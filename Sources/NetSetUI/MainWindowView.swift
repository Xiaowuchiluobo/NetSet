import SwiftUI
import NetSetCore

private enum SidebarDestination: Hashable {
    case interfaces
    case profiles
    case locations
    case tool(String)
}

public struct NetSetMainWindowRootView: View {
    @ObservedObject public var controller: NetSetAppController

    @State private var selection: SidebarDestination? = .interfaces
    @State private var selectedInterfaceID: String?
    @State private var dismissedHelperBanner = false
    @State private var toolPrefillHost: String?

    public init(controller: NetSetAppController) {
        self._controller = ObservedObject(wrappedValue: controller)
    }

    private var activeExternalNIC: NetworkInterface? {
        controller.snapshot?.externalDebugInterfaces.first(where: { $0.linkStatus == .connected })
            ?? controller.snapshot?.externalDebugInterfaces.first(where: { $0.isHardwarePresent })
            ?? controller.snapshot?.externalDebugInterfaces.first
    }

    private var groupedTools: [(category: ToolCategory, modules: [any NetToolModule])] {
        ToolCategory.allCases.compactMap { category in
            let list = controller.tools.filter { $0.category == category }
            return list.isEmpty ? nil : (category, list)
        }
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("网络核心") {
                    Label("网卡与多 IP", systemImage: "network")
                        .tag(SidebarDestination.interfaces)
                    Label("设备方案", systemImage: "square.stack.3d.up")
                        .tag(SidebarDestination.profiles)
                    Label("系统位置", systemImage: "mappin.and.ellipse")
                        .tag(SidebarDestination.locations)
                }

                Section("工具箱（模块化）") {
                    ForEach(groupedTools, id: \.category) { group in
                        Text(group.category.displayTitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                        ForEach(group.modules, id: \.id) { tool in
                            HStack(spacing: 8) {
                                Label(tool.title, systemImage: tool.systemImage)
                                Spacer(minLength: 4)
                                if !tool.isImplemented {
                                    Circle()
                                        .fill(Color.orange.opacity(0.65))
                                        .frame(width: 6, height: 6)
                                        .help(tool.phaseNote)
                                }
                            }
                            .tag(SidebarDestination.tool(tool.id))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if let errorMessage = controller.errorMessage {
                    ErrorBannerView(message: errorMessage) {
                        controller.clearError()
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                }

                helperOnboardingBanner
                    .padding(.horizontal, 18)
                    .padding(.top, 12)

                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .bottomTrailing) {
                if let toast = controller.toastMessage {
                    ToastOverlayView(message: toast)
                        .padding(20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.85), value: controller.toastMessage)
            .navigationTitle(currentTitle)
            .toolbar {
                toolbarContent
            }
        }
        .task {
            controller.startObservingChanges()
            if controller.snapshot == nil {
                await controller.refresh()
            }
            if selectedInterfaceID == nil {
                selectedInterfaceID = activeExternalNIC?.id
            }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .interfaces, .none:
            InterfacesWorkspaceView(controller: controller, selectedInterfaceID: $selectedInterfaceID)
        case .profiles:
            ProfilesWorkspaceView(controller: controller)
        case .locations:
            LocationsWorkspaceView(controller: controller)
        case .tool(let toolID):
            if let tool = controller.tools.first(where: { $0.id == toolID }) {
                ToolHostView(
                    controller: controller,
                    tool: tool,
                    selectedInterfaceID: $selectedInterfaceID,
                    prefillHost: toolPrefillHost,
                    onOpenTool: { toolID, host in
                        toolPrefillHost = host
                        selection = .tool(toolID)
                    }
                )
            } else {
                EmptyStateView(title: "未找到工具模块", systemImage: "puzzlepiece.extension")
            }
        }
    }

    private var currentTitle: String {
        switch selection {
        case .interfaces, .none: return "网卡与多 IP"
        case .profiles: return "设备方案"
        case .locations: return "系统位置"
        case .tool(let id):
            let name = controller.tools.first(where: { $0.id == id })?.title ?? "工具"
            return name
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            if controller.isExecutingPrivilegedAction {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text("授权/生效中…")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            if controller.supportsModeSwitching {
                dataSourceModeMenu
            } else if let snapshot = controller.snapshot {
                StatusPill(
                    text: snapshot.dataSourceMode == .mock ? "模拟模式 (Mock)" : "真实系统模式",
                    color: snapshot.dataSourceMode == .mock ? .orange : .green,
                    showDot: true
                )
            }

            helperStatusMenu

            if let snapshot = controller.snapshot {
                Menu {
                    ForEach(snapshot.locations) { loc in
                        Button {
                            Task { await controller.switchLocation(to: loc.id) }
                        } label: {
                            HStack {
                                Text(loc.name)
                                if loc.id == snapshot.activeLocationID {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(snapshot.activeLocation?.name ?? "位置", systemImage: "mappin.and.ellipse")
                }
                .help("快速切换 macOS 系统位置")
            }

            if controller.snapshot?.dataSourceMode == .mock, let extNIC = activeExternalNIC {
                Button {
                    Task { await controller.simulateExternalNICPlugToggle(interfaceID: extNIC.id) }
                } label: {
                    Label(extNIC.linkStatus == .connected ? "模拟拔出" : "模拟重插", systemImage: "cable.connector")
                }
                .help("演示外接 USB 网卡拔插与多 IP 自动恢复")
            }

            Button {
                Task { await controller.refresh() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .help("刷新网络快照")
        }
    }

    private var dataSourceModeMenu: some View {
        Menu {
            Button {
                Task { await controller.switchDataSourceMode(to: .live) }
            } label: {
                HStack {
                    Text("真实网卡 (Live)")
                    if controller.dataSourceMode == .live {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Button {
                Task { await controller.switchDataSourceMode(to: .mock) }
            } label: {
                HStack {
                    Text("模拟演示 (Mock)")
                    if controller.dataSourceMode == .mock {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(controller.dataSourceMode == .mock ? Color.orange : Color.green)
                    .frame(width: 6, height: 6)
                Text(controller.dataSourceMode == .mock ? "模拟演示" : "真实网卡")
                    .font(.caption2.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(controller.dataSourceMode == .mock ? Color.orange : Color.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                (controller.dataSourceMode == .mock ? Color.orange : Color.green).opacity(0.12),
                in: Capsule()
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("切换数据源模式（真实网卡 / 模拟演示）")
    }

    // MARK: - 免密后台服务（Helper Daemon）

    /// Helper daemon status, only meaningful in live data-source mode.
    private var liveHelperStatus: HelperDaemonStatus? {
        guard controller.snapshot?.dataSourceMode == .live else { return nil }
        return controller.snapshot?.helperStatus
    }

    private var showsHelperOnboardingBanner: Bool {
        guard !dismissedHelperBanner, let status = liveHelperStatus else { return false }
        switch status {
        case .notInstalled, .needsUpdate: return true
        case .running, .unavailable: return false
        }
    }

    @ViewBuilder
    private var helperOnboardingBanner: some View {
        if showsHelperOnboardingBanner, let status = liveHelperStatus {
            let isUpdate: Bool = {
                if case .needsUpdate = status { return true }
                return false
            }()
            let accent: Color = isUpdate ? .blue : .orange

            HStack(spacing: 12) {
                Image(systemName: isUpdate ? "arrow.triangle.2.circlepath.circle" : "lock.shield.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 38, height: 38)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(isUpdate ? "免密后台服务有新版本" : "启用免密后台服务")
                        .font(.headline)
                    Text("仅需授权一次管理员密码，后续增删静态 IP、切换设备方案与修改路由全部免密秒生效")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button {
                    Task { await controller.installPrivilegedHelper() }
                } label: {
                    Label(isUpdate ? "一键升级" : "一键启用免密", systemImage: "checkmark.shield.fill")
                        .font(.callout.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(accent)

                Button {
                    dismissedHelperBanner = true
                } label: {
                    Text("暂不提示")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(accent.opacity(0.5), lineWidth: 1.4)
            )
        }
    }

    @ViewBuilder
    private var helperStatusMenu: some View {
        if let status = liveHelperStatus {
            Menu {
                switch status {
                case .running(let version):
                    Text("后台服务运行中 (v\(version))")
                    Divider()
                    Button(role: .destructive) {
                        Task { await controller.uninstallPrivilegedHelper() }
                    } label: {
                        Label("卸载免密服务", systemImage: "trash")
                    }
                case .notInstalled:
                    Button {
                        Task { await controller.installPrivilegedHelper() }
                    } label: {
                        Label("一键授权启用（仅需一次）", systemImage: "checkmark.shield")
                    }
                case .needsUpdate(let installedVersion, let bundledVersion):
                    Button {
                        Task { await controller.installPrivilegedHelper() }
                    } label: {
                        Label("升级服务 (v\(installedVersion) → v\(bundledVersion))", systemImage: "arrow.triangle.2.circlepath")
                    }
                case .unavailable(let reason):
                    Text(reason)
                    Divider()
                    Button {
                        Task { await controller.installPrivilegedHelper() }
                    } label: {
                        Label("重新安装免密服务", systemImage: "arrow.clockwise")
                    }
                }
            } label: {
                helperStatusMenuLabel(status)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("免密后台服务状态")
        }
    }

    private func helperStatusMenuLabel(_ status: HelperDaemonStatus) -> some View {
        let (icon, accent, title): (String, Color, String) = {
            switch status {
            case .running: return ("checkmark.shield.fill", Color.green, "免密模式")
            case .notInstalled: return ("lock.shield", Color.orange, "启用免密")
            case .needsUpdate: return ("arrow.triangle.2.circlepath.circle", Color.blue, "升级免密")
            case .unavailable: return ("exclamationmark.shield.fill", Color.red, "服务异常")
            }
        }()
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(accent.opacity(0.12), in: Capsule())
    }
}
