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
        case .interfaces, .none: return "网卡与多 IP · 原型 A"
        case .profiles: return "设备方案 · 原型 A"
        case .locations: return "系统位置 · 原型 A"
        case .tool(let id):
            let name = controller.tools.first(where: { $0.id == id })?.title ?? "工具"
            return "\(name) · 原型 A"
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            if let snapshot = controller.snapshot {
                StatusPill(
                    text: snapshot.dataSourceMode == .mock ? "模拟模式 (Mock)" : "真实系统模式",
                    color: snapshot.dataSourceMode == .mock ? .orange : .green,
                    showDot: true
                )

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

            if let extNIC = activeExternalNIC {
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
}
