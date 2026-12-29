import Foundation

public enum ExecutorMode: String, Hashable, Codable, Sendable {
    case mock
    case adminPrompt
    case privilegedHelper

    public var displayTitle: String {
        switch self {
        case .mock: return "模拟执行器"
        case .adminPrompt: return "单次密码 / Touch ID 授权"
        case .privilegedHelper: return "免密 Helper 守护进程"
        }
    }
}

public enum PrivilegedOperation: Hashable, Codable, Sendable {
    case setStaticPrimaryIP(bsdName: String, serviceName: String, ip: String, mask: String, router: String?, dns: [String])
    case setDHCP(bsdName: String, serviceName: String)
    case addAliasIP(bsdName: String, ip: String, mask: String)
    case removeAliasIP(bsdName: String, ip: String)
    case setInterfaceEnabled(bsdName: String, serviceName: String, enabled: Bool)
    case reorderServices(serviceNames: [String])
    case switchLocation(name: String)
    case createLocation(name: String)
    case deleteLocation(name: String)
    case addRoute(destinationCIDR: String, gateway: String?, interfaceName: String?)
    case deleteRoute(destinationCIDR: String, gateway: String?, interfaceName: String?)
}

public protocol PrivilegedExecutorProtocol: Sendable {
    var mode: ExecutorMode { get }
    func execute(batch: [PrivilegedOperation]) async throws
}
