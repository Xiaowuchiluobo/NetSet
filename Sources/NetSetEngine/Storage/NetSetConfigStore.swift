import Foundation
import NetSetCore

/// 磁盘持久化的 NetSet 配置：内置方案、网卡别名、按网卡激活的方案与托管路由等。
public struct NetSetPersistedConfig: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var profiles: [DeviceProfile]
    /// 网卡别名，key 为小写 MAC 地址或稳定网卡标识。
    public var interfaceAliases: [String: String]
    /// 每块网卡当前激活的方案 ID，key 与 interfaceAliases 一致。
    public var activeProfileByInterfaceKey: [String: UUID]
    /// 每块网卡（按 bsdName）托管的静态路由。
    public var managedRoutesByInterface: [String: [ProfileRouteRule]]
    public var autoRestoreOnReplug: Bool

    public init(
        schemaVersion: Int = 1,
        profiles: [DeviceProfile] = [],
        interfaceAliases: [String: String] = [:],
        activeProfileByInterfaceKey: [String: UUID] = [:],
        managedRoutesByInterface: [String: [ProfileRouteRule]] = [:],
        autoRestoreOnReplug: Bool = true
    ) {
        self.schemaVersion = schemaVersion
        self.profiles = profiles
        self.interfaceAliases = interfaceAliases
        self.activeProfileByInterfaceKey = activeProfileByInterfaceKey
        self.managedRoutesByInterface = managedRoutesByInterface
        self.autoRestoreOnReplug = autoRestoreOnReplug
    }
}

/// 基于 JSON 文件的配置仓库：首次加载时写入 4 个内置出厂方案，
/// 之后所有改动都走“读 - 改 - 原子写”落盘。测试可通过 `fileURL` 注入隔离的临时文件。
public actor NetSetConfigStore {
    private let fileURL: URL
    private var cachedConfig: NetSetPersistedConfig?

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("NetSet", isDirectory: true)
                .appendingPathComponent("config.json")
        }
    }

    // MARK: - 加载与落盘

    public func loadConfig() throws -> NetSetPersistedConfig {
        try ensureLoaded()
    }

    private func ensureLoaded() throws -> NetSetPersistedConfig {
        if let cachedConfig { return cachedConfig }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let config = try decoder.decode(NetSetPersistedConfig.self, from: data)
            cachedConfig = config
            return config
        }
        let seeded = NetSetPersistedConfig(profiles: Self.defaultProfiles())
        try persist(seeded)
        cachedConfig = seeded
        return seeded
    }

    private func persist(_ config: NetSetPersistedConfig) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
    }

    /// 读 - 改 - 原子写：任何字段改动都立即落盘。
    private func update(_ transform: (inout NetSetPersistedConfig) throws -> Void) throws {
        var config = try ensureLoaded()
        try transform(&config)
        cachedConfig = config
        try persist(config)
    }

    // MARK: - 方案

    public func profiles() throws -> [DeviceProfile] {
        try ensureLoaded().profiles
    }

    public func saveProfile(_ profile: DeviceProfile) throws {
        try update { config in
            if let index = config.profiles.firstIndex(where: { $0.id == profile.id }) {
                config.profiles[index] = profile
            } else {
                config.profiles.append(profile)
            }
        }
    }

    public func deleteProfile(id: UUID) throws {
        try update { config in
            guard let index = config.profiles.firstIndex(where: { $0.id == id }) else {
                throw NetworkServiceError.profileNotFound(id)
            }
            config.profiles.remove(at: index)
            // 同步清理各网卡对该方案的激活引用，避免残留悬挂 UUID。
            config.activeProfileByInterfaceKey = config.activeProfileByInterfaceKey.filter { $0.value != id }
        }
    }

    // MARK: - 网卡别名

    public func alias(forKey key: String) throws -> String? {
        try ensureLoaded().interfaceAliases[key]
    }

    public func setAlias(_ alias: String?, forKey key: String) throws {
        try update { config in
            if let alias {
                config.interfaceAliases[key] = alias
            } else {
                config.interfaceAliases.removeValue(forKey: key)
            }
        }
    }

    public func allAliases() throws -> [String: String] {
        try ensureLoaded().interfaceAliases
    }

    // MARK: - 按网卡激活的方案

    public func activeProfileID(forKey key: String) throws -> UUID? {
        try ensureLoaded().activeProfileByInterfaceKey[key]
    }

    public func setActiveProfileID(_ id: UUID?, forKey key: String) throws {
        try update { config in
            if let id {
                config.activeProfileByInterfaceKey[key] = id
            } else {
                config.activeProfileByInterfaceKey.removeValue(forKey: key)
            }
        }
    }

    public func allActiveProfileIDs() throws -> [String: UUID] {
        try ensureLoaded().activeProfileByInterfaceKey
    }

    // MARK: - 托管路由

    public func managedRoutes(forBSDName bsdName: String) throws -> [ProfileRouteRule] {
        try ensureLoaded().managedRoutesByInterface[bsdName] ?? []
    }

    public func setManagedRoutes(_ rules: [ProfileRouteRule], forBSDName bsdName: String) throws {
        try update { config in
            if rules.isEmpty {
                config.managedRoutesByInterface.removeValue(forKey: bsdName)
            } else {
                config.managedRoutesByInterface[bsdName] = rules
            }
        }
    }

    public func allManagedRoutes() throws -> [String: [ProfileRouteRule]] {
        try ensureLoaded().managedRoutesByInterface
    }

    // MARK: - 重新插拔自动恢复

    public func autoRestoreOnReplug() throws -> Bool {
        try ensureLoaded().autoRestoreOnReplug
    }

    public func setAutoRestoreOnReplug(_ enabled: Bool) throws {
        try update { $0.autoRestoreOnReplug = enabled }
    }

    // MARK: - 内置出厂方案

    /// 与 MockNetworkService 中的演示方案保持一致的 4 个出厂预设。
    /// 使用固定 UUID，保证重复播种时幂等；lastUsedAt 置空以便确定性序列化。
    private static func defaultProfiles() -> [DeviceProfile] {
        [
            DeviceProfile(
                id: UUID(uuidString: "22222222-2222-4222-8222-222222222201")!,
                name: "华为核心交换机",
                category: "交换机",
                accentColorName: "blue",
                isPinned: true,
                target: .anyConnectedExternalEthernet,
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: [
                        IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", label: "主管理口", isPrimary: true),
                        IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", label: "业务网段", isPrimary: false),
                        IPv4AddressEntry(address: "172.16.0.10", subnetMask: "255.255.255.0", label: "带外网段", isPrimary: false)
                    ],
                    router: nil,
                    dnsServers: []
                ),
                routes: [
                    ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", useInterfaceDirectly: false, note: "交换机互联管理段")
                ],
                notes: "不设默认网关，保持 Wi-Fi 正常上网；通过 10.10.1.1 到达核心互联段。",
                lastUsedAt: nil
            ),
            DeviceProfile(
                id: UUID(uuidString: "22222222-2222-4222-8222-222222222202")!,
                name: "产线 PLC 直连",
                category: "工控/PLC",
                accentColorName: "orange",
                isPinned: true,
                target: .anyConnectedExternalEthernet,
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: [
                        IPv4AddressEntry(address: "192.168.0.50", subnetMask: "255.255.255.0", label: "西门子主站", isPrimary: true),
                        IPv4AddressEntry(address: "192.168.250.50", subnetMask: "255.255.255.0", label: "欧姆龙段", isPrimary: false),
                        IPv4AddressEntry(address: "169.254.1.50", subnetMask: "255.255.0.0", label: "链路本地", isPrimary: false)
                    ],
                    router: nil,
                    dnsServers: []
                ),
                routes: [],
                notes: "同时覆盖常见工控网段，直连无需配置网关。",
                lastUsedAt: nil
            ),
            DeviceProfile(
                id: UUID(uuidString: "22222222-2222-4222-8222-222222222203")!,
                name: "摄像头 / 嵌入式出厂",
                category: "嵌入式",
                accentColorName: "green",
                isPinned: true,
                target: .anyConnectedExternalEthernet,
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: [
                        IPv4AddressEntry(address: "192.168.1.100", subnetMask: "255.255.255.0", label: "通用出厂段", isPrimary: true),
                        IPv4AddressEntry(address: "192.0.0.100", subnetMask: "255.255.255.0", label: "海康默认段", isPrimary: false)
                    ],
                    router: nil,
                    dnsServers: []
                ),
                routes: [],
                notes: "批量激活与调试出厂摄像头/开发板。",
                lastUsedAt: nil
            ),
            DeviceProfile(
                id: UUID(uuidString: "22222222-2222-4222-8222-222222222204")!,
                name: "机房带外 BMC / IPMI",
                category: "服务器",
                accentColorName: "purple",
                isPinned: false,
                target: .specificInterface(macAddress: "00:e0:4c:68:12:a1", fallbackName: "绿联 USB-C 千兆口"),
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: [
                        IPv4AddressEntry(address: "192.168.100.10", subnetMask: "255.255.255.0", label: "IPMI 主口", isPrimary: true),
                        IPv4AddressEntry(address: "10.0.0.10", subnetMask: "255.255.255.0", label: "带外跳板", isPrimary: false)
                    ],
                    router: nil,
                    dnsServers: []
                ),
                routes: [
                    ProfileRouteRule(destinationCIDR: "10.0.1.0/24", gateway: "10.0.0.1", useInterfaceDirectly: false, note: "二号机柜带外段")
                ],
                notes: "绑定绿联 USB-C 千兆口，防止插错网口。",
                lastUsedAt: nil
            )
        ]
    }
}
