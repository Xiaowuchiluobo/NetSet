import Foundation

public enum InterfaceKind: String, Hashable, Codable, Sendable, CaseIterable {
    case externalEthernet
    case builtInEthernet
    case wifi
    case thunderboltBridge
    case virtual
    case other

    public var displayTitle: String {
        switch self {
        case .externalEthernet: return "外接以太网"
        case .builtInEthernet: return "内置以太网"
        case .wifi: return "Wi-Fi"
        case .thunderboltBridge: return "雷雳网桥"
        case .virtual: return "系统虚拟口"
        case .other: return "其他接口"
        }
    }

    public var symbolName: String {
        switch self {
        case .externalEthernet: return "cable.connector"
        case .builtInEthernet: return "network"
        case .wifi: return "wifi"
        case .thunderboltBridge: return "bolt.horizontal.circle"
        case .virtual: return "point.3.connected.trianglepath.dotted"
        case .other: return "questionmark.circle"
        }
    }
}

public enum LinkStatus: String, Hashable, Codable, Sendable {
    case connected
    case disconnected
    case disabled

    public var displayTitle: String {
        switch self {
        case .connected: return "已连接"
        case .disconnected: return "未插入网线"
        case .disabled: return "已禁用"
        }
    }
}

public struct NetworkInterface: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var bsdName: String
    public var hardwarePortName: String
    public var customAlias: String?
    public var macAddress: String
    public var kind: InterfaceKind
    public var linkStatus: LinkStatus
    public var linkSpeed: String?
    public var mtu: Int
    public var serviceOrder: Int
    public var isEnabled: Bool
    public var ipv4: IPv4Configuration
    public var activeProfileID: UUID?
    public var serviceName: String?
    public var isHardwarePresent: Bool

    public init(
        id: String,
        bsdName: String,
        hardwarePortName: String,
        customAlias: String? = nil,
        macAddress: String,
        kind: InterfaceKind,
        linkStatus: LinkStatus,
        linkSpeed: String? = nil,
        mtu: Int = 1500,
        serviceOrder: Int = 1,
        isEnabled: Bool = true,
        ipv4: IPv4Configuration = IPv4Configuration(),
        activeProfileID: UUID? = nil,
        serviceName: String? = nil,
        isHardwarePresent: Bool = true
    ) {
        self.id = id
        self.bsdName = bsdName
        self.hardwarePortName = hardwarePortName
        self.customAlias = customAlias
        self.macAddress = macAddress
        self.kind = kind
        self.linkStatus = linkStatus
        self.linkSpeed = linkSpeed
        self.mtu = mtu
        self.serviceOrder = serviceOrder
        self.isEnabled = isEnabled
        self.ipv4 = ipv4
        self.activeProfileID = activeProfileID
        self.serviceName = serviceName
        self.isHardwarePresent = isHardwarePresent
    }

    public var displayName: String {
        if let alias = customAlias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
            return alias
        }
        if let serviceName = serviceName?.trimmingCharacters(in: .whitespacesAndNewlines), !serviceName.isEmpty {
            return serviceName
        }
        return hardwarePortName
    }

    public var effectiveStatusTitle: String {
        if !isEnabled { return LinkStatus.disabled.displayTitle }
        if !isHardwarePresent && !isVirtual { return "未接入设备" }
        return linkStatus.displayTitle
    }

    public var isVirtual: Bool {
        kind == .virtual
    }

    public var isExternalDebugCandidate: Bool {
        kind == .externalEthernet || kind == .builtInEthernet
    }
}
