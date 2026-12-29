import Foundation
import NetSetCore

public actor MacOSNetworkService: NetworkServiceProtocol {
    private let reader: any NetworkSystemReading
    private let executor: any PrivilegedExecutorProtocol
    private let store: NetSetConfigStore
    private let monitor: any NetworkChangeMonitoring
    private let helperManager: any HelperManaging

    /// Tracks recent `IPv4AddressEntry.id -> address` mappings across snapshots because
    /// live `MacOSNetworkReader` calls generate fresh random UUIDs on each read.
    private var currentEntryAddressesByInterfaceID: [String: [UUID: String]] = [:]
    private var previousEntryAddressesByInterfaceID: [String: [UUID: String]] = [:]

    public init(
        reader: any NetworkSystemReading = MacOSNetworkReader(),
        executor: any PrivilegedExecutorProtocol = AutoPrivilegedExecutor(),
        store: NetSetConfigStore = NetSetConfigStore(),
        monitor: any NetworkChangeMonitoring = SCDynamicStoreMonitor(),
        helperManager: any HelperManaging = HelperInstaller()
    ) {
        self.reader = reader
        self.executor = executor
        self.store = store
        self.monitor = monitor
        self.helperManager = helperManager
    }

    // MARK: - Internal Helpers

    internal static func interfaceKey(for interface: NetworkInterface) -> String {
        let trimmedMAC = interface.macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedMAC.isEmpty && trimmedMAC != "—" {
            return trimmedMAC.lowercased()
        }
        return "svc:\(interface.serviceName ?? interface.id)"
    }

    internal static func normalizedIPv4CIDR(_ raw: String) -> (network: UInt32, prefix: Int)? {
        let cleaned = trimmed(raw)
        guard !cleaned.isEmpty else { return nil }

        let slashParts = cleaned.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count == 1 || slashParts.count == 2 else { return nil }

        let ipParts = slashParts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(ipParts.count) else { return nil }

        var octets: [UInt32] = []
        octets.reserveCapacity(4)
        for part in ipParts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber) else {
                return nil
            }
            if part.count > 1, part.first == "0" {
                return nil
            }
            guard let octet = UInt32(part), octet <= 255 else {
                return nil
            }
            octets.append(octet)
        }

        let explicitOctetCount = octets.count
        while octets.count < 4 {
            octets.append(0)
        }
        let ipValue = (octets[0] << 24) | (octets[1] << 16) | (octets[2] << 8) | octets[3]

        let prefix: Int
        if slashParts.count == 2 {
            let prefixStr = String(slashParts[1])
            guard !prefixStr.isEmpty,
                  prefixStr.allSatisfy(\.isNumber),
                  let parsedPrefix = Int(prefixStr),
                  (0...32).contains(parsedPrefix) else {
                return nil
            }
            prefix = parsedPrefix
        } else {
            prefix = explicitOctetCount * 8
        }

        let mask: UInt32
        if prefix == 0 {
            mask = 0
        } else if prefix == 32 {
            mask = 0xFFFF_FFFF
        } else {
            mask = 0xFFFF_FFFF << (32 - prefix)
        }

        return (network: ipValue & mask, prefix: prefix)
    }

    internal static func canonicalIPv4CIDR(_ raw: String) -> String? {
        guard let parsed = normalizedIPv4CIDR(raw) else { return nil }
        return "\(IPv4Validation.uint32ToIPv4(parsed.network))/\(parsed.prefix)"
    }

    internal static func routeDestinationsMatch(_ lhs: String, _ rhs: String) -> Bool {
        if let left = normalizedIPv4CIDR(lhs), let right = normalizedIPv4CIDR(rhs) {
            return left.network == right.network && left.prefix == right.prefix
        }
        return trimmed(lhs).caseInsensitiveCompare(trimmed(rhs)) == .orderedSame
    }

    // MARK: - Reading

    public func fetchSnapshot() async throws -> NetworkSnapshot {
        async let rawInterfacesTask = reader.readInterfaces()
        async let locationTask = reader.readLocations()
        async let rawRoutesTask = reader.readRoutes()
        async let configTask = store.loadConfig()
        async let helperStatusTask = helperManager.status()

        let (rawInterfaces, locationResult, rawRoutes, config) = try await (
            rawInterfacesTask,
            locationTask,
            rawRoutesTask,
            configTask
        )
        let helperStatus = await helperStatusTask

        let profilesByID = Dictionary(
            config.profiles.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        var interfaces = rawInterfaces.sorted { $0.serviceOrder < $1.serviceOrder }
        var activeProfileByBSDName: [String: DeviceProfile] = [:]

        for index in interfaces.indices {
            let key = Self.interfaceKey(for: interfaces[index])
            interfaces[index].customAlias = config.interfaceAliases[key]

            if let persistedID = config.activeProfileByInterfaceKey[key],
               let profile = profilesByID[persistedID] {
                interfaces[index].activeProfileID = persistedID
                let bsdName = Self.trimmed(interfaces[index].bsdName)
                if !bsdName.isEmpty {
                    activeProfileByBSDName[bsdName] = profile
                }
            } else {
                interfaces[index].activeProfileID = nil
            }
        }

        recordEntryIDs(for: interfaces)

        var routes = rawRoutes
        for index in routes.indices {
            let interfaceName = routes[index].interfaceName
            guard let managedRules = config.managedRoutesByInterface[interfaceName],
                  managedRules.contains(where: { Self.routeDestinationsMatch(routes[index].destination, $0.destinationCIDR) }) else {
                continue
            }
            routes[index].managedByNetSet = true
            if let activeProfile = activeProfileByBSDName[interfaceName],
               activeProfile.routes.contains(where: { Self.routeDestinationsMatch(routes[index].destination, $0.destinationCIDR) }) {
                routes[index].sourceProfileID = activeProfile.id
            } else {
                routes[index].sourceProfileID = nil
            }
        }

        var pendingRestoreInterfaceIDs: Set<String> = []
        for nic in interfaces where nic.isEnabled && nic.linkStatus == .connected && nic.isExternalDebugCandidate {
            guard let activeProfileID = nic.activeProfileID,
                  let profile = profilesByID[activeProfileID] else {
                continue
            }

            let liveIPs = Set(nic.ipv4.addresses.map { Self.trimmed($0.address) })
            let allIPsPresent = profile.ipv4.mode != .staticManual
                || profile.ipv4.addresses.allSatisfy { liveIPs.contains(Self.trimmed($0.address)) }

            let nicRoutes = routes.filter { $0.interfaceName == nic.bsdName }
            let allRoutesPresent = profile.routes.allSatisfy { rule in
                nicRoutes.contains(where: { Self.routeDestinationsMatch($0.destination, rule.destinationCIDR) })
            }

            if !allIPsPresent || !allRoutesPresent {
                pendingRestoreInterfaceIDs.insert(nic.id)
            }
        }

        return NetworkSnapshot(
            interfaces: interfaces,
            locations: locationResult.locations,
            profiles: config.profiles,
            routes: routes,
            activeLocationID: locationResult.activeLocationID,
            dataSourceMode: .live,
            lastUpdatedAt: Date(),
            pendingRestoreInterfaceIDs: pendingRestoreInterfaceIDs,
            autoRestoreOnReplug: config.autoRestoreOnReplug,
            helperStatus: helperStatus
        )
    }

    // MARK: - Profile & IPv4 Mutations

    public func applyDeviceProfile(_ profileID: UUID, toInterfaceID: String?) async throws -> NetworkSnapshot {
        async let configTask = store.loadConfig()
        async let interfacesTask = reader.readInterfaces()

        let (config, rawInterfaces) = try await (configTask, interfacesTask)
        let interfaces = rawInterfaces.sorted { $0.serviceOrder < $1.serviceOrder }

        guard let profile = config.profiles.first(where: { $0.id == profileID }) else {
            throw NetworkServiceError.profileNotFound(profileID)
        }

        try Self.validateIPv4Configuration(profile.ipv4)
        for rule in profile.routes {
            try Self.validateRouteRule(rule, requireGatewayWhenNotDirect: true)
        }

        let targetNIC = try Self.resolveTargetInterface(
            for: profile,
            explicitInterfaceID: toInterfaceID,
            from: interfaces
        )
        let serviceName = try Self.resolveServiceName(for: targetNIC)
        let bsdName = try Self.requireBSDName(for: targetNIC)

        if (profile.ipv4.mode == .staticManual && profile.ipv4.addresses.count > 1)
            || profile.routes.contains(where: \.useInterfaceDirectly) {
            try Self.requireHardwarePresent(for: targetNIC, action: "应用多 IP 或直连路由方案")
        }

        var batch: [PrivilegedOperation] = []
        let newIPSet: Set<String>
        if profile.ipv4.mode == .staticManual {
            newIPSet = Set(profile.ipv4.addresses.map { Self.trimmed($0.address) })
        } else {
            newIPSet = []
        }

        if !bsdName.isEmpty && targetNIC.isHardwarePresent {
            for oldEntry in targetNIC.ipv4.addresses {
                let oldIP = Self.trimmed(oldEntry.address)
                if !newIPSet.contains(oldIP) {
                    batch.append(.removeAliasIP(bsdName: bsdName, ip: oldIP))
                }
            }
        }

        switch profile.ipv4.mode {
        case .staticManual:
            if let primaryIndex = profile.ipv4.addresses.firstIndex(where: \.isPrimary) ?? profile.ipv4.addresses.indices.first {
                let primary = profile.ipv4.addresses[primaryIndex]
                batch.append(
                    .setStaticPrimaryIP(
                        bsdName: bsdName,
                        serviceName: serviceName,
                        ip: Self.trimmed(primary.address),
                        mask: Self.trimmed(primary.subnetMask),
                        router: Self.trimmedNonEmpty(profile.ipv4.router),
                        dns: Self.cleanedDNS(profile.ipv4.dnsServers)
                    )
                )
                for (index, entry) in profile.ipv4.addresses.enumerated() where index != primaryIndex {
                    batch.append(
                        .addAliasIP(
                            bsdName: bsdName,
                            ip: Self.trimmed(entry.address),
                            mask: Self.trimmed(entry.subnetMask)
                        )
                    )
                }
            }
        case .dhcp:
            batch.append(.setDHCP(bsdName: bsdName, serviceName: serviceName))
        case .disabled:
            batch.append(.setInterfaceEnabled(bsdName: bsdName, serviceName: serviceName, enabled: false))
        }

        for oldRule in config.managedRoutesByInterface[bsdName] ?? [] {
            batch.append(Self.deleteRouteOperation(for: oldRule, bsdName: bsdName))
        }

        for rule in profile.routes {
            batch.append(
                .addRoute(
                    destinationCIDR: Self.trimmed(rule.destinationCIDR),
                    gateway: rule.useInterfaceDirectly ? nil : Self.trimmedNonEmpty(rule.gateway),
                    interfaceName: rule.useInterfaceDirectly ? bsdName : nil
                )
            )
        }

        try await executor.execute(batch: batch)

        let key = Self.interfaceKey(for: targetNIC)
        try await store.setActiveProfileID(profile.id, forKey: key)
        var updatedProfile = profile
        updatedProfile.lastUsedAt = Date()
        try await store.saveProfile(updatedProfile)
        try await store.setManagedRoutes(profile.routes, forBSDName: bsdName)

        return try await fetchSnapshot()
    }

    public func restoreActiveProfile(onInterfaceID: String) async throws -> NetworkSnapshot {
        async let interfacesTask = reader.readInterfaces()
        async let configTask = store.loadConfig()

        let (interfaces, config) = try await (interfacesTask, configTask)
        if let nic = interfaces.first(where: { $0.id == onInterfaceID }),
           let profileID = config.activeProfileByInterfaceKey[Self.interfaceKey(for: nic)],
           config.profiles.contains(where: { $0.id == profileID }) {
            return try await applyDeviceProfile(profileID, toInterfaceID: onInterfaceID)
        }

        return try await fetchSnapshot()
    }

    public func applyIPv4Configuration(_ config: IPv4Configuration, toInterfaceID: String) async throws -> NetworkSnapshot {
        try Self.validateIPv4Configuration(config)

        let interfaces = try await reader.readInterfaces()
        guard let nic = interfaces.first(where: { $0.id == toInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(toInterfaceID)
        }

        let serviceName = try Self.resolveServiceName(for: nic)
        let bsdName = try Self.requireBSDName(for: nic)

        if config.mode == .staticManual && config.addresses.count > 1 {
            try Self.requireHardwarePresent(for: nic, action: "配置多个静态 IP")
        }

        var batch: [PrivilegedOperation] = []
        let newIPSet: Set<String>
        if config.mode == .staticManual {
            newIPSet = Set(config.addresses.map { Self.trimmed($0.address) })
        } else {
            newIPSet = []
        }

        if !bsdName.isEmpty && nic.isHardwarePresent {
            for oldEntry in nic.ipv4.addresses {
                let oldIP = Self.trimmed(oldEntry.address)
                if !newIPSet.contains(oldIP) {
                    batch.append(.removeAliasIP(bsdName: bsdName, ip: oldIP))
                }
            }
        }

        switch config.mode {
        case .staticManual:
            if let primaryIndex = config.addresses.firstIndex(where: \.isPrimary) ?? config.addresses.indices.first {
                let primary = config.addresses[primaryIndex]
                batch.append(
                    .setStaticPrimaryIP(
                        bsdName: bsdName,
                        serviceName: serviceName,
                        ip: Self.trimmed(primary.address),
                        mask: Self.trimmed(primary.subnetMask),
                        router: Self.trimmedNonEmpty(config.router),
                        dns: Self.cleanedDNS(config.dnsServers)
                    )
                )
                for (index, entry) in config.addresses.enumerated() where index != primaryIndex {
                    batch.append(
                        .addAliasIP(
                            bsdName: bsdName,
                            ip: Self.trimmed(entry.address),
                            mask: Self.trimmed(entry.subnetMask)
                        )
                    )
                }
            }
        case .dhcp:
            batch.append(.setDHCP(bsdName: bsdName, serviceName: serviceName))
        case .disabled:
            batch.append(.setInterfaceEnabled(bsdName: bsdName, serviceName: serviceName, enabled: false))
        }

        if !batch.isEmpty {
            try await executor.execute(batch: batch)
        }

        try await store.setActiveProfileID(nil, forKey: Self.interfaceKey(for: nic))
        return try await fetchSnapshot()
    }

    public func addAliasIP(_ entry: IPv4AddressEntry, toInterfaceID: String) async throws -> NetworkSnapshot {
        let ip = Self.trimmed(entry.address)
        let mask = Self.trimmed(entry.subnetMask)
        guard IPv4Validation.isValidIPv4(ip) else {
            throw NetworkServiceError.invalidIP(ip)
        }
        guard IPv4Validation.isValidSubnetMask(mask) else {
            throw NetworkServiceError.invalidMask(mask)
        }

        let interfaces = try await reader.readInterfaces()
        guard let nic = interfaces.first(where: { $0.id == toInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(toInterfaceID)
        }

        if nic.ipv4.addresses.contains(where: { Self.trimmed($0.address) == ip }) {
            throw NetworkServiceError.duplicateIP(ip)
        }

        let bsdName = try Self.requireBSDName(for: nic)
        let batch: [PrivilegedOperation]
        if nic.ipv4.mode == .staticManual && nic.ipv4.addresses.isEmpty {
            let serviceName = try Self.resolveServiceName(for: nic)
            batch = [
                .setStaticPrimaryIP(
                    bsdName: bsdName,
                    serviceName: serviceName,
                    ip: ip,
                    mask: mask,
                    router: Self.trimmedNonEmpty(nic.ipv4.router),
                    dns: Self.cleanedDNS(nic.ipv4.dnsServers)
                )
            ]
        } else {
            try Self.requireHardwarePresent(for: nic, action: "添加静态副 IP")
            batch = [.addAliasIP(bsdName: bsdName, ip: ip, mask: mask)]
        }

        try await executor.execute(batch: batch)
        return try await fetchSnapshot()
    }

    public func removeIP(entryID: UUID, fromInterfaceID: String) async throws -> NetworkSnapshot {
        let interfaces = try await reader.readInterfaces()
        guard let nic = interfaces.first(where: { $0.id == fromInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(fromInterfaceID)
        }

        guard let target = resolveEntry(entryID: entryID, on: nic) else {
            return try await fetchSnapshot()
        }

        let bsdName = try Self.requireBSDName(for: nic)
        let isPrimary = (nic.ipv4.primaryAddress?.id == target.id)
        let remaining = nic.ipv4.addresses.filter { $0.id != target.id }

        let batch: [PrivilegedOperation]
        if !isPrimary || remaining.isEmpty {
            try Self.requireHardwarePresent(for: nic, action: "移除副 IP")
            batch = [.removeAliasIP(bsdName: bsdName, ip: Self.trimmed(target.address))]
        } else {
            let serviceName = try Self.resolveServiceName(for: nic)
            let nextPrimary = remaining[0]
            var ops: [PrivilegedOperation] = [
                .setStaticPrimaryIP(
                    bsdName: bsdName,
                    serviceName: serviceName,
                    ip: Self.trimmed(nextPrimary.address),
                    mask: Self.trimmed(nextPrimary.subnetMask),
                    router: Self.trimmedNonEmpty(nic.ipv4.router),
                    dns: Self.cleanedDNS(nic.ipv4.dnsServers)
                )
            ]
            if nic.isHardwarePresent {
                ops.append(.removeAliasIP(bsdName: bsdName, ip: Self.trimmed(target.address)))
                for extra in remaining.dropFirst() {
                    ops.append(
                        .addAliasIP(
                            bsdName: bsdName,
                            ip: Self.trimmed(extra.address),
                            mask: Self.trimmed(extra.subnetMask)
                        )
                    )
                }
            }
            batch = ops
        }

        try await executor.execute(batch: batch)
        return try await fetchSnapshot()
    }

    public func setPrimaryIP(entryID: UUID, onInterfaceID: String) async throws -> NetworkSnapshot {
        let interfaces = try await reader.readInterfaces()
        guard let nic = interfaces.first(where: { $0.id == onInterfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(onInterfaceID)
        }

        guard let target = resolveEntry(entryID: entryID, on: nic) else {
            return try await fetchSnapshot()
        }

        let bsdName = try Self.requireBSDName(for: nic)
        let serviceName = try Self.resolveServiceName(for: nic)
        if nic.ipv4.addresses.count > 1 {
            try Self.requireHardwarePresent(for: nic, action: "重排多 IP 别名")
        }

        var batch: [PrivilegedOperation] = [
            .setStaticPrimaryIP(
                bsdName: bsdName,
                serviceName: serviceName,
                ip: Self.trimmed(target.address),
                mask: Self.trimmed(target.subnetMask),
                router: Self.trimmedNonEmpty(nic.ipv4.router),
                dns: Self.cleanedDNS(nic.ipv4.dnsServers)
            )
        ]

        for other in nic.ipv4.addresses where other.id != target.id {
            batch.append(
                .addAliasIP(
                    bsdName: bsdName,
                    ip: Self.trimmed(other.address),
                    mask: Self.trimmed(other.subnetMask)
                )
            )
        }

        try await executor.execute(batch: batch)
        return try await fetchSnapshot()
    }

    public func resetInterfaceToDHCP(interfaceID: String) async throws -> NetworkSnapshot {
        async let interfacesTask = reader.readInterfaces()
        async let configTask = store.loadConfig()

        let (interfaces, config) = try await (interfacesTask, configTask)
        guard let nic = interfaces.first(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }

        let serviceName = try Self.resolveServiceName(for: nic)
        let bsdName = try Self.requireBSDName(for: nic)

        var batch: [PrivilegedOperation] = []
        if !bsdName.isEmpty && nic.isHardwarePresent {
            for entry in nic.ipv4.addresses {
                batch.append(.removeAliasIP(bsdName: bsdName, ip: Self.trimmed(entry.address)))
            }
        }
        batch.append(.setDHCP(bsdName: bsdName, serviceName: serviceName))

        for rule in config.managedRoutesByInterface[bsdName] ?? [] {
            batch.append(Self.deleteRouteOperation(for: rule, bsdName: bsdName))
        }

        try await executor.execute(batch: batch)
        try await store.setActiveProfileID(nil, forKey: Self.interfaceKey(for: nic))
        try await store.setManagedRoutes([], forBSDName: bsdName)

        return try await fetchSnapshot()
    }

    public func setInterfaceEnabled(_ enabled: Bool, interfaceID: String) async throws -> NetworkSnapshot {
        let interfaces = try await reader.readInterfaces()
        guard let nic = interfaces.first(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }

        let serviceName = try Self.resolveServiceName(for: nic)
        let bsdName = try Self.requireBSDName(for: nic)

        try await executor.execute(
            batch: [.setInterfaceEnabled(bsdName: bsdName, serviceName: serviceName, enabled: enabled)]
        )
        return try await fetchSnapshot()
    }

    public func reorderInterfaces(orderedIDs: [String]) async throws -> NetworkSnapshot {
        let interfaces = try await reader.readInterfaces().sorted { $0.serviceOrder < $1.serviceOrder }
        let interfacesByID = Dictionary(
            interfaces.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var orderedServiceNames: [String] = []
        var seenServices = Set<String>()
        var seenInterfaceIDs = Set<String>()

        func appendService(for nic: NetworkInterface) {
            let serviceName: String?
            if let explicit = Self.trimmedNonEmpty(nic.serviceName) {
                serviceName = explicit
            } else if !nic.isVirtual {
                serviceName = Self.trimmedNonEmpty(nic.hardwarePortName)
            } else {
                serviceName = nil
            }
            guard let resolved = serviceName, seenServices.insert(resolved).inserted else {
                return
            }
            orderedServiceNames.append(resolved)
        }

        for id in orderedIDs {
            guard seenInterfaceIDs.insert(id).inserted,
                  let nic = interfacesByID[id] else {
                continue
            }
            appendService(for: nic)
        }

        for nic in interfaces where !seenInterfaceIDs.contains(nic.id) {
            appendService(for: nic)
        }

        guard !orderedServiceNames.isEmpty else {
            throw NetworkServiceError.operationFailed("没有可用于排序的 macOS 网络服务")
        }

        try await executor.execute(batch: [.reorderServices(serviceNames: orderedServiceNames)])
        return try await fetchSnapshot()
    }

    // MARK: - Locations

    public func switchLocation(to locationID: String) async throws -> NetworkSnapshot {
        let locationResult = try await reader.readLocations()
        guard let location = locationResult.locations.first(where: { $0.id == locationID }) else {
            throw NetworkServiceError.locationNotFound(locationID)
        }

        try await executor.execute(batch: [.switchLocation(name: location.name)])
        return try await fetchSnapshot()
    }

    public func createLocation(name: String) async throws -> NetworkSnapshot {
        let cleanName = Self.trimmed(name)
        let locationResult = try await reader.readLocations()
        guard !cleanName.isEmpty,
              !locationResult.locations.contains(where: { $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) else {
            throw NetworkServiceError.invalidLocationName
        }

        try await executor.execute(batch: [.createLocation(name: cleanName)])
        return try await fetchSnapshot()
    }

    public func deleteLocation(id locationID: String) async throws -> NetworkSnapshot {
        let locationResult = try await reader.readLocations()
        guard let location = locationResult.locations.first(where: { $0.id == locationID }) else {
            throw NetworkServiceError.locationNotFound(locationID)
        }

        if location.isActive || location.id == locationResult.activeLocationID {
            throw NetworkServiceError.cannotDeleteActiveLocation
        }

        try await executor.execute(batch: [.deleteLocation(name: location.name)])
        return try await fetchSnapshot()
    }

    // MARK: - Routes

    public func addRoute(_ rule: ProfileRouteRule, interfaceName: String?) async throws -> NetworkSnapshot {
        try Self.validateRouteRule(rule, requireGatewayWhenNotDirect: true)

        let interfaces = try await reader.readInterfaces().sorted { $0.serviceOrder < $1.serviceOrder }
        let resolvedBSDName: String?
        if let explicit = Self.trimmedNonEmpty(interfaceName) {
            if let matched = interfaces.first(where: { $0.id == explicit || $0.bsdName == explicit }) {
                let matchedBSD = Self.trimmed(matched.bsdName)
                resolvedBSDName = matchedBSD.isEmpty ? explicit : matchedBSD
            } else {
                resolvedBSDName = explicit
            }
        } else {
            let fallback = interfaces.first(where: {
                $0.isExternalDebugCandidate && $0.linkStatus == .connected && !Self.trimmed($0.bsdName).isEmpty
            }) ?? interfaces.first(where: {
                $0.isExternalDebugCandidate && !Self.trimmed($0.bsdName).isEmpty
            })
            resolvedBSDName = fallback.map { Self.trimmed($0.bsdName) }
        }

        let cleanCIDR = Self.trimmed(rule.destinationCIDR)
        let cleanGateway = rule.useInterfaceDirectly ? nil : Self.trimmedNonEmpty(rule.gateway)

        if rule.useInterfaceDirectly {
            guard let bsdName = resolvedBSDName, !bsdName.isEmpty else {
                throw NetworkServiceError.operationFailed("直连路由必须指定有效的出口网卡")
            }
            try await executor.execute(
                batch: [.addRoute(destinationCIDR: cleanCIDR, gateway: nil, interfaceName: bsdName)]
            )
        } else {
            try await executor.execute(
                batch: [.addRoute(destinationCIDR: cleanCIDR, gateway: cleanGateway, interfaceName: nil)]
            )
        }

        if let bsdName = resolvedBSDName, !bsdName.isEmpty {
            let normalizedRule = ProfileRouteRule(
                id: rule.id,
                destinationCIDR: cleanCIDR,
                gateway: cleanGateway,
                useInterfaceDirectly: rule.useInterfaceDirectly,
                note: rule.note
            )
            var existingRules = try await store.managedRoutes(forBSDName: bsdName)
            if let matchIndex = existingRules.firstIndex(where: {
                Self.routeDestinationsMatch($0.destinationCIDR, normalizedRule.destinationCIDR)
            }) {
                existingRules[matchIndex] = normalizedRule
            } else {
                existingRules.append(normalizedRule)
            }
            try await store.setManagedRoutes(existingRules, forBSDName: bsdName)
        }

        return try await fetchSnapshot()
    }

    public func deleteRoute(id routeID: String) async throws -> NetworkSnapshot {
        let routes = try await reader.readRoutes()
        guard let route = routes.first(where: { $0.id == routeID }) else {
            throw NetworkServiceError.operationFailed("未找到指定路由：\(routeID)")
        }

        let expandedCIDR: String
        if Self.trimmed(route.destination).lowercased() == "default" {
            expandedCIDR = "0.0.0.0/0"
        } else if let canonical = Self.canonicalIPv4CIDR(route.destination) {
            expandedCIDR = canonical
        } else {
            throw NetworkServiceError.invalidCIDR(route.destination)
        }

        let trimmedGateway = Self.trimmed(route.gateway)
        let deleteOp: PrivilegedOperation
        if IPv4Validation.isValidIPv4(trimmedGateway) {
            deleteOp = .deleteRoute(destinationCIDR: expandedCIDR, gateway: trimmedGateway, interfaceName: nil)
        } else {
            deleteOp = .deleteRoute(destinationCIDR: expandedCIDR, gateway: nil, interfaceName: route.interfaceName)
        }

        try await executor.execute(batch: [deleteOp])

        let bsdName = Self.trimmed(route.interfaceName)
        if !bsdName.isEmpty {
            let existing = try await store.managedRoutes(forBSDName: bsdName)
            let remaining = existing.filter { !Self.routeDestinationsMatch($0.destinationCIDR, route.destination) }
            if remaining.count != existing.count {
                try await store.setManagedRoutes(remaining, forBSDName: bsdName)
            }
        }

        return try await fetchSnapshot()
    }

    // MARK: - Local-Only Zero-Prompt Mutations

    public func setInterfaceAlias(_ alias: String?, interfaceID: String) async throws -> NetworkSnapshot {
        let interfaces = try await reader.readInterfaces()
        guard let nic = interfaces.first(where: { $0.id == interfaceID }) else {
            throw NetworkServiceError.interfaceNotFound(interfaceID)
        }

        let normalized = Self.trimmedNonEmpty(alias)
        try await store.setAlias(normalized, forKey: Self.interfaceKey(for: nic))
        return try await fetchSnapshot()
    }

    public func saveDeviceProfile(_ profile: DeviceProfile) async throws -> NetworkSnapshot {
        try Self.validateIPv4Configuration(profile.ipv4)
        for rule in profile.routes {
            try Self.validateRouteRule(rule, requireGatewayWhenNotDirect: false)
        }

        try await store.saveProfile(profile)
        return try await fetchSnapshot()
    }

    public func deleteDeviceProfile(_ profileID: UUID) async throws -> NetworkSnapshot {
        try await store.deleteProfile(id: profileID)
        return try await fetchSnapshot()
    }

    public func setAutoRestoreOnReplug(_ enabled: Bool) async throws -> NetworkSnapshot {
        try await store.setAutoRestoreOnReplug(enabled)
        return try await fetchSnapshot()
    }

    public func installPrivilegedHelper() async throws -> NetworkSnapshot {
        try await helperManager.install()
        return try await fetchSnapshot()
    }

    public func uninstallPrivilegedHelper() async throws -> NetworkSnapshot {
        try await helperManager.uninstall()
        return try await fetchSnapshot()
    }

    // MARK: - Observation & Compatibility

    public nonisolated func observeChanges() -> AsyncStream<Void> {
        monitor.events()
    }

    public func simulateExternalNICPlugToggle(interfaceID: String) async throws -> NetworkSnapshot {
        try await fetchSnapshot()
    }

    // MARK: - Private Helpers

    private func recordEntryIDs(for interfaces: [NetworkInterface]) {
        previousEntryAddressesByInterfaceID = currentEntryAddressesByInterfaceID
        var updated: [String: [UUID: String]] = [:]
        for nic in interfaces {
            var map: [UUID: String] = [:]
            for entry in nic.ipv4.addresses {
                map[entry.id] = Self.trimmed(entry.address)
            }
            updated[nic.id] = map
        }
        currentEntryAddressesByInterfaceID = updated
    }

    private func resolveEntry(entryID: UUID, on nic: NetworkInterface) -> IPv4AddressEntry? {
        if let directMatch = nic.ipv4.addresses.first(where: { $0.id == entryID }) {
            return directMatch
        }
        let cachedAddress = currentEntryAddressesByInterfaceID[nic.id]?[entryID]
            ?? previousEntryAddressesByInterfaceID[nic.id]?[entryID]
        guard let cachedAddress else { return nil }
        return nic.ipv4.addresses.first(where: { Self.trimmed($0.address) == cachedAddress })
    }

    private static func resolveTargetInterface(
        for profile: DeviceProfile,
        explicitInterfaceID: String?,
        from interfaces: [NetworkInterface]
    ) throws -> NetworkInterface {
        if let explicitID = explicitInterfaceID {
            guard let matched = interfaces.first(where: { $0.id == explicitID }) else {
                throw NetworkServiceError.interfaceNotFound(explicitID)
            }
            return matched
        }

        let resolved: NetworkInterface?
        switch profile.target {
        case .specificInterface(let macAddress, _):
            let nonWiFi = interfaces.filter { $0.kind != .wifi }
            resolved = nonWiFi.first(where: { $0.macAddress.caseInsensitiveCompare(macAddress) == .orderedSame })
                ?? nonWiFi.first(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })
                ?? nonWiFi.first(where: { $0.isExternalDebugCandidate && $0.isHardwarePresent })
                ?? nonWiFi.first(where: { $0.isExternalDebugCandidate })
        case .anyConnectedExternalEthernet:
            resolved = interfaces.first(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })
                ?? interfaces.first(where: { $0.isExternalDebugCandidate && $0.isHardwarePresent })
                ?? interfaces.first(where: { $0.isExternalDebugCandidate })
        }

        guard let target = resolved else {
            throw NetworkServiceError.interfaceNotFound("external")
        }
        return target
    }

    private static func resolveServiceName(for interface: NetworkInterface) throws -> String {
        if let serviceName = trimmedNonEmpty(interface.serviceName) {
            return serviceName
        }
        if let hardwarePort = trimmedNonEmpty(interface.hardwarePortName) {
            return hardwarePort
        }
        throw NetworkServiceError.operationFailed("网卡 \(interface.id) 缺少 macOS 网络服务名称")
    }

    private static func requireBSDName(for interface: NetworkInterface) throws -> String {
        let bsdName = trimmed(interface.bsdName)
        guard !bsdName.isEmpty else {
            throw NetworkServiceError.operationFailed("网卡 \(interface.id) 缺少 BSD 设备名称")
        }
        return bsdName
    }

    private static func requireHardwarePresent(for interface: NetworkInterface, action: String) throws {
        guard interface.isHardwarePresent else {
            let bsd = trimmed(interface.bsdName)
            let devHint = bsd.isEmpty ? "" : "（\(bsd)）"
            throw NetworkServiceError.operationFailed(
                "网卡「\(interface.displayName)」\(devHint) 当前未插入电脑，系统内核中不存在该设备，无法\(action)。请先插上对应外接网卡后再试。"
            )
        }
    }

    private static func validateIPv4Configuration(_ config: IPv4Configuration) throws {
        var seen = Set<String>()
        for entry in config.addresses {
            let ip = trimmed(entry.address)
            let mask = trimmed(entry.subnetMask)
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
        if let router = trimmedNonEmpty(config.router), !IPv4Validation.isValidIPv4(router) {
            throw NetworkServiceError.invalidIP(router)
        }
        for dns in config.dnsServers {
            if let cleanDNS = trimmedNonEmpty(dns), !IPv4Validation.isValidIPv4(cleanDNS) {
                throw NetworkServiceError.invalidIP(cleanDNS)
            }
        }
    }

    private static func validateRouteRule(_ rule: ProfileRouteRule, requireGatewayWhenNotDirect: Bool) throws {
        let cidr = trimmed(rule.destinationCIDR)
        guard IPv4Validation.isValidCIDR(cidr) else {
            throw NetworkServiceError.invalidCIDR(rule.destinationCIDR)
        }
        if !rule.useInterfaceDirectly {
            if let gw = trimmedNonEmpty(rule.gateway) {
                guard IPv4Validation.isValidIPv4(gw) else {
                    throw NetworkServiceError.invalidIP(gw)
                }
            } else if requireGatewayWhenNotDirect {
                throw NetworkServiceError.operationFailed("路由 \(cidr) 必须指定网关或启用直连出口")
            }
        }
    }

    private static func deleteRouteOperation(for rule: ProfileRouteRule, bsdName: String) -> PrivilegedOperation {
        let cidr = trimmed(rule.destinationCIDR)
        let gateway = rule.useInterfaceDirectly ? nil : trimmedNonEmpty(rule.gateway)
        let interfaceName = (rule.useInterfaceDirectly || gateway == nil) ? bsdName : nil
        return .deleteRoute(destinationCIDR: cidr, gateway: gateway, interfaceName: interfaceName)
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = trimmed(value)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func cleanedDNS(_ servers: [String]) -> [String] {
        servers.map { trimmed($0) }.filter { !$0.isEmpty }
    }
}
