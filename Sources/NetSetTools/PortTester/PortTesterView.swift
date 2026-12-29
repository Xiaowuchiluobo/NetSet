import AppKit
import NetSetCore
import SwiftUI

public struct LivePortTesterToolModule: NetToolModule {
    public let id = "port-tester"
    public let title = "端口测试"
    public let subtitle = "单端口、多端口及端口范围并发 TCP 探测，支持绑定指定源 IP / 出口网卡"
    public let systemImage = "bolt.horizontal.circle"
    public let category: ToolCategory = .diagnostics
    public let phaseNote = "已就绪"
    public let isImplemented = true

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(PortTesterView(context: context))
    }
}

private struct SourceIPOption: Identifiable, Hashable {
    var id: String { ipAddress }
    let ipAddress: String
    let displayLabel: String
    let isFromSelectedInterface: Bool
}

private struct PortTesterView: View {
    let context: ToolLaunchContext

    private static let timeoutOptions: [Int] = [500, 1000, 2000, 3000]

    @State private var hostInput = ""
    @State private var portsInput = "22,80,443,8000-8010"
    @State private var selectedSourceIP = ""
    @State private var timeoutMs = 1000
    @State private var openOnly = false

    @State private var isScanning = false
    @State private var activeTargetHost = ""
    @State private var activeSourceIP = ""
    @State private var scanRunID: UUID?
    @State private var scanTask: Task<Void, Never>?

    @State private var totalPortsCount = 0
    @State private var resultsByPort: [UInt16: PortScanResult] = [:]
    @State private var errorMessage: String?
    @State private var localToastMessage: String?
    @State private var toastClearTask: Task<Void, Never>?

    private var parsedPortsResult: Result<[UInt16], PortSpecError> {
        PortSpecParser.parse(portsInput)
    }

    private var trimmedHost: String {
        hostInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sourceIPOptions: (selected: [SourceIPOption], others: [SourceIPOption]) {
        var seen = Set<String>()
        var selectedOptions: [SourceIPOption] = []
        var otherOptions: [SourceIPOption] = []

        func appendOptions(from nic: NetworkInterface, isSelected: Bool) {
            let sortedEntries = nic.ipv4.addresses.sorted { lhs, rhs in
                if lhs.isPrimary != rhs.isPrimary {
                    return lhs.isPrimary && !rhs.isPrimary
                }
                return false
            }
            for entry in sortedEntries {
                let ip = entry.address.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ip.isEmpty, seen.insert(ip).inserted else { continue }
                var title = "\(nic.bsdName) · \(ip)"
                if entry.isPrimary {
                    title += " (主)"
                }
                let trimmedLabel = entry.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedLabel.isEmpty {
                    title += " · \(trimmedLabel)"
                }
                let option = SourceIPOption(
                    ipAddress: ip,
                    displayLabel: title,
                    isFromSelectedInterface: isSelected
                )
                if isSelected {
                    selectedOptions.append(option)
                } else {
                    otherOptions.append(option)
                }
            }
        }

        let selectedNIC = context.selectedInterface
        if let selectedNIC {
            appendOptions(from: selectedNIC, isSelected: true)
        }

        let remainingNICs = context.interfaces
            .filter { $0.id != selectedNIC?.id }
            .sorted { $0.serviceOrder < $1.serviceOrder }
        for nic in remainingNICs {
            appendOptions(from: nic, isSelected: false)
        }

        return (selectedOptions, otherOptions)
    }

    private var allAvailableSourceIPs: Set<String> {
        let grouped = sourceIPOptions
        return Set((grouped.selected + grouped.others).map(\.ipAddress))
    }

    private var sortedResults: [PortScanResult] {
        resultsByPort.values.sorted { $0.port < $1.port }
    }

    private var displayedResults: [PortScanResult] {
        if openOnly {
            return sortedResults.filter { $0.state.isOpen }
        }
        return sortedResults
    }

    private var openCount: Int {
        resultsByPort.values.reduce(0) { $0 + ($1.state.isOpen ? 1 : 0) }
    }

    private var refusedCount: Int {
        resultsByPort.values.reduce(0) { $0 + ($1.state.isRefused ? 1 : 0) }
    }

    private var timeoutCount: Int {
        resultsByPort.values.reduce(0) { $0 + ($1.state.isTimeout ? 1 : 0) }
    }

    private var errorCount: Int {
        resultsByPort.values.reduce(0) { partial, result in
            if case .error = result.state { return partial + 1 }
            return partial
        }
    }

    private var completedPortsCount: Int {
        resultsByPort.count
    }

    private var progressValue: Double {
        guard totalPortsCount > 0 else { return 0 }
        return min(1.0, Double(completedPortsCount) / Double(totalPortsCount))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputCard

                    if let errorMessage {
                        errorBanner(errorMessage)
                    }

                    summaryCard
                    resultsCard
                }
                .padding(20)
            }

            if let localToastMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(localToastMessage)
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            applyPrefillHost(context.prefillHost)
            reconcileSelectedSourceIP()
        }
        .onChange(of: context.prefillHost) { _, newValue in
            applyPrefillHost(newValue)
        }
        .onChange(of: context.interfaces) { _, _ in
            reconcileSelectedSourceIP()
        }
        .onDisappear {
            stopScan()
            toastClearTask?.cancel()
            toastClearTask = nil
        }
    }

    private var inputCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("目标主机")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("例如 192.168.1.1 或 device.local", text: $hostInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .onSubmit {
                                startScan()
                            }
                    }

                    if isScanning {
                        Button(role: .destructive) {
                            stopScan()
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                                .frame(minWidth: 96)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            startScan()
                        } label: {
                            Label("开始探测 ↵", systemImage: "bolt.horizontal.circle.fill")
                                .frame(minWidth: 96)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button {
                        context.onOpenTool?("ping-tool", trimmedHost)
                    } label: {
                        Label("Ping 此主机", systemImage: "waveform.path.ecg")
                    }
                    .buttonStyle(.bordered)
                    .disabled(trimmedHost.isEmpty || context.onOpenTool == nil)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("端口表达式")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        portCountBadge
                    }

                    TextField("例如 22,80,443,8000-8010", text: $portsInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit {
                            startScan()
                        }

                    HStack(spacing: 6) {
                        Text("预设:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(PortSpecParser.presets) { preset in
                            let isSelected = normalizedSpec(portsInput) == normalizedSpec(preset.portsText)
                            Button {
                                portsInput = preset.portsText
                                errorMessage = nil
                            } label: {
                                Text(preset.title)
                                    .font(.caption2.weight(isSelected ? .semibold : .medium))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }

                Divider()

                HStack(spacing: 14) {
                    HStack(spacing: 6) {
                        Text("源 IP 绑定")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        let grouped = sourceIPOptions
                        Picker("源 IP 绑定", selection: $selectedSourceIP) {
                            Text("自动（系统路由）").tag("")
                            if !grouped.selected.isEmpty {
                                ForEach(grouped.selected) { option in
                                    Text(option.displayLabel).tag(option.ipAddress)
                                }
                            }
                            if !grouped.selected.isEmpty && !grouped.others.isEmpty {
                                Divider()
                            }
                            if !grouped.others.isEmpty {
                                ForEach(grouped.others) { option in
                                    Text(option.displayLabel).tag(option.ipAddress)
                                }
                            }
                        }
                        .labelsHidden()
                        .frame(minWidth: 230, maxWidth: 320)
                    }

                    HStack(spacing: 6) {
                        Text("超时")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("超时", selection: $timeoutMs) {
                            ForEach(Self.timeoutOptions, id: \.self) { ms in
                                Text("\(ms)ms").tag(ms)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }

                    Spacer(minLength: 0)

                    if !selectedSourceIP.isEmpty {
                        statusPill(
                            text: "已绑定 \(selectedSourceIP)",
                            color: .accentColor,
                            systemImage: "link"
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var portCountBadge: some View {
        switch parsedPortsResult {
        case .success(let ports):
            Text("共 \(ports.count) 个端口（上限 \(PortSpecParser.maxPorts)）")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        case .failure(let error):
            Text(error.errorDescription ?? "端口表达式无效")
                .font(.caption2)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    private var summaryCard: some View {
        cardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    if isScanning {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(statusSummaryText)
                        .font(.subheadline.weight(.medium))

                    Spacer()

                    counterBadge(title: "开放", count: openCount, color: .green)
                    counterBadge(title: "拒绝", count: refusedCount, color: .orange)
                    counterBadge(title: "超时", count: timeoutCount, color: .secondary)
                    if errorCount > 0 {
                        counterBadge(title: "错误", count: errorCount, color: .red)
                    }

                    Divider()
                        .frame(height: 16)

                    Toggle("仅看开放端口", isOn: $openOnly)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    Button {
                        copyText(formattedReport, label: "端口探测结果")
                    } label: {
                        Label("复制结果", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(sortedResults.isEmpty)
                }

                ProgressView(value: progressValue)
                    .progressViewStyle(.linear)
            }
        }
    }

    private var resultsCard: some View {
        cardContainer(padding: 0) {
            VStack(spacing: 0) {
                resultsHeaderRow
                Divider()

                if displayedResults.isEmpty {
                    emptyResultsView
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(displayedResults) { result in
                            resultRow(result)
                            if result.id != displayedResults.last?.id {
                                Divider()
                                    .padding(.horizontal, 14)
                            }
                        }
                    }
                }
            }
        }
    }

    private var resultsHeaderRow: some View {
        HStack(spacing: 12) {
            Text("端口")
                .frame(width: 72, alignment: .leading)
            Text("服务")
                .frame(width: 112, alignment: .leading)
            Text("状态")
                .frame(width: 84, alignment: .leading)
            Text("RTT / 详情")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("复制")
                .frame(width: 56, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.03))
    }

    private func resultRow(_ result: PortScanResult) -> some View {
        let hostForCopy = activeTargetHost.isEmpty ? trimmedHost : activeTargetHost
        let copyPayload = "\(hostForCopy):\(result.port)"

        return Button {
            copyText(copyPayload, label: copyPayload)
        } label: {
            HStack(spacing: 12) {
                Text("\(result.port)")
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .frame(width: 72, alignment: .leading)

                Text(result.serviceName)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(result.serviceName == "—" ? .secondary : .primary)
                    .frame(width: 112, alignment: .leading)

                statePill(for: result.state)
                    .frame(width: 84, alignment: .leading)

                stateDetailText(for: result.state)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击复制 \(copyPayload)")
    }

    @ViewBuilder
    private var emptyResultsView: some View {
        VStack(spacing: 8) {
            if isScanning && openOnly {
                Image(systemName: "hourglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("正在探测中，暂未发现开放端口…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if !sortedResults.isEmpty && openOnly {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("当前筛选下没有开放端口")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("取消勾选「仅看开放端口」可查看全部 \(sortedResults.count) 条结果")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if isScanning {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                Text("正在并发探测 \(activeTargetHost)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("输入目标主机与端口范围后点击「开始探测」")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("多 IP 调试时可在「源 IP 绑定」中强制指定本地出口源地址")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button {
                errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.red.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.3), lineWidth: 1)
        )
    }

    private func statePill(for state: PortProbeState) -> some View {
        switch state {
        case .open:
            return statusPill(text: "开放", color: .green, showDot: true)
        case .refused:
            return statusPill(text: "拒绝", color: .orange, showDot: true)
        case .timeout:
            return statusPill(text: "超时", color: .secondary, showDot: true)
        case .error:
            return statusPill(text: "错误", color: .red, showDot: true)
        }
    }

    @ViewBuilder
    private func stateDetailText(for state: PortProbeState) -> some View {
        switch state {
        case .open(let ms):
            Text(String(format: "%.1f ms", ms))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.primary)
        case .refused(let ms):
            Text(String(format: "%.1f ms（RST 拒绝）", ms))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
        case .timeout:
            Text("超过 \(timeoutMs) ms 无响应")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
        case .error(let reason):
            Text(reason)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }

    private func counterBadge(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(.caption, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
        }
    }

    private func statusPill(
        text: String,
        color: Color,
        systemImage: String? = nil,
        showDot: Bool = false
    ) -> some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule())
    }

    private func cardContainer<Content: View>(
        padding: CGFloat = 14,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }

    private var statusSummaryText: String {
        if totalPortsCount == 0 {
            return "等待探测"
        }
        let target = activeTargetHost.isEmpty ? trimmedHost : activeTargetHost
        let sourceSuffix = activeSourceIP.isEmpty ? "自动路由" : "源 IP \(activeSourceIP)"
        if isScanning {
            return "探测中 \(completedPortsCount)/\(totalPortsCount) · \(target)（\(sourceSuffix)）"
        }
        return "已完成 \(completedPortsCount)/\(totalPortsCount) · \(target)（\(sourceSuffix)）"
    }

    private var formattedReport: String {
        let target = activeTargetHost.isEmpty ? trimmedHost : activeTargetHost
        let sourceLabel = activeSourceIP.isEmpty ? "自动（系统路由）" : activeSourceIP
        var lines: [String] = [
            "目标: \(target) | 源 IP: \(sourceLabel) | 超时: \(timeoutMs)ms",
            "统计: 开放 \(openCount) / 拒绝 \(refusedCount) / 超时 \(timeoutCount) / 错误 \(errorCount)"
        ]
        for result in displayedResults {
            let stateText: String
            switch result.state {
            case .open(let ms):
                stateText = String(format: "OPEN %.1fms", ms)
            case .refused(let ms):
                stateText = String(format: "REFUSED %.1fms", ms)
            case .timeout:
                stateText = "TIMEOUT"
            case .error(let reason):
                stateText = "ERROR (\(reason))"
            }
            lines.append("\(target):\(result.port) [\(result.serviceName)] -> \(stateText)")
        }
        return lines.joined(separator: "\n")
    }

    private func normalizedSpec(_ raw: String) -> String {
        raw.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "，", with: ",")
    }

    private func applyPrefillHost(_ prefill: String?) {
        guard let trimmed = prefill?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return
        }
        hostInput = trimmed
    }

    private func reconcileSelectedSourceIP() {
        guard !selectedSourceIP.isEmpty else { return }
        if !allAvailableSourceIPs.contains(selectedSourceIP) {
            selectedSourceIP = ""
        }
    }

    private func copyText(_ text: String, label: String) {
        if let onCopyText = context.onCopyText {
            onCopyText(text, label)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        withAnimation(.easeInOut(duration: 0.18)) {
            localToastMessage = "已复制：\(label)"
        }
        toastClearTask?.cancel()
        toastClearTask = Task {
            try? await Task.sleep(for: .seconds(2.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                localToastMessage = nil
            }
        }
    }

    private func stopScan() {
        scanRunID = nil
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    private func startScan() {
        let host = trimmedHost
        guard !host.isEmpty else {
            errorMessage = PortScannerError.emptyHost.errorDescription
            return
        }

        let ports: [UInt16]
        switch PortSpecParser.parse(portsInput) {
        case .success(let parsed):
            ports = parsed
        case .failure(let error):
            errorMessage = error.errorDescription
            return
        }

        stopScan()

        let runID = UUID()
        let chosenSourceIP = selectedSourceIP
        let chosenTimeoutMs = timeoutMs

        scanRunID = runID
        activeTargetHost = host
        activeSourceIP = chosenSourceIP
        totalPortsCount = ports.count
        resultsByPort = [:]
        errorMessage = nil
        isScanning = true

        scanTask = Task {
            let targetAddr: in_addr
            do {
                targetAddr = try await TCPPortScanner.resolveIPv4HostAsync(host)
            } catch {
                guard !Task.isCancelled, scanRunID == runID else { return }
                errorMessage = error.localizedDescription
                isScanning = false
                scanTask = nil
                scanRunID = nil
                return
            }

            guard !Task.isCancelled, scanRunID == runID else { return }

            let stream = TCPPortScanner.scan(
                targetAddr: targetAddr,
                ports: ports,
                sourceIP: chosenSourceIP.isEmpty ? nil : chosenSourceIP,
                timeoutMs: chosenTimeoutMs,
                maxConcurrency: 32
            )

            for await result in stream {
                if Task.isCancelled || scanRunID != runID { break }
                resultsByPort[result.port] = result
            }

            guard scanRunID == runID else { return }
            isScanning = false
            scanTask = nil
            scanRunID = nil
        }
    }
}
