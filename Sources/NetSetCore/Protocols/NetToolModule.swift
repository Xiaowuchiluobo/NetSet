import SwiftUI

public enum ToolCategory: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case calculators
    case routing
    case diagnostics

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .calculators: return "计算工具"
        case .routing: return "路由与拓扑"
        case .diagnostics: return "连通诊断"
        }
    }
}

public struct ToolLaunchContext: Sendable {
    public var interfaces: [NetworkInterface]
    public var routes: [RouteEntry]
    public var profiles: [DeviceProfile]
    public var selectedInterfaceID: String?
    public var prefillHost: String?
    public var prefillMask: String?
    public var onApplyIPToInterface: (@MainActor @Sendable (String, IPv4AddressEntry) -> Void)?
    public var onAddRoute: (@MainActor @Sendable (ProfileRouteRule, String?) -> Void)?
    public var onDeleteRoute: (@MainActor @Sendable (String) -> Void)?
    public var onRefreshRoutes: (@MainActor @Sendable () -> Void)?
    public var onSaveRouteToProfile: (@MainActor @Sendable (UUID, ProfileRouteRule) -> Void)?
    public var onCopyText: (@MainActor @Sendable (String, String?) -> Void)?
    public var onOpenTool: (@MainActor @Sendable (String, String?) -> Void)?

    public init(
        interfaces: [NetworkInterface],
        routes: [RouteEntry],
        profiles: [DeviceProfile] = [],
        selectedInterfaceID: String? = nil,
        prefillHost: String? = nil,
        prefillMask: String? = nil,
        onApplyIPToInterface: (@MainActor @Sendable (String, IPv4AddressEntry) -> Void)? = nil,
        onAddRoute: (@MainActor @Sendable (ProfileRouteRule, String?) -> Void)? = nil,
        onDeleteRoute: (@MainActor @Sendable (String) -> Void)? = nil,
        onRefreshRoutes: (@MainActor @Sendable () -> Void)? = nil,
        onSaveRouteToProfile: (@MainActor @Sendable (UUID, ProfileRouteRule) -> Void)? = nil,
        onCopyText: (@MainActor @Sendable (String, String?) -> Void)? = nil,
        onOpenTool: (@MainActor @Sendable (String, String?) -> Void)? = nil
    ) {
        self.interfaces = interfaces
        self.routes = routes
        self.profiles = profiles
        self.selectedInterfaceID = selectedInterfaceID
        self.prefillHost = prefillHost
        self.prefillMask = prefillMask
        self.onApplyIPToInterface = onApplyIPToInterface
        self.onAddRoute = onAddRoute
        self.onDeleteRoute = onDeleteRoute
        self.onRefreshRoutes = onRefreshRoutes
        self.onSaveRouteToProfile = onSaveRouteToProfile
        self.onCopyText = onCopyText
        self.onOpenTool = onOpenTool
    }

    public var selectedInterface: NetworkInterface? {
        if let id = selectedInterfaceID {
            return interfaces.first(where: { $0.id == id })
        }
        return interfaces.first(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })
            ?? interfaces.first
    }
}

@MainActor
public protocol NetToolModule: Sendable {
    var id: String { get }
    var title: String { get }
    var subtitle: String { get }
    var systemImage: String { get }
    var category: ToolCategory { get }
    var phaseNote: String { get }
    var isImplemented: Bool { get }

    func makeView(context: ToolLaunchContext) -> AnyView
}
