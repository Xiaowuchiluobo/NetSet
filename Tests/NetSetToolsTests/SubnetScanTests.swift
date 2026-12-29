import XCTest
@testable import NetSetCore
@testable import NetSetTools

final class SubnetScanTests: XCTestCase {
    // MARK: - SubnetTargetParser (CIDR)

    func testParseCIDR24() throws {
        let plan = try SubnetTargetParser.parse("192.168.1.0/24").get()
        XCTAssertEqual(plan.displayLabel, "192.168.1.0/24")
        XCTAssertEqual(plan.hosts.count, 254)
        XCTAssertEqual(plan.hosts.first, "192.168.1.1")
        XCTAssertEqual(plan.hosts.last, "192.168.1.254")
        XCTAssertTrue(plan.isMatrixFriendly)

        let normalized = try SubnetTargetParser.parse(" 192.168.1.133/24 ").get()
        XCTAssertEqual(normalized, plan)
    }

    func testParseCIDR30And31And32() throws {
        let p30 = try SubnetTargetParser.parse("10.0.0.4/30").get()
        XCTAssertEqual(p30.displayLabel, "10.0.0.4/30")
        XCTAssertEqual(p30.hosts, ["10.0.0.5", "10.0.0.6"])
        XCTAssertTrue(p30.isMatrixFriendly)

        // RFC 3021 /31
        let p31 = try SubnetTargetParser.parse("192.0.2.0/31").get()
        XCTAssertEqual(p31.displayLabel, "192.0.2.0/31")
        XCTAssertEqual(p31.hosts, ["192.0.2.0", "192.0.2.1"])

        let p32 = try SubnetTargetParser.parse("32.1.20.1/32").get()
        XCTAssertEqual(p32.displayLabel, "32.1.20.1/32")
        XCTAssertEqual(p32.hosts, ["32.1.20.1"])
    }

    func testParseCIDR22AllowedAnd21And8Rejected() throws {
        let p22 = try SubnetTargetParser.parse("10.10.0.0/22").get()
        XCTAssertEqual(p22.hosts.count, 1022)
        XCTAssertEqual(p22.hosts.first, "10.10.0.1")
        XCTAssertEqual(p22.hosts.last, "10.10.3.254")
        XCTAssertFalse(p22.isMatrixFriendly)

        XCTAssertEqual(
            SubnetTargetParser.parse("10.10.0.0/21"),
            .failure(.tooManyHosts(2046, max: SubnetTargetParser.maxHosts))
        )
        XCTAssertEqual(
            SubnetTargetParser.parse("10.0.0.0/8"),
            .failure(.tooManyHosts(16_777_214, max: SubnetTargetParser.maxHosts))
        )
    }

    // MARK: - SubnetTargetParser (Ranges & Single IP)

    func testParseFullRangeAndCrossOctetRange() throws {
        let full = try SubnetTargetParser.parse("192.168.1.10-192.168.1.20").get()
        XCTAssertEqual(full.displayLabel, "192.168.1.10-192.168.1.20")
        XCTAssertEqual(full.hosts.count, 11)
        XCTAssertEqual(full.hosts.first, "192.168.1.10")
        XCTAssertEqual(full.hosts.last, "192.168.1.20")

        let spaced = try SubnetTargetParser.parse(" 192.168.1.254 - 192.168.2.2 ").get()
        XCTAssertEqual(
            spaced.hosts,
            ["192.168.1.254", "192.168.1.255", "192.168.2.0", "192.168.2.1", "192.168.2.2"]
        )

        let matrix256 = try SubnetTargetParser.parse("10.0.0.0-10.0.0.255").get()
        XCTAssertEqual(matrix256.hosts.count, 256)
        XCTAssertTrue(matrix256.isMatrixFriendly)

        let matrix257 = try SubnetTargetParser.parse("10.0.0.0-10.0.1.0").get()
        XCTAssertEqual(matrix257.hosts.count, 257)
        XCTAssertFalse(matrix257.isMatrixFriendly)

        XCTAssertEqual(
            SubnetTargetParser.parse("10.0.0.0-10.0.4.0"),
            .failure(.tooManyHosts(1025, max: SubnetTargetParser.maxHosts))
        )
    }

    func testParseShortLastOctetRangeAndSingleIP() throws {
        let shortRange = try SubnetTargetParser.parse("32.1.20.1-20").get()
        XCTAssertEqual(shortRange.displayLabel, "32.1.20.1-20")
        XCTAssertEqual(shortRange.hosts.count, 20)
        XCTAssertEqual(shortRange.hosts.first, "32.1.20.1")
        XCTAssertEqual(shortRange.hosts.last, "32.1.20.20")

        let single = try SubnetTargetParser.parse(" 32.1.20.1 ").get()
        XCTAssertEqual(single.displayLabel, "32.1.20.1")
        XCTAssertEqual(single.hosts, ["32.1.20.1"])
    }

    func testParseErrorsAndDescriptions() {
        XCTAssertEqual(SubnetTargetParser.parse(""), .failure(.empty))
        XCTAssertEqual(SubnetTargetParser.parse("   \n\t "), .failure(.empty))

        XCTAssertEqual(
            SubnetTargetParser.parse("192.168.1.20-192.168.1.10"),
            .failure(.reversedRange("192.168.1.20-192.168.1.10"))
        )
        XCTAssertEqual(
            SubnetTargetParser.parse("32.1.20.50-10"),
            .failure(.reversedRange("32.1.20.50-10"))
        )

        let invalids = [
            "not-an-ip",
            "192.168.1.0/33",
            "192.168.1.0/",
            "192.168.1.1-256",
            "192.168.1.1-05",
            "192.168.1.1-192.168.1",
            "192.168.1.1-2-3",
            "999.1.1.1"
        ]
        for input in invalids {
            XCTAssertEqual(SubnetTargetParser.parse(input), .failure(.invalidFormat(input)))
        }

        let errors: [SubnetTargetError] = [
            .empty,
            .invalidFormat("bad"),
            .reversedRange("10.0.0.2-1"),
            .tooManyHosts(2046, max: 1024)
        ]
        for error in errors {
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        }
    }

    func testSuggestedCIDR() {
        let entry24 = IPv4AddressEntry(address: "32.1.20.133", subnetMask: "255.255.255.0")
        XCTAssertEqual(SubnetTargetParser.suggestedCIDR(for: entry24), "32.1.20.0/24")

        let entry22 = IPv4AddressEntry(address: "172.16.5.20", subnetMask: "255.255.252.0")
        XCTAssertEqual(SubnetTargetParser.suggestedCIDR(for: entry22), "172.16.4.0/22")

        let entry30 = IPv4AddressEntry(address: "10.0.0.5", subnetMask: "255.255.255.252")
        XCTAssertEqual(SubnetTargetParser.suggestedCIDR(for: entry30), "10.0.0.4/30")

        let entry8 = IPv4AddressEntry(address: "10.20.30.40", subnetMask: "255.0.0.0")
        XCTAssertEqual(SubnetTargetParser.suggestedCIDR(for: entry8), "10.20.30.0/24")

        let entry16 = IPv4AddressEntry(address: "172.16.88.9", subnetMask: "255.255.0.0")
        XCTAssertEqual(SubnetTargetParser.suggestedCIDR(for: entry16), "172.16.88.0/24")

        let invalid = IPv4AddressEntry(address: "bad-ip", subnetMask: "255.255.255.0")
        XCTAssertNil(SubnetTargetParser.suggestedCIDR(for: invalid))
    }

    // MARK: - SubnetScanner

    func testMergeARPPrefersInterfaceAndIgnoresIncomplete() {
        let hosts = [
            SubnetHostResult(ipAddress: "32.1.20.1", lastOctet: 1, state: .online(rttMs: 1.2)),
            SubnetHostResult(ipAddress: "32.1.20.2", lastOctet: 2, state: .offline)
        ]
        let entries = [
            ArpEntry(
                ipAddress: "32.1.20.1",
                macAddress: "00:18:82:11:22:33",
                interfaceName: "en0",
                vendor: "Huawei"
            ),
            ArpEntry(
                ipAddress: "32.1.20.1",
                macAddress: "00:74:9c:96:6e:0d",
                interfaceName: "en7",
                vendor: nil
            ),
            ArpEntry(
                ipAddress: "32.1.20.2",
                macAddress: "(incomplete)",
                interfaceName: "en7",
                isIncomplete: true
            )
        ]

        let enriched = SubnetScanner.mergeARP(entries: entries, into: hosts, preferredInterface: "en7")
        XCTAssertEqual(enriched[0].macAddress, "00:74:9c:96:6e:0d")
        XCTAssertEqual(enriched[0].vendor, "Ruijie")
        XCTAssertNil(enriched[1].macAddress)
        XCTAssertNil(enriched[1].vendor)
    }

    func testLoopbackScanReportsOnline() async {
        var results: [SubnetHostResult] = []
        for await result in SubnetScanner.scan(
            hosts: ["127.0.0.1"],
            localIPs: ["127.0.0.1"],
            egress: .automatic,
            timeoutMs: 1000,
            maxConcurrency: 4
        ) {
            results.append(result)
        }

        XCTAssertEqual(results.count, 1)
        let first = results[0]
        XCTAssertEqual(first.ipAddress, "127.0.0.1")
        XCTAssertEqual(first.lastOctet, 1)
        XCTAssertTrue(first.isLocalInterfaceIP)
        if case .online(let rttMs) = first.state {
            XCTAssertNotNil(rttMs)
        } else {
            XCTFail("Expected .online for 127.0.0.1, got \(first.state)")
        }
    }

    func testProbeInvalidInputReturnsOffline() async {
        let invalidIP = await SubnetScanner.probeSingleHost(ip: "bad-ip", egress: .automatic, timeoutMs: 200)
        XCTAssertEqual(invalidIP, .offline)

        let invalidBSD = await SubnetScanner.probeSingleHost(ip: "127.0.0.1", egress: .interface(bsdName: "en0;id"), timeoutMs: 200)
        XCTAssertEqual(invalidBSD, .offline)

        let invalidSrc = await SubnetScanner.probeSingleHost(ip: "127.0.0.1", egress: .sourceIP("999.0.0.1"), timeoutMs: 200)
        XCTAssertEqual(invalidSrc, .offline)
    }

    func testBuildPingArgumentsUsesNumericImmediateExitAndRetryInterval() {
        XCTAssertEqual(
            SubnetScanner.buildPingArguments(ip: "192.168.2.1", egress: .automatic, timeoutMs: 400),
            ["-n", "-o", "-c", "2", "-i", "0.15", "-W", "400", "192.168.2.1"]
        )
        XCTAssertEqual(
            SubnetScanner.buildPingArguments(ip: "192.168.2.1", egress: .automatic, timeoutMs: 400, probeCount: 1),
            ["-n", "-o", "-c", "1", "-W", "400", "192.168.2.1"]
        )
        XCTAssertEqual(
            SubnetScanner.buildPingArguments(ip: "192.168.2.1", egress: .interface(bsdName: "en0"), timeoutMs: 400),
            ["-n", "-o", "-c", "2", "-i", "0.15", "-W", "400", "-b", "en0", "192.168.2.1"]
        )
        XCTAssertEqual(
            SubnetScanner.buildPingArguments(ip: "192.168.2.1", egress: .sourceIP("192.168.2.79"), timeoutMs: 400),
            ["-n", "-o", "-c", "2", "-i", "0.15", "-W", "400", "-S", "192.168.2.79", "192.168.2.1"]
        )
        XCTAssertNil(SubnetScanner.buildPingArguments(ip: "bad-ip", egress: .automatic, timeoutMs: 400))
        XCTAssertNil(SubnetScanner.buildPingArguments(ip: "192.168.2.1", egress: .interface(bsdName: "en0;id"), timeoutMs: 400))
        XCTAssertNil(SubnetScanner.buildPingArguments(ip: "192.168.2.1", egress: .sourceIP("999.0.0.1"), timeoutMs: 400))
    }

    // MARK: - Registry

    @MainActor
    func testRegistryContainsSubnetScanModule() {
        let modules = NetSetToolRegistry.defaultModules
        XCTAssertEqual(modules.count, 6)
        XCTAssertEqual(modules.map(\.id), [
            "subnet-calc",
            "route-manager",
            "port-tester",
            "ping-tool",
            "subnet-scan",
            "arp-table"
        ])

        guard let module = modules.first(where: { $0.id == "subnet-scan" }) else {
            XCTFail("Missing subnet-scan module in NetSetToolRegistry.defaultModules")
            return
        }
        XCTAssertEqual(module.title, "网段通断测试")
        XCTAssertEqual(module.category, .diagnostics)
        XCTAssertEqual(module.phaseNote, "已就绪")
        XCTAssertTrue(module.isImplemented)

        let context = ToolLaunchContext(interfaces: [], routes: [])
        _ = module.makeView(context: context)
    }
}
