import Foundation
import NetSetCore

public actor MockWiFiService: WiFiServiceProtocol {
    private var snapshot: WiFiStatusSnapshot
    private var networks: [WiFiNetworkSummary]

    public init() {
        self.snapshot = WiFiStatusSnapshot(
            interfaceName: "en0",
            isPowerOn: true,
            isConnected: true,
            ssid: "Office-5G-Lab",
            bssid: "00:74:9c:96:6e:0d",
            rssi: -44,
            noise: -95,
            transmitRateMbps: 866,
            phyMode: "802.11ax (Wi-Fi 6)",
            channelNumber: 149,
            channelBand: .band5GHz,
            channelWidthMHz: 80,
            security: .wpa2Wpa3Transition,
            countryCode: "CN",
            savedSSIDs: ["Office-5G-Lab", "Lab-Guest-2.4G", "Phone-Hotspot"],
            locationAuthorization: .authorized
        )
        self.networks = MockWiFiService.makeDefaultNetworks()
    }

    // MARK: - WiFiServiceProtocol

    public func fetchStatus() async -> WiFiStatusSnapshot {
        snapshot
    }

    public func scanNetworks(forceRefresh: Bool) async throws -> [WiFiNetworkSummary] {
        guard snapshot.isPowerOn else {
            throw WiFiServiceError.wifiPoweredOff
        }
        var summaries = networks
        for index in summaries.indices {
            summaries[index].isCurrent = summaries[index].ssid == snapshot.ssid
            summaries[index].isSaved = snapshot.savedSSIDs.contains(summaries[index].ssid)
        }
        return summaries.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isSaved != rhs.isSaved { return lhs.isSaved }
            if lhs.rssi != rhs.rssi { return lhs.rssi > rhs.rssi }
            return lhs.ssid < rhs.ssid
        }
    }

    public func connect(ssid: String, password: String?) async throws -> WiFiStatusSnapshot {
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSSID.isEmpty else {
            throw WiFiServiceError.networkNotFound(ssid)
        }
        guard snapshot.isPowerOn else {
            throw WiFiServiceError.wifiPoweredOff
        }
        guard let target = networks.first(where: { $0.ssid == trimmedSSID }) else {
            throw WiFiServiceError.networkNotFound(trimmedSSID)
        }

        let isSaved = snapshot.savedSSIDs.contains(trimmedSSID)
        if target.security.isEnterprise && !isSaved {
            throw WiFiServiceError.enterpriseUnsupportedInApp(trimmedSSID)
        }
        let hasSuppliedPassword = !(password ?? "").isEmpty
        if !hasSuppliedPassword && !isSaved && target.security.requiresPassword {
            throw WiFiServiceError.passwordRequired(trimmedSSID)
        }

        snapshot.isConnected = true
        snapshot.ssid = target.ssid
        snapshot.bssid = target.bestBSSID
        snapshot.rssi = target.rssi
        snapshot.noise = target.noise
        snapshot.transmitRateMbps = target.channelBand == .band2GHz ? 144 : 866
        snapshot.phyMode = "802.11ax (Wi-Fi 6)"
        snapshot.channelNumber = target.channelNumber
        snapshot.channelBand = target.channelBand
        snapshot.channelWidthMHz = target.channelWidthMHz
        snapshot.security = target.security
        if !snapshot.savedSSIDs.contains(trimmedSSID) {
            snapshot.savedSSIDs.append(trimmedSSID)
        }
        snapshot.updatedAt = Date()
        return snapshot
    }

    public func setPower(_ on: Bool) async throws -> WiFiStatusSnapshot {
        snapshot.isPowerOn = on
        if !on {
            snapshot.isConnected = false
            snapshot.ssid = nil
            snapshot.bssid = nil
            snapshot.rssi = nil
            snapshot.noise = nil
            snapshot.transmitRateMbps = nil
        }
        snapshot.updatedAt = Date()
        return snapshot
    }

    nonisolated public func requestLocationAuthorization() {}

    nonisolated public func openLocationPrivacySettings() {}

    // MARK: - Demo data

    private static func makeDefaultNetworks() -> [WiFiNetworkSummary] {
        [
            WiFiNetworkSummary(
                ssid: "Office-5G-Lab",
                bestBSSID: "00:74:9c:96:6e:0d",
                rssi: -44,
                noise: -95,
                channelNumber: 149,
                channelBand: .band5GHz,
                channelWidthMHz: 80,
                security: .wpa2Wpa3Transition,
                isSaved: true,
                isCurrent: true,
                apCount: 3
            ),
            WiFiNetworkSummary(
                ssid: "Phone-Hotspot",
                bestBSSID: "9a:21:7d:44:10:a2",
                rssi: -52,
                noise: -92,
                channelNumber: 36,
                channelBand: .band5GHz,
                channelWidthMHz: 80,
                security: .wpa3Personal,
                isSaved: true,
                isCurrent: false,
                apCount: 1
            ),
            WiFiNetworkSummary(
                ssid: "Lab-Guest-2.4G",
                bestBSSID: "0a:11:2f:83:7b:e4",
                rssi: -58,
                noise: -90,
                channelNumber: 6,
                channelBand: .band2GHz,
                channelWidthMHz: 20,
                security: .wpa2Personal,
                isSaved: true,
                isCurrent: false,
                apCount: 2
            ),
            WiFiNetworkSummary(
                ssid: "Corp-Secure-8021X",
                bestBSSID: "b8:be:f4:02:5c:11",
                rssi: -69,
                noise: -94,
                channelNumber: 52,
                channelBand: .band5GHz,
                channelWidthMHz: 80,
                security: .enterprise,
                isSaved: false,
                isCurrent: false,
                apCount: 2
            ),
            WiFiNetworkSummary(
                ssid: "MeetingRoom-5G",
                bestBSSID: "c4:04:15:6d:9a:70",
                rssi: -71,
                noise: -93,
                channelNumber: 40,
                channelBand: .band5GHz,
                channelWidthMHz: 80,
                security: .wpa2Personal,
                isSaved: false,
                isCurrent: false,
                apCount: 2
            ),
            WiFiNetworkSummary(
                ssid: "Factory-Debug-Open",
                bestBSSID: "e6:5f:01:33:c8:9b",
                rssi: -63,
                noise: -89,
                channelNumber: 11,
                channelBand: .band2GHz,
                channelWidthMHz: 20,
                security: .open,
                isSaved: false,
                isCurrent: false,
                apCount: 1
            )
        ]
    }
}
