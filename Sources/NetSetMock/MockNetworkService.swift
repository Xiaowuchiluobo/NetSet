import Foundation
import NetSetCore

public actor MockNetworkService: NetworkServiceProtocol {
    private var interfaces: [NetworkInterface]
    private var locations: [NetworkLocation]
    private var profiles: [DeviceProfile]
    private var routes: [RouteEntry]
    private var activeLocationID: String?
    /// Remembers the last active profile's static IP configuration per interface when unplugged.
    private var savedActiveConfigsBeforeUnplug: [String: (IPv4Configuration, UUID?)] = [:]

    public init() {
        let profileSwitchID = UUID(uuidString: "11111111-1111-4111-8111-111111111101")!
        let profilePLCID = UUID(uuidString: "11111111-1111-4111-8111-111111111102")!
        let profileCameraID = UUID(uuidString: "11111111-1111-4111-8111-111111111103")!
        let profileBMCID = UUID(uuidString: "11111111-1111-4111-8111-111111111104")!

        let switchIPs = [
            IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", label: "主管理口", isPrimary: true),
            IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", label: "业务网段", isPrimary: false),
            IPv4AddressEntry(address: "172.16.0.10", subnetMask: "255.255.255.0", label: "带外网段", isPrimary: false)
        ]

        self.interfaces = [
            NetworkInterface(
                id: "en0",
                bsdName: "en0",
                hardwarePortName: "Wi-Fi",
                customAlias: nil,
                macAddress: "a4:83:e7:91:3f:2c",
                kind: .wifi,
                linkStatus: .connected,
                linkSpeed: "Wi-Fi 6E",
                mtu: 1500,
                serviceOrder: 1,
                isEnabled: true,
                ipv4: IPv4Configuration(
                    mode: .dhcp,
                    addresses: [
                        IPv4AddressEntry(address: "192.168.31.88", subnetMask: "255.255.255.0", label: "办公 Wi-Fi", isPrimary: true)
                    ],
                    router: "192.168.31.1",
                    dnsServers: ["223.5.5.5", "114.114.114.114"]
                ),
                activeProfileID: nil
            ),
            NetworkInterface(
                id: "en7",
                bsdName: "en7",
                hardwarePortName: "USB 10/100/1000 LAN",
                customAlias: "绿联 USB-C 千兆口",
                macAddress: "00:e0:4c:68:12:a1",
                kind: .externalEthernet,
                linkStatus: .connected,
                linkSpeed: "1000baseT",
                mtu: 1500,
                serviceOrder: 2,
                isEnabled: true,
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: switchIPs,
                    router: nil,
                    dnsServers: []
                ),
                activeProfileID: profileSwitchID
            ),
            NetworkInterface(
                id: "en9",
                bsdName: "en9",
                hardwarePortName: "AX88179A USB 3.0 Gigabit",
                customAlias: "备用雷电网口",
                macAddress: "f8:e4:3b:21:9c:04",
                kind: .externalEthernet,
                linkStatus: .disconnected,
                linkSpeed: nil,
                mtu: 1500,
                serviceOrder: 3,
                isEnabled: true,
                ipv4: IPv4Configuration(mode: .dhcp, addresses: [], router: nil, dnsServers: []),
                activeProfileID: nil
            ),
            NetworkInterface(
                id: "utun4",
                bsdName: "utun4",
                hardwarePortName: "utun4 (系统隧道)",
                customAlias: nil,
                macAddress: "—",
                kind: .virtual,
                linkStatus: .connected,
                linkSpeed: nil,
                mtu: 1420,
                serviceOrder: 4,
                isEnabled: true,
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: [
                        IPv4AddressEntry(address: "198.18.0.1", subnetMask: "255.255.0.0", label: "隧道虚拟地址", isPrimary: true)
                    ],
                    router: nil,
                    dnsServers: []
                ),
                activeProfileID: nil
            )
        ]

        self.locations = [
            NetworkLocation(id: "loc-auto", name: "自动", isActive: true, interfaceSummary: "Wi-Fi DHCP + 外接网口调试"),
            NetworkLocation(id: "loc-office", name: "公司办公网", isActive: false, interfaceSummary: "代理与内网 DNS 优先"),
            NetworkLocation(id: "loc-lab", name: "机房离线调试", isActive: false, interfaceSummary: "仅启用有线网口")
        ]
        self.activeLocationID = "loc-auto"

        self.profiles = [
            DeviceProfile(
                id: profileSwitchID,
                name: "华为核心交换机",
                category: "交换机",
                accentColorName: "blue",
                isPinned: true,
                target: .anyConnectedExternalEthernet,
                ipv4: IPv4Configuration(
                    mode: .staticManual,
                    addresses: switchIPs,
                    router: nil,
                    dnsServers: []
                ),
                routes: [
                    ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", useInterfaceDirectly: false, note: "交换机互联管理段")
                ],
                notes: "不设默认网关，保持 Wi-Fi 正常上网；通过 10.10.1.1 到达核心互联段。",
                lastUsedAt: Date().addingTimeInterval(-300)
            ),
            DeviceProfile(
                id: profilePLCID,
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
                lastUsedAt: Date().addingTimeInterval(-86_400)
            ),
            DeviceProfile(
                id: profileCameraID,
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
                lastUsedAt: Date().addingTimeInterval(-172_800)
            ),
            DeviceProfile(
                id: profileBMCID,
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

        self.routes = [
            RouteEntry(
                id: "route-default-en0",
                destination: "default",
                gateway: "192.168.31.1",
                flags: "UGScg",
                interfaceName: "en0",
                ipVersion: .ipv4,
                isDefaultRoute: true,
                isSystemNoise: false,
                managedByNetSet: false
            ),
            RouteEntry(
                id: "route-managed-switch",
                destination: "10.20.0.0/16",
                gateway: "10.10.1.1",
                flags: "UGSc",
                interfaceName: "en7",
                ipVersion: .ipv4,
                isDefaultRoute: false,
                isSystemNoise: false,
                managedByNetSet: true,
                sourceProfileID: profileSwitchID
            ),
            RouteEntry(
                id: "route-noise-lo0",
                destination: "127.0.0.1/32",
                gateway: "127.0.0.1",
                flags: "UH",
                interfaceName: "lo0",
                ipVersion: .ipv4,
                isDefaultRoute: false,
                isSystemNoise: true,
                managedByNetSet: false
            ),
            RouteEntry(
                id: "route-noise-mcast",
                destination: "224.0.0.0/4",
                gateway: "link#14",
                flags: "UmCS",
                interfaceName: "en0",
                ipVersion: .ipv4,
                isDefaultRoute: false,
                isSystemNoise: true,
                managedByNetSet: false
            ),
            RouteEntry(
                id: "route-noise-utun4",
                destination: "198.18.0.0/16",
                gateway: "198.18.0.1",
                flags: "UGSc",
                interfaceName: "utun4",
                ipVersion: .ipv4,
                isDefaultRoute: false,
                isSystemNoise: true,
                managedByNetSet: false
            ),
            RouteEntry(
                id: "route-noise-v6-link",
                destination: "fe80::/64",
                gateway: "link#14",
                flags: "UC",
                interfaceName: "en0",
                ipVersion: .ipv6,
                isDefaultRoute: false,
                isSystemNoise: true,
                managedByNetSet: false
            )
        ]
    }

    public func fetchSnapshot() async throws -> NetworkSnapshot {
        makeSnapshot()
    }

    public func applyIPv4Configuration(_ config: IPv4Configuration, toInterfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == toInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(toInterfaceID)
        }
        try validateConfiguration(config)
        var normalized = config
        if normalized.mode == .staticManual, !normalized.addresses.isEmpty,
           !normalized.addresses.contains(where: \.isPrimary) {
            normalized.addresses[0].isPrimary = true
        }
        if normalized.mode == .dhcp {
            normalized.addresses = [
                IPv4AddressEntry(
                    address: dhcpLeaseAddress(for: interfaces[index].bsdName),
                    subnetMask: "255.255.255.0",
                    label: "DHCP 租约",
                    isPrimary: true
                )
            ]
        } else if normalized.mode == .disabled {
            normalized.addresses = []
            normalized.router = nil
        }
        interfaces[index].ipv4 = normalized
        interfaces[index].activeProfileID = nil
        return makeSnapshot()
    }

    public func addAliasIP(_ entry: IPv4AddressEntry, toInterfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == toInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(toInterfaceID)
        }
        let ip = entry.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let mask = entry.subnetMask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard IPv4Validation.isValidIPv4(ip) else {
            throw NetworkServiceError.invalidIP(ip)
        }
        guard IPv4Validation.isValidSubnetMask(mask) else {
            throw NetworkServiceError.invalidMask(mask)
        }
        if interfaces[index].ipv4.addresses.contains(where: { $0.address == ip }) {
            throw NetworkServiceError.duplicateIP(ip)
        }
        var newEntry = entry
        newEntry.address = ip
        newEntry.subnetMask = mask
        if interfaces[index].ipv4.addresses.isEmpty {
            newEntry.isPrimary = true
        } else if newEntry.isPrimary {
            for idx in interfaces[index].ipv4.addresses.indices {
                interfaces[index].ipv4.addresses[idx].isPrimary = false
            }
        }
        if interfaces[index].ipv4.mode == .disabled {
            interfaces[index].ipv4.mode = .staticManual
        }
        interfaces[index].ipv4.addresses.append(newEntry)
        return makeSnapshot()
    }

    public func removeIP(entryID: UUID, fromInterfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == fromInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(fromInterfaceID)
        }
        interfaces[index].ipv4.addresses.removeAll { $0.id == entryID }
        if !interfaces[index].ipv4.addresses.isEmpty,
           !interfaces[index].ipv4.addresses.contains(where: \.isPrimary) {
            interfaces[index].ipv4.addresses[0].isPrimary = true
        }
        return makeSnapshot()
    }

    public func setPrimaryIP(entryID: UUID, onInterfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == onInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(onInterfaceID)
        }
        guard interfaces[index].ipv4.addresses.contains(where: { $0.id == entryID }) else {
            return makeSnapshot()
        }
        for idx in interfaces[index].ipv4.addresses.indices {
            interfaces[index].ipv4.addresses[idx].isPrimary = (interfaces[index].ipv4.addresses[idx].id == entryID)
        }
        return makeSnapshot()
    }

    public func setInterfaceEnabled(_ enabled: Bool, interfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }
        interfaces[index].isEnabled = enabled
        if !enabled {
            interfaces[index].linkStatus = .disabled
        } else {
            interfaces[index].linkStatus = interfaces[index].bsdName == "en9" ? .disconnected : .connected
        }
        return makeSnapshot()
    }

    public func setInterfaceAlias(_ alias: String?, interfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }
        let cleaned = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        interfaces[index].customAlias = (cleaned?.isEmpty == true) ? nil : cleaned
        return makeSnapshot()
    }

    public func reorderInterfaces(orderedIDs: [String]) async throws -> NetworkSnapshot {
        var nextOrder = 1
        for id in orderedIDs {
            if let index = interfaces.firstIndex(where: { $0.id == id }) {
                interfaces[index].serviceOrder = nextOrder
                nextOrder += 1
            }
        }
        for idx in interfaces.indices where !orderedIDs.contains(interfaces[idx].id) {
            interfaces[idx].serviceOrder = nextOrder
            nextOrder += 1
        }
        interfaces.sort { $0.serviceOrder < $1.serviceOrder }
        return makeSnapshot()
    }

    public func applyDeviceProfile(_ profileID: UUID, toInterfaceID: String?) async throws -> NetworkSnapshot {
        guard let profileIndex = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw NetworkServiceError.profileNotFound(profileID)
        }
        let profile = profiles[profileIndex]
        try validateConfiguration(profile.ipv4)

        let targetIndex: Int?
        if let explicitID = toInterfaceID {
            targetIndex = interfaces.firstIndex(where: { $0.id == explicitID })
        } else {
            switch profile.target {
            case .specificInterface(let mac, _):
                targetIndex = interfaces.firstIndex(where: { $0.macAddress.caseInsensitiveCompare(mac) == .orderedSame })
                    ?? interfaces.firstIndex(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })
            case .anyConnectedExternalEthernet:
                targetIndex = interfaces.firstIndex(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })
                    ?? interfaces.firstIndex(where: { $0.isExternalDebugCandidate })
            }
        }

        guard let index = targetIndex else {
            throw NetworkServiceError.interfaceNotFound(toInterfaceID ?? "external")
        }

        let bsdName = interfaces[index].bsdName
        // Clone addresses with fresh stable IDs so SwiftUI diffs update cleanly
        var config = profile.ipv4
        config.addresses = config.addresses.map {
            IPv4AddressEntry(address: $0.address, subnetMask: $0.subnetMask, label: $0.label, isPrimary: $0.isPrimary)
        }
        if config.mode == .staticManual, !config.addresses.isEmpty,
           !config.addresses.contains(where: \.isPrimary) {
            config.addresses[0].isPrimary = true
        }
        interfaces[index].ipv4 = config
        interfaces[index].activeProfileID = profile.id
        profiles[profileIndex].lastUsedAt = Date()

        // Remove previous NetSet-managed routes for this interface and install the new profile's routes.
        routes.removeAll { $0.managedByNetSet && $0.interfaceName == bsdName }
        for rule in profile.routes {
            routes.append(
                RouteEntry(
                    id: "route-profile-\(rule.id.uuidString)",
                    destination: rule.destinationCIDR,
                    gateway: rule.useInterfaceDirectly ? "link#\(bsdName)" : (rule.gateway ?? "link#\(bsdName)"),
                    flags: rule.useInterfaceDirectly ? "UCSc" : "UGSc",
                    interfaceName: bsdName,
                    ipVersion: .ipv4,
                    isDefaultRoute: false,
                    isSystemNoise: false,
                    managedByNetSet: true,
                    sourceProfileID: profile.id
                )
            )
        }
        return makeSnapshot()
    }

    public func resetInterfaceToDHCP(interfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }
        let bsdName = interfaces[index].bsdName
        let leasedIP = interfaces[index].linkStatus == .connected
            ? [IPv4AddressEntry(address: dhcpLeaseAddress(for: bsdName), subnetMask: "255.255.255.0", label: "DHCP 租约", isPrimary: true)]
            : []
        interfaces[index].ipv4 = IPv4Configuration(
            mode: .dhcp,
            addresses: leasedIP,
            router: interfaces[index].kind == .wifi ? "192.168.31.1" : nil,
            dnsServers: interfaces[index].kind == .wifi ? ["223.5.5.5", "114.114.114.114"] : []
        )
        interfaces[index].activeProfileID = nil
        routes.removeAll { $0.managedByNetSet && $0.interfaceName == bsdName }
        return makeSnapshot()
    }

    public func saveDeviceProfile(_ profile: DeviceProfile) async throws -> NetworkSnapshot {
        try validateConfiguration(profile.ipv4)
        for route in profile.routes {
            guard IPv4Validation.isValidCIDR(route.destinationCIDR) else {
                throw NetworkServiceError.invalidCIDR(route.destinationCIDR)
            }
            if !route.useInterfaceDirectly, let gw = route.gateway, !gw.isEmpty, !IPv4Validation.isValidIPv4(gw) {
                throw NetworkServiceError.invalidIP(gw)
            }
        }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        return makeSnapshot()
    }

    public func deleteDeviceProfile(_ profileID: UUID) async throws -> NetworkSnapshot {
        profiles.removeAll { $0.id == profileID }
        for idx in interfaces.indices where interfaces[idx].activeProfileID == profileID {
            interfaces[idx].activeProfileID = nil
        }
        routes.removeAll { $0.sourceProfileID == profileID }
        return makeSnapshot()
    }

    public func switchLocation(to locationID: String) async throws -> NetworkSnapshot {
        guard locations.contains(where: { $0.id == locationID }) else {
            throw NetworkServiceError.locationNotFound(locationID)
        }
        activeLocationID = locationID
        for idx in locations.indices {
            locations[idx].isActive = (locations[idx].id == locationID)
        }
        return makeSnapshot()
    }

    public func createLocation(name: String) async throws -> NetworkSnapshot {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !locations.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw NetworkServiceError.invalidLocationName
        }
        let newLocation = NetworkLocation(
            id: "loc-\(UUID().uuidString.prefix(8))",
            name: trimmed,
            isActive: false,
            interfaceSummary: "自定义位置配置"
        )
        locations.append(newLocation)
        return makeSnapshot()
    }

    public func deleteLocation(id locationID: String) async throws -> NetworkSnapshot {
        guard let index = locations.firstIndex(where: { $0.id == locationID }) else {
            throw NetworkServiceError.locationNotFound(locationID)
        }
        if locations[index].id == activeLocationID {
            throw NetworkServiceError.cannotDeleteActiveLocation
        }
        locations.remove(at: index)
        return makeSnapshot()
    }

    public func addRoute(_ rule: ProfileRouteRule, interfaceName: String?) async throws -> NetworkSnapshot {
        guard IPv4Validation.isValidCIDR(rule.destinationCIDR) else {
            throw NetworkServiceError.invalidCIDR(rule.destinationCIDR)
        }
        if !rule.useInterfaceDirectly, let gw = rule.gateway, !gw.isEmpty, !IPv4Validation.isValidIPv4(gw) {
            throw NetworkServiceError.invalidIP(gw)
        }
        let resolvedInterface = interfaceName ?? interfaces.first(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })?.bsdName ?? "en7"
        routes.append(
            RouteEntry(
                id: "route-manual-\(rule.id.uuidString)",
                destination: rule.destinationCIDR,
                gateway: rule.useInterfaceDirectly ? "link#\(resolvedInterface)" : (rule.gateway ?? "link#\(resolvedInterface)"),
                flags: rule.useInterfaceDirectly ? "UCSc" : "UGSc",
                interfaceName: resolvedInterface,
                ipVersion: .ipv4,
                isDefaultRoute: false,
                isSystemNoise: false,
                managedByNetSet: true,
                sourceProfileID: nil
            )
        )
        return makeSnapshot()
    }

    public func deleteRoute(id routeID: String) async throws -> NetworkSnapshot {
        routes.removeAll { $0.id == routeID }
        return makeSnapshot()
    }

    public func simulateExternalNICPlugToggle(interfaceID: String) async throws -> NetworkSnapshot {
        guard let index = interfaces.firstIndex(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }
        let nic = interfaces[index]
        guard nic.isEnabled else {
            return makeSnapshot()
        }
        if nic.linkStatus == .connected {
            savedActiveConfigsBeforeUnplug[nic.id] = (nic.ipv4, nic.activeProfileID)
            interfaces[index].linkStatus = .disconnected
            interfaces[index].linkSpeed = nil
            interfaces[index].ipv4.addresses = []
        } else {
            interfaces[index].linkStatus = .connected
            interfaces[index].linkSpeed = "1000baseT"
            if let saved = savedActiveConfigsBeforeUnplug.removeValue(forKey: nic.id) {
                interfaces[index].ipv4 = saved.0
                interfaces[index].activeProfileID = saved.1
            } else if nic.ipv4.mode == .dhcp {
                interfaces[index].ipv4.addresses = [
                    IPv4AddressEntry(address: dhcpLeaseAddress(for: nic.bsdName), subnetMask: "255.255.255.0", label: "DHCP 租约", isPrimary: true)
                ]
            }
        }
        return makeSnapshot()
    }

    private func validateConfiguration(_ config: IPv4Configuration) throws {
        var seen = Set<String>()
        for entry in config.addresses {
            let ip = entry.address.trimmingCharacters(in: .whitespacesAndNewlines)
            let mask = entry.subnetMask.trimmingCharacters(in: .whitespacesAndNewlines)
            guard IPv4Validation.isValidIPv4(ip) else {
                throw NetworkServiceError.invalidIP(ip)
            }
            guard IPv4Validation.isValidSubnetMask(mask) else {
                throw NetworkServiceError.invalidMask(mask)
            }
            if !seen.insert(ip).inserted {
                throw NetworkServiceError.duplicateIP(ip)
            }
        }
        if let router = config.router?.trimmingCharacters(in: .whitespacesAndNewlines), !router.isEmpty {
            guard IPv4Validation.isValidIPv4(router) else {
                throw NetworkServiceError.invalidIP(router)
            }
        }
        for dns in config.dnsServers {
            let trimmed = dns.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !IPv4Validation.isValidIPv4(trimmed) {
                throw NetworkServiceError.invalidIP(trimmed)
            }
        }
    }

    private func dhcpLeaseAddress(for bsdName: String) -> String {
        switch bsdName {
        case "en0": return "192.168.31.88"
        case "en7": return "192.168.31.124"
        case "en9": return "192.168.31.156"
        default: return "192.168.31.201"
        }
    }

    private func makeSnapshot() -> NetworkSnapshot {
        NetworkSnapshot(
            interfaces: interfaces.sorted { $0.serviceOrder < $1.serviceOrder },
            locations: locations,
            profiles: profiles,
            routes: routes,
            activeLocationID: activeLocationID,
            dataSourceMode: .mock,
            lastUpdatedAt: Date()
        )
    }
}
