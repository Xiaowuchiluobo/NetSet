import Foundation

public enum ProfileTargetMatcher: Hashable, Codable, Sendable {
    case anyConnectedExternalEthernet
    case specificInterface(macAddress: String, fallbackName: String)

    public var displayTitle: String {
        switch self {
        case .anyConnectedExternalEthernet:
            return "当前已插入的外接网卡"
        case .specificInterface(let mac, let fallback):
            return "\(fallback) (\(mac))"
        }
    }
}

public struct ProfileRouteRule: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var destinationCIDR: String
    public var gateway: String?
    public var useInterfaceDirectly: Bool
    public var note: String

    public init(
        id: UUID = UUID(),
        destinationCIDR: String,
        gateway: String? = nil,
        useInterfaceDirectly: Bool = false,
        note: String = ""
    ) {
        self.id = id
        self.destinationCIDR = destinationCIDR
        self.gateway = gateway
        self.useInterfaceDirectly = useInterfaceDirectly
        self.note = note
    }
}

public struct DeviceProfile: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var category: String
    public var accentColorName: String
    public var isPinned: Bool
    public var target: ProfileTargetMatcher
    public var ipv4: IPv4Configuration
    public var routes: [ProfileRouteRule]
    public var notes: String
    public var lastUsedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        category: String = "通用调试",
        accentColorName: String = "blue",
        isPinned: Bool = false,
        target: ProfileTargetMatcher = .anyConnectedExternalEthernet,
        ipv4: IPv4Configuration = IPv4Configuration(mode: .staticManual),
        routes: [ProfileRouteRule] = [],
        notes: String = "",
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.accentColorName = accentColorName
        self.isPinned = isPinned
        self.target = target
        self.ipv4 = ipv4
        self.routes = routes
        self.notes = notes
        self.lastUsedAt = lastUsedAt
    }

    public static let availableAccentColors: [String] = [
        "blue", "green", "orange", "purple", "teal", "red"
    ]
}
