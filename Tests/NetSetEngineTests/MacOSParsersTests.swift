import XCTest
import NetSetCore
@testable import NetSetEngine

final class MacOSParsersTests: XCTestCase {
    func testParseNetworkServiceOrder() {
        let fixture = """
        An asterisk (*) denotes that a network service is disabled.
        (1) AX88179A
        (Hardware Port: AX88179A, Device: en7)

        (*) Wi-Fi
        (Hardware Port: Wi-Fi, Device: en0)

        (3) iPhone USB
        (Hardware Port: iPhone USB, Device: en6)

        (4) TrustAccess
        (Hardware Port: com.venustech.trustAccessVS, Device: )

        (5) wg0
        (Hardware Port: com.wireguard.macos, Device: )

        (6) 办公有线网卡 (主)
        (Hardware Port: USB 10/100/1000 LAN, Device: en8)
        """

        let services = MacOSCommandParsers.parseNetworkServiceOrder(fixture)
        XCTAssertEqual(services.count, 6)

        XCTAssertEqual(
            services[0],
            ParsedNetworkService(order: 1, serviceName: "AX88179A", hardwarePort: "AX88179A", device: "en7", isEnabled: true)
        )
        XCTAssertEqual(
            services[1],
            ParsedNetworkService(order: 2, serviceName: "Wi-Fi", hardwarePort: "Wi-Fi", device: "en0", isEnabled: false)
        )
        XCTAssertEqual(
            services[2],
            ParsedNetworkService(order: 3, serviceName: "iPhone USB", hardwarePort: "iPhone USB", device: "en6", isEnabled: true)
        )
        XCTAssertEqual(
            services[3],
            ParsedNetworkService(order: 4, serviceName: "TrustAccess", hardwarePort: "com.venustech.trustAccessVS", device: nil, isEnabled: true)
        )
        XCTAssertEqual(
            services[4],
            ParsedNetworkService(order: 5, serviceName: "wg0", hardwarePort: "com.wireguard.macos", device: nil, isEnabled: true)
        )
        XCTAssertEqual(
            services[5],
            ParsedNetworkService(order: 6, serviceName: "办公有线网卡 (主)", hardwarePort: "USB 10/100/1000 LAN", device: "en8", isEnabled: true)
        )
    }

    func testParseNetworkServiceOrderWithLeadingDisabledServiceNeverCollidesOrder() {
        let fixture = """
        An asterisk (*) denotes that a network service is disabled.
        (*) USB 10/100/1000 LAN
        (Hardware Port: USB 10/100/1000 LAN, Device: en6)

        (1) USB 10/100/1000 LAN 2
        (Hardware Port: USB 10/100/1000 LAN, Device: en6)

        (2) USB 10/100/1000 LAN 3
        (Hardware Port: USB 10/100/1000 LAN, Device: en6)

        (3) AX88179A
        (Hardware Port: AX88179A, Device: en11)
        """

        let services = MacOSCommandParsers.parseNetworkServiceOrder(fixture)
        XCTAssertEqual(services.map(\.order), [1, 2, 3, 4])
        XCTAssertEqual(services.map(\.serviceName), [
            "USB 10/100/1000 LAN",
            "USB 10/100/1000 LAN 2",
            "USB 10/100/1000 LAN 3",
            "AX88179A"
        ])
        XCTAssertEqual(services.map(\.isEnabled), [false, true, true, true])
    }

    func testParseHardwarePorts() {
        let fixture = """

        Hardware Port: Ethernet Adapter (en3)
        Device: en3
        Ethernet Address: d2:bf:ad:63:cc:5b

        Hardware Port: Thunderbolt Bridge
        Device: bridge0
        Ethernet Address: 36:32:98:a2:ba:00

        Hardware Port: Wi-Fi
        Device: en0
        Ethernet Address: f8:73:df:09:18:ce

        Hardware Port: Virtual Adapter
        Device: en99
        Ethernet Address: N/A

        VLAN Configurations
        ===================
        """

        let ports = MacOSCommandParsers.parseHardwarePorts(fixture)
        XCTAssertEqual(ports.count, 4)

        XCTAssertEqual(
            ports["en3"],
            ParsedHardwarePort(hardwarePort: "Ethernet Adapter (en3)", bsdName: "en3", macAddress: "d2:bf:ad:63:cc:5b")
        )
        XCTAssertEqual(
            ports["bridge0"],
            ParsedHardwarePort(hardwarePort: "Thunderbolt Bridge", bsdName: "bridge0", macAddress: "36:32:98:a2:ba:00")
        )
        XCTAssertEqual(
            ports["en0"],
            ParsedHardwarePort(hardwarePort: "Wi-Fi", bsdName: "en0", macAddress: "f8:73:df:09:18:ce")
        )
        XCTAssertEqual(
            ports["en99"],
            ParsedHardwarePort(hardwarePort: "Virtual Adapter", bsdName: "en99", macAddress: nil)
        )
    }

    func testParseNetworkSetupGetInfo() {
        let dhcpFixture = """
        DHCP Configuration
        IP address: 192.168.2.79
        Subnet mask: 255.255.255.0
        Router: 192.168.2.1
        Client ID: 
        IPv6: Automatic
        IPv6 IP address: none
        IPv6 Router: none
        Wi-Fi ID: f8:73:df:09:18:ce
        """
        XCTAssertEqual(
            MacOSCommandParsers.parseNetworkSetupGetInfo(dhcpFixture),
            ParsedServiceIPv4Info(
                mode: .dhcp,
                ipAddress: "192.168.2.79",
                subnetMask: "255.255.255.0",
                router: "192.168.2.1",
                macAddress: "f8:73:df:09:18:ce"
            )
        )

        let manualFixture = """
        Manual Configuration
        IP address: 32.1.20.133
        Subnet mask: 255.255.255.0
        Router: (null)
        IPv6: Automatic
        IPv6 IP address: none
        IPv6 Router: none
        Ethernet Address: (null)
        """
        XCTAssertEqual(
            MacOSCommandParsers.parseNetworkSetupGetInfo(manualFixture),
            ParsedServiceIPv4Info(
                mode: .staticManual,
                ipAddress: "32.1.20.133",
                subnetMask: "255.255.255.0",
                router: nil,
                macAddress: nil
            )
        )

        let vpnOnlyIPv6Fixture = """
        IPv6: Automatic
        IPv6 IP address: none
        IPv6 Router: none
        """
        XCTAssertEqual(
            MacOSCommandParsers.parseNetworkSetupGetInfo(vpnOnlyIPv6Fixture),
            ParsedServiceIPv4Info(
                mode: .disabled,
                ipAddress: nil,
                subnetMask: nil,
                router: nil,
                macAddress: nil
            )
        )
    }

    func testParseDNSServers() {
        let withServers = """
        223.5.5.5
        114.114.114.114
        2400:3200::1
        """
        XCTAssertEqual(
            MacOSCommandParsers.parseDNSServers(withServers),
            ["223.5.5.5", "114.114.114.114", "2400:3200::1"]
        )

        let emptyLower = "there aren't any dns servers set on AX88179A."
        XCTAssertEqual(MacOSCommandParsers.parseDNSServers(emptyLower), [])

        let emptyMixed = "There aren't any DNS Servers set on Wi-Fi.\n"
        XCTAssertEqual(MacOSCommandParsers.parseDNSServers(emptyMixed), [])
    }

    func testParseIfconfig() {
        let fixture = """
        en7: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        \toptions=6464<VLAN_MTU,TSO4,TSO6,CHANNEL_IO,PARTIAL_CSUM,ZEROINVERT_CSUM>
        \tether 00:e0:4c:68:12:a1
        \tinet 192.168.1.10 netmask 0xffffff00 broadcast 192.168.1.255
        \tinet 10.10.1.2 netmask 0xffff0000 broadcast 10.10.255.255
        \tinet 172.16.0.1 netmask 0xfffffffc broadcast 172.16.0.3
        \tmedia: autoselect (1000baseT <full-duplex>)
        \tstatus: active
        en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        \tether 46:77:05:db:d8:49
        \tinet6 fe80::1818:d0e0:909e:2b27%en0 prefixlen 64 secured scopeid 0xb
        \tinet 192.168.2.79 netmask 0xffffff00 broadcast 192.168.2.255
        \tmedia: autoselect
        \tstatus: active
        en3: flags=8963<UP,BROADCAST,SMART,RUNNING,PROMISC,SIMPLEX,MULTICAST> mtu 9000
        \tether d2:bf:ad:63:cc:5b
        \tmedia: none
        \tstatus: inactive
        utun0: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1360
        \tinet 10.144.144.2 --> 10.144.144.2 netmask 0xffffff00
        """

        let parsed = MacOSCommandParsers.parseIfconfig(fixture)
        XCTAssertEqual(parsed.count, 4)

        let en7 = parsed["en7"]
        XCTAssertEqual(
            en7,
            ParsedIfconfigInterface(
                bsdName: "en7",
                mtu: 1500,
                macAddress: "00:e0:4c:68:12:a1",
                ipv4Addresses: [
                    ParsedIfconfigIPv4(address: "192.168.1.10", subnetMask: "255.255.255.0"),
                    ParsedIfconfigIPv4(address: "10.10.1.2", subnetMask: "255.255.0.0"),
                    ParsedIfconfigIPv4(address: "172.16.0.1", subnetMask: "255.255.255.252")
                ],
                linkSpeed: "1000baseT",
                isUp: true,
                isRunning: true,
                isActive: true
            )
        )

        let en0 = parsed["en0"]
        XCTAssertEqual(en0?.ipv4Addresses, [ParsedIfconfigIPv4(address: "192.168.2.79", subnetMask: "255.255.255.0")])
        XCTAssertNil(en0?.linkSpeed)
        XCTAssertEqual(en0?.isActive, true)

        let en3 = parsed["en3"]
        XCTAssertEqual(en3?.mtu, 9000)
        XCTAssertEqual(en3?.isActive, false)
        XCTAssertNil(en3?.linkSpeed)

        let utun0 = parsed["utun0"]
        XCTAssertEqual(utun0?.mtu, 1360)
        XCTAssertEqual(utun0?.isUp, true)
        XCTAssertEqual(utun0?.isRunning, true)
        XCTAssertEqual(utun0?.ipv4Addresses, [ParsedIfconfigIPv4(address: "10.144.144.2", subnetMask: "255.255.255.0")])
    }

    func testParseScselectLocations() {
        let fixture = """
        Defined sets include: (* == current set)
         * 93E9D9C6-5DC7-4EF5-BCB3-C125964B4966\t(Automatic)
           68A8C8E7-78A1-494D-82ED-F32DD3ECE990\t(未命名 2)
           AAAA1111-2222-3333-4444-555566667777\t(Lab (Switch Rack))
        """

        let locations = MacOSCommandParsers.parseScselectLocations(fixture)
        XCTAssertEqual(
            locations,
            [
                NetworkLocation(id: "93E9D9C6-5DC7-4EF5-BCB3-C125964B4966", name: "Automatic", isActive: true, interfaceSummary: ""),
                NetworkLocation(id: "68A8C8E7-78A1-494D-82ED-F32DD3ECE990", name: "未命名 2", isActive: false, interfaceSummary: ""),
                NetworkLocation(id: "AAAA1111-2222-3333-4444-555566667777", name: "Lab (Switch Rack)", isActive: false, interfaceSummary: "")
            ]
        )
    }

    func testParseNetstatRoutesIPv4AndIPv6() {
        let v4Fixture = """
        Routing tables

        Internet:
        Destination        Gateway            Flags               Netif Expire
        default            192.168.2.1        UGScg                 en0
        default            link#12            UCSIg             bridge0      !
        10/24              10.0.0.2           UGSc                utun5
        10.20/16           192.168.2.254      UGSc                  en0
        192.168.2          link#11            UCS                   en0      !
        127                127.0.0.1          UCS                   lo0
        224.0.0/4          link#11            UmCS                  en0      !
        """

        let v4Routes = MacOSCommandParsers.parseNetstatRoutes(v4Fixture, version: .ipv4)
        XCTAssertEqual(v4Routes.count, 7)
        XCTAssertEqual(Set(v4Routes.map(\.id)).count, v4Routes.count)

        XCTAssertTrue(v4Routes[0].isDefaultRoute)
        XCTAssertFalse(v4Routes[0].isSystemNoise)
        XCTAssertEqual(v4Routes[0].interfaceName, "en0")

        XCTAssertTrue(v4Routes[1].isDefaultRoute)
        XCTAssertTrue(v4Routes[1].isSystemNoise)

        XCTAssertEqual(v4Routes[2].destination, "10/24")
        XCTAssertTrue(v4Routes[2].isSystemNoise)

        XCTAssertEqual(v4Routes[3].destination, "10.20/16")
        XCTAssertFalse(v4Routes[3].isSystemNoise)

        XCTAssertEqual(v4Routes[4].destination, "192.168.2")
        XCTAssertTrue(v4Routes[4].isSystemNoise)

        XCTAssertTrue(v4Routes[5].isSystemNoise)
        XCTAssertTrue(v4Routes[6].isSystemNoise)

        // Deterministic IDs across repeated parses.
        XCTAssertEqual(
            v4Routes.map(\.id),
            MacOSCommandParsers.parseNetstatRoutes(v4Fixture, version: .ipv4).map(\.id)
        )

        let v6Fixture = """
        Routing tables

        Internet6:
        Destination                             Gateway                                 Flags               Netif Expire
        default                                 fe80::1%en0                             UGcg                  en0
        default                                 fe80::%utun1                            UGcIg               utun1
        ::1                                     ::1                                     UHL                   lo0
        fe80::%en0/64                           link#11                                 UCI                   en0
        """

        let v6Routes = MacOSCommandParsers.parseNetstatRoutes(v6Fixture, version: .ipv6)
        XCTAssertEqual(v6Routes.count, 4)
        XCTAssertEqual(Set(v6Routes.map(\.id)).count, v6Routes.count)
        XCTAssertTrue(v6Routes[0].isDefaultRoute)
        XCTAssertTrue(v6Routes[0].isSystemNoise)
        XCTAssertTrue(v6Routes[1].isDefaultRoute)
        XCTAssertTrue(v6Routes[1].isSystemNoise)
        XCTAssertTrue(v6Routes[2].isSystemNoise)
        XCTAssertTrue(v6Routes[3].isSystemNoise)
    }

    func testSCDynamicStoreMonitorStartAndCancel() async {
        let monitor = SCDynamicStoreMonitor(debounceInterval: 0.05)
        let stream = monitor.events()
        let task = Task {
            for await _ in stream {
                break
            }
        }

        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await task.value
    }

    func testMacOSNetworkReaderLiveSmoke() async throws {
        let reader = MacOSNetworkReader()

        let locationResult = try await reader.readLocations()
        XCTAssertFalse(locationResult.locations.isEmpty)

        let interfaces = try await reader.readInterfaces()
        XCTAssertFalse(interfaces.isEmpty)
        XCTAssertEqual(Set(interfaces.map(\.id)).count, interfaces.count)
        XCTAssertTrue(
            interfaces.contains(where: { $0.bsdName == "en0" || $0.kind == .wifi }),
            "Expected live interfaces to contain en0 or a Wi-Fi interface"
        )

        let routes = try await reader.readRoutes()
        XCTAssertFalse(routes.isEmpty)
        XCTAssertEqual(Set(routes.map(\.id)).count, routes.count)
    }
}
