import AppKit
import NetSetCore
import SwiftUI

public struct LivePortTesterToolModule: NetToolModule {
    public let id = "port-tester"
    public let title = "端口测试"
    public let subtitle = "并发端口扫描与连续 TCPing 探测，支持绑定源 IP 与实时时延监控"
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

private enum PortTesterMode: String, CaseIterable, Identifiable {
    case scan
    case tcpPing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .scan: return "端口扫描"
        case .tcpPing: return "连续 TCPing"
        }
    }

    var systemImage: String {
        switch self {
        case .scan: return "bolt.horizontal.circle"
        case .tcpPing: return "waveform.path.ecg.rectangle"
        }
    }
}

private struct TCPingPortPreset: Identifiable, Hashable {
    var id: UInt16 { port }
    let port: UInt16
    let label: String
}

private struct PortTesterView: View {
    let context: ToolLaunchContext

    private static let timeoutOptions: [Int] = [500, 1000, 2000, 3000]
    private static let tcpPingIntervalOptions: [(ms: Int, label: String)] = [
        (500, "0.5s"),
        (1000, "1s"),
        (2000, "2s"),
        (5000, "5s")
    ]
    private static let tcpPingCountOptions: [(count: Int, label: String)] = [
        (0, "持续"),
        (4, "4 次"),
        (10, "10 次"),
        (20, "20 次"),
        (50, "50 次")
    ]
    private static let tcpPingPresets: [TCPingPortPreset] = [
        TCPingPortPreset(port: 22, label: "22 SSH"),
        TCPingPortPreset(port: 80, label: "80 HTTP"),
        TCPingPortPreset(port: 443, label: "443 HTTPS"),
        TCPingPortPreset(port: 3389, label: "3389 RDP"),
        TCPingPortPreset(port: 502, label: "502 Modbus"),
        TCPingPortPreset(port: 8080, label: "8080"),
        TCPingPortPreset(port: 23, label: "23 Telnet")
    ]
    private static let maxTCPingChartSamples = 60
    private static let maxTCPingLogEvents = 500

    @State private var mode: PortTesterMode = .scan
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

    // Continuous TCPing state
    @State private var tcpPingPortInput = "80"
    @State private var tcpPingIntervalMs = 1000
    @State private var tcpPingMaxCount = 0
    @State private var isTCPinging = false
    @State private var tcpPingRunID: UUID?
    @State private var tcpPingTask: Task<Void, Never>?
    @State private var tcpPingEvents: [TCPingEvent] = []
    @State private var tcpPingChartSamples: [TCPingEvent] = []
    @State private var tcpPingStats = TCPingStats()
    @State private var activeTCPingHost = ""
    @State private var activeTCPingPort: UInt16 = 80
    @State private var activeTCPingSourceIP = ""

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
                    modeSwitcherBar

                    if mode == .scan {
                        inputCard

                        if let errorMessage {
                            errorBanner(errorMessage)
                        }

                        summaryCard
                        resultsCard
                    } else {
                        tcpPingControlCard

                        if let errorMessage {
                            errorBanner(errorMessage)
                        }

                        tcpPingStatCards
                        tcpPingChartCard
                        tcpPingLogCard
                    }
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
        .onChange(of: context.prefillHost) { newValue in
            applyPrefillHost(newValue)
        }
        .onChange(of: context.interfaces) { _ in
            reconcileSelectedSourceIP()
        }
        .onDisappear {
            stopScan()
            stopTCPing()
            toastClearTask?.cancel()
            toastClearTask = nil
        }
    }

    private var modeSwitcherBar: some View {
        HStack(spacing: 10) {
            Picker("模式", selection: $mode) {
                ForEach(PortTesterMode.allCases) { item in
                    Label(item.title, systemImage: item.systemImage).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)

            Text(mode == .scan ? "批量并发探测开放端口，点击行内「TCPing」可转入持续监测" : "按固定间隔持续发起 TCP 三次握手，观测端口连通性与时延波动")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: 0)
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
            Text("操作")
                .frame(width: 112, alignment: .trailing)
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

        return HStack(spacing: 12) {
            Button {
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
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击复制 \(copyPayload)")

            HStack(spacing: 6) {
                Button {
                    launchTCPing(host: hostForCopy, port: result.port)
                } label: {
                    Text("TCPing")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .fixedSize()
                .help("对 \(hostForCopy):\(result.port) 发起连续 TCPing 监测")

                Button {
                    copyText(copyPayload, label: copyPayload)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("复制 \(copyPayload)")
            }
            .frame(width: 112, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Continuous TCPing UI

    private var tcpPingControlCard: some View {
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
                                startTCPing()
                            }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("目标端口")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("80", text: $tcpPingPortInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 100)
                            .onSubmit {
                                startTCPing()
                            }
                    }

                    if isTCPinging {
                        Button(role: .destructive) {
                            stopTCPing()
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                                .frame(minWidth: 110)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .fixedSize()
                    } else {
                        Button {
                            startTCPing()
                        } label: {
                            Label("开始 TCPing ↵", systemImage: "waveform.path.ecg.rectangle")
                                .frame(minWidth: 110)
                        }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                    }

                    Button {
                        context.onOpenTool?("ping-tool", trimmedHost)
                    } label: {
                        Label("Ping 此主机", systemImage: "waveform.path.ecg")
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .disabled(trimmedHost.isEmpty || context.onOpenTool == nil)
                }

                HStack(spacing: 6) {
                    Text("常用端口:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(Self.tcpPingPresets) { preset in
                        let isSelected = tcpPingPortInput.trimmingCharacters(in: .whitespacesAndNewlines) == String(preset.port)
                        Button {
                            tcpPingPortInput = String(preset.port)
                            errorMessage = nil
                        } label: {
                            Text(preset.label)
                                .font(.system(.caption2, design: .monospaced).weight(isSelected ? .semibold : .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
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
                        .frame(minWidth: 210, maxWidth: 280)
                    }

                    HStack(spacing: 6) {
                        Text("间隔")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("间隔", selection: $tcpPingIntervalMs) {
                            ForEach(Self.tcpPingIntervalOptions, id: \.ms) { option in
                                Text(option.label).tag(option.ms)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 78)
                    }

                    HStack(spacing: 6) {
                        Text("次数")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("次数", selection: $tcpPingMaxCount) {
                            ForEach(Self.tcpPingCountOptions, id: \.count) { option in
                                Text(option.label).tag(option.count)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 82)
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
                        .frame(width: 92)
                    }

                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var tcpPingStatCards: some View {
        let rateColor: Color = {
            guard tcpPingStats.sentCount > 0 else { return .secondary }
            if tcpPingStats.successRatePercent >= 99 { return .green }
            if tcpPingStats.successRatePercent >= 50 { return .orange }
            return .red
        }()

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 112), spacing: 10)],
            spacing: 10
        ) {
            tcpPingStatTile(title: "已发", value: "\(tcpPingStats.sentCount)", color: .primary)
            tcpPingStatTile(title: "开放", value: "\(tcpPingStats.openCount)", color: .green)
            tcpPingStatTile(title: "拒绝 RST", value: "\(tcpPingStats.refusedCount)", color: tcpPingStats.refusedCount > 0 ? .orange : .secondary)
            tcpPingStatTile(title: "超时/错误", value: "\(tcpPingStats.failedCount)", color: tcpPingStats.failedCount > 0 ? .red : .secondary)
            tcpPingStatTile(
                title: "成功率",
                value: tcpPingStats.sentCount > 0 ? String(format: "%.1f%%", tcpPingStats.successRatePercent) : "—",
                color: rateColor
            )
            tcpPingStatTile(title: "最小 RTT (ms)", value: formatLatency(tcpPingStats.minLatencyMs), color: .primary)
            tcpPingStatTile(title: "平均 RTT (ms)", value: formatLatency(tcpPingStats.avgLatencyMs), color: .primary)
            tcpPingStatTile(title: "最大 RTT (ms)", value: formatLatency(tcpPingStats.maxLatencyMs), color: .primary)
        }
    }

    private func tcpPingStatTile(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.92),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var tcpPingChartCard: some View {
        cardContainer(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("TCP 握手时延波动")
                        .font(.headline)
                    Text("最近 \(tcpPingChartSamples.count) 个样本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let latest = tcpPingChartSamples.last {
                        statePill(for: latest.state)
                        if let ms = latest.state.latencyMs {
                            Text(String(format: "%.2f ms", ms))
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 10) {
                        legendDot(color: .green, label: "开放")
                        legendDot(color: .orange, label: "RST 拒绝")
                        legendDot(color: .red, label: "超时/错误")
                    }
                }

                if tcpPingChartSamples.isEmpty {
                    Text("尚无 TCPing 样本，输入目标主机与端口后点击「开始 TCPing」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .center)
                } else {
                    let windowMax = tcpPingChartSamples.compactMap { $0.state.latencyMs }.max() ?? 1
                    let scale = max(windowMax, 1.0)
                    HStack(alignment: .bottom, spacing: 2) {
                        ForEach(tcpPingChartSamples) { event in
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(tcpPingBarColor(for: event.state))
                                .frame(width: 7, height: tcpPingBarHeight(for: event.state, scale: scale))
                                .help(event.displayText)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .bottomLeading)
                }
            }
        }
    }

    private var tcpPingLogCard: some View {
        cardContainer(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("TCPing 实时日志")
                        .font(.headline)
                    if isTCPinging {
                        ProgressView()
                            .controlSize(.mini)
                        Text("\(activeTCPingHost):\(activeTCPingPort)\(activeTCPingSourceIP.isEmpty ? "" : " (源 \(activeTCPingSourceIP))")")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button {
                        clearTCPingResults()
                    } label: {
                        Label("清空", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(tcpPingEvents.isEmpty)

                    Button {
                        copyText(formattedTCPingLog, label: "TCPing 日志")
                    } label: {
                        Label("复制日志", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(tcpPingEvents.isEmpty)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if tcpPingEvents.isEmpty {
                                Text("等待 TCPing 探测输出…")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            } else {
                                ForEach(tcpPingEvents) { event in
                                    Text(event.displayText)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(tcpPingLogColor(for: event.state))
                                        .textSelection(.enabled)
                                        .id(event.id)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 190, maxHeight: 290)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                    .onChange(of: tcpPingEvents.count) { _ in
                        if let lastID = tcpPingEvents.last?.id {
                            proxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 8, height: 12)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func tcpPingBarColor(for state: PortProbeState) -> Color {
        switch state {
        case .open: return .green
        case .refused: return .orange
        case .timeout, .error: return .red
        }
    }

    private func tcpPingBarHeight(for state: PortProbeState, scale: Double) -> CGFloat {
        switch state {
        case .open(let ms), .refused(let ms):
            return max(4, CGFloat((ms / scale) * 52))
        case .timeout, .error:
            return 56
        }
    }

    private func tcpPingLogColor(for state: PortProbeState) -> Color {
        switch state {
        case .open: return .green
        case .refused: return .orange
        case .timeout, .error: return .red
        }
    }

    private func formatLatency(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.2f", value)
    }

    private var formattedTCPingLog: String {
        let header = "TCPing \(activeTCPingHost):\(activeTCPingPort) | 源 IP: \(activeTCPingSourceIP.isEmpty ? "自动" : activeTCPingSourceIP) | 已发 \(tcpPingStats.sentCount) / 开放 \(tcpPingStats.openCount) / RST \(tcpPingStats.refusedCount) / 失败 \(tcpPingStats.failedCount) | 成功率 \(String(format: "%.1f%%", tcpPingStats.successRatePercent))"
        return ([header] + tcpPingEvents.map(\.displayText)).joined(separator: "\n")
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

    private func stopTCPing() {
        tcpPingRunID = nil
        tcpPingTask?.cancel()
        tcpPingTask = nil
        isTCPinging = false
    }

    private func clearTCPingResults() {
        tcpPingEvents = []
        tcpPingChartSamples = []
        tcpPingStats = TCPingStats()
    }

    private func launchTCPing(host: String, port: UInt16) {
        stopScan()
        hostInput = host
        tcpPingPortInput = String(port)
        mode = .tcpPing
        startTCPing()
    }

    private func startTCPing() {
        let host = trimmedHost
        guard !host.isEmpty else {
            errorMessage = PortScannerError.emptyHost.errorDescription
            return
        }

        let trimmedPort = tcpPingPortInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(trimmedPort), port >= 1 else {
            errorMessage = "请输入有效端口号（1-65535）"
            return
        }

        stopScan()
        stopTCPing()
        clearTCPingResults()

        let runID = UUID()
        let chosenSourceIP = selectedSourceIP
        let chosenIntervalMs = tcpPingIntervalMs
        let chosenTimeoutMs = timeoutMs
        let chosenMaxCount: Int? = tcpPingMaxCount > 0 ? tcpPingMaxCount : nil

        tcpPingRunID = runID
        activeTCPingHost = host
        activeTCPingPort = port
        activeTCPingSourceIP = chosenSourceIP
        errorMessage = nil
        isTCPinging = true

        tcpPingTask = Task {
            let stream = TCPPortScanner.tcpPing(
                host: host,
                port: port,
                sourceIP: chosenSourceIP.isEmpty ? nil : chosenSourceIP,
                intervalMs: chosenIntervalMs,
                timeoutMs: chosenTimeoutMs,
                maxCount: chosenMaxCount
            )

            for await event in stream {
                if Task.isCancelled || tcpPingRunID != runID { break }
                tcpPingStats.record(event)
                tcpPingEvents.append(event)
                if tcpPingEvents.count > Self.maxTCPingLogEvents {
                    tcpPingEvents.removeFirst(tcpPingEvents.count - Self.maxTCPingLogEvents)
                }
                tcpPingChartSamples.append(event)
                if tcpPingChartSamples.count > Self.maxTCPingChartSamples {
                    tcpPingChartSamples.removeFirst(tcpPingChartSamples.count - Self.maxTCPingChartSamples)
                }
            }

            guard tcpPingRunID == runID else { return }
            isTCPinging = false
            tcpPingTask = nil
            tcpPingRunID = nil
        }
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
        stopTCPing()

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
