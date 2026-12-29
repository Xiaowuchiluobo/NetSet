import Foundation
import XCTest

@testable import NetSetCore
@testable import NetSetEngine

final class MacOSNetworkServiceTests: XCTestCase {

    // MARK: - Test Doubles

    private final class FakeNetworkReader: NetworkSystemReading, @unchecked Sendable {
        private let lock = NSLock()
        private var interfaces: [NetworkInterface]
        private var locations: [NetworkLocation]
        private var activeLocationID: String?
        private var routes: [RouteEntry]
        private var regenerateEntryIDsOnRead: Bool

        init(
            interfaces: [NetworkInterface],
            locations: [NetworkLocation],
            activeLocationID: String?,
            routes: [RouteEntry],
            regenerateEntryIDsOnRead: Bool = false
        ) {
            self.interfaces = interfaces
            self.locations = locations
            self.activeLocationID = activeLocationID
            self.routes = routes
            self.regenerateEntryIDsOnRead = regenerateEntryIDsOnRead
        }

        func update(
            interfaces: [NetworkInterface]? = nil,
            locations: [NetworkLocation]? = nil,
            activeLocationID: String?? = nil,
            routes: [RouteEntry]? = nil,
            regenerateEntryIDsOnRead: Bool? = nil
        ) {
            lock.lock()
            defer { lock.unlock() }
            if let interfaces { self.interfaces = interfaces }
            if let locations { self.locations = locations }
            if let activeLocationID { self.activeLocationID = activeLocationID }
            if let routes { self.routes = routes }
            if let regenerateEntryIDsOnRead { self.regenerateEntryIDsOnRead = regenerateEntryIDsOnRead }
        }

        func readInterfaces() async throws -> [NetworkInterface] {
            lock.withLock {
                guard regenerateEntryIDsOnRead else { return interfaces }
                return interfaces.map { nic in
                    var copy = nic
                    copy.ipv4.addresses = nic.ipv4.addresses.map { entry in
                        IPv4AddressEntry(
                            id: UUID(),
                            address: entry.address,
                            subnetMask: entry.subnetMask,
                            label: entry.label,
                            isPrimary: entry.isPrimary
                        )
                    }
                    return copy
                }
            }
        }

        func readLocations() async throws -> (locations: [NetworkLocation], activeLocationID: String?) {
            lock.withLock {
                (locations: locations, activeLocationID: activeLocationID)
            }
        }

        func readRoutes() async throws -> [RouteEntry] {
            lock.withLock { routes }
        }
    }

    private final class RecordingExecutor: PrivilegedExecutorProtocol, @unchecked Sendable {
        let mode: ExecutorMode = .mock
        private let lock = NSLock()
        private var recordedBatches: [[PrivilegedOperation]] = []
        private var errorToThrow: Error?

        func setError(_ error: Error?) {
            lock.lock()
            defer { lock.unlock() }
            errorToThrow = error
        }

        func execute(batch: [PrivilegedOperation]) async throws {
            let pendingError: Error? = lock.withLock {
                recordedBatches.append(batch)
                return errorToThrow
            }
            if let pendingError {
                throw pendingError
            }
        }

        var batches: [[PrivilegedOperation]] {
            lock.lock()
            defer { lock.unlock() }
            return recordedBatches
        }
    }

    private final class FakeChangeMonitor: NetworkChangeMonitoring, @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [AsyncStream<Void>.Continuation] = []

        func events() -> AsyncStream<Void> {
            AsyncStream { continuation in
                lock.lock()
                continuations.append(continuation)
                lock.unlock()
            }
        }

        func emit() {
            lock.lock()
            let current = continuations
            lock.unlock()
            for continuation in current {
                continuation.yield(())
            }
        }

        func finish() {
            lock.lock()
            let current = continuations
            continuations.removeAll()
            lock.unlock()
            for continuation in current {
                continuation.finish()
            }
        }
    }

    // MARK: - Fixtures

    private func makeTempConfigURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacOSNetworkServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("config.json")
    }

    private func makeWiFiInterface() -> NetworkInterface {
        NetworkInterface(
            id: "en0",
            bsdName: "en0",
            hardwarePortName: "Wi-Fi",
            macAddress: "A4:83:E7:91:3F:2C",
            kind: .wifi,
            linkStatus: .connected,
            linkSpeed: "Wi-Fi 6E",
            mtu: 1500,
            serviceOrder: 1,
            isEnabled: true,
            ipv4: IPv4Configuration(
                mode: .dhcp,
                addresses: [
                    IPv4AddressEntry(address: "192.168.31.88", subnetMask: "255.255.255.0", isPrimary: true)
                ],
                router: "192.168.31.1",
                dnsServers: ["223.5.5.5"]
            ),
            serviceName: "Wi-Fi"
        )
    }

    private func makeExternalInterface(
        id: String = "en7",
        bsdName: String = "en7",
        mac: String = "00:E0:4C:68:12:A1",
        serviceName: String = "USB 10/100/1000 LAN",
        serviceOrder: Int = 2,
        linkStatus: LinkStatus = .connected,
        isEnabled: Bool = true,
        ipv4: IPv4Configuration = IPv4Configuration(mode: .dhcp, addresses: [], router: nil, dnsServers: [])
    ) -> NetworkInterface {
        NetworkInterface(
            id: id,
            bsdName: bsdName,
            hardwarePortName: "USB 10/100/1000 LAN",
            macAddress: mac,
            kind: .externalEthernet,
            linkStatus: linkStatus,
            linkSpeed: linkStatus == .connected ? "1000baseT" : nil,
            mtu: 1500,
            serviceOrder: serviceOrder,
            isEnabled: isEnabled,
            ipv4: ipv4,
            serviceName: serviceName
        )
    }

    private func makeVirtualInterface() -> NetworkInterface {
        NetworkInterface(
            id: "utun4",
            bsdName: "utun4",
            hardwarePortName: "utun4 (系统隧道)",
            macAddress: "—",
            kind: .virtual,
            linkStatus: .connected,
            mtu: 1420,
            serviceOrder: 4,
            isEnabled: true,
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "198.18.0.1", subnetMask: "255.255.0.0", isPrimary: true)
                ]
            ),
            serviceName: nil
        )
    }

    private func makeDefaultLocations() -> [NetworkLocation] {
        [
            NetworkLocation(id: "loc-auto", name: "Automatic", isActive: true),
            NetworkLocation(id: "loc-lab", name: "Lab Bench", isActive: false)
        ]
    }

    private func makeService(
        interfaces: [NetworkInterface],
        locations: [NetworkLocation]? = nil,
        activeLocationID: String? = "loc-auto",
        routes: [RouteEntry] = [],
        regenerateEntryIDsOnRead: Bool = false
    ) throws -> (
        service: MacOSNetworkService,
        reader: FakeNetworkReader,
        executor: RecordingExecutor,
        store: NetSetConfigStore,
        monitor: FakeChangeMonitor,
        configURL: URL
    ) {
        let url = try makeTempConfigURL()
        let reader = FakeNetworkReader(
            interfaces: interfaces,
            locations: locations ?? makeDefaultLocations(),
            activeLocationID: activeLocationID,
            routes: routes,
            regenerateEntryIDsOnRead: regenerateEntryIDsOnRead
        )
        let executor = RecordingExecutor()
        let store = NetSetConfigStore(fileURL: url)
        let monitor = FakeChangeMonitor()
        let service = MacOSNetworkService(
            reader: reader,
            executor: executor,
            store: store,
            monitor: monitor
        )
        return (service, reader, executor, store, monitor, url)
    }

    private func targetsWiFi(_ operation: PrivilegedOperation, wifiService: String = "Wi-Fi", wifiBSD: String = "en0") -> Bool {
        switch operation {
        case .setStaticPrimaryIP(let bsd, let service, _, _, _, _),
             .setDHCP(let bsd, let service),
             .setInterfaceEnabled(let bsd, let service, _):
            return bsd == wifiBSD || service == wifiService
        case .addAliasIP(let bsd, _, _),
             .removeAliasIP(let bsd, _):
            return bsd == wifiBSD
        case .addRoute(_, _, let iface),
             .deleteRoute(_, _, let iface):
            return iface == wifiBSD
        case .reorderServices, .switchLocation, .createLocation, .deleteLocation:
            return false
        }
    }

    // MARK: - Tests

    func testFetchSnapshotAppliesPersistedStateManagedRoutesAndPendingRestore() async throws {
        let profileID = UUID()
        let danglingID = UUID()
        let profile = DeviceProfile(
            id: profileID,
            name: "核心交换机调试",
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                    IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false)
                ],
                router: nil,
                dnsServers: []
            ),
            routes: [
                ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1"),
                ProfileRouteRule(destinationCIDR: "10.0.0.0/24", gateway: "10.10.1.1")
            ]
        )

        let fullIPv4 = IPv4Configuration(
            mode: .staticManual,
            addresses: [
                IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false)
            ]
        )
        let en7 = makeExternalInterface(ipv4: fullIPv4)
        let en8 = makeExternalInterface(
            id: "en8",
            bsdName: "en8",
            mac: "11:22:33:44:55:66",
            serviceName: "Backup USB LAN",
            serviceOrder: 3,
            linkStatus: .disconnected,
            ipv4: IPv4Configuration(mode: .staticManual, addresses: [])
        )
        let en9 = makeExternalInterface(
            id: "en9",
            bsdName: "en9",
            mac: "77:88:99:AA:BB:CC",
            serviceName: "Disabled USB LAN",
            serviceOrder: 5,
            linkStatus: .connected,
            isEnabled: false,
            ipv4: IPv4Configuration(mode: .staticManual, addresses: [])
        )
        let wifi = makeWiFiInterface()

        // Compressed macOS route notation: "10.20/16" == "10.20.0.0/16", "10/24" == "10.0.0.0/24".
        let matchingRoutes = [
            RouteEntry(id: "r1", destination: "10.20/16", gateway: "10.10.1.1", flags: "UGSc", interfaceName: "en7"),
            RouteEntry(id: "r2", destination: "10/24", gateway: "10.10.1.1", flags: "UGSc", interfaceName: "en7"),
            RouteEntry(id: "r3", destination: "172.16.9.0/24", gateway: "10.10.1.1", flags: "UGSc", interfaceName: "en7"),
            RouteEntry(id: "r4", destination: "default", gateway: "192.168.31.1", flags: "UGScg", interfaceName: "en0", isDefaultRoute: true)
        ]

        let env = try makeService(interfaces: [wifi, en7, en8, en9], routes: matchingRoutes)
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }

        try await env.store.saveProfile(profile)
        try await env.store.setAlias("绿联调试口", forKey: MacOSNetworkService.interfaceKey(for: en7))
        try await env.store.setActiveProfileID(profileID, forKey: MacOSNetworkService.interfaceKey(for: en7))
        try await env.store.setActiveProfileID(profileID, forKey: MacOSNetworkService.interfaceKey(for: en8))
        try await env.store.setActiveProfileID(profileID, forKey: MacOSNetworkService.interfaceKey(for: en9))
        try await env.store.setActiveProfileID(danglingID, forKey: MacOSNetworkService.interfaceKey(for: wifi))
        try await env.store.setManagedRoutes([
            ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1"),
            ProfileRouteRule(destinationCIDR: "10.0.0.0/24", gateway: "10.10.1.1"),
            ProfileRouteRule(destinationCIDR: "172.16.9.0/24", gateway: "10.10.1.1")
        ], forBSDName: "en7")
        try await env.store.setAutoRestoreOnReplug(false)

        // All IPs & routes present (using compressed notation).
        let healthy = try await env.service.fetchSnapshot()
        XCTAssertEqual(healthy.dataSourceMode, .live)
        XCTAssertFalse(healthy.autoRestoreOnReplug)
        XCTAssertTrue(healthy.pendingRestoreInterfaceIDs.isEmpty)
        XCTAssertEqual(healthy.activeLocationID, "loc-auto")

        let healthyEn7 = try XCTUnwrap(healthy.interfaces.first(where: { $0.id == "en7" }))
        XCTAssertEqual(healthyEn7.customAlias, "绿联调试口")
        XCTAssertEqual(healthyEn7.activeProfileID, profileID)

        let healthyWiFi = try XCTUnwrap(healthy.interfaces.first(where: { $0.id == "en0" }))
        XCTAssertNil(healthyWiFi.activeProfileID, "悬挂的 activeProfileID 应被忽略")

        let r1 = try XCTUnwrap(healthy.routes.first(where: { $0.id == "r1" }))
        XCTAssertTrue(r1.managedByNetSet)
        XCTAssertEqual(r1.sourceProfileID, profileID)
        let r2 = try XCTUnwrap(healthy.routes.first(where: { $0.id == "r2" }))
        XCTAssertTrue(r2.managedByNetSet)
        XCTAssertEqual(r2.sourceProfileID, profileID)
        let r3 = try XCTUnwrap(healthy.routes.first(where: { $0.id == "r3" }))
        XCTAssertTrue(r3.managedByNetSet)
        XCTAssertNil(r3.sourceProfileID, "非激活方案的手动托管路由不应绑定 sourceProfileID")
        let r4 = try XCTUnwrap(healthy.routes.first(where: { $0.id == "r4" }))
        XCTAssertFalse(r4.managedByNetSet)

        // Missing alias IP -> flagged in pendingRestoreInterfaceIDs.
        let missingAliasEn7 = makeExternalInterface(
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true)]
            )
        )
        env.reader.update(interfaces: [wifi, missingAliasEn7, en8, en9])
        let missingIPSnap = try await env.service.fetchSnapshot()
        XCTAssertEqual(missingIPSnap.pendingRestoreInterfaceIDs, ["en7"])

        // Missing managed route -> flagged in pendingRestoreInterfaceIDs.
        env.reader.update(
            interfaces: [wifi, en7, en8, en9],
            routes: [RouteEntry(id: "r1", destination: "10.20/16", gateway: "10.10.1.1", flags: "UGSc", interfaceName: "en7")]
        )
        let missingRouteSnap = try await env.service.fetchSnapshot()
        XCTAssertEqual(missingRouteSnap.pendingRestoreInterfaceIDs, ["en7"])

        // Active profile on Wi-Fi does NOT trigger pendingRestoreInterfaceIDs.
        try await env.store.setActiveProfileID(profileID, forKey: MacOSNetworkService.interfaceKey(for: wifi))
        env.reader.update(interfaces: [wifi, en7, en8, en9], routes: matchingRoutes)
        let wifiIgnoredSnap = try await env.service.fetchSnapshot()
        XCTAssertTrue(wifiIgnoredSnap.pendingRestoreInterfaceIDs.isEmpty)

        XCTAssertTrue(env.executor.batches.isEmpty, "fetchSnapshot 绝不能触发提权执行器")
    }

    func testApplyDeviceProfileSingleBatchProtectsWiFiAndPersists() async throws {
        let wifi = makeWiFiInterface()
        let oldEn7 = makeExternalInterface(
            mac: "00:e0:4c:68:12:a1",
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                    IPv4AddressEntry(address: "192.168.99.9", subnetMask: "255.255.255.0", isPrimary: false)
                ]
            )
        )
        let profileID = UUID()
        let oldRule = ProfileRouteRule(destinationCIDR: "10.99.0.0/16", gateway: "10.10.1.1")
        let newRule = ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1")
        let profile = DeviceProfile(
            id: profileID,
            name: "核心交换机",
            target: .specificInterface(macAddress: "00:E0:4C:68:12:A1", fallbackName: "USB LAN"),
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                    IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false),
                    IPv4AddressEntry(address: "172.16.0.10", subnetMask: "255.255.255.0", isPrimary: false)
                ],
                router: nil,
                dnsServers: []
            ),
            routes: [newRule]
        )

        let env = try makeService(interfaces: [wifi, oldEn7])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }

        try await env.store.saveProfile(profile)
        try await env.store.setManagedRoutes([oldRule], forBSDName: "en7")

        // Apply with toInterfaceID: nil so .specificInterface case-insensitive MAC matcher runs.
        _ = try await env.service.applyDeviceProfile(profileID, toInterfaceID: nil)

        XCTAssertEqual(env.executor.batches.count, 1)
        let batch = env.executor.batches[0]
        XCTAssertFalse(batch.contains(where: { targetsWiFi($0) }), "不得修改 Wi-Fi 接口")

        XCTAssertEqual(batch, [
            .removeAliasIP(bsdName: "en7", ip: "192.168.99.9"),
            .setStaticPrimaryIP(
                bsdName: "en7",
                serviceName: "USB 10/100/1000 LAN",
                ip: "192.168.1.10",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            ),
            .addAliasIP(bsdName: "en7", ip: "10.10.1.2", mask: "255.255.255.0"),
            .addAliasIP(bsdName: "en7", ip: "172.16.0.10", mask: "255.255.255.0"),
            .deleteRoute(destinationCIDR: "10.99.0.0/16", gateway: "10.10.1.1", interfaceName: nil),
            .addRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil)
        ])

        // Verify disk persistence via a brand new store instance.
        let reloadedStore = NetSetConfigStore(fileURL: env.configURL)
        let reloadedConfig = try await reloadedStore.loadConfig()
        XCTAssertEqual(reloadedConfig.activeProfileByInterfaceKey["00:e0:4c:68:12:a1"], profileID)
        XCTAssertEqual(reloadedConfig.managedRoutesByInterface["en7"], [newRule])
        let persistedProfile = try XCTUnwrap(reloadedConfig.profiles.first(where: { $0.id == profileID }))
        XCTAssertNotNil(persistedProfile.lastUsedAt)

        // Unknown profile throws with no extra batch.
        let missingID = UUID()
        do {
            _ = try await env.service.applyDeviceProfile(missingID, toInterfaceID: "en7")
            XCTFail("期望抛 profileNotFound")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .profileNotFound(missingID))
        }
        XCTAssertEqual(env.executor.batches.count, 1)

        // Invalid profile throws with no extra batch.
        let invalidProfileID = UUID()
        let invalidProfile = DeviceProfile(
            id: invalidProfileID,
            name: "非法 IP 方案",
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "999.1.1.1", subnetMask: "255.255.255.0", isPrimary: true)]
            )
        )
        try await env.store.saveProfile(invalidProfile)
        do {
            _ = try await env.service.applyDeviceProfile(invalidProfileID, toInterfaceID: "en7")
            XCTFail("期望抛 invalidIP")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .invalidIP("999.1.1.1"))
        }
        XCTAssertEqual(env.executor.batches.count, 1)
    }

    func testApplyDeviceProfileSpecificInterfaceFallbackSkipsWiFi() async throws {
        let wifi = makeWiFiInterface()
        let en7 = makeExternalInterface(id: "en7", bsdName: "en7", mac: "aa:bb:cc:dd:ee:ff", linkStatus: .connected)
        let profileID = UUID()
        let profile = DeviceProfile(
            id: profileID,
            name: "回退外接网卡",
            target: .specificInterface(macAddress: "de:ad:be:ef:00:01", fallbackName: "Missing NIC"),
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "192.168.50.10", subnetMask: "255.255.255.0", isPrimary: true)]
            )
        )

        let env = try makeService(interfaces: [wifi, en7])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }
        try await env.store.saveProfile(profile)

        _ = try await env.service.applyDeviceProfile(profileID, toInterfaceID: nil)
        XCTAssertEqual(env.executor.batches.count, 1)
        XCTAssertEqual(env.executor.batches[0], [
            .setStaticPrimaryIP(
                bsdName: "en7",
                serviceName: "USB 10/100/1000 LAN",
                ip: "192.168.50.10",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            )
        ])
    }

    func testRestoreActiveProfileReappliesMissingAliasesAndRoutesInOneBatch() async throws {
        let profileID = UUID()
        let rule = ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1")
        let profile = DeviceProfile(
            id: profileID,
            name: "可恢复方案",
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                    IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false)
                ],
                router: nil,
                dnsServers: []
            ),
            routes: [rule]
        )

        let wifi = makeWiFiInterface()
        let partialEn7 = makeExternalInterface(
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true)]
            )
        )
        let en8NoProfile = makeExternalInterface(id: "en8", bsdName: "en8", mac: "12:34:56:78:9a:bc", serviceName: "Extra LAN", serviceOrder: 3)

        let env = try makeService(interfaces: [wifi, partialEn7, en8NoProfile], routes: [])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }
        try await env.store.saveProfile(profile)
        try await env.store.setActiveProfileID(profileID, forKey: MacOSNetworkService.interfaceKey(for: partialEn7))

        let before = try await env.service.fetchSnapshot()
        XCTAssertEqual(before.pendingRestoreInterfaceIDs, ["en7"])

        // No active profile on en8 -> 0 executor batches.
        _ = try await env.service.restoreActiveProfile(onInterfaceID: "en8")
        XCTAssertTrue(env.executor.batches.isEmpty)

        // Restore en7 -> exactly 1 batch.
        _ = try await env.service.restoreActiveProfile(onInterfaceID: "en7")
        XCTAssertEqual(env.executor.batches.count, 1)
        XCTAssertEqual(env.executor.batches[0], [
            .setStaticPrimaryIP(
                bsdName: "en7",
                serviceName: "USB 10/100/1000 LAN",
                ip: "192.168.1.10",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            ),
            .addAliasIP(bsdName: "en7", ip: "10.10.1.2", mask: "255.255.255.0"),
            .addRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil)
        ])

        // Once reader reflects restored state, pendingRestoreInterfaceIDs becomes empty.
        let restoredEn7 = makeExternalInterface(
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                    IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false)
                ]
            )
        )
        env.reader.update(
            interfaces: [wifi, restoredEn7, en8NoProfile],
            routes: [RouteEntry(id: "r-restored", destination: "10.20/16", gateway: "10.10.1.1", flags: "UGSc", interfaceName: "en7")]
        )
        let after = try await env.service.fetchSnapshot()
        XCTAssertTrue(after.pendingRestoreInterfaceIDs.isEmpty)
    }

    func testResetInterfaceToDHCPOneBatchAndClearsStore() async throws {
        let wifi = makeWiFiInterface()
        let en7 = makeExternalInterface(
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [
                    IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true),
                    IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false),
                    IPv4AddressEntry(address: "172.16.0.10", subnetMask: "255.255.255.0", isPrimary: false)
                ]
            )
        )
        let routeA = ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1")
        let routeB = ProfileRouteRule(destinationCIDR: "172.16.8.0/24", gateway: nil, useInterfaceDirectly: true)

        let env = try makeService(interfaces: [wifi, en7])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }
        try await env.store.setActiveProfileID(UUID(), forKey: MacOSNetworkService.interfaceKey(for: en7))
        try await env.store.setManagedRoutes([routeA, routeB], forBSDName: "en7")

        _ = try await env.service.resetInterfaceToDHCP(interfaceID: "en7")

        XCTAssertEqual(env.executor.batches.count, 1)
        XCTAssertEqual(env.executor.batches[0], [
            .removeAliasIP(bsdName: "en7", ip: "192.168.1.10"),
            .removeAliasIP(bsdName: "en7", ip: "10.10.1.2"),
            .removeAliasIP(bsdName: "en7", ip: "172.16.0.10"),
            .setDHCP(bsdName: "en7", serviceName: "USB 10/100/1000 LAN"),
            .deleteRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil),
            .deleteRoute(destinationCIDR: "172.16.8.0/24", gateway: nil, interfaceName: "en7")
        ])

        let reloaded = try await NetSetConfigStore(fileURL: env.configURL).loadConfig()
        XCTAssertNil(reloaded.activeProfileByInterfaceKey[MacOSNetworkService.interfaceKey(for: en7)])
        XCTAssertNil(reloaded.managedRoutesByInterface["en7"])
    }

    func testAddAliasIPRemoveIPAndSetPrimaryIP() async throws {
        let ip1 = IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true)
        let ip2 = IPv4AddressEntry(address: "10.10.1.2", subnetMask: "255.255.255.0", isPrimary: false)
        let ip3 = IPv4AddressEntry(address: "172.16.0.10", subnetMask: "255.255.255.0", isPrimary: false)

        let en7 = makeExternalInterface(
            ipv4: IPv4Configuration(mode: .staticManual, addresses: [ip1, ip2, ip3])
        )
        let emptyStaticEn8 = makeExternalInterface(
            id: "en8",
            bsdName: "en8",
            mac: "12:34:56:78:9a:bc",
            serviceName: "Empty Static LAN",
            serviceOrder: 3,
            ipv4: IPv4Configuration(mode: .staticManual, addresses: [])
        )

        let env = try makeService(interfaces: [makeWiFiInterface(), en7, emptyStaticEn8])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }

        // 1. addAliasIP on populated NIC -> .addAliasIP
        _ = try await env.service.addAliasIP(
            IPv4AddressEntry(address: "192.168.50.10", subnetMask: "255.255.255.0"),
            toInterfaceID: "en7"
        )
        XCTAssertEqual(env.executor.batches.last, [
            .addAliasIP(bsdName: "en7", ip: "192.168.50.10", mask: "255.255.255.0")
        ])

        // 2. addAliasIP on empty .staticManual NIC -> .setStaticPrimaryIP
        _ = try await env.service.addAliasIP(
            IPv4AddressEntry(address: "192.168.60.10", subnetMask: "255.255.255.0"),
            toInterfaceID: "en8"
        )
        XCTAssertEqual(env.executor.batches.last, [
            .setStaticPrimaryIP(
                bsdName: "en8",
                serviceName: "Empty Static LAN",
                ip: "192.168.60.10",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            )
        ])

        // 3. Duplicate IP throws with 0 additional batches.
        let batchCountBeforeDup = env.executor.batches.count
        do {
            _ = try await env.service.addAliasIP(
                IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0"),
                toInterfaceID: "en7"
            )
            XCTFail("期望抛 duplicateIP")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .duplicateIP("192.168.1.10"))
        }
        XCTAssertEqual(env.executor.batches.count, batchCountBeforeDup)

        // 4. removeIP secondary -> single .removeAliasIP
        _ = try await env.service.removeIP(entryID: ip2.id, fromInterfaceID: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .removeAliasIP(bsdName: "en7", ip: "10.10.1.2")
        ])

        // 5. removeIP primary with remaining addresses -> promote next, remove old primary, re-add remaining
        _ = try await env.service.removeIP(entryID: ip1.id, fromInterfaceID: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .setStaticPrimaryIP(
                bsdName: "en7",
                serviceName: "USB 10/100/1000 LAN",
                ip: "10.10.1.2",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            ),
            .removeAliasIP(bsdName: "en7", ip: "192.168.1.10"),
            .addAliasIP(bsdName: "en7", ip: "172.16.0.10", mask: "255.255.255.0")
        ])

        // 6. removeIP sole address -> single .removeAliasIP (never flips to DHCP)
        let soleIP = IPv4AddressEntry(address: "192.168.1.10", subnetMask: "255.255.255.0", isPrimary: true)
        env.reader.update(interfaces: [
            makeWiFiInterface(),
            makeExternalInterface(ipv4: IPv4Configuration(mode: .staticManual, addresses: [soleIP]))
        ])
        _ = try await env.service.removeIP(entryID: soleIP.id, fromInterfaceID: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .removeAliasIP(bsdName: "en7", ip: "192.168.1.10")
        ])

        // 7. setPrimaryIP -> .setStaticPrimaryIP(target) + .addAliasIP(others)
        env.reader.update(interfaces: [makeWiFiInterface(), en7])
        _ = try await env.service.setPrimaryIP(entryID: ip3.id, onInterfaceID: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .setStaticPrimaryIP(
                bsdName: "en7",
                serviceName: "USB 10/100/1000 LAN",
                ip: "172.16.0.10",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            ),
            .addAliasIP(bsdName: "en7", ip: "192.168.1.10", mask: "255.255.255.0"),
            .addAliasIP(bsdName: "en7", ip: "10.10.1.2", mask: "255.255.255.0")
        ])

        // 8. Regenerated UUIDs still resolve via cached ID->address mapping.
        env.reader.update(interfaces: [makeWiFiInterface(), en7], regenerateEntryIDsOnRead: true)
        let snapWithFreshIDs = try await env.service.fetchSnapshot()
        let freshEn7 = try XCTUnwrap(snapWithFreshIDs.interfaces.first(where: { $0.id == "en7" }))
        let freshIP2ID = try XCTUnwrap(freshEn7.ipv4.addresses.first(where: { $0.address == "10.10.1.2" })?.id)
        _ = try await env.service.removeIP(entryID: freshIP2ID, fromInterfaceID: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .removeAliasIP(bsdName: "en7", ip: "10.10.1.2")
        ])

        // 9. applyIPv4Configuration executes 1 batch and clears activeProfileID.
        try await env.store.setActiveProfileID(UUID(), forKey: MacOSNetworkService.interfaceKey(for: en7))
        env.reader.update(interfaces: [makeWiFiInterface(), en7], regenerateEntryIDsOnRead: false)
        _ = try await env.service.applyIPv4Configuration(
            IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "192.168.88.10", subnetMask: "255.255.255.0", isPrimary: true)]
            ),
            toInterfaceID: "en7"
        )
        XCTAssertEqual(env.executor.batches.last, [
            .removeAliasIP(bsdName: "en7", ip: "192.168.1.10"),
            .removeAliasIP(bsdName: "en7", ip: "10.10.1.2"),
            .removeAliasIP(bsdName: "en7", ip: "172.16.0.10"),
            .setStaticPrimaryIP(
                bsdName: "en7",
                serviceName: "USB 10/100/1000 LAN",
                ip: "192.168.88.10",
                mask: "255.255.255.0",
                router: nil,
                dns: []
            )
        ])
        let activeAfterManual = try await env.store.activeProfileID(forKey: MacOSNetworkService.interfaceKey(for: en7))
        XCTAssertNil(activeAfterManual)

        // 10. setInterfaceEnabled -> single .setInterfaceEnabled
        _ = try await env.service.setInterfaceEnabled(false, interfaceID: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .setInterfaceEnabled(bsdName: "en7", serviceName: "USB 10/100/1000 LAN", enabled: false)
        ])
    }

    func testReorderInterfacesLocationsRoutesAndObservation() async throws {
        let wifi = makeWiFiInterface()
        let en7 = makeExternalInterface(id: "en7", bsdName: "en7", serviceName: "USB 10/100/1000 LAN", serviceOrder: 2)
        let en8 = makeExternalInterface(
            id: "en8",
            bsdName: "en8",
            mac: "12:34:56:78:9a:bc",
            serviceName: "AX88179A",
            serviceOrder: 3
        )
        let utun = makeVirtualInterface()
        let route1 = RouteEntry(id: "r-compressed", destination: "10.20/16", gateway: "10.10.1.1", flags: "UGSc", interfaceName: "en7")
        let route2 = RouteEntry(id: "r-direct", destination: "172.16.8/24", gateway: "link#12", flags: "UCSc", interfaceName: "en7")

        let env = try makeService(interfaces: [wifi, en7, en8, utun], routes: [route1, route2])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }

        // reorderInterfaces skips virtual utun4 without serviceName and deduplicates.
        _ = try await env.service.reorderInterfaces(orderedIDs: ["en8", "utun4", "en8", "en7"])
        XCTAssertEqual(env.executor.batches.last, [
            .reorderServices(serviceNames: ["AX88179A", "USB 10/100/1000 LAN", "Wi-Fi"])
        ])

        // switchLocation
        _ = try await env.service.switchLocation(to: "loc-lab")
        XCTAssertEqual(env.executor.batches.last, [
            .switchLocation(name: "Lab Bench")
        ])
        do {
            _ = try await env.service.switchLocation(to: "loc-missing")
            XCTFail("期望抛 locationNotFound")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .locationNotFound("loc-missing"))
        }

        // createLocation trims and rejects blank/duplicate
        _ = try await env.service.createLocation(name: "  Field Debug  ")
        XCTAssertEqual(env.executor.batches.last, [
            .createLocation(name: "Field Debug")
        ])
        let countAfterCreate = env.executor.batches.count
        for badName in ["   ", "lab bench"] {
            do {
                _ = try await env.service.createLocation(name: badName)
                XCTFail("期望抛 invalidLocationName: \(badName)")
            } catch let error as NetworkServiceError {
                XCTAssertEqual(error, .invalidLocationName)
            }
        }
        XCTAssertEqual(env.executor.batches.count, countAfterCreate)

        // deleteLocation rejects active location and deletes inactive location
        do {
            _ = try await env.service.deleteLocation(id: "loc-auto")
            XCTFail("期望抛 cannotDeleteActiveLocation")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .cannotDeleteActiveLocation)
        }
        XCTAssertEqual(env.executor.batches.count, countAfterCreate)

        _ = try await env.service.deleteLocation(id: "loc-lab")
        XCTAssertEqual(env.executor.batches.last, [
            .deleteLocation(name: "Lab Bench")
        ])

        // addRoute persists into managedRoutes
        let addedRule = ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", note: "测试")
        _ = try await env.service.addRoute(addedRule, interfaceName: "en7")
        XCTAssertEqual(env.executor.batches.last, [
            .addRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil)
        ])
        let storedRoutesAfterAdd = try await env.store.managedRoutes(forBSDName: "en7")
        XCTAssertEqual(storedRoutesAfterAdd.map(\.destinationCIDR), ["10.20.0.0/16"])

        // deleteRoute expands compressed destination and clears store entry
        _ = try await env.service.deleteRoute(id: "r-compressed")
        XCTAssertEqual(env.executor.batches.last, [
            .deleteRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil)
        ])
        let storedRoutesAfterDelete = try await env.store.managedRoutes(forBSDName: "en7")
        XCTAssertTrue(storedRoutesAfterDelete.isEmpty)

        // deleteRoute handles link# gateway via interfaceName
        _ = try await env.service.deleteRoute(id: "r-direct")
        XCTAssertEqual(env.executor.batches.last, [
            .deleteRoute(destinationCIDR: "172.16.8.0/24", gateway: nil, interfaceName: "en7")
        ])

        // observeChanges emits events from monitor
        let stream = env.service.observeChanges()
        let waitTask = Task { () -> Bool in
            for await _ in stream {
                return true
            }
            return false
        }
        env.monitor.emit()
        let received = await waitTask.value
        env.monitor.finish()
        XCTAssertTrue(received)

        // simulateExternalNICPlugToggle triggers 0 executor calls
        let countBeforePlugToggle = env.executor.batches.count
        let snap = try await env.service.simulateExternalNICPlugToggle(interfaceID: "en7")
        XCTAssertEqual(snap.dataSourceMode, .live)
        XCTAssertEqual(env.executor.batches.count, countBeforePlugToggle)
    }

    func testLocalOnlyActionsTriggerZeroExecutorCallsAndPersist() async throws {
        let wifi = makeWiFiInterface()
        let en7 = makeExternalInterface()
        let env = try makeService(interfaces: [wifi, en7])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }

        // setInterfaceAlias set & clear
        _ = try await env.service.setInterfaceAlias("  主调试口  ", interfaceID: "en7")
        let afterAlias = try await NetSetConfigStore(fileURL: env.configURL).alias(forKey: "00:e0:4c:68:12:a1")
        XCTAssertEqual(afterAlias, "主调试口")

        _ = try await env.service.setInterfaceAlias("   ", interfaceID: "en7")
        let afterClearAlias = try await NetSetConfigStore(fileURL: env.configURL).alias(forKey: "00:e0:4c:68:12:a1")
        XCTAssertNil(afterClearAlias)

        // saveDeviceProfile create, update, and validation errors
        let customID = UUID()
        var customProfile = DeviceProfile(
            id: customID,
            name: "本地新方案",
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "192.168.77.10", subnetMask: "255.255.255.0", isPrimary: true)]
            ),
            routes: [ProfileRouteRule(destinationCIDR: "10.77.0.0/16", gateway: "192.168.77.1")]
        )
        _ = try await env.service.saveDeviceProfile(customProfile)
        customProfile.notes = "已更新"
        _ = try await env.service.saveDeviceProfile(customProfile)

        let badIPProfile = DeviceProfile(
            name: "坏 IP",
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "bad.ip", subnetMask: "255.255.255.0", isPrimary: true)]
            )
        )
        do {
            _ = try await env.service.saveDeviceProfile(badIPProfile)
            XCTFail("期望抛 invalidIP")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .invalidIP("bad.ip"))
        }

        let badCIDRProfile = DeviceProfile(
            name: "坏 CIDR",
            ipv4: IPv4Configuration(mode: .staticManual, addresses: []),
            routes: [ProfileRouteRule(destinationCIDR: "10.0.0.0/99", gateway: "10.0.0.1")]
        )
        do {
            _ = try await env.service.saveDeviceProfile(badCIDRProfile)
            XCTFail("期望抛 invalidCIDR")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .invalidCIDR("10.0.0.0/99"))
        }

        // deleteDeviceProfile removes profile and clears activeProfileID reference
        try await env.store.setActiveProfileID(customID, forKey: MacOSNetworkService.interfaceKey(for: en7))
        _ = try await env.service.deleteDeviceProfile(customID)
        let afterDelete = try await NetSetConfigStore(fileURL: env.configURL).loadConfig()
        XCTAssertFalse(afterDelete.profiles.contains(where: { $0.id == customID }))
        XCTAssertNil(afterDelete.activeProfileByInterfaceKey["00:e0:4c:68:12:a1"])

        // setAutoRestoreOnReplug persists false -> true
        _ = try await env.service.setAutoRestoreOnReplug(false)
        let autoOff = try await NetSetConfigStore(fileURL: env.configURL).autoRestoreOnReplug()
        XCTAssertFalse(autoOff)
        _ = try await env.service.setAutoRestoreOnReplug(true)
        let autoOn = try await NetSetConfigStore(fileURL: env.configURL).autoRestoreOnReplug()
        XCTAssertTrue(autoOn)

        XCTAssertTrue(env.executor.batches.isEmpty, "纯本地操作必须 0 次提权执行")
    }

    func testAddAliasIPOnUnpluggedHardwareReturnsFriendlyErrorWithoutCallingIfconfig() async throws {
        let unplugged = NetworkInterface(
            id: "en6#2",
            bsdName: "en6",
            hardwarePortName: "USB 10/100/1000 LAN",
            macAddress: "—",
            kind: .externalEthernet,
            linkStatus: .disconnected,
            serviceOrder: 2,
            isEnabled: true,
            ipv4: IPv4Configuration(
                mode: .staticManual,
                addresses: [IPv4AddressEntry(address: "10.0.0.200", subnetMask: "255.255.255.0", isPrimary: true)]
            ),
            serviceName: "USB 10/100/1000 LAN 2",
            isHardwarePresent: false
        )
        let env = try makeService(interfaces: [unplugged], routes: [])
        defer { try? FileManager.default.removeItem(at: env.configURL.deletingLastPathComponent()) }

        do {
            _ = try await env.service.addAliasIP(
                IPv4AddressEntry(address: "192.168.10.20", subnetMask: "255.255.255.0", isPrimary: false),
                toInterfaceID: "en6#2"
            )
            XCTFail("期望未接入网卡添加副 IP 抛友好错误")
        } catch let error as NetworkServiceError {
            guard case .operationFailed(let message) = error else {
                XCTFail("期望 operationFailed，实际为 \(error)")
                return
            }
            XCTAssertTrue(message.contains("未插入电脑"), "错误文案应提示网卡未插入电脑: \(message)")
            XCTAssertTrue(message.contains("en6"), "错误文案应包含 BSD 名: \(message)")
        }
        XCTAssertTrue(env.executor.batches.isEmpty, "未插入网卡添加副 IP 不应调用 ifconfig")

        _ = try await env.service.resetInterfaceToDHCP(interfaceID: "en6#2")
        XCTAssertEqual(env.executor.batches.count, 1)
        XCTAssertEqual(
            env.executor.batches[0],
            [.setDHCP(bsdName: "en6", serviceName: "USB 10/100/1000 LAN 2")],
            "未插入网卡恢复 DHCP 应跳过 removeAliasIP，仅执行 networksetup setDHCP"
        )
    }
}
