import Foundation

public enum DataSourceMode: String, Hashable, Codable, Sendable {
    case mock
    case live

    public var badgeTitle: String {
        switch self {
        case .mock: return "模拟数据"
        case .live: return "真实网卡"
        }
    }
}

public enum HelperDaemonStatus: Hashable, Codable, Sendable {
    case notInstalled
    case running(version: String)
    case needsUpdate(installedVersion: String, bundledVersion: String)
    case unavailable(reason: String)

    public var isReady: Bool {
        if case .running = self { return true }
        return false
    }
}

public enum NetworkServiceError: LocalizedError, Sendable, Equatable {
    case invalidIP(String)
    case invalidMask(String)
    case invalidCIDR(String)
    case duplicateIP(String)
    case interfaceNotFound(String)
    case profileNotFound(UUID)
    case locationNotFound(String)
    case cannotDeleteActiveLocation
    case cannotDeleteProtectedRoute(String)
    case invalidLocationName
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidIP(let ip):
            return "IPv4 地址格式无效：\(ip)"
        case .invalidMask(let mask):
            return "子网掩码无效（需为连续掩码）：\(mask)"
        case .invalidCIDR(let cidr):
            return "CIDR 网段格式无效：\(cidr)"
        case .duplicateIP(let ip):
            return "该网卡已存在相同的 IP 地址：\(ip)"
        case .interfaceNotFound(let id):
            return "未找到指定网卡：\(id)"
        case .profileNotFound:
            return "未找到指定的设备方案"
        case .locationNotFound:
            return "未找到指定的系统位置"
        case .cannotDeleteActiveLocation:
            return "不能删除当前正在使用的系统位置，请先切换到其他位置"
        case .cannotDeleteProtectedRoute(let dest):
            return "受保护的默认路由需要二次确认后才可删除：\(dest)"
        case .invalidLocationName:
            return "位置名称不能为空或与现有位置重复"
        case .operationFailed(let reason):
            return "操作失败：\(reason)"
        }
    }
}

public struct NetworkSnapshot: Sendable, Equatable {
    public var interfaces: [NetworkInterface]
    public var locations: [NetworkLocation]
    public var profiles: [DeviceProfile]
    public var routes: [RouteEntry]
    public var activeLocationID: String?
    public var dataSourceMode: DataSourceMode
    public var lastUpdatedAt: Date
    public var pendingRestoreInterfaceIDs: Set<String>
    public var autoRestoreOnReplug: Bool
    public var helperStatus: HelperDaemonStatus

    public init(
        interfaces: [NetworkInterface],
        locations: [NetworkLocation],
        profiles: [DeviceProfile],
        routes: [RouteEntry],
        activeLocationID: String?,
        dataSourceMode: DataSourceMode,
        lastUpdatedAt: Date = Date(),
        pendingRestoreInterfaceIDs: Set<String> = [],
        autoRestoreOnReplug: Bool = true,
        helperStatus: HelperDaemonStatus = .notInstalled
    ) {
        self.interfaces = interfaces
        self.locations = locations
        self.profiles = profiles
        self.routes = routes
        self.activeLocationID = activeLocationID
        self.dataSourceMode = dataSourceMode
        self.lastUpdatedAt = lastUpdatedAt
        self.pendingRestoreInterfaceIDs = pendingRestoreInterfaceIDs
        self.autoRestoreOnReplug = autoRestoreOnReplug
        self.helperStatus = helperStatus
    }

    public var activeLocation: NetworkLocation? {
        locations.first(where: { $0.id == activeLocationID }) ?? locations.first(where: \.isActive)
    }

    public var wifiInterface: NetworkInterface? {
        interfaces.first(where: { $0.kind == .wifi })
    }

    public var externalDebugInterfaces: [NetworkInterface] {
        interfaces.filter { $0.isExternalDebugCandidate }
            .sorted { $0.serviceOrder < $1.serviceOrder }
    }
}

public protocol NetworkServiceProtocol: Sendable {
    func fetchSnapshot() async throws -> NetworkSnapshot
    func applyIPv4Configuration(_ config: IPv4Configuration, toInterfaceID: String) async throws -> NetworkSnapshot
    func addAliasIP(_ entry: IPv4AddressEntry, toInterfaceID: String) async throws -> NetworkSnapshot
    func removeIP(entryID: UUID, fromInterfaceID: String) async throws -> NetworkSnapshot
    func setPrimaryIP(entryID: UUID, onInterfaceID: String) async throws -> NetworkSnapshot
    func setInterfaceEnabled(_ enabled: Bool, interfaceID: String) async throws -> NetworkSnapshot
    func setInterfaceAlias(_ alias: String?, interfaceID: String) async throws -> NetworkSnapshot
    func reorderInterfaces(orderedIDs: [String]) async throws -> NetworkSnapshot
    func applyDeviceProfile(_ profileID: UUID, toInterfaceID: String?) async throws -> NetworkSnapshot
    func resetInterfaceToDHCP(interfaceID: String) async throws -> NetworkSnapshot
    func saveDeviceProfile(_ profile: DeviceProfile) async throws -> NetworkSnapshot
    func deleteDeviceProfile(_ profileID: UUID) async throws -> NetworkSnapshot
    func switchLocation(to locationID: String) async throws -> NetworkSnapshot
    func createLocation(name: String) async throws -> NetworkSnapshot
    func deleteLocation(id locationID: String) async throws -> NetworkSnapshot
    func addRoute(_ rule: ProfileRouteRule, interfaceName: String?) async throws -> NetworkSnapshot
    func deleteRoute(id routeID: String) async throws -> NetworkSnapshot
    func simulateExternalNICPlugToggle(interfaceID: String) async throws -> NetworkSnapshot
    func observeChanges() -> AsyncStream<Void>
    func restoreActiveProfile(onInterfaceID: String) async throws -> NetworkSnapshot
    func setAutoRestoreOnReplug(_ enabled: Bool) async throws -> NetworkSnapshot
    func installPrivilegedHelper() async throws -> NetworkSnapshot
    func uninstallPrivilegedHelper() async throws -> NetworkSnapshot
}

public extension NetworkServiceProtocol {
    func observeChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func restoreActiveProfile(onInterfaceID: String) async throws -> NetworkSnapshot {
        try await fetchSnapshot()
    }

    func setAutoRestoreOnReplug(_ enabled: Bool) async throws -> NetworkSnapshot {
        try await fetchSnapshot()
    }

    func installPrivilegedHelper() async throws -> NetworkSnapshot {
        try await fetchSnapshot()
    }

    func uninstallPrivilegedHelper() async throws -> NetworkSnapshot {
        try await fetchSnapshot()
    }
}
