import XCTest
@testable import NetSetCore
@testable import NetSetMock

final class NetSetCoreTests: XCTestCase {
    func testIPv4ValidationBasics() {
        XCTAssertTrue(IPv4Validation.isValidIPv4("192.168.1.10"))
        XCTAssertTrue(IPv4Validation.isValidIPv4("0.0.0.0"))
        XCTAssertTrue(IPv4Validation.isValidIPv4("255.255.255.255"))

        XCTAssertFalse(IPv4Validation.isValidIPv4("256.1.1.1"))
        XCTAssertFalse(IPv4Validation.isValidIPv4("192.168.1"))
        XCTAssertFalse(IPv4Validation.isValidIPv4("192.168.01.1"))
        XCTAssertFalse(IPv4Validation.isValidIPv4("abc.def.ghi.jkl"))
    }

    func testSubnetMaskAndCIDRConversion() {
        XCTAssertEqual(IPv4Validation.prefixLength(fromMask: "255.255.255.0"), 24)
        XCTAssertEqual(IPv4Validation.prefixLength(fromMask: "255.255.255.252"), 30)
        XCTAssertEqual(IPv4Validation.prefixLength(fromMask: "0.0.0.0"), 0)
        XCTAssertEqual(IPv4Validation.prefixLength(fromMask: "255.255.255.255"), 32)
        XCTAssertNil(IPv4Validation.prefixLength(fromMask: "255.0.255.0"))

        XCTAssertEqual(IPv4Validation.mask(fromPrefixLength: 24), "255.255.255.0")
        XCTAssertEqual(IPv4Validation.mask(fromPrefixLength: 16), "255.255.0.0")
        XCTAssertNil(IPv4Validation.mask(fromPrefixLength: 33))

        XCTAssertTrue(IPv4Validation.isValidCIDR("10.20.0.0/16"))
        XCTAssertFalse(IPv4Validation.isValidCIDR("10.20.0.0/33"))
        XCTAssertFalse(IPv4Validation.isValidCIDR("10.20.0.0"))
    }

    func testQuickIPv4InputParsing() {
        switch IPv4Validation.parseQuickIPv4Input("192.168.50.10", fallbackMask: "255.255.255.0") {
        case .success(let parsed):
            XCTAssertEqual(parsed.address, "192.168.50.10")
            XCTAssertEqual(parsed.subnetMask, "255.255.255.0")
        case .failure(let error):
            XCTFail("Unexpected failure: \(error)")
        }

        switch IPv4Validation.parseQuickIPv4Input("10.20.30.40/16", fallbackMask: "255.255.255.0") {
        case .success(let parsed):
            XCTAssertEqual(parsed.address, "10.20.30.40")
            XCTAssertEqual(parsed.subnetMask, "255.255.0.0")
        case .failure(let error):
            XCTFail("Unexpected failure: \(error)")
        }

        switch IPv4Validation.parseQuickIPv4Input("172.16.0.5 255.255.255.252") {
        case .success(let parsed):
            XCTAssertEqual(parsed.address, "172.16.0.5")
            XCTAssertEqual(parsed.subnetMask, "255.255.255.252")
        case .failure(let error):
            XCTFail("Unexpected failure: \(error)")
        }

        if case .failure(let err) = IPv4Validation.parseQuickIPv4Input("999.1.1.1") {
            XCTAssertEqual(err, .invalidIP("999.1.1.1"))
        } else {
            XCTFail("Expected invalidIP failure")
        }

        if case .failure(let err) = IPv4Validation.parseQuickIPv4Input("10.0.0.1/33") {
            XCTAssertEqual(err, .invalidCIDR("10.0.0.1/33"))
        } else {
            XCTFail("Expected invalidCIDR failure")
        }

        if case .failure(let err) = IPv4Validation.parseQuickIPv4Input("10.0.0.1 255.0.255.0") {
            XCTAssertEqual(err, .invalidMask("255.0.255.0"))
        } else {
            XCTFail("Expected invalidMask failure")
        }
    }

    func testMockNetworkServiceInitialSnapshotAndProfileSwitch() async throws {
        let service = MockNetworkService()
        let initial = try await service.fetchSnapshot()

        XCTAssertEqual(initial.interfaces.count, 4)
        XCTAssertEqual(initial.locations.count, 3)
        XCTAssertEqual(initial.profiles.count, 4)

        let wifiBefore = try XCTUnwrap(initial.wifiInterface)
        let extBefore = try XCTUnwrap(initial.interfaces.first(where: { $0.bsdName == "en7" }))
        XCTAssertEqual(extBefore.ipv4.addresses.count, 3)

        let plcProfile = try XCTUnwrap(initial.profiles.first(where: { $0.name.contains("PLC") }))
        let afterPLC = try await service.applyDeviceProfile(plcProfile.id, toInterfaceID: extBefore.id)

        let wifiAfter = try XCTUnwrap(afterPLC.wifiInterface)
        let extAfter = try XCTUnwrap(afterPLC.interfaces.first(where: { $0.bsdName == "en7" }))
        XCTAssertEqual(wifiAfter.ipv4, wifiBefore.ipv4)
        XCTAssertEqual(extAfter.activeProfileID, plcProfile.id)
        XCTAssertEqual(extAfter.ipv4.addresses.map(\.address), ["192.168.0.50", "192.168.250.50", "169.254.1.50"])
        XCTAssertFalse(afterPLC.routes.contains(where: { $0.managedByNetSet && $0.interfaceName == "en7" }))
    }

    func testMockNetworkServiceAliasIPAndPrimaryPromotion() async throws {
        let service = MockNetworkService()
        let extra = IPv4AddressEntry(address: "192.168.99.10", subnetMask: "255.255.255.0", label: "临时测试")
        let afterAdd = try await service.addAliasIP(extra, toInterfaceID: "en7")
        let en7 = try XCTUnwrap(afterAdd.interfaces.first(where: { $0.id == "en7" }))
        XCTAssertEqual(en7.ipv4.addresses.count, 4)

        let addedID = try XCTUnwrap(en7.ipv4.addresses.first(where: { $0.address == "192.168.99.10" })?.id)
        let afterPrimary = try await service.setPrimaryIP(entryID: addedID, onInterfaceID: "en7")
        let en7Primary = try XCTUnwrap(afterPrimary.interfaces.first(where: { $0.id == "en7" }))
        XCTAssertEqual(en7Primary.ipv4.primaryAddress?.address, "192.168.99.10")

        let afterRemove = try await service.removeIP(entryID: addedID, fromInterfaceID: "en7")
        let en7Removed = try XCTUnwrap(afterRemove.interfaces.first(where: { $0.id == "en7" }))
        XCTAssertEqual(en7Removed.ipv4.addresses.count, 3)
        XCTAssertTrue(en7Removed.ipv4.addresses.contains(where: \.isPrimary))
    }

    func testMockNetworkServiceLocationsAndPlugToggle() async throws {
        let service = MockNetworkService()
        let created = try await service.createLocation(name: "现场调试")
        let newLoc = try XCTUnwrap(created.locations.first(where: { $0.name == "现场调试" }))
        let switched = try await service.switchLocation(to: newLoc.id)
        XCTAssertEqual(switched.activeLocationID, newLoc.id)

        do {
            _ = try await service.deleteLocation(id: newLoc.id)
            XCTFail("Expected cannotDeleteActiveLocation error")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .cannotDeleteActiveLocation)
        }

        let switchedBack = try await service.switchLocation(to: "loc-auto")
        XCTAssertEqual(switchedBack.activeLocationID, "loc-auto")
        let deleted = try await service.deleteLocation(id: newLoc.id)
        XCTAssertFalse(deleted.locations.contains(where: { $0.id == newLoc.id }))

        let unplugged = try await service.simulateExternalNICPlugToggle(interfaceID: "en7")
        XCTAssertEqual(unplugged.interfaces.first(where: { $0.id == "en7" })?.linkStatus, .disconnected)
        XCTAssertTrue(unplugged.interfaces.first(where: { $0.id == "en7" })?.ipv4.addresses.isEmpty == true)

        let replugged = try await service.simulateExternalNICPlugToggle(interfaceID: "en7")
        XCTAssertEqual(replugged.interfaces.first(where: { $0.id == "en7" })?.linkStatus, .connected)
        XCTAssertEqual(replugged.interfaces.first(where: { $0.id == "en7" })?.ipv4.addresses.count, 3)
    }

    func testMockNetworkServiceResetToDHCP() async throws {
        let service = MockNetworkService()
        let afterReset = try await service.resetInterfaceToDHCP(interfaceID: "en7")
        let en7 = try XCTUnwrap(afterReset.interfaces.first(where: { $0.id == "en7" }))
        XCTAssertEqual(en7.ipv4.mode, .dhcp)
        XCTAssertNil(en7.activeProfileID)
        XCTAssertFalse(afterReset.routes.contains(where: { $0.managedByNetSet && $0.interfaceName == "en7" }))
    }
}
