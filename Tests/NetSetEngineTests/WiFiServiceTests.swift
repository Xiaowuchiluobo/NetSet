import Foundation
import NetSetCore
import XCTest

@testable import NetSetEngine

final class WiFiServiceTests: XCTestCase {

    // MARK: - WiFiSignalQuality

    func testSignalQualityFromRSSI() {
        XCTAssertEqual(WiFiSignalQuality.from(rssi: nil), .unavailable)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: 0), .unavailable)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: 20), .unavailable)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -1), .excellent)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -40), .excellent)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -55), .excellent)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -56), .good)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -67), .good)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -68), .fair)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -77), .fair)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -78), .weak)
        XCTAssertEqual(WiFiSignalQuality.from(rssi: -95), .weak)
    }

    func testSignalQualityBarsAndTitles() {
        XCTAssertEqual(WiFiSignalQuality.excellent.signalBars, 3)
        XCTAssertEqual(WiFiSignalQuality.good.signalBars, 3)
        XCTAssertEqual(WiFiSignalQuality.fair.signalBars, 2)
        XCTAssertEqual(WiFiSignalQuality.weak.signalBars, 1)
        XCTAssertEqual(WiFiSignalQuality.unavailable.signalBars, 0)
        XCTAssertEqual(WiFiSignalQuality.excellent.displayTitle, "极佳")
        XCTAssertEqual(WiFiSignalQuality.unavailable.displayTitle, "无信号")
    }

    // MARK: - WiFiStatusSnapshot computed properties

    func testSnapshotSNR() {
        var snapshot = WiFiStatusSnapshot(rssi: -44, noise: -95)
        XCTAssertEqual(snapshot.snr, 51)

        snapshot.rssi = nil
        XCTAssertNil(snapshot.snr)

        snapshot.rssi = -44
        snapshot.noise = 0
        XCTAssertNil(snapshot.snr)

        snapshot.noise = 40
        XCTAssertNil(snapshot.snr)
    }

    func testSnapshotSignalQualityRequiresConnection() {
        let disconnected = WiFiStatusSnapshot(isConnected: false, rssi: -40)
        XCTAssertEqual(disconnected.signalQuality, .unavailable)

        let connected = WiFiStatusSnapshot(isConnected: true, rssi: -40)
        XCTAssertEqual(connected.signalQuality, .excellent)
    }

    func testSnapshotChannelSummary() {
        var snapshot = WiFiStatusSnapshot(channelNumber: 149, channelBand: .band5GHz, channelWidthMHz: 80)
        XCTAssertEqual(snapshot.channelSummary, "Ch 149 · 5 GHz · 80 MHz")

        snapshot.channelBand = .unknown
        XCTAssertEqual(snapshot.channelSummary, "Ch 149 · 80 MHz")

        snapshot.channelWidthMHz = nil
        XCTAssertEqual(snapshot.channelSummary, "Ch 149")

        snapshot.channelNumber = nil
        XCTAssertNil(snapshot.channelSummary)

        snapshot.channelNumber = 0
        XCTAssertNil(snapshot.channelSummary)
    }

    func testSnapshotFormattedTransmitRate() {
        var snapshot = WiFiStatusSnapshot(transmitRateMbps: 866)
        XCTAssertEqual(snapshot.formattedTransmitRate, "866 Mbps")

        snapshot.transmitRateMbps = 234.5
        XCTAssertEqual(snapshot.formattedTransmitRate, "234.5 Mbps")

        snapshot.transmitRateMbps = 0
        XCTAssertNil(snapshot.formattedTransmitRate)

        snapshot.transmitRateMbps = -3
        XCTAssertNil(snapshot.formattedTransmitRate)

        snapshot.transmitRateMbps = nil
        XCTAssertNil(snapshot.formattedTransmitRate)
    }

    func testSnapshotSSIDRedactionByLocationPrivacy() {
        var snapshot = WiFiStatusSnapshot(isConnected: true, locationAuthorization: .denied)
        XCTAssertTrue(snapshot.isSSIDRedactedByLocationPrivacy)

        snapshot.ssid = ""
        XCTAssertTrue(snapshot.isSSIDRedactedByLocationPrivacy)

        snapshot.ssid = "Office-5G-Lab"
        XCTAssertFalse(snapshot.isSSIDRedactedByLocationPrivacy)

        snapshot.ssid = nil
        snapshot.locationAuthorization = .authorized
        XCTAssertFalse(snapshot.isSSIDRedactedByLocationPrivacy)

        snapshot.locationAuthorization = .denied
        snapshot.isConnected = false
        XCTAssertFalse(snapshot.isSSIDRedactedByLocationPrivacy)
    }

    func testChannelBandCompactLabels() {
        XCTAssertEqual(WiFiChannelBand.band2GHz.compactLabel, "2.4G")
        XCTAssertEqual(WiFiChannelBand.band5GHz.compactLabel, "5G")
        XCTAssertEqual(WiFiChannelBand.band6GHz.compactLabel, "6G")
        XCTAssertEqual(WiFiChannelBand.unknown.compactLabel, "—")
        XCTAssertEqual(WiFiChannelBand.band5GHz.rawValue, "5 GHz")
    }

    func testSecurityKindMetadata() {
        XCTAssertFalse(WiFiSecurityKind.open.requiresPassword)
        XCTAssertFalse(WiFiSecurityKind.unknown.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.wep.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.wpa2Personal.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.wpa3Personal.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.wpa2Wpa3Transition.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.wpaPersonal.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.enterprise.requiresPassword)
        XCTAssertTrue(WiFiSecurityKind.enterprise.isEnterprise)
        XCTAssertFalse(WiFiSecurityKind.wpa3Personal.isEnterprise)
        XCTAssertEqual(WiFiSecurityKind.open.displayTitle, "开放网络")
        XCTAssertEqual(WiFiSecurityKind.enterprise.displayTitle, "企业认证 (802.1X)")
    }

    // MARK: - parsePreferredNetworksOutput

    func testParsePreferredNetworksOutputStandardOutput() {
        let output = """
        Preferred networks on en0:

        \tOffice-5G-Lab
        \tLab-Guest-2.4G
        \tPhone-Hotspot
        """
        XCTAssertEqual(
            MacOSWiFiService.parsePreferredNetworksOutput(output),
            ["Office-5G-Lab", "Lab-Guest-2.4G", "Phone-Hotspot"]
        )
    }

    func testParsePreferredNetworksOutputCJKNamesAndSpaces() {
        let output = """
        Preferred networks on en0:

        \t公司 Wi-Fi 5G
        \t  spaced name  
        \tHome
        """
        XCTAssertEqual(
            MacOSWiFiService.parsePreferredNetworksOutput(output),
            ["公司 Wi-Fi 5G", "spaced name", "Home"]
        )
    }

    func testParsePreferredNetworksOutputEmptyList() {
        XCTAssertEqual(MacOSWiFiService.parsePreferredNetworksOutput("Preferred networks on en0:\n\n"), [])
        XCTAssertEqual(MacOSWiFiService.parsePreferredNetworksOutput(""), [])
        XCTAssertEqual(MacOSWiFiService.parsePreferredNetworksOutput("\n\n\n"), [])
    }

    // MARK: - aggregateScannedNetworks

    private func makeRaw(
        _ ssid: String,
        bssid: String? = nil,
        rssi: Int,
        channelNumber: Int? = nil,
        channelBand: WiFiChannelBand = .unknown,
        channelWidthMHz: Int? = nil,
        security: WiFiSecurityKind = .unknown
    ) -> MacOSWiFiService.RawScannedNetwork {
        MacOSWiFiService.RawScannedNetwork(
            ssid: ssid,
            bssid: bssid,
            rssi: rssi,
            channelNumber: channelNumber,
            channelBand: channelBand,
            channelWidthMHz: channelWidthMHz,
            security: security
        )
    }

    func testAggregateDeduplicatesBySSIDAndTracksAPCount() {
        let raw = [
            makeRaw("Office", bssid: "aa:aa:aa:aa:aa:01", rssi: -60, channelNumber: 36, channelBand: .band5GHz, channelWidthMHz: 80, security: .wpa2Personal),
            makeRaw("Office", bssid: "aa:aa:aa:aa:aa:02", rssi: -48, channelNumber: 149, channelBand: .band5GHz, channelWidthMHz: 80, security: .wpa2Personal),
            makeRaw("Office", bssid: "aa:aa:aa:aa:aa:03", rssi: -48, channelNumber: 6, channelBand: .band2GHz, channelWidthMHz: 20, security: .wpa2Personal),
            makeRaw("Guest", bssid: "bb:bb:bb:bb:bb:01", rssi: -55, channelNumber: 6, channelBand: .band2GHz, channelWidthMHz: 20, security: .open),
            makeRaw("Home", bssid: "cc:cc:cc:cc:cc:01", rssi: -52, channelNumber: 5, channelBand: .band6GHz, channelWidthMHz: 80, security: .wpa3Personal)
        ]

        let result = MacOSWiFiService.aggregateScannedNetworks(raw, savedSSIDs: ["Home"], currentSSID: "Office")

        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result.map(\.ssid), ["Office", "Home", "Guest"])

        let office = result[0]
        XCTAssertTrue(office.isCurrent)
        XCTAssertFalse(office.isSaved)
        XCTAssertEqual(office.apCount, 3)
        XCTAssertEqual(office.rssi, -48)
        XCTAssertEqual(office.bestBSSID, "aa:aa:aa:aa:aa:02")
        XCTAssertEqual(office.channelNumber, 149)
        XCTAssertEqual(office.channelBand, .band5GHz)

        let home = result[1]
        XCTAssertTrue(home.isSaved)
        XCTAssertEqual(home.apCount, 1)
        XCTAssertEqual(home.channelBand, .band6GHz)
        XCTAssertTrue(home.signalQuality == .good || home.signalQuality == .excellent)

        let guest = result[2]
        XCTAssertFalse(guest.isSaved)
        XCTAssertFalse(guest.isCurrent)
        XCTAssertEqual(guest.security, .open)
    }

    func testAggregateTiePrefersHigherBand() {
        let raw = [
            makeRaw("Dual", bssid: "dd:aa:aa:aa:aa:01", rssi: -50, channelNumber: 6, channelBand: .band2GHz),
            makeRaw("Dual", bssid: "dd:aa:aa:aa:aa:02", rssi: -50, channelNumber: 149, channelBand: .band5GHz),
            makeRaw("Dual", bssid: "dd:aa:aa:aa:aa:03", rssi: -50, channelNumber: 5, channelBand: .band6GHz)
        ]

        let result = MacOSWiFiService.aggregateScannedNetworks(raw, savedSSIDs: [], currentSSID: nil)

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].apCount, 3)
        XCTAssertEqual(result[0].rssi, -50)
        XCTAssertEqual(result[0].channelBand, .band6GHz)
        XCTAssertEqual(result[0].bestBSSID, "dd:aa:aa:aa:aa:03")
    }

    func testAggregateSortingCurrentThenSavedThenRSSIThenAlphabetical() {
        let raw = [
            makeRaw("Zeta", rssi: -50, security: .wpa2Personal),
            makeRaw("Alpha", rssi: -50, security: .wpa2Personal),
            makeRaw("SavedWeak", rssi: -78, security: .wpa2Personal),
            makeRaw("UnsavedWeak", rssi: -80, security: .wpa2Personal)
        ]

        let result = MacOSWiFiService.aggregateScannedNetworks(
            raw,
            savedSSIDs: ["SavedWeak"],
            currentSSID: "Zeta"
        )

        XCTAssertEqual(result.map(\.ssid), ["Zeta", "SavedWeak", "Alpha", "UnsavedWeak"])
    }

    func testAggregateIgnoresBlankAndWhitespaceSSIDs() {
        let raw = [
            makeRaw("", rssi: -40),
            makeRaw("   ", rssi: -41),
            makeRaw("\t\n", rssi: -42),
            makeRaw("  Real  ", rssi: -43)
        ]

        let result = MacOSWiFiService.aggregateScannedNetworks(raw, savedSSIDs: [], currentSSID: nil)

        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].ssid, "Real")
    }

    // MARK: - Live smoke (read-only; never connects, toggles power, or requests authorization)

    func testLiveFetchStatusSmoke() async {
        let service = MacOSWiFiService()
        let snapshot = await service.fetchStatus()

        XCTAssertFalse(snapshot.interfaceName.isEmpty)
        XCTAssertTrue(abs(snapshot.updatedAt.timeIntervalSinceNow) < 5)

        if snapshot.isConnected {
            XCTAssertNotNil(snapshot.rssi)
        }
        if let rssi = snapshot.rssi, snapshot.isConnected {
            XCTAssertEqual(snapshot.signalQuality, WiFiSignalQuality.from(rssi: rssi))
        }

        do {
            let data = try JSONEncoder().encode(snapshot)
            let decoded = try JSONDecoder().decode(WiFiStatusSnapshot.self, from: data)
            XCTAssertEqual(decoded.ssid, snapshot.ssid)
            XCTAssertEqual(decoded.isPowerOn, snapshot.isPowerOn)
            XCTAssertEqual(decoded.locationAuthorization, snapshot.locationAuthorization)
        } catch {
            XCTFail("WiFiStatusSnapshot must round-trip through Codable: \(error)")
        }
    }
}
