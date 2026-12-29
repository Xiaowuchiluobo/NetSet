import SwiftUI
import NetSetCore

private enum SidebarDestination: Hashable {
    case interfaces
    case profiles
    case locations
    case tool(String)
}

public struct NetSetMainWindowRootView: View {
    public let controller: NetSetAppController

    @State private var selection: SidebarDestination? = .interfaces
    @State private var selectedInterfaceID: String?

    public init(controller: NetSetAppController) {
        self.controller = controller
    }

    private var activeExternalNIC: NetworkInterface? {
        controller.snapshot?.externalDebugInterfaces.first(where: { $0.linkStatus == .connected })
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
                    selectedInterfaceID: $selectedInterfaceID
                )
            } else {
                ContentUnavailableView("未找到工具模块", systemImage: "puzzlepiece.extension")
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
}
