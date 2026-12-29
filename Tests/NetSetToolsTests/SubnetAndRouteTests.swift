import XCTest
@testable import NetSetCore
@testable import NetSetTools

final class SubnetAndRouteTests: XCTestCase {
    func testPrefixCalculationsAllStandardAndEdgeCases() throws {
        let p0 = try XCTUnwrap(SubnetCalculator.calculate(ip: "192.168.1.10", prefixLength: 0))
        XCTAssertEqual(p0.inputIP, "192.168.1.10")
        XCTAssertEqual(p0.prefixLength, 0)
        XCTAssertEqual(p0.subnetMask, "0.0.0.0")
        XCTAssertEqual(p0.wildcardMask, "255.255.255.255")
        XCTAssertEqual(p0.networkAddress, "0.0.0.0")
        XCTAssertEqual(p0.networkCIDR, "0.0.0.0/0")
        XCTAssertEqual(p0.broadcastAddress, "255.255.255.255")
        XCTAssertEqual(p0.firstUsableHost, "0.0.0.1")
        XCTAssertEqual(p0.lastUsableHost, "255.255.255.254")
        XCTAssertEqual(p0.totalAddresses, 4_294_967_296)
        XCTAssertEqual(p0.usableHosts, 4_294_967_294)
        XCTAssertEqual(p0.scope, .privateRFC1918)

        let p8 = try XCTUnwrap(SubnetCalculator.calculate(ip: "10.20.30.40", prefixLength: 8))
        XCTAssertEqual(p8.subnetMask, "255.0.0.0")
        XCTAssertEqual(p8.wildcardMask, "0.255.255.255")
        XCTAssertEqual(p8.networkAddress, "10.0.0.0")
        XCTAssertEqual(p8.broadcastAddress, "10.255.255.255")
        XCTAssertEqual(p8.firstUsableHost, "10.0.0.1")
        XCTAssertEqual(p8.lastUsableHost, "10.255.255.254")
        XCTAssertEqual(p8.totalAddresses, 16_777_216)
        XCTAssertEqual(p8.usableHosts, 16_777_214)

        let p16 = try XCTUnwrap(SubnetCalculator.calculate(ip: "172.16.45.9", prefixLength: 16))
        XCTAssertEqual(p16.subnetMask, "255.255.0.0")
        XCTAssertEqual(p16.wildcardMask, "0.0.255.255")
        XCTAssertEqual(p16.networkCIDR, "172.16.0.0/16")
        XCTAssertEqual(p16.broadcastAddress, "172.16.255.255")
        XCTAssertEqual(p16.firstUsableHost, "172.16.0.1")
        XCTAssertEqual(p16.lastUsableHost, "172.16.255.254")
        XCTAssertEqual(p16.totalAddresses, 65_536)
        XCTAssertEqual(p16.usableHosts, 65_534)

        let p24 = try XCTUnwrap(SubnetCalculator.calculate(ip: "192.168.1.10", prefixLength: 24))
        XCTAssertEqual(p24.subnetMask, "255.255.255.0")
        XCTAssertEqual(p24.wildcardMask, "0.0.0.255")
        XCTAssertEqual(p24.networkCIDR, "192.168.1.0/24")
        XCTAssertEqual(p24.broadcastAddress, "192.168.1.255")
        XCTAssertEqual(p24.firstUsableHost, "192.168.1.1")
        XCTAssertEqual(p24.lastUsableHost, "192.168.1.254")
        XCTAssertEqual(p24.totalAddresses, 256)
        XCTAssertEqual(p24.usableHosts, 254)

        let p25 = try XCTUnwrap(SubnetCalculator.calculate(ip: "192.168.1.200", prefixLength: 25))
        XCTAssertEqual(p25.subnetMask, "255.255.255.128")
        XCTAssertEqual(p25.wildcardMask, "0.0.0.127")
        XCTAssertEqual(p25.networkCIDR, "192.168.1.128/25")
        XCTAssertEqual(p25.broadcastAddress, "192.168.1.255")
        XCTAssertEqual(p25.firstUsableHost, "192.168.1.129")
        XCTAssertEqual(p25.lastUsableHost, "192.168.1.254")
        XCTAssertEqual(p25.totalAddresses, 128)
        XCTAssertEqual(p25.usableHosts, 126)

        let p30 = try XCTUnwrap(SubnetCalculator.calculate(ip: "10.0.0.5", prefixLength: 30))
        XCTAssertEqual(p30.subnetMask, "255.255.255.252")
        XCTAssertEqual(p30.wildcardMask, "0.0.0.3")
        XCTAssertEqual(p30.networkCIDR, "10.0.0.4/30")
        XCTAssertEqual(p30.broadcastAddress, "10.0.0.7")
        XCTAssertEqual(p30.firstUsableHost, "10.0.0.5")
        XCTAssertEqual(p30.lastUsableHost, "10.0.0.6")
        XCTAssertEqual(p30.totalAddresses, 4)
        XCTAssertEqual(p30.usableHosts, 2)

        // RFC 3021 /31
        let p31 = try XCTUnwrap(SubnetCalculator.calculate(ip: "192.0.2.1", prefixLength: 31))
        XCTAssertEqual(p31.subnetMask, "255.255.255.254")
        XCTAssertEqual(p31.wildcardMask, "0.0.0.1")
        XCTAssertEqual(p31.networkAddress, "192.0.2.0")
        XCTAssertEqual(p31.broadcastAddress, "192.0.2.1")
        XCTAssertEqual(p31.firstUsableHost, "192.0.2.0")
        XCTAssertEqual(p31.lastUsableHost, "192.0.2.1")
        XCTAssertEqual(p31.totalAddresses, 2)
        XCTAssertEqual(p31.usableHosts, 2)

        // Host route /32
        let p32 = try XCTUnwrap(SubnetCalculator.calculate(ip: "1.1.1.1", prefixLength: 32))
        XCTAssertEqual(p32.subnetMask, "255.255.255.255")
        XCTAssertEqual(p32.wildcardMask, "0.0.0.0")
        XCTAssertEqual(p32.networkAddress, "1.1.1.1")
        XCTAssertEqual(p32.networkCIDR, "1.1.1.1/32")
        XCTAssertEqual(p32.broadcastAddress, "1.1.1.1")
        XCTAssertEqual(p32.firstUsableHost, "1.1.1.1")
        XCTAssertEqual(p32.lastUsableHost, "1.1.1.1")
        XCTAssertEqual(p32.totalAddresses, 1)
        XCTAssertEqual(p32.usableHosts, 1)
        XCTAssertEqual(p32.scope, .publicInternet)
    }

    func testCalculateOverloadsConsistency() {
        let byPrefix = SubnetCalculator.calculate(ip: "192.168.1.10", prefixLength: 24)
        let byMask = SubnetCalculator.calculate(ip: " 192.168.1.10 ", mask: " 255.255.255.0 ")
        let byCIDR = SubnetCalculator.calculate(cidr: " 192.168.1.10/24 ")
        XCTAssertNotNil(byPrefix)
        XCTAssertEqual(byPrefix, byMask)
        XCTAssertEqual(byPrefix, byCIDR)
    }

    func testBinaryStringFormatting() throws {
        XCTAssertEqual(SubnetCalculator.binaryString(for: 0xC0A8_010A), "11000000.10101000.00000001.00001010")
        XCTAssertEqual(SubnetCalculator.binaryString(for: 0), "00000000.00000000.00000000.00000000")
        XCTAssertEqual(SubnetCalculator.binaryString(for: 0xFFFF_FFFF), "11111111.11111111.11111111.11111111")

        let res = try XCTUnwrap(SubnetCalculator.calculate(cidr: "192.168.1.10/24"))
        XCTAssertEqual(res.ipBinary, "11000000.10101000.00000001.00001010")
        XCTAssertEqual(res.maskBinary, "11111111.11111111.11111111.00000000")
        XCTAssertEqual(res.networkBinary, "11000000.10101000.00000001.00000000")
    }

    func testAddressScopeClassification() throws {
        func scope(_ ip: String) throws -> IPv4AddressScope {
            let value = try XCTUnwrap(IPv4Validation.ipv4ToUInt32(ip))
            return SubnetCalculator.addressScope(for: value)
        }

        XCTAssertEqual(try scope("10.0.0.1"), .privateRFC1918)
        XCTAssertEqual(try scope("172.16.0.1"), .privateRFC1918)
        XCTAssertEqual(try scope("172.31.255.254"), .privateRFC1918)
        XCTAssertEqual(try scope("192.168.1.1"), .privateRFC1918)
        XCTAssertEqual(try scope("172.15.255.255"), .publicInternet)
        XCTAssertEqual(try scope("172.32.0.1"), .publicInternet)

        XCTAssertEqual(try scope("127.0.0.1"), .loopback)
        XCTAssertEqual(try scope("169.254.1.10"), .linkLocal)
        XCTAssertEqual(try scope("100.64.0.1"), .carrierGradeNAT)
        XCTAssertEqual(try scope("100.127.255.254"), .carrierGradeNAT)
        XCTAssertEqual(try scope("100.63.255.255"), .publicInternet)
        XCTAssertEqual(try scope("100.128.0.1"), .publicInternet)

        XCTAssertEqual(try scope("224.0.0.1"), .multicast)
        XCTAssertEqual(try scope("239.255.255.250"), .multicast)
        XCTAssertEqual(try scope("0.0.0.0"), .reserved)
        XCTAssertEqual(try scope("198.18.0.1"), .reserved)
        XCTAssertEqual(try scope("240.0.0.1"), .reserved)
        XCTAssertEqual(try scope("255.255.255.255"), .reserved)

        XCTAssertEqual(try scope("1.1.1.1"), .publicInternet)
        XCTAssertEqual(try scope("8.8.8.8"), .publicInternet)

        for item in IPv4AddressScope.allCases {
            XCTAssertFalse(item.displayTitle.isEmpty)
        }
    }

    func testAreInSameSubnet() {
        XCTAssertEqual(SubnetCalculator.areInSameSubnet(ipA: "192.168.1.10", ipB: "192.168.1.250", prefixLength: 24), true)
        XCTAssertEqual(SubnetCalculator.areInSameSubnet(ipA: "192.168.1.10", ipB: "192.168.2.10", prefixLength: 24), false)
        XCTAssertEqual(SubnetCalculator.areInSameSubnet(ipA: "192.168.1.10", ipB: "192.168.1.200", prefixLength: 25), false)
        XCTAssertEqual(SubnetCalculator.areInSameSubnet(ipA: "1.1.1.1", ipB: "255.255.255.254", prefixLength: 0), true)
        XCTAssertEqual(SubnetCalculator.areInSameSubnet(ipA: "10.0.0.1", ipB: "10.0.0.1", prefixLength: 32), true)
        XCTAssertEqual(SubnetCalculator.areInSameSubnet(ipA: "10.0.0.1", ipB: "10.0.0.2", prefixLength: 32), false)

        XCTAssertNil(SubnetCalculator.areInSameSubnet(ipA: "999.0.0.1", ipB: "10.0.0.1", prefixLength: 24))
        XCTAssertNil(SubnetCalculator.areInSameSubnet(ipA: "10.0.0.1", ipB: "bad", prefixLength: 24))
        XCTAssertNil(SubnetCalculator.areInSameSubnet(ipA: "10.0.0.1", ipB: "10.0.0.2", prefixLength: -1))
        XCTAssertNil(SubnetCalculator.areInSameSubnet(ipA: "10.0.0.1", ipB: "10.0.0.2", prefixLength: 33))
    }

    func testSubnetSplitter() {
        let q26 = SubnetCalculator.split(baseCIDR: "192.168.10.5/24", intoPrefix: 26)
        XCTAssertEqual(q26.count, 4)
        XCTAssertEqual(q26.map(\.networkCIDR), [
            "192.168.10.0/26",
            "192.168.10.64/26",
            "192.168.10.128/26",
            "192.168.10.192/26"
        ])
        XCTAssertEqual(q26[0].firstUsable, "192.168.10.1")
        XCTAssertEqual(q26[0].lastUsable, "192.168.10.62")
        XCTAssertEqual(q26[0].broadcast, "192.168.10.63")
        XCTAssertEqual(q26[0].usableHosts, 62)

        // Default limit cap = 64 for /24 -> /31 (128 total slices)
        let q31 = SubnetCalculator.split(baseCIDR: "10.0.0.0/24", intoPrefix: 31)
        XCTAssertEqual(q31.count, 64)
        XCTAssertEqual(q31[0].networkCIDR, "10.0.0.0/31")
        XCTAssertEqual(q31[0].firstUsable, "10.0.0.0")
        XCTAssertEqual(q31[0].lastUsable, "10.0.0.1")
        XCTAssertEqual(q31[0].usableHosts, 2)
        XCTAssertEqual(q31[63].networkCIDR, "10.0.0.126/31")

        // /29 -> /32
        let q32 = SubnetCalculator.split(baseCIDR: "10.0.0.0/29", intoPrefix: 32)
        XCTAssertEqual(q32.count, 8)
        XCTAssertEqual(q32[7].networkCIDR, "10.0.0.7/32")
        XCTAssertEqual(q32[7].usableHosts, 1)

        // /0 -> /32 with limit must not overflow
        let huge = SubnetCalculator.split(baseCIDR: "0.0.0.0/0", intoPrefix: 32, limit: 64)
        XCTAssertEqual(huge.count, 64)
        XCTAssertEqual(huge.first?.networkCIDR, "0.0.0.0/32")
        XCTAssertEqual(huge.last?.networkCIDR, "0.0.0.63/32")
        XCTAssertEqual(SubnetCalculator.totalSplitCount(fromPrefix: 0, intoPrefix: 32), 4_294_967_296)

        // Invalid split requests
        XCTAssertTrue(SubnetCalculator.split(baseCIDR: "192.168.1.0/24", intoPrefix: 24).isEmpty)
        XCTAssertTrue(SubnetCalculator.split(baseCIDR: "192.168.1.0/24", intoPrefix: 16).isEmpty)
        XCTAssertTrue(SubnetCalculator.split(baseCIDR: "192.168.1.0/24", intoPrefix: 33).isEmpty)
        XCTAssertTrue(SubnetCalculator.split(baseCIDR: "192.168.1.0/24", intoPrefix: -1).isEmpty)
        XCTAssertTrue(SubnetCalculator.split(baseCIDR: "192.168.1.0/24", intoPrefix: 26, limit: 0).isEmpty)
        XCTAssertTrue(SubnetCalculator.split(baseCIDR: "invalid", intoPrefix: 26).isEmpty)
    }

    func testInvalidInputsReturnNil() {
        XCTAssertNil(SubnetCalculator.calculate(ip: "256.1.1.1", prefixLength: 24))
        XCTAssertNil(SubnetCalculator.calculate(ip: "192.168.1", prefixLength: 24))
        XCTAssertNil(SubnetCalculator.calculate(ip: "192.168.01.1", prefixLength: 24))
        XCTAssertNil(SubnetCalculator.calculate(ip: "192.168.1.1", prefixLength: -1))
        XCTAssertNil(SubnetCalculator.calculate(ip: "192.168.1.1", prefixLength: 33))

        XCTAssertNil(SubnetCalculator.calculate(ip: "192.168.1.1", mask: "255.0.255.0"))
        XCTAssertNil(SubnetCalculator.calculate(ip: "192.168.1.1", mask: "bad"))

        XCTAssertNil(SubnetCalculator.calculate(cidr: "192.168.1.1"))
        XCTAssertNil(SubnetCalculator.calculate(cidr: "192.168.1.1/"))
        XCTAssertNil(SubnetCalculator.calculate(cidr: "192.168.1.1/33"))
        XCTAssertNil(SubnetCalculator.calculate(cidr: "192.168.1.1/abc"))
        XCTAssertNil(SubnetCalculator.calculate(cidr: "192.168.1.1/24/8"))
    }

    func testRouteManagerHelpersAndCanonicalization() {
        XCTAssertEqual(RouteManagerHelper.canonicalIPv4CIDR(from: "10.20.0.0/16"), "10.20.0.0/16")
        XCTAssertEqual(RouteManagerHelper.canonicalIPv4CIDR(from: "10.20/16"), "10.20.0.0/16")
        XCTAssertEqual(RouteManagerHelper.canonicalIPv4CIDR(from: "192.168.1/24"), "192.168.1.0/24")
        XCTAssertNil(RouteManagerHelper.canonicalIPv4CIDR(from: "default"))
        XCTAssertNil(RouteManagerHelper.canonicalIPv4CIDR(from: "fe80::/64"))
        XCTAssertNil(RouteManagerHelper.canonicalIPv4CIDR(from: "10.20.0.0/33"))
        XCTAssertNil(RouteManagerHelper.canonicalIPv4CIDR(from: "10.020/16"))

        let defaultRoute = RouteEntry(
            id: "r1", destination: "default", gateway: "192.168.31.1",
            flags: "UGScg", interfaceName: "en0", ipVersion: .ipv4, isDefaultRoute: true
        )
        let managedRoute = RouteEntry(
            id: "r2", destination: "10.20/16", gateway: "10.10.1.1",
            flags: "UGSc", interfaceName: "en7", ipVersion: .ipv4, managedByNetSet: true
        )
        let directRoute = RouteEntry(
            id: "r3", destination: "172.16.10.0/24", gateway: "link#en7",
            flags: "UCSc", interfaceName: "en7", ipVersion: .ipv4
        )
        let noiseV6Route = RouteEntry(
            id: "r4", destination: "fe80::/64", gateway: "link#14",
            flags: "UC", interfaceName: "en0", ipVersion: .ipv6, isSystemNoise: true
        )

        XCTAssertNil(RouteManagerHelper.profileRouteRule(from: defaultRoute))
        XCTAssertNil(RouteManagerHelper.profileRouteRule(from: noiseV6Route))

        let gwRule = RouteManagerHelper.profileRouteRule(from: managedRoute)
        XCTAssertEqual(gwRule?.destinationCIDR, "10.20.0.0/16")
        XCTAssertEqual(gwRule?.gateway, "10.10.1.1")
        XCTAssertEqual(gwRule?.useInterfaceDirectly, false)

        let directRule = RouteManagerHelper.profileRouteRule(from: directRoute)
        XCTAssertEqual(directRule?.destinationCIDR, "172.16.10.0/24")
        XCTAssertNil(directRule?.gateway)
        XCTAssertEqual(directRule?.useInterfaceDirectly, true)

        let allRoutes = [noiseV6Route, directRoute, managedRoute, defaultRoute]
        let hidden = RouteManagerHelper.filterRoutes(
            allRoutes, version: .all, interfaceFilter: nil, searchText: "", hideSystemNoise: true
        )
        XCTAssertEqual(hidden.hiddenNoiseCount, 1)
        XCTAssertEqual(hidden.visible.map(\.id), ["r1", "r2", "r3"])

        let shownV6 = RouteManagerHelper.filterRoutes(
            allRoutes, version: .ipv6, interfaceFilter: nil, searchText: "", hideSystemNoise: false
        )
        XCTAssertEqual(shownV6.hiddenNoiseCount, 1)
        XCTAssertEqual(shownV6.visible.map(\.id), ["r4"])

        let byIface = RouteManagerHelper.filterRoutes(
            allRoutes, version: .ipv4, interfaceFilter: "en7", searchText: "172.16", hideSystemNoise: true
        )
        XCTAssertEqual(byIface.visible.map(\.id), ["r3"])

        XCTAssertNil(RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: "10.20.0.0/16", useInterfaceDirectly: false, gateway: "10.10.1.1", interfaceName: ""
        ))
        XCTAssertNil(RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: "10.20.0.0/16", useInterfaceDirectly: true, gateway: "", interfaceName: "en7"
        ))
        XCTAssertNotNil(RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: "bad", useInterfaceDirectly: false, gateway: "10.10.1.1", interfaceName: ""
        ))
        XCTAssertNotNil(RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: "10.20.0.0/16", useInterfaceDirectly: false, gateway: "bad", interfaceName: ""
        ))
        XCTAssertNotNil(RouteManagerHelper.validateAddRouteInput(
            destinationCIDR: "10.20.0.0/16", useInterfaceDirectly: true, gateway: "", interfaceName: ""
        ))
    }

    @MainActor
    func testToolModuleMetadata() {
        let subnetModule = LiveSubnetCalcToolModule()
        XCTAssertEqual(subnetModule.id, "subnet-calc")
        XCTAssertEqual(subnetModule.title, "子网掩码计算器")
        XCTAssertEqual(subnetModule.category, .calculators)
        XCTAssertEqual(subnetModule.phaseNote, "已就绪")
        XCTAssertTrue(subnetModule.isImplemented)

        let routeModule = LiveRouteManagerToolModule()
        XCTAssertEqual(routeModule.id, "route-manager")
        XCTAssertEqual(routeModule.title, "路由表管理")
        XCTAssertEqual(routeModule.category, .routing)
        XCTAssertEqual(routeModule.phaseNote, "已就绪")
        XCTAssertTrue(routeModule.isImplemented)

        let context = ToolLaunchContext(interfaces: [], routes: [])
        _ = subnetModule.makeView(context: context)
        _ = routeModule.makeView(context: context)
    }
}
