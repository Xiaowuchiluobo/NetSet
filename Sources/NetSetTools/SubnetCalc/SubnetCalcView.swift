import SwiftUI
import AppKit
import NetSetCore

public struct LiveSubnetCalcToolModule: NetToolModule {
    public let id = "subnet-calc"
    public let title = "子网掩码计算器"
    public let subtitle = "CIDR / 点分掩码双向换算、反掩码与主机段计算，支持一键填入网卡"
    public let systemImage = "function"
    public let category: ToolCategory = .calculators
    public let phaseNote = "已就绪"
    public let isImplemented = true

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(SubnetCalcView(context: context))
    }
}

private enum SubnetAuxTab: String, CaseIterable, Identifiable {
    case sameSubnet
    case split

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sameSubnet: return "同网段判断"
        case .split: return "子网划分"
        }
    }
}

private struct SubnetCalcView: View {
    let context: ToolLaunchContext

    private static let quickPrefixes: [Int] = [8, 16, 24, 25, 26, 28, 30, 31, 32]
    private static let splitDisplayLimit = 64

    @State private var ipCIDRText: String
    @State private var maskText: String
    @State private var prefixLength: Int
    @State private var isSyncingInputs = false
    @State private var inputError: String?
    @State private var copiedHint: String?
    @State private var copiedHintTask: Task<Void, Never>?

    @State private var selectedAuxTab: SubnetAuxTab = .sameSubnet
    @State private var compareIPA: String
    @State private var compareIPB: String = "192.168.1.20"
    @State private var comparePrefix: Int
    @State private var splitTargetPrefix: Int

    init(context: ToolLaunchContext) {
        self.context = context
        let initialCIDR = Self.resolveInitialInput(from: context)
        let parsed = SubnetCalculator.calculate(cidr: initialCIDR)
        let resolvedPrefix = parsed?.prefixLength ?? 24
        let resolvedMask = parsed?.subnetMask ?? "255.255.255.0"
        let resolvedIP = parsed?.inputIP ?? "192.168.1.10"

        _ipCIDRText = State(initialValue: initialCIDR)
        _maskText = State(initialValue: resolvedMask)
        _prefixLength = State(initialValue: resolvedPrefix)
        _compareIPA = State(initialValue: resolvedIP)
        _comparePrefix = State(initialValue: resolvedPrefix)
        _splitTargetPrefix = State(initialValue: min(32, resolvedPrefix + 2))
    }

    private var currentResult: SubnetCalculationResult? {
        if let cidrResult = SubnetCalculator.calculate(cidr: ipCIDRText) {
            return cidrResult
        }
        return SubnetCalculator.calculate(ip: ipCIDRText, prefixLength: prefixLength)
    }

    private var selectedNIC: NetworkInterface? {
        context.selectedInterface
    }

    private var existingIPOnSelectedNIC: Bool {
        guard let result = currentResult, let nic = selectedNIC else { return false }
        return nic.ipv4.addresses.contains(where: { $0.address == result.inputIP })
    }

    private var sameSubnetComparison: (isSame: Bool, networkA: String, networkB: String)? {
        guard let isSame = SubnetCalculator.areInSameSubnet(ipA: compareIPA, ipB: compareIPB, prefixLength: comparePrefix),
              let resA = SubnetCalculator.calculate(ip: compareIPA, prefixLength: comparePrefix),
              let resB = SubnetCalculator.calculate(ip: compareIPB, prefixLength: comparePrefix) else {
            return nil
        }
        return (isSame: isSame, networkA: resA.networkCIDR, networkB: resB.networkCIDR)
    }

    private var splitSlices: [SubnetSlice] {
        guard let result = currentResult, result.prefixLength < 32 else { return [] }
        let safeTarget = max(result.prefixLength + 1, min(32, splitTargetPrefix))
        return SubnetCalculator.split(
            baseCIDR: result.networkCIDR,
            intoPrefix: safeTarget,
            limit: Self.splitDisplayLimit
        )
    }

    private var totalSplitSubnets: UInt64 {
        guard let result = currentResult, result.prefixLength < 32 else { return 0 }
        let safeTarget = max(result.prefixLength + 1, min(32, splitTargetPrefix))
        return SubnetCalculator.totalSplitCount(fromPrefix: result.prefixLength, intoPrefix: safeTarget) ?? 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                inputCard

                if let result = currentResult {
                    resultGridCard(result)
                    linkageBarCard(result)
                    binaryVisualizationCard(result)
                    auxiliaryToolsCard(result)
                } else {
                    errorPlaceholderCard
                }
            }
            .padding(20)
        }
        .onChange(of: context.prefillHost) { _, newValue in
            guard let host = newValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !host.isEmpty else {
                return
            }
            applyPrefill(host: host, mask: context.prefillMask)
        }
        .onChange(of: context.prefillMask) { _, newMask in
            guard let mask = newMask?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !mask.isEmpty,
                  let prefix = IPv4Validation.prefixLength(fromMask: mask),
                  let currentIP = currentIPAddressOnly() else {
                return
            }
            syncFrom(ip: currentIP, prefix: prefix, rewriteIPCIDR: true, rewriteMask: true)
        }
    }

    // MARK: - Cards

    private var inputCard: some View {
        SubnetCardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Label("地址与掩码输入", systemImage: "slider.horizontal.3")
                        .font(.headline)
                    Spacer()
                    if let copiedHint {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                            Text("已复制 \(copiedHint)")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(.green)
                        .transition(.opacity)
                    } else if let nic = selectedNIC, let primary = nic.ipv4.primaryAddress {
                        Button("填入 \(nic.bsdName) 主 IP") {
                            let resolvedPrefix = primary.cidrPrefix ?? 24
                            syncFrom(ip: primary.address, prefix: resolvedPrefix, rewriteIPCIDR: true, rewriteMask: true)
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    }
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("IP / CIDR 地址")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            TextField("例如 192.168.1.10/24", text: $ipCIDRText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                                .onChange(of: ipCIDRText) { _, newValue in
                                    handleIPCIDRChanged(newValue)
                                }
                            Text("/\(prefixLength)")
                                .font(.system(.caption, design: .monospaced).weight(.bold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("点分十进制子网掩码")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("例如 255.255.255.0", text: $maskText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .onChange(of: maskText) { _, newValue in
                                handleMaskChanged(newValue)
                            }
                    }
                    .frame(maxWidth: 220)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text("前缀长度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Slider(
                            value: Binding(
                                get: { Double(prefixLength) },
                                set: { newValue in
                                    let clamped = max(0, min(32, Int(newValue.rounded())))
                                    guard clamped != prefixLength else { return }
                                    handlePrefixSelected(clamped)
                                }
                            ),
                            in: 0...32,
                            step: 1
                        )
                        Text("/\(prefixLength)")
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .frame(width: 34, alignment: .trailing)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text("快捷前缀:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            ForEach(Self.quickPrefixes, id: \.self) { preset in
                                let selected = prefixLength == preset
                                Button {
                                    handlePrefixSelected(preset)
                                } label: {
                                    Text("/\(preset)")
                                        .font(.system(.caption2, design: .monospaced).weight(selected ? .bold : .medium))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            selected ? Color.accentColor : Color.primary.opacity(0.06),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(selected ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let inputError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Text(inputError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private func resultGridCard(_ result: SubnetCalculationResult) -> some View {
        let hostNote: String? = {
            switch result.prefixLength {
            case 32: return "主机路由 (/32)"
            case 31: return "RFC 3021 点对点"
            case 0: return "全网段默认掩码"
            default: return nil
            }
        }()

        return SubnetCardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Label("计算结果", systemImage: "square.grid.2x2")
                        .font(.headline)
                    SubnetBadgePill(
                        text: result.scope.displayTitle,
                        color: scopeColor(result.scope),
                        systemImage: scopeIcon(result.scope)
                    )
                    if let hostNote {
                        SubnetBadgePill(text: hostNote, color: .orange)
                    }
                    Spacer()
                    Button {
                        copyValue(summaryText(for: result), label: "子网计算摘要")
                    } label: {
                        Label("复制全部", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 250), spacing: 10)],
                    spacing: 10
                ) {
                    copyableResultTile(
                        title: "网络号 (CIDR)",
                        value: result.networkCIDR,
                        subtitle: "纯网络地址：\(result.networkAddress)",
                        copyLabel: result.networkCIDR,
                        accent: .blue
                    )
                    copyableResultTile(
                        title: "广播地址",
                        value: result.broadcastAddress,
                        subtitle: result.prefixLength == 32 ? "单主机路由无广播语义" : "同网段二层定向广播",
                        copyLabel: result.broadcastAddress,
                        accent: .secondary
                    )
                    copyableResultTile(
                        title: "可用主机范围",
                        value: result.prefixLength == 32
                            ? result.firstUsableHost
                            : "\(result.firstUsableHost) ~ \(result.lastUsableHost)",
                        subtitle: result.prefixLength == 31
                            ? "RFC 3021：两个地址均可用"
                            : (result.prefixLength == 32 ? "仅包含本机地址" : "已排除网络号与广播地址"),
                        copyValueOverride: "\(result.firstUsableHost)-\(result.lastUsableHost)",
                        copyLabel: "可用主机范围",
                        accent: .green
                    )
                    copyableResultTile(
                        title: "总地址数 / 可用主机数",
                        value: "\(formatCount(result.totalAddresses)) / \(formatCount(result.usableHosts))",
                        subtitle: "地址容量 2^\(32 - result.prefixLength)",
                        copyValueOverride: "\(result.usableHosts)",
                        copyLabel: "可用主机数",
                        accent: .purple
                    )
                    copyableResultTile(
                        title: "子网掩码",
                        value: result.subnetMask,
                        subtitle: "前缀长度 /\(result.prefixLength)",
                        copyLabel: result.subnetMask,
                        accent: .primary
                    )
                    copyableResultTile(
                        title: "反掩码（Wildcard，ACL 常用）",
                        value: result.wildcardMask,
                        subtitle: "OSPF / ACL 通配符掩码",
                        copyLabel: result.wildcardMask,
                        accent: .orange
                    )
                }

                Text("提示：点击任意结果卡片即可复制对应字段。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func linkageBarCard(_ result: SubnetCalculationResult) -> some View {
        SubnetCardSurface(padding: 14, cornerRadius: 12) {
            HStack(spacing: 12) {
                if let nic = selectedNIC {
                    HStack(spacing: 8) {
                        Image(systemName: nic.kind.symbolName)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("联动目标：\(nic.displayName) (\(nic.bsdName))")
                                .font(.callout.weight(.medium))
                            Text("将写入 \(result.inputIP) / \(result.subnetMask)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Label("未选择目标网卡", systemImage: "network.slash")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if existingIPOnSelectedNIC {
                    SubnetBadgePill(text: "该 IP 已存在", color: .orange, systemImage: "info.circle.fill")
                }

                Spacer()

                Button {
                    guard let nic = selectedNIC else { return }
                    let entry = IPv4AddressEntry(
                        address: result.inputIP,
                        subnetMask: result.subnetMask,
                        label: "子网计算器"
                    )
                    context.onApplyIPToInterface?(nic.id, entry)
                } label: {
                    Label("一键添加到当前网卡", systemImage: "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(selectedNIC == nil || context.onApplyIPToInterface == nil || existingIPOnSelectedNIC)

                Button {
                    context.onOpenTool?("route-manager", result.networkCIDR)
                } label: {
                    Label("用此网段添加路由", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(context.onOpenTool == nil)
            }
        }
    }

    private func binaryVisualizationCard(_ result: SubnetCalculationResult) -> some View {
        SubnetCardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Label("二进制位视图", systemImage: "number")
                        .font(.headline)
                    Spacer()
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.accentColor)
                                .frame(width: 10, height: 10)
                            Text("网络位 (\(result.prefixLength))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.secondary.opacity(0.65))
                                .frame(width: 10, height: 10)
                            Text("主机位 (\(32 - result.prefixLength))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    binaryRow(label: "IP 地址", dottedBinary: result.ipBinary, prefixLength: result.prefixLength, decimal: result.inputIP)
                    binaryRow(label: "子网掩码", dottedBinary: result.maskBinary, prefixLength: result.prefixLength, decimal: result.subnetMask)
                    binaryRow(label: "网络地址", dottedBinary: result.networkBinary, prefixLength: result.prefixLength, decimal: result.networkAddress)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private func auxiliaryToolsCard(_ result: SubnetCalculationResult) -> some View {
        SubnetCardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("辅助计算工具", systemImage: "wrench.and.screwdriver")
                        .font(.headline)
                    Spacer()
                    Picker("辅助工具", selection: $selectedAuxTab) {
                        ForEach(SubnetAuxTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }

                switch selectedAuxTab {
                case .sameSubnet:
                    sameSubnetSection(result)
                case .split:
                    subnetSplitSection(result)
                }
            }
        }
    }

    private func sameSubnetSection(_ result: SubnetCalculationResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("IP 地址 A")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("192.168.1.10", text: $compareIPA)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("IP 地址 B")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("192.168.1.20", text: $compareIPB)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("前缀长度")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("前缀长度", selection: $comparePrefix) {
                        ForEach(0...32, id: \.self) { value in
                            Text("/\(value)").tag(value)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 78)
                }

                Button("跟随上方") {
                    compareIPA = result.inputIP
                    comparePrefix = result.prefixLength
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let comparison = sameSubnetComparison {
                HStack(spacing: 10) {
                    SubnetBadgePill(
                        text: comparison.isSame ? "属于同一网段" : "不在同一网段",
                        color: comparison.isSame ? .green : .orange,
                        systemImage: comparison.isSame ? "checkmark.circle.fill" : "xmark.circle.fill"
                    )
                    Text("A: \(comparison.networkA)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text("B: \(comparison.networkB)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("请输入合法的两个 IPv4 地址以进行判断。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func subnetSplitSection(_ result: SubnetCalculationResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if result.prefixLength >= 32 {
                Text("当前网段为 /32 主机路由，无法继续划分为更小的子网。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                let targetChoices = Array((result.prefixLength + 1)...32)
                let effectiveTarget = max(result.prefixLength + 1, min(32, splitTargetPrefix))
                let slices = splitSlices
                let totalCount = totalSplitSubnets

                HStack(spacing: 12) {
                    Text("基准网段")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(result.networkCIDR)
                        .font(.system(.callout, design: .monospaced).weight(.semibold))

                    Image(systemName: "arrow.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text("目标前缀")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("目标前缀", selection: Binding(
                        get: { effectiveTarget },
                        set: { splitTargetPrefix = $0 }
                    )) {
                        ForEach(targetChoices, id: \.self) { value in
                            Text("/\(value)").tag(value)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 78)

                    Spacer()

                    SubnetBadgePill(
                        text: totalCount > UInt64(Self.splitDisplayLimit)
                            ? "共 \(formatCount(totalCount)) 个（仅展示前 \(Self.splitDisplayLimit) 个）"
                            : "共 \(formatCount(totalCount)) 个子网",
                        color: totalCount > UInt64(Self.splitDisplayLimit) ? .orange : .blue
                    )
                }

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("子网网段")
                            .frame(width: 145, alignment: .leading)
                        Text("可用主机范围")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("广播地址")
                            .frame(width: 125, alignment: .leading)
                        Text("可用数")
                            .frame(width: 72, alignment: .trailing)
                        Text("操作")
                            .frame(width: 74, alignment: .trailing)
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05))

                    Divider()

                    ForEach(slices) { slice in
                        HStack(spacing: 10) {
                            Button {
                                copyValue(slice.networkCIDR, label: slice.networkCIDR)
                            } label: {
                                Text(slice.networkCIDR)
                                    .font(.system(.caption, design: .monospaced).weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .frame(width: 145, alignment: .leading)

                            Text(
                                effectiveTarget == 32
                                    ? slice.firstUsable
                                    : "\(slice.firstUsable) ~ \(slice.lastUsable)"
                            )
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text(slice.broadcast)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 125, alignment: .leading)

                            Text(formatCount(slice.usableHosts))
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 72, alignment: .trailing)

                            HStack(spacing: 6) {
                                Button {
                                    copyValue(slice.networkCIDR, label: slice.networkCIDR)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .help("复制子网网段")

                                if let openTool = context.onOpenTool {
                                    Button {
                                        openTool("route-manager", slice.networkCIDR)
                                    } label: {
                                        Image(systemName: "point.3.connected.trianglepath.dotted")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                    .help("用此子网添加路由")
                                }
                            }
                            .foregroundStyle(.secondary)
                            .frame(width: 74, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)

                        if slice.id != slices.last?.id {
                            Divider()
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }
    }

    private var errorPlaceholderCard: some View {
        SubnetCardSurface {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("请输入有效的 IPv4 地址或 CIDR 网段")
                        .font(.callout.weight(.medium))
                    Text("支持格式：192.168.1.10/24、10.0.0.1（搭配点分掩码 255.255.0.0）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Subviews

    private func copyableResultTile(
        title: String,
        value: String,
        subtitle: String,
        copyValueOverride: String? = nil,
        copyLabel: String,
        accent: Color
    ) -> some View {
        Button {
            copyValue(copyValueOverride ?? value, label: copyLabel)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Text(value)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("点击复制：\(copyLabel)")
    }

    private func binaryRow(
        label: String,
        dottedBinary: String,
        prefixLength: Int,
        decimal: String
    ) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)

            Text(coloredBinaryAttributedString(dottedBinary, prefixLength: prefixLength))
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)

            Spacer(minLength: 8)

            Text(decimal)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private func coloredBinaryAttributedString(_ dottedBinary: String, prefixLength: Int) -> AttributedString {
        var result = AttributedString()
        var bitIndex = 0
        for character in dottedBinary {
            var segment = AttributedString(String(character))
            if character == "." {
                segment.foregroundColor = Color.secondary.opacity(0.45)
            } else if bitIndex < prefixLength {
                segment.foregroundColor = Color.accentColor
                segment.inlinePresentationIntent = .stronglyEmphasized
                bitIndex += 1
            } else {
                segment.foregroundColor = Color.secondary
                bitIndex += 1
            }
            result.append(segment)
        }
        return result
    }

    // MARK: - Sync & Helpers

    private static func resolveInitialInput(from context: ToolLaunchContext) -> String {
        if let rawHost = context.prefillHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHost.isEmpty {
            if SubnetCalculator.calculate(cidr: rawHost) != nil {
                return rawHost
            }
            if IPv4Validation.isValidIPv4(rawHost) {
                if let rawMask = context.prefillMask?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let prefix = IPv4Validation.prefixLength(fromMask: rawMask) {
                    return "\(rawHost)/\(prefix)"
                }
                return "\(rawHost)/24"
            }
            return rawHost
        }

        if let primary = context.selectedInterface?.ipv4.primaryAddress,
           let prefix = primary.cidrPrefix {
            return "\(primary.address)/\(prefix)"
        }
        return "192.168.1.10/24"
    }

    private func applyPrefill(host: String, mask: String?) {
        if let parsed = SubnetCalculator.calculate(cidr: host) {
            syncFrom(ip: parsed.inputIP, prefix: parsed.prefixLength, rewriteIPCIDR: true, rewriteMask: true)
            return
        }
        if IPv4Validation.isValidIPv4(host) {
            let resolvedPrefix: Int
            if let rawMask = mask?.trimmingCharacters(in: .whitespacesAndNewlines),
               let prefix = IPv4Validation.prefixLength(fromMask: rawMask) {
                resolvedPrefix = prefix
            } else {
                resolvedPrefix = prefixLength
            }
            syncFrom(ip: host, prefix: resolvedPrefix, rewriteIPCIDR: true, rewriteMask: true)
            return
        }
        ipCIDRText = host
        inputError = "预填地址格式无效：\(host)"
    }

    private func currentIPAddressOnly() -> String? {
        let trimmed = ipCIDRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("/") {
            let head = String(trimmed.split(separator: "/", omittingEmptySubsequences: false)[0])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return IPv4Validation.isValidIPv4(head) ? head : nil
        }
        return IPv4Validation.isValidIPv4(trimmed) ? trimmed : nil
    }

    private func handleIPCIDRChanged(_ newValue: String) {
        guard !isSyncingInputs else { return }
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            inputError = "请输入 IPv4 地址或 CIDR 网段"
            return
        }
        if trimmed.contains("/") {
            if let result = SubnetCalculator.calculate(cidr: trimmed) {
                syncFrom(ip: result.inputIP, prefix: result.prefixLength, rewriteIPCIDR: false, rewriteMask: true)
            } else {
                inputError = "CIDR 格式无效（示例：192.168.1.10/24）"
            }
        } else if IPv4Validation.isValidIPv4(trimmed) {
            syncFrom(ip: trimmed, prefix: prefixLength, rewriteIPCIDR: false, rewriteMask: true)
        } else {
            inputError = "IPv4 地址格式无效"
        }
    }

    private func handleMaskChanged(_ newValue: String) {
        guard !isSyncingInputs else { return }
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newPrefix = IPv4Validation.prefixLength(fromMask: trimmed) else {
            inputError = "子网掩码无效（必须为连续掩码）"
            return
        }
        let ip = currentIPAddressOnly() ?? currentResult?.inputIP ?? "192.168.1.10"
        syncFrom(ip: ip, prefix: newPrefix, rewriteIPCIDR: true, rewriteMask: false)
    }

    private func handlePrefixSelected(_ newPrefix: Int) {
        let ip = currentIPAddressOnly() ?? currentResult?.inputIP ?? "192.168.1.10"
        syncFrom(ip: ip, prefix: newPrefix, rewriteIPCIDR: true, rewriteMask: true)
    }

    private func syncFrom(
        ip: String,
        prefix: Int,
        rewriteIPCIDR: Bool,
        rewriteMask: Bool
    ) {
        guard let mask = IPv4Validation.mask(fromPrefixLength: prefix) else { return }
        isSyncingInputs = true
        defer { isSyncingInputs = false }

        prefixLength = prefix
        if rewriteIPCIDR {
            ipCIDRText = "\(ip)/\(prefix)"
        }
        if rewriteMask {
            maskText = mask
        }
        inputError = nil
        if prefix < 32 && splitTargetPrefix <= prefix {
            splitTargetPrefix = min(32, prefix + 1)
        }
    }

    private func copyValue(_ value: String, label: String) {
        if let onCopyText = context.onCopyText {
            onCopyText(value, label)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }
        copiedHint = label
        copiedHintTask?.cancel()
        copiedHintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            copiedHint = nil
        }
    }

    private func summaryText(for result: SubnetCalculationResult) -> String {
        [
            "输入地址：\(result.inputIP)/\(result.prefixLength)",
            "网络号：\(result.networkCIDR)",
            "广播地址：\(result.broadcastAddress)",
            "可用主机范围：\(result.firstUsableHost) ~ \(result.lastUsableHost)",
            "总地址数：\(formatCount(result.totalAddresses))",
            "可用主机数：\(formatCount(result.usableHosts))",
            "子网掩码：\(result.subnetMask)",
            "反掩码（Wildcard）：\(result.wildcardMask)",
            "地址类型：\(result.scope.displayTitle)"
        ].joined(separator: "\n")
    }

    private func formatCount(_ value: UInt64) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    private func scopeColor(_ scope: IPv4AddressScope) -> Color {
        switch scope {
        case .privateRFC1918: return .blue
        case .loopback: return .teal
        case .linkLocal: return .orange
        case .carrierGradeNAT: return .purple
        case .multicast: return .pink
        case .reserved: return .secondary
        case .publicInternet: return .green
        }
    }

    private func scopeIcon(_ scope: IPv4AddressScope) -> String {
        switch scope {
        case .privateRFC1918: return "lock.shield.fill"
        case .loopback: return "arrow.triangle.2.circlepath"
        case .linkLocal: return "cable.connector"
        case .carrierGradeNAT: return "building.2.fill"
        case .multicast: return "dot.radiowaves.left.and.right"
        case .reserved: return "exclamationmark.triangle.fill"
        case .publicInternet: return "globe"
        }
    }
}

private struct SubnetCardSurface<Content: View>: View {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.03), radius: 6, y: 2)
    }
}

private struct SubnetBadgePill: View {
    let text: String
    let color: Color
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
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
}
