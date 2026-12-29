import SwiftUI
import AppKit
import NetSetCore

public struct LiveRouteManagerToolModule: NetToolModule {
    public let id = "route-manager"
    public let title = "路由表管理"
    public let subtitle = "IPv4 / IPv6 路由表展示、系统噪音过滤、静态路由增删与方案联动"
    public let systemImage = "point.3.connected.trianglepath.dotted"
    public let category: ToolCategory = .routing
    public let phaseNote = "已就绪"
    public let isImplemented = true

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(RouteManagerView(context: context))
    }
}

internal enum RouteManagerHelper: Sendable {
    enum VersionFilter: String, CaseIterable, Identifiable, Sendable {
        case ipv4
        case ipv6
        case all

        var id: String { rawValue }

        var displayTitle: String {
            switch self {
            case .ipv4: return "IPv4"
            case .ipv6: return "IPv6"
            case .all: return "全部"
            }
        }
    }

    /// 将完整或 macOS `netstat` 缩写形式的 IPv4 目标网段规范化为标准 CIDR。
    /// 例如 `"10.20/16"` -> `"10.20.0.0/16"`，`"192.168.1/24"` -> `"192.168.1.0/24"`。
    static func canonicalIPv4CIDR(from destination: String) -> String? {
        let trimmed = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "default" else {
            return nil
        }

        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return nil
        }

        let prefixPart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefixPart.isEmpty,
              prefixPart.allSatisfy(\.isNumber),
              let prefix = Int(prefixPart),
              (0...32).contains(prefix) else {
            return nil
        }

        let octetsRaw = String(parts[0])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(octetsRaw.count) else {
            return nil
        }

        var octets: [UInt32] = []
        octets.reserveCapacity(4)
        for part in octetsRaw {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber) else {
                return nil
            }
            if part.count > 1, part.first == "0" {
                return nil
            }
            guard let octet = UInt32(part), octet <= 255 else {
                return nil
            }
            octets.append(octet)
        }
        while octets.count < 4 {
            octets.append(0)
        }

        let fullIP = octets.map(String.init).joined(separator: ".")
        let candidate = "\(fullIP)/\(prefix)"
        return IPv4Validation.isValidCIDR(candidate) ? candidate : nil
    }

    /// 将非默认 IPv4 CIDR 路由转换为可保存到设备方案的 `ProfileRouteRule`。
    static func profileRouteRule(from route: RouteEntry) -> ProfileRouteRule? {
        guard route.ipVersion == .ipv4,
              !route.isDefaultRoute,
              let cidr = canonicalIPv4CIDR(from: route.destination) else {
            return nil
        }

        let trimmedGateway = route.gateway.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesGateway = IPv4Validation.isValidIPv4(trimmedGateway)
        return ProfileRouteRule(
            destinationCIDR: cidr,
            gateway: usesGateway ? trimmedGateway : nil,
            useInterfaceDirectly: !usesGateway,
            note: "从路由表导入 (\(route.interfaceName))"
        )
    }

    /// 过滤并排序路由列表，同时返回当前筛选条件下命中的系统噪音条数。
    static func filterRoutes(
        _ routes: [RouteEntry],
        version: VersionFilter,
        interfaceFilter: String?,
        searchText: String,
        hideSystemNoise: Bool,
        profileNamesByID: [UUID: String] = [:]
    ) -> (visible: [RouteEntry], hiddenNoiseCount: Int) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanedInterface = interfaceFilter?.trimmingCharacters(in: .whitespacesAndNewlines)

        let matched = routes.filter { route in
            switch version {
            case .ipv4:
                guard route.ipVersion == .ipv4 else { return false }
            case .ipv6:
                guard route.ipVersion == .ipv6 else { return false }
            case .all:
                break
            }

            if let cleanedInterface, !cleanedInterface.isEmpty, route.interfaceName != cleanedInterface {
                return false
            }

            if !query.isEmpty {
                let profileName = route.sourceProfileID.flatMap { profileNamesByID[$0] } ?? ""
                let hits = route.destination.lowercased().contains(query)
                    || route.gateway.lowercased().contains(query)
                    || route.interfaceName.lowercased().contains(query)
                    || route.flags.lowercased().contains(query)
                    || profileName.lowercased().contains(query)
                guard hits else { return false }
            }
            return true
        }

        let hiddenNoiseCount = matched.reduce(into: 0) { count, route in
            if route.isSystemNoise { count += 1 }
        }

        let filtered = hideSystemNoise ? matched.filter { !$0.isSystemNoise } : matched
        let sorted = filtered.sorted { lhs, rhs in
            let lhsRank = sortRank(for: lhs)
            let rhsRank = sortRank(for: rhs)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.destination != rhs.destination { return lhs.destination < rhs.destination }
            if lhs.interfaceName != rhs.interfaceName { return lhs.interfaceName < rhs.interfaceName }
            return lhs.id < rhs.id
        }

        return (visible: sorted, hiddenNoiseCount: hiddenNoiseCount)
    }

    /// 校验新增静态路由表单，返回 `nil` 表示校验通过。
    static func validateAddRouteInput(
        destinationCIDR: String,
        useInterfaceDirectly: Bool,
        gateway: String,
        interfaceName: String
    ) -> String? {
        let dest = destinationCIDR.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty else {
            return "请输入目标网段 CIDR（例如 10.20.0.0/16）"
        }
        guard IPv4Validation.isValidCIDR(dest) else {
            return "目标网段 CIDR 格式无效：\(dest)"
        }
        if useInterfaceDirectly {
            let iface = interfaceName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !iface.isEmpty else {
                return "直连路由请选择出口网卡"
            }
        } else {
            let gw = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !gw.isEmpty else {
                return "请输入下一跳网关 IPv4 地址"
            }
            guard IPv4Validation.isValidIPv4(gw) else {
                return "网关 IPv4 地址格式无效：\(gw)"
            }
        }
        return nil
    }

    private static func sortRank(for route: RouteEntry) -> Int {
        if route.isDefaultRoute { return 0 }
        if route.managedByNetSet { return 1 }
        if !route.isSystemNoise { return 2 }
        return 3
    }
}

private struct RouteManagerView: View {
    let context: ToolLaunchContext

    @State private var destinationCIDR: String
    @State private var useInterfaceDirectly = false
    @State private var gatewayDraft = ""
    @State private var selectedBSDName: String
    @State private var noteDraft = ""
    @State private var formValidationError: String?

    @State private var versionFilter: RouteManagerHelper.VersionFilter = .all
    @State private var interfaceFilter: String = ""
    @State private var searchText = ""
    @State private var hideSystemNoise = true

    @State private var pendingDefaultRouteToDelete: RouteEntry?
    @State private var isDefaultDeleteDialogPresented = false
    @State private var copiedHint: String?
    @State private var copiedHintTask: Task<Void, Never>?

    init(context: ToolLaunchContext) {
        self.context = context
        let initialPrefill = context.prefillHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let defaultBSD = context.selectedInterface?.bsdName ?? context.interfaces.first?.bsdName ?? ""
        _destinationCIDR = State(initialValue: initialPrefill)
        _selectedBSDName = State(initialValue: defaultBSD)
    }

    private var profileNamesByID: [UUID: String] {
        Dictionary(
            context.profiles.map { ($0.id, $0.name) },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    private var availableInterfaceFilterNames: [String] {
        let fromInterfaces = context.interfaces.map(\.bsdName)
        let fromRoutes = context.routes.map(\.interfaceName)
        return Array(Set(fromInterfaces + fromRoutes))
            .filter { !$0.isEmpty }
            .sorted()
    }

    private var filterResult: (visible: [RouteEntry], hiddenNoiseCount: Int) {
        RouteManagerHelper.filterRoutes(
            context.routes,
            version: versionFilter,
            interfaceFilter: interfaceFilter.isEmpty ? nil : interfaceFilter,
            searchText: searchText,
            hideSystemNoise: hideSystemNoise,
            profileNamesByID: profileNamesByID
        )
    }

    private var liveFormError: String? {
        let trimmedDest = destinationCIDR.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGateway = gatewayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedDest.isEmpty && trimmedGateway.isEmpty {
            return formValidationError
        }
        if !trimmedDest.isEmpty && !IPv4Validation.isValidCIDR(trimmedDest) {
            return "目标网段 CIDR 格式无效（示例：10.20.0.0/16）"
        }
        if !useInterfaceDirectly && !trimmedGateway.isEmpty && !IPv4Validation.isValidIPv4(trimmedGateway) {
            return "网关 IPv4 地址格式无效"
        }
        return formValidationError
    }

    private var canSubmitRoute: Bool {
        RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: destinationCIDR,
            useInterfaceDirectly: useInterfaceDirectly,
            gateway: gatewayDraft,
            interfaceName: selectedBSDName
        ) == nil && context.onAddRoute != nil
    }

    private var defaultRouteCount: Int {
        filterResult.visible.filter(\.isDefaultRoute).count
    }

    private var managedRouteCount: Int {
        filterResult.visible.filter(\.managedByNetSet).count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                addRouteCard
                filterBarCard
                routeTableCard
            }
            .padding(20)
        }
        .onChange(of: context.prefillHost) { _, newValue in
            guard let prefill = newValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !prefill.isEmpty else {
                return
            }
            destinationCIDR = prefill
            formValidationError = nil
        }
        .onChange(of: context.selectedInterfaceID) { _, _ in
            if selectedBSDName.isEmpty, let bsd = context.selectedInterface?.bsdName {
                selectedBSDName = bsd
            }
        }
        .confirmationDialog(
            "删除默认路由可能导致断网",
            isPresented: $isDefaultDeleteDialogPresented,
            titleVisibility: .visible,
            presenting: pendingDefaultRouteToDelete
        ) { route in
            Button("确认删除默认路由", role: .destructive) {
                context.onDeleteRoute?(route.id)
                pendingDefaultRouteToDelete = nil
            }
            Button("取消", role: .cancel) {
                pendingDefaultRouteToDelete = nil
            }
        } message: { route in
            Text("删除默认路由（\(route.destination) -> \(route.gateway)，出口 \(route.interfaceName)）可能导致当前设备断网，请确认是否继续。")
        }
    }

    // MARK: - Cards

    private var addRouteCard: some View {
        RouteCardSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Label("新增静态路由", systemImage: "plus.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    Picker("出口模式", selection: $useInterfaceDirectly) {
                        Text("通过网关").tag(false)
                        Text("直连出口网卡").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                    .onChange(of: useInterfaceDirectly) { _, _ in
                        formValidationError = nil
                    }

                    Spacer()

                    if let copiedHint {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                            Text("已复制 \(copiedHint)")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(.green)
                    } else {
                        Text("按回车键可快速提交")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("目标网段 (CIDR)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("例如 10.20.0.0/16", text: $destinationCIDR)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))
                            .onSubmit { submitNewRoute() }
                            .onChange(of: destinationCIDR) { _, _ in
                                formValidationError = nil
                            }
                    }
                    .frame(minWidth: 180, maxWidth: 230)

                    if useInterfaceDirectly {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("出口网卡")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("出口网卡", selection: $selectedBSDName) {
                                ForEach(context.interfaces) { nic in
                                    Text("\(nic.displayName) (\(nic.bsdName))").tag(nic.bsdName)
                                }
                            }
                            .labelsHidden()
                            .frame(minWidth: 180, maxWidth: 240)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("下一跳网关")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let router = context.selectedInterface?.ipv4.router, !router.isEmpty {
                                    Button("填入 \(router)") {
                                        gatewayDraft = router
                                        formValidationError = nil
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption2)
                                }
                            }
                            TextField("例如 10.10.1.1", text: $gatewayDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                                .onSubmit { submitNewRoute() }
                                .onChange(of: gatewayDraft) { _, _ in
                                    formValidationError = nil
                                }
                        }
                        .frame(minWidth: 170, maxWidth: 220)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("备注（可选）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("例如 交换机管理段", text: $noteDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { submitNewRoute() }
                    }

                    Button {
                        submitNewRoute()
                    } label: {
                        Text("添加路由 ↵")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmitRoute)
                }

                if let error = liveFormError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
    }

    private var filterBarCard: some View {
        RouteCardSurface(padding: 12, cornerRadius: 12) {
            HStack(spacing: 12) {
                Picker("IP 版本", selection: $versionFilter) {
                    ForEach(RouteManagerHelper.VersionFilter.allCases) { version in
                        Text(version.displayTitle).tag(version)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)

                Picker("网卡筛选", selection: $interfaceFilter) {
                    Text("全部网卡").tag("")
                    ForEach(availableInterfaceFilterNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                TextField("搜索网段、网关、网卡或标志…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 160)

                Toggle(isOn: $hideSystemNoise) {
                    HStack(spacing: 6) {
                        Text("隐藏系统噪音路由")
                            .font(.caption)
                        RouteBadgePill(
                            text: hideSystemNoise
                                ? "已隐藏 \(filterResult.hiddenNoiseCount)"
                                : "噪音 \(filterResult.hiddenNoiseCount)",
                            color: filterResult.hiddenNoiseCount > 0 ? .orange : .secondary
                        )
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                Button {
                    context.onRefreshRoutes?()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(context.onRefreshRoutes == nil)
            }
        }
    }

    private var routeTableCard: some View {
        let rows = filterResult.visible

        return RouteCardSurface(padding: 0, cornerRadius: 14) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("路由表")
                        .font(.headline)
                    RouteBadgePill(text: "显示 \(rows.count) 条", color: .blue)
                    if defaultRouteCount > 0 {
                        RouteBadgePill(text: "默认路由 \(defaultRouteCount)", color: .orange, systemImage: "star.fill")
                    }
                    if managedRouteCount > 0 {
                        RouteBadgePill(text: "NetSet 托管 \(managedRouteCount)", color: .green, systemImage: "checkmark.shield.fill")
                    }
                    Spacer()
                    Text("共读取 \(context.routes.count) 条系统路由")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider()

                HStack(spacing: 10) {
                    Text("目标网段")
                        .frame(width: 190, alignment: .leading)
                    Text("网关 / 下一跳")
                        .frame(width: 160, alignment: .leading)
                    Text("网卡")
                        .frame(width: 72, alignment: .leading)
                    Text("标志")
                        .frame(width: 78, alignment: .leading)
                    Text("状态 / 归属")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("操作")
                        .frame(width: 150, alignment: .trailing)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.04))

                Divider()

                if rows.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text(context.routes.isEmpty ? "当前暂无路由表数据" : "没有符合当前筛选条件的路由")
                            .font(.callout.weight(.medium))
                        if !context.routes.isEmpty {
                            HStack(spacing: 8) {
                                if hideSystemNoise && filterResult.hiddenNoiseCount > 0 {
                                    Button("显示隐藏的 \(filterResult.hiddenNoiseCount) 条噪音路由") {
                                        hideSystemNoise = false
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                Button("重置筛选") {
                                    versionFilter = .all
                                    interfaceFilter = ""
                                    searchText = ""
                                    hideSystemNoise = true
                                }
                                .buttonStyle(.link)
                                .font(.caption)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { route in
                            routeRow(route)
                            if route.id != rows.last?.id {
                                Divider()
                                    .padding(.leading, 16)
                            }
                        }
                    }
                }
            }
        }
    }

    private func routeRow(_ route: RouteEntry) -> some View {
        let saveableRule = RouteManagerHelper.profileRouteRule(from: route)
        let sourceProfileName = route.sourceProfileID.flatMap { profileNamesByID[$0] }
        let rowTint: Color = {
            if route.isDefaultRoute { return Color.orange.opacity(0.06) }
            if route.managedByNetSet { return Color.green.opacity(0.05) }
            return Color.clear
        }()

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    copyValue(route.destination, label: route.destination)
                } label: {
                    Text(route.destination)
                        .font(.system(.callout, design: .monospaced).weight(route.isDefaultRoute ? .bold : .medium))
                        .foregroundStyle(route.isSystemNoise ? Color.secondary : Color.primary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("点击复制目标网段")
            }
            .frame(width: 190, alignment: .leading)

            Button {
                copyValue(route.gateway, label: route.gateway)
            } label: {
                Text(route.gateway)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(route.isSystemNoise ? Color.secondary.opacity(0.85) : Color.secondary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .help("点击复制网关")
            .frame(width: 160, alignment: .leading)

            Text(route.interfaceName)
                .font(.system(.caption, design: .monospaced).weight(.medium))
                .foregroundStyle(route.isSystemNoise ? Color.secondary : Color.accentColor)
                .frame(width: 72, alignment: .leading)

            Text(route.flags)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)

            HStack(spacing: 6) {
                if route.isDefaultRoute {
                    RouteBadgePill(text: "默认路由", color: .orange, systemImage: "star.fill")
                }
                if route.managedByNetSet {
                    RouteBadgePill(text: "NetSet 托管", color: .teal, systemImage: "checkmark.shield.fill")
                }
                if let sourceProfileName {
                    RouteBadgePill(text: sourceProfileName, color: .blue)
                }
                if route.isSystemNoise {
                    RouteBadgePill(text: "系统噪音", color: .secondary)
                }
                if route.ipVersion == .ipv6 {
                    RouteBadgePill(text: "IPv6", color: .purple)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                if let saveableRule {
                    Menu {
                        if context.profiles.isEmpty {
                            Text("暂无可用设备方案")
                        } else {
                            ForEach(context.profiles) { profile in
                                Button {
                                    context.onSaveRouteToProfile?(profile.id, saveableRule)
                                } label: {
                                    Text("\(profile.name) (\(profile.category))")
                                }
                            }
                        }
                    } label: {
                        Text("存至方案")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(context.onSaveRouteToProfile == nil || context.profiles.isEmpty)
                    .help("将此静态路由保存到设备方案")
                }

                Button(role: .destructive) {
                    if route.isDefaultRoute {
                        pendingDefaultRouteToDelete = route
                        isDefaultDeleteDialogPresented = true
                    } else {
                        context.onDeleteRoute?(route.id)
                    }
                } label: {
                    Text("删除")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(.red)
                .disabled(context.onDeleteRoute == nil)
            }
            .frame(width: 150, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(rowTint)
    }

    // MARK: - Actions

    private func submitNewRoute() {
        let trimmedDest = destinationCIDR.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGateway = gatewayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedInterface: String? = {
            if useInterfaceDirectly {
                return selectedBSDName.isEmpty ? nil : selectedBSDName
            }
            return context.selectedInterface?.bsdName
        }()

        if let error = RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: trimmedDest,
            useInterfaceDirectly: useInterfaceDirectly,
            gateway: trimmedGateway,
            interfaceName: selectedBSDName
        ) {
            formValidationError = error
            return
        }

        let rule = ProfileRouteRule(
            destinationCIDR: trimmedDest,
            gateway: useInterfaceDirectly ? nil : trimmedGateway,
            useInterfaceDirectly: useInterfaceDirectly,
            note: trimmedNote
        )
        context.onAddRoute?(rule, resolvedInterface)
        destinationCIDR = ""
        gatewayDraft = ""
        noteDraft = ""
        formValidationError = nil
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
}

private struct RouteCardSurface<Content: View>: View {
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

private struct RouteBadgePill: View {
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
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.12), in: Capsule())
    }
}
