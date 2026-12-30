import AppKit
import NetSetCore
import SwiftUI

public struct LiveSubnetScanToolModule: NetToolModule {
    public let id = "subnet-scan"
    public let title = "网段通断测试"
    public let subtitle = "并发扫描指定 CIDR 或 IP 范围段内主机的通断与延迟，支持绑定网卡 / 源 IP"
    public let systemImage = "dot.radiowaves.left.and.right"
    public let category: ToolCategory = .diagnostics
    public let phaseNote = "已就绪"
    public let isImplemented = true

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(SubnetScanView(context: context))
    }
}

private enum SubnetScanViewMode: String, CaseIterable, Identifiable {
    case list
    case matrix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: return "列表视图"
        case .matrix: return "色块矩阵"
        }
    }

    var systemImage: String {
        switch self {
        case .list: return "list.bullet"
        case .matrix: return "square.grid.3x3.fill"
        }
    }
}

private struct SubnetChip: Identifiable, Hashable {
    var id: String { "\(interfaceBSD):\(cidr)" }
    let interfaceBSD: String
    let cidr: String
    let label: String
}

private struct EgressOption: Identifiable, Hashable {
    var id: SubnetEgressBinding { binding }
    let binding: SubnetEgressBinding
    let displayLabel: String
}

private struct SubnetScanView: View {
    let context: ToolLaunchContext

    private static let timeoutOptions: [Int] = [250, 400, 800, 1500]
    private static let probeCountOptions: [Int] = [1, 2, 3]
    private static let concurrencyOptions: [Int] = [16, 32, 64]

    @State private var targetInput = ""
    @State private var selectedEgress: SubnetEgressBinding = .automatic
    @State private var timeoutMs = 400
    @State private var probeCount = 2
    @State private var maxConcurrency = 32
    @State private var viewMode: SubnetScanViewMode = .list
    @State private var onlineOnly = false
    @State private var searchText = ""

    @State private var isScanning = false
    @State private var isEnrichingARP = false
    @State private var activePlan: SubnetScanPlan?
    @State private var activeEgress: SubnetEgressBinding = .automatic
    @State private var resultsByIP: [String: SubnetHostResult] = [:]
    @State private var selectedHostIP: String?
    @State private var scanRunID: UUID?
    @State private var scanTask: Task<Void, Never>?
    @State private var arpTask: Task<Void, Never>?
    @State private var submitErrorMessage: String?

    @State private var localToastMessage: String?
    @State private var toastClearTask: Task<Void, Never>?

    private var trimmedTarget: String {
        targetInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedTargetResult: Result<SubnetScanPlan, SubnetTargetError> {
        SubnetTargetParser.parse(targetInput)
    }

    private var inlineValidationError: String? {
        if let submitErrorMessage {
            return submitErrorMessage
        }
        guard !trimmedTarget.isEmpty else { return nil }
        if case .failure(let error) = parsedTargetResult {
            return error.errorDescription
        }
        return nil
    }

    private var localIPs: Set<String> {
        Set(context.interfaces.flatMap { $0.ipv4.addresses.map(\.address) })
    }

    private var suggestedSubnetChips: [SubnetChip] {
        let prioritizedInterfaces = context.interfaces
            .filter { !$0.isVirtual && !$0.ipv4.addresses.isEmpty }
            .sorted { lhs, rhs in
                func priority(_ nic: NetworkInterface) -> Int {
                    if nic.isExternalDebugCandidate && nic.linkStatus == .connected { return 0 }
                    if nic.kind == .wifi && nic.linkStatus == .connected { return 1 }
                    if nic.linkStatus == .connected { return 2 }
                    if nic.isHardwarePresent { return 3 }
                    return 4
                }
                let lp = priority(lhs)
                let rp = priority(rhs)
                if lp != rp { return lp < rp }
                return lhs.serviceOrder < rhs.serviceOrder
            }

        var seen = Set<String>()
        var chips: [SubnetChip] = []
        for nic in prioritizedInterfaces {
            let sortedEntries = nic.ipv4.addresses.sorted { lhs, rhs in
                if lhs.isPrimary != rhs.isPrimary {
                    return lhs.isPrimary && !rhs.isPrimary
                }
                return false
            }
            var nicChipCount = 0
            for entry in sortedEntries {
                guard let cidr = SubnetTargetParser.suggestedCIDR(for: entry),
                      seen.insert(cidr).inserted else {
                    continue
                }
                let chipLabel = nicChipCount == 0 ? "\(nic.bsdName): \(cidr)" : cidr
                chips.append(SubnetChip(interfaceBSD: nic.bsdName, cidr: cidr, label: chipLabel))
                nicChipCount += 1
            }
        }
        return chips
    }

    private var interfaceEgressOptions: [EgressOption] {
        let selectedID = context.selectedInterface?.id
        let ordered = context.interfaces
            .filter { $0.kind != .virtual }
            .sorted { lhs, rhs in
                let lhsSelected = lhs.id == selectedID
                let rhsSelected = rhs.id == selectedID
                if lhsSelected != rhsSelected { return lhsSelected }
                return lhs.serviceOrder < rhs.serviceOrder
            }
        var seen = Set<String>()
        return ordered.compactMap { nic in
            guard seen.insert(nic.bsdName).inserted else { return nil }
            return EgressOption(
                binding: .interface(bsdName: nic.bsdName),
                displayLabel: "绑定网卡 (-b \(nic.bsdName)) · \(nic.displayName)"
            )
        }
    }

    private var sourceIPEgressOptions: [EgressOption] {
        let selectedID = context.selectedInterface?.id
        let orderedNICs = context.interfaces.sorted { lhs, rhs in
            let lhsSelected = lhs.id == selectedID
            let rhsSelected = rhs.id == selectedID
            if lhsSelected != rhsSelected { return lhsSelected }
            return lhs.serviceOrder < rhs.serviceOrder
        }
        var seen = Set<String>()
        var options: [EgressOption] = []
        for nic in orderedNICs {
            let sortedEntries = nic.ipv4.addresses.sorted { lhs, rhs in
                if lhs.isPrimary != rhs.isPrimary {
                    return lhs.isPrimary && !rhs.isPrimary
                }
                return false
            }
            for entry in sortedEntries {
                let ip = entry.address.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ip.isEmpty, seen.insert(ip).inserted else { continue }
                var label = "源 IP (-S \(ip)) · \(nic.bsdName)"
                if entry.isPrimary {
                    label += " (主)"
                }
                options.append(EgressOption(binding: .sourceIP(ip), displayLabel: label))
            }
        }
        return options
    }

    private var validEgressBindings: Set<SubnetEgressBinding> {
        var bindings: Set<SubnetEgressBinding> = [.automatic]
        for option in interfaceEgressOptions { bindings.insert(option.binding) }
        for option in sourceIPEgressOptions { bindings.insert(option.binding) }
        return bindings
    }

    private var orderedResults: [SubnetHostResult] {
        guard let plan = activePlan else { return [] }
        return plan.hosts.compactMap { resultsByIP[$0] }
    }

    private var displayedResults: [SubnetHostResult] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return orderedResults.filter { item in
            if onlineOnly && !item.state.isOnline {
                return false
            }
            if !query.isEmpty {
                let haystacks = [
                    item.ipAddress,
                    item.macAddress ?? "",
                    item.vendor ?? ""
                ]
                if !haystacks.contains(where: { $0.lowercased().contains(query) }) {
                    return false
                }
            }
            return true
        }
    }

    private var totalCount: Int {
        activePlan?.hosts.count ?? 0
    }

    private var onlineCount: Int {
        resultsByIP.values.reduce(0) { $0 + ($1.state.isOnline ? 1 : 0) }
    }

    private var offlineCount: Int {
        resultsByIP.values.reduce(0) { $0 + ($1.state.isOffline ? 1 : 0) }
    }

    private var completedCount: Int {
        onlineCount + offlineCount
    }

    private var progressValue: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, Double(completedCount) / Double(totalCount))
    }

    private var isMatrixAvailable: Bool {
        activePlan?.isMatrixFriendly ?? true
    }

    private var preferredARPInterface: String? {
        if case .interface(let bsd) = activeEgress {
            return bsd
        }
        return context.selectedInterface?.bsdName
    }

    private var onlineIPsText: String {
        orderedResults
            .filter { $0.state.isOnline }
            .map(\.ipAddress)
            .joined(separator: "\n")
    }

    private var selectedHostResult: SubnetHostResult? {
        guard let selectedHostIP else { return nil }
        return resultsByIP[selectedHostIP]
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputCard
                    summaryAndToolbarCard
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
            applyInitialTargetIfNeeded()
            reconcileSelectedEgress()
        }
        .onChange(of: context.prefillHost) { newValue in
            applyPrefillHost(newValue)
        }
        .onChange(of: context.interfaces) { _ in
            reconcileSelectedEgress()
        }
        .onChange(of: targetInput) { _ in
            submitErrorMessage = nil
        }
        .onDisappear {
            stopScan()
            toastClearTask?.cancel()
            toastClearTask = nil
        }
    }

    // MARK: - Input & Control Card

    private var inputCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("目标网段 / IP 范围")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            targetCountBadge
                        }

                        TextField("如 192.168.1.0/24、192.168.1.1-50 或 192.168.1.10-192.168.1.20", text: $targetInput)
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
                                .frame(minWidth: 104)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            startScan()
                        } label: {
                            Label("开始扫描 ↵", systemImage: "dot.radiowaves.left.and.right")
                                .frame(minWidth: 104)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if let errorText = inlineValidationError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if !suggestedSubnetChips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text("当前网卡网段:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            ForEach(suggestedSubnetChips) { chip in
                                let isSelected = trimmedTarget == chip.cidr
                                Button {
                                    targetInput = chip.cidr
                                    submitErrorMessage = nil
                                } label: {
                                    Text(chip.label)
                                        .font(.system(.caption2, design: .monospaced).weight(isSelected ? .semibold : .medium))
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
                        }
                    }
                }

                Divider()

                HStack(spacing: 14) {
                    HStack(spacing: 6) {
                        Text("出口绑定")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("出口绑定", selection: $selectedEgress) {
                            Text("自动（系统路由）").tag(SubnetEgressBinding.automatic)
                            if !interfaceEgressOptions.isEmpty {
                                Divider()
                                ForEach(interfaceEgressOptions) { option in
                                    Text(option.displayLabel).tag(option.binding)
                                }
                            }
                            if !sourceIPEgressOptions.isEmpty {
                                Divider()
                                ForEach(sourceIPEgressOptions) { option in
                                    Text(option.displayLabel).tag(option.binding)
                                }
                            }
                        }
                        .labelsHidden()
                        .frame(minWidth: 240, maxWidth: 330)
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

                    HStack(spacing: 6) {
                        Text("发包")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("发包", selection: $probeCount) {
                            ForEach(Self.probeCountOptions, id: \.self) { count in
                                Text("\(count) 次").tag(count)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 74)
                    }
                    .help("每台主机最多发送的 ICMP 探测次数（收到首个回包即刻判定在线；默认 2 次可避免无线/冷 ARP 首包丢失误判）")

                    HStack(spacing: 6) {
                        Text("并发")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("并发", selection: $maxConcurrency) {
                            ForEach(Self.concurrencyOptions, id: \.self) { value in
                                Text("\(value)").tag(value)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 72)
                    }

                    Spacer(minLength: 0)

                    if selectedEgress != .automatic {
                        statusPill(
                            text: egressBadgeText(selectedEgress),
                            color: .accentColor,
                            systemImage: "link"
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var targetCountBadge: some View {
        switch parsedTargetResult {
        case .success(let plan):
            Text("共 \(plan.hosts.count) 台（上限 \(SubnetTargetParser.maxHosts)）")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        case .failure:
            if !trimmedTarget.isEmpty {
                Text("格式或范围无效")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }

    // MARK: - KPI Summary & Toolbar Card

    private var summaryAndToolbarCard: some View {
        cardContainer(padding: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    kpiTile(title: "总计", value: "\(totalCount)", color: .primary)
                    kpiTile(title: "在线", value: "\(onlineCount)", color: .green)
                    kpiTile(title: "离线", value: "\(offlineCount)", color: .secondary)
                    kpiTile(
                        title: "进度",
                        value: totalCount > 0 ? "\(completedCount)/\(totalCount)" : "—",
                        color: isScanning ? .accentColor : .primary,
                        showSpinner: isScanning
                    )
                }

                ProgressView(value: progressValue)
                    .progressViewStyle(.linear)

                HStack(spacing: 10) {
                    viewModeSwitcher

                    if !isMatrixAvailable {
                        Text("超过 256 台时仅支持列表视图")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("仅看在线", isOn: $onlineOnly)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("搜索 IP / MAC / 厂商", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.callout)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .frame(minWidth: 160, maxWidth: 230)

                    Spacer(minLength: 4)

                    Button {
                        copyText(onlineIPsText, label: "在线 IP（\(onlineCount) 台）")
                    } label: {
                        Label("复制在线 IP", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(onlineCount == 0)

                    Button {
                        refreshARPEnrichment()
                    } label: {
                        if isEnrichingARP {
                            HStack(spacing: 5) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("刷新中")
                            }
                        } else {
                            Label("刷新 MAC/厂商", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(orderedResults.isEmpty || isEnrichingARP)
                }
            }
        }
    }

    private var viewModeSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(SubnetScanViewMode.allCases) { mode in
                let disabled = (mode == .matrix && !isMatrixAvailable)
                let selected = viewMode == mode
                Button {
                    guard !disabled else { return }
                    viewMode = mode
                } label: {
                    Label(mode.title, systemImage: mode.systemImage)
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            selected ? Color.accentColor : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .foregroundStyle(selected ? Color.white : (disabled ? Color.secondary.opacity(0.45) : Color.primary))
                }
                .buttonStyle(.plain)
                .disabled(disabled)
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func kpiTile(
        title: String,
        value: String,
        color: Color,
        showSpinner: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if showSpinner {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            Text(value)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Results Card

    private var resultsCard: some View {
        cardContainer(padding: 0) {
            if activePlan == nil {
                emptyInitialView
            } else if viewMode == .matrix && isMatrixAvailable {
                matrixResultsView
            } else {
                listResultsView
            }
        }
    }

    private var emptyInitialView: some View {
        VStack(spacing: 8) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("输入 CIDR 网段或 IP 范围后点击「开始扫描」")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("支持 /24、/30、/31、/32、完整范围（192.168.1.10-192.168.1.20）与末段简写（192.168.1.1-50）")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    // MARK: List View

    private var listResultsView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("IP 地址")
                    .frame(width: 176, alignment: .leading)
                Text("状态")
                    .frame(width: 82, alignment: .leading)
                Text("延迟")
                    .frame(width: 86, alignment: .leading)
                Text("MAC 地址")
                    .frame(width: 146, alignment: .leading)
                Text("厂商")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("操作")
                    .frame(width: 168, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.03))

            Divider()

            if displayedResults.isEmpty {
                emptyFilteredView
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(displayedResults) { item in
                        listRow(item)
                        if item.id != displayedResults.last?.id {
                            Divider()
                                .padding(.horizontal, 14)
                        }
                    }
                }
            }
        }
    }

    private func listRow(_ item: SubnetHostResult) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Button {
                    copyText(item.ipAddress, label: "IP 地址 \(item.ipAddress)")
                } label: {
                    Text(item.ipAddress)
                        .font(.system(.callout, design: .monospaced).weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("点击复制 \(item.ipAddress)")

                if item.isLocalInterfaceIP {
                    localBadge
                }
            }
            .frame(width: 176, alignment: .leading)

            hostStatePill(item.state)
                .frame(width: 82, alignment: .leading)

            Text(formatRTT(item.state))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(item.state.isOnline ? .primary : .secondary)
                .frame(width: 86, alignment: .leading)

            Group {
                if let mac = item.macAddress {
                    Button {
                        copyText(mac, label: "MAC 地址 \(mac)")
                    } label: {
                        Text(mac)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .help("点击复制 \(mac)")
                } else {
                    Text("—")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 146, alignment: .leading)

            Group {
                if let vendor = item.vendor {
                    Text(vendor)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                } else {
                    Text("—")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    context.onOpenTool?("ping-tool", item.ipAddress)
                } label: {
                    Label("Ping", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()

                Button {
                    context.onOpenTool?("port-tester", item.ipAddress)
                } label: {
                    Label("测端口", systemImage: "bolt.horizontal.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
            .frame(width: 168, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var emptyFilteredView: some View {
        VStack(spacing: 6) {
            Image(systemName: isScanning && onlineOnly ? "hourglass" : "line.3.horizontal.decrease.circle")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(isScanning && onlineOnly ? "正在扫描中，暂未发现匹配在线主机…" : "当前筛选条件下无匹配主机")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    // MARK: Matrix Grid View

    private var matrixResultsView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(activePlan?.displayLabel ?? "")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                Spacer()
                legendItem(color: .green, label: "在线")
                legendItem(color: Color.primary.opacity(0.18), label: "离线")
                legendItem(color: .blue.opacity(0.55), label: "探测中")
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                        .frame(width: 12, height: 12)
                    Text("本机 IP")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.03))

            Divider()

            if displayedResults.isEmpty {
                emptyFilteredView
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 42, maximum: 54), spacing: 6)],
                    spacing: 6
                ) {
                    ForEach(displayedResults) { item in
                        matrixTile(item)
                    }
                }
                .padding(14)
            }

            if let selected = selectedHostResult {
                Divider()
                matrixDetailStrip(selected)
            }
        }
    }

    private func matrixTile(_ item: SubnetHostResult) -> some View {
        let isSelected = selectedHostIP == item.ipAddress
        let fillColor: Color
        let textColor: Color

        switch item.state {
        case .online:
            fillColor = Color.green.opacity(0.82)
            textColor = .white
        case .offline:
            fillColor = Color.primary.opacity(0.08)
            textColor = .secondary
        case .pending:
            fillColor = Color.blue.opacity(0.18)
            textColor = .blue
        }

        let borderColor: Color = isSelected
            ? Color.primary
            : (item.isLocalInterfaceIP ? Color.accentColor : Color.clear)
        let lineWidth: CGFloat = isSelected ? 2 : (item.isLocalInterfaceIP ? 1.8 : 0)

        return Button {
            selectedHostIP = item.ipAddress
        } label: {
            Text(".\(item.lastOctet)")
                .font(.system(.caption2, design: .monospaced).weight(item.state.isOnline ? .bold : .medium))
                .foregroundStyle(textColor)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(fillColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: lineWidth)
                )
        }
        .buttonStyle(.plain)
        .help(tileHelpText(for: item))
    }

    private func matrixDetailStrip(_ item: SubnetHostResult) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Text(item.ipAddress)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                if item.isLocalInterfaceIP {
                    localBadge
                }
            }

            hostStatePill(item.state)

            Text(formatRTT(item.state))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)

            if let mac = item.macAddress {
                Text(mac)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if let vendor = item.vendor {
                Text(vendor)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.blue.opacity(0.12), in: Capsule())
                    .foregroundStyle(.blue)
            }

            Spacer(minLength: 8)

            Button {
                copyText(item.ipAddress, label: "IP 地址 \(item.ipAddress)")
            } label: {
                Label("复制 IP", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                context.onOpenTool?("ping-tool", item.ipAddress)
            } label: {
                Label("Ping", systemImage: "waveform.path.ecg")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                context.onOpenTool?("port-tester", item.ipAddress)
            } label: {
                Label("测端口", systemImage: "bolt.horizontal.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.03))
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color)
                .frame(width: 12, height: 12)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func tileHelpText(for item: SubnetHostResult) -> String {
        var parts = [item.ipAddress]
        switch item.state {
        case .online(let rtt):
            parts.append(rtt.map { String(format: "在线 %.2f ms", $0) } ?? "在线")
        case .offline:
            parts.append("离线")
        case .pending:
            parts.append("探测中")
        }
        if let mac = item.macAddress { parts.append(mac) }
        if let vendor = item.vendor { parts.append(vendor) }
        if item.isLocalInterfaceIP { parts.append("本机 IP") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Shared UI Helpers

    private var localBadge: some View {
        Text("本机")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
    }

    private func hostStatePill(_ state: HostProbeState) -> some View {
        switch state {
        case .online:
            return statusPill(text: "在线", color: .green, showDot: true)
        case .offline:
            return statusPill(text: "离线", color: .secondary, showDot: true)
        case .pending:
            return statusPill(text: "探测中", color: .blue, showDot: true)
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

    private func formatRTT(_ state: HostProbeState) -> String {
        guard case .online(let rtt) = state, let rtt else { return "—" }
        return String(format: "%.2f ms", rtt)
    }

    private func egressBadgeText(_ binding: SubnetEgressBinding) -> String {
        switch binding {
        case .automatic:
            return "自动路由"
        case .interface(let bsdName):
            return "已绑定 \(bsdName)"
        case .sourceIP(let ip):
            return "源 IP \(ip)"
        }
    }

    // MARK: - Actions & Lifecycle

    private func applyInitialTargetIfNeeded() {
        guard targetInput.isEmpty else { return }
        if let prefill = context.prefillHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prefill.isEmpty {
            targetInput = prefill
            return
        }
        if let firstChip = suggestedSubnetChips.first {
            targetInput = firstChip.cidr
        }
    }

    private func applyPrefillHost(_ prefill: String?) {
        guard let trimmed = prefill?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return
        }
        targetInput = trimmed
        submitErrorMessage = nil
    }

    private func reconcileSelectedEgress() {
        if !validEgressBindings.contains(selectedEgress) {
            selectedEgress = .automatic
        }
    }

    private func copyText(_ text: String, label: String) {
        guard !text.isEmpty else { return }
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
        arpTask?.cancel()
        arpTask = nil
        isScanning = false
        isEnrichingARP = false
    }

    private func startScan() {
        let plan: SubnetScanPlan
        switch SubnetTargetParser.parse(targetInput) {
        case .success(let parsed):
            plan = parsed
        case .failure(let error):
            submitErrorMessage = error.errorDescription
            return
        }

        stopScan()

        let runID = UUID()
        let chosenEgress = selectedEgress
        let chosenTimeoutMs = timeoutMs
        let chosenProbeCount = probeCount
        let chosenConcurrency = maxConcurrency
        let localIPSet = localIPs

        submitErrorMessage = nil
        scanRunID = runID
        activePlan = plan
        activeEgress = chosenEgress
        selectedHostIP = nil
        if !plan.isMatrixFriendly && viewMode == .matrix {
            viewMode = .list
        }

        var initialResults: [String: SubnetHostResult] = [:]
        initialResults.reserveCapacity(plan.hosts.count)
        for ip in plan.hosts {
            let lastOctet = Int(IPv4Validation.ipv4ToUInt32(ip).map { $0 & 0xFF } ?? 0)
            initialResults[ip] = SubnetHostResult(
                ipAddress: ip,
                lastOctet: lastOctet,
                state: .pending,
                isLocalInterfaceIP: localIPSet.contains(ip)
            )
        }
        resultsByIP = initialResults
        isScanning = true

        scanTask = Task {
            let stream = SubnetScanner.scan(
                hosts: plan.hosts,
                localIPs: localIPSet,
                egress: chosenEgress,
                timeoutMs: chosenTimeoutMs,
                probeCount: chosenProbeCount,
                maxConcurrency: chosenConcurrency
            )

            for await result in stream {
                if Task.isCancelled || scanRunID != runID { break }
                resultsByIP[result.ipAddress] = result
            }

            guard !Task.isCancelled, scanRunID == runID else { return }
            isScanning = false
            scanTask = nil
            await performARPEnrichment(forRunID: runID)
        }
    }

    private func refreshARPEnrichment() {
        guard !isEnrichingARP, !orderedResults.isEmpty else { return }
        let currentRunID = scanRunID
        arpTask?.cancel()
        arpTask = Task {
            await performARPEnrichment(forRunID: currentRunID)
        }
    }

    private func performARPEnrichment(forRunID expectedRunID: UUID?) async {
        let snapshot = orderedResults
        guard !snapshot.isEmpty else { return }

        isEnrichingARP = true
        let preferredBSD = preferredARPInterface
        let enriched = await SubnetScanner.enrichWithARP(
            results: snapshot,
            preferredInterface: preferredBSD
        )
        guard !Task.isCancelled, scanRunID == expectedRunID else {
            isEnrichingARP = false
            return
        }
        for item in enriched {
            resultsByIP[item.ipAddress] = item
        }
        isEnrichingARP = false
        arpTask = nil
    }
}
