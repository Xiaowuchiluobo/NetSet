import Foundation

public enum IPVersion: String, Hashable, Codable, Sendable, CaseIterable {
    case ipv4
    case ipv6

    public var displayTitle: String {
        switch self {
        case .ipv4: return "IPv4"
        case .ipv6: return "IPv6"
        }
    }
}

public struct RouteEntry: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var destination: String
    public var gateway: String
    public var flags: String
    public var interfaceName: String
    public var ipVersion: IPVersion
    public var isDefaultRoute: Bool
    public var isSystemNoise: Bool
    public var managedByNetSet: Bool
    public var sourceProfileID: UUID?

    public init(
        id: String,
        destination: String,
        gateway: String,
        flags: String,
        interfaceName: String,
        ipVersion: IPVersion = .ipv4,
        isDefaultRoute: Bool = false,
        isSystemNoise: Bool = false,
        managedByNetSet: Bool = false,
        sourceProfileID: UUID? = nil
    ) {
        self.id = id
        self.destination = destination
        self.gateway = gateway
        self.flags = flags
        self.interfaceName = interfaceName
        self.ipVersion = ipVersion
        self.isDefaultRoute = isDefaultRoute
        self.isSystemNoise = isSystemNoise
        self.managedByNetSet = managedByNetSet
        self.sourceProfileID = sourceProfileID
    }
}
