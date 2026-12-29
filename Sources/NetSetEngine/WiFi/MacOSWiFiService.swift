import AppKit
import CoreLocation
import CoreWLAN
import Foundation
import NetSetCore

public final class MacOSWiFiService: WiFiServiceProtocol, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.netset.wifi.corewlan", qos: .userInitiated)
    private let interfaceName: String?

    public init(interfaceName: String? = nil) {
        self.interfaceName = interfaceName
    }

    // MARK: - WiFiServiceProtocol

    public func fetchStatus() async -> WiFiStatusSnapshot {
        let hardware = (try? await runOnWLANQueue { [interfaceName] in
            MacOSWiFiService.captureHardwareSnapshot(interfaceName: interfaceName)
        }) ?? WiFiStatusSnapshot(interfaceName: interfaceName ?? "en0")
        var snapshot = hardware
        snapshot.locationAuthorization = await MainActor.run { LocationAuthHelper.currentAuthorization() }
        return snapshot
    }

    public func scanNetworks(forceRefresh: Bool) async throws -> [WiFiNetworkSummary] {
        try await runOnWLANQueue { [interfaceName] in
            guard let iface = MacOSWiFiService.resolveInterface(interfaceName: interfaceName) else {
                throw WiFiServiceError.interfaceUnavailable
            }
            guard iface.powerOn() else {
                throw WiFiServiceError.wifiPoweredOff
            }

            let scanned: [CWNetwork]
            if !forceRefresh, let cached = iface.cachedScanResults(), !cached.isEmpty {
                scanned = Array(cached)
            } else {
                do {
                    scanned = Array(try iface.scanForNetworks(withName: nil))
                } catch {
                    throw WiFiServiceError.scanFailed(error.localizedDescription)
                }
            }

            let raw = scanned.map { MacOSWiFiService.rawNetwork(from: $0) }
            let savedSSIDs = MacOSWiFiService.readPreferredNetworks(bsdName: iface.interfaceName)
            return MacOSWiFiService.aggregateScannedNetworks(raw, savedSSIDs: savedSSIDs, currentSSID: iface.ssid())
        }
    }

    public func connect(ssid: String, password: String?) async throws -> WiFiStatusSnapshot {
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSSID.isEmpty else {
            throw WiFiServiceError.networkNotFound(ssid)
        }
        try await runOnWLANQueue { [interfaceName, trimmedSSID] in
            guard let iface = MacOSWiFiService.resolveInterface(interfaceName: interfaceName) else {
                throw WiFiServiceError.interfaceUnavailable
            }
            guard iface.powerOn() else {
                throw WiFiServiceError.wifiPoweredOff
            }
            guard let bsdName = iface.interfaceName, !bsdName.isEmpty else {
                throw WiFiServiceError.interfaceUnavailable
            }

            let savedSSIDs = MacOSWiFiService.readPreferredNetworks(bsdName: bsdName)
            let candidates: [CWNetwork]
            do {
                candidates = Array(try iface.scanForNetworks(withName: trimmedSSID))
            } catch {
                throw WiFiServiceError.scanFailed(error.localizedDescription)
            }
            let best = candidates.max(by: MacOSWiFiService.networkPriority)

            if let suppliedPassword = password, !suppliedPassword.isEmpty {
                if let best {
                    do {
                        try iface.associate(to: best, password: suppliedPassword)
                    } catch {
                        throw WiFiServiceError.associationFailed(error.localizedDescription)
                    }
                } else {
                    let result = MacOSWiFiService.runNetworkSetup(
                        arguments: ["-setairportnetwork", bsdName, trimmedSSID, suppliedPassword]
                    )
                    try MacOSWiFiService.throwOnNetworkSetupFailure(result, ssid: trimmedSSID)
                }
            } else {
                let candidateSecurity = best.map { MacOSWiFiService.mapNetworkSecurity($0) }
                if let best, candidateSecurity == .open {
                    do {
                        try iface.associate(to: best, password: nil)
                    } catch {
                        throw WiFiServiceError.associationFailed(error.localizedDescription)
                    }
                } else if candidateSecurity == .enterprise, !savedSSIDs.contains(trimmedSSID) {
                    throw WiFiServiceError.enterpriseUnsupportedInApp(trimmedSSID)
                } else if savedSSIDs.contains(trimmedSSID) {
                    let result = MacOSWiFiService.runNetworkSetup(
                        arguments: ["-setairportnetwork", bsdName, trimmedSSID]
                    )
                    try MacOSWiFiService.throwOnNetworkSetupFailure(result, ssid: trimmedSSID)
                } else {
                    throw WiFiServiceError.passwordRequired(trimmedSSID)
                }
            }
        }
        return await fetchStatus()
    }

    public func setPower(_ on: Bool) async throws -> WiFiStatusSnapshot {
        try await runOnWLANQueue { [interfaceName] in
            guard let iface = MacOSWiFiService.resolveInterface(interfaceName: interfaceName) else {
                throw WiFiServiceError.interfaceUnavailable
            }
            do {
                try iface.setPower(on)
            } catch {
                throw WiFiServiceError.powerToggleFailed(error.localizedDescription)
            }
        }
        return await fetchStatus()
    }

    @MainActor
    public func requestLocationAuthorization() {
        LocationAuthHelper.shared.requestAuthorization()
    }

    @MainActor
    public func openLocationPrivacySettings() {
        LocationAuthHelper.shared.openPrivacyPanel()
    }

    // MARK: - CoreWLAN access

    /// Serializes every CoreWLAN call onto one dedicated queue; CoreWLAN is not documented as thread safe.
    private func runOnWLANQueue<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func resolveInterface(interfaceName: String?) -> CWInterface? {
        let client = CWWiFiClient.shared()
        if let interfaceName, !interfaceName.isEmpty {
            return client.interface(withName: interfaceName)
        }
        return client.interface()
    }

    private static func captureHardwareSnapshot(interfaceName: String?) -> WiFiStatusSnapshot {
        guard let iface = resolveInterface(interfaceName: interfaceName) else {
            return WiFiStatusSnapshot(interfaceName: interfaceName ?? "en0")
        }

        let powerOn = iface.powerOn()
        let serviceActive = iface.serviceActive()
        let observedSSID = iface.ssid().flatMap { $0.isEmpty ? nil : $0 }
        let observedRSSI = iface.rssiValue()
        let observedNoise = iface.noiseMeasurement()
        let observedTransmitRate = iface.transmitRate()
        let channel = iface.wlanChannel()

        let rssi: Int? = observedRSSI == 0 ? nil : observedRSSI
        let noise: Int? = observedNoise == 0 ? nil : observedNoise
        let transmitRate: Double? = observedTransmitRate > 0 ? observedTransmitRate : nil
        let channelNumber: Int? = channel.flatMap { $0.channelNumber > 0 ? $0.channelNumber : nil }

        let isConnected = powerOn
            && (serviceActive
                || ((rssi ?? 0) < 0 && (transmitRate ?? 0) > 0)
                || !(observedSSID ?? "").isEmpty)

        return WiFiStatusSnapshot(
            interfaceName: iface.interfaceName ?? (interfaceName ?? "en0"),
            isPowerOn: powerOn,
            isConnected: isConnected,
            ssid: observedSSID,
            bssid: iface.bssid(),
            rssi: rssi,
            noise: noise,
            transmitRateMbps: transmitRate,
            phyMode: mapPHYMode(iface.activePHYMode()),
            channelNumber: channelNumber,
            channelBand: channel.map { mapChannelBand($0.channelBand) } ?? .unknown,
            channelWidthMHz: channel.flatMap { mapChannelWidth($0.channelWidth) },
            security: mapSecurityKind(iface.security()),
            countryCode: iface.countryCode(),
            savedSSIDs: readPreferredNetworks(bsdName: iface.interfaceName),
            locationAuthorization: .notDetermined,
            updatedAt: Date()
        )
    }

    // MARK: - Preferred networks (networksetup)

    internal struct NetworkSetupResult: Equatable, Sendable {
        internal let exitStatus: Int32
        internal let standardOutput: String
        internal let standardError: String

        internal var combinedOutput: String {
            standardOutput + "\n" + standardError
        }
    }

    /// Parses `networksetup -listpreferredwirelessnetworks` output: skips the localized
    /// header line (or the first line ending with a colon), trims tabs/whitespace, drops empty lines.
    internal static func parsePreferredNetworksOutput(_ output: String) -> [String] {
        var networks: [String] = []
        var isFirstContentLine = true
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if isFirstContentLine {
                isFirstContentLine = false
                if line.hasPrefix("Preferred networks on") || line.hasSuffix(":") {
                    continue
                }
            }
            networks.append(line)
        }
        return networks
    }

    private static func readPreferredNetworks(bsdName: String?) -> [String] {
        guard let bsdName, !bsdName.isEmpty else { return [] }
        let result = runNetworkSetup(arguments: ["-listpreferredwirelessnetworks", bsdName])
        guard result.exitStatus == 0 else { return [] }
        return parsePreferredNetworksOutput(result.standardOutput)
    }

    private static func runNetworkSetup(arguments: [String]) -> NetworkSetupResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return NetworkSetupResult(exitStatus: -1, standardOutput: "", standardError: error.localizedDescription)
        }
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return NetworkSetupResult(
            exitStatus: process.terminationStatus,
            standardOutput: String(data: stdoutData, encoding: .utf8) ?? "",
            standardError: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }

    private static func throwOnNetworkSetupFailure(_ result: NetworkSetupResult, ssid: String) throws {
        let lowered = result.combinedOutput.lowercased()
        if lowered.contains("password") || lowered.contains("failed to join") {
            throw WiFiServiceError.passwordRequired(ssid)
        }
        if lowered.contains("could not find") {
            throw WiFiServiceError.associationFailed(describeNetworkSetupFailure(result))
        }
        if result.exitStatus != 0 {
            throw WiFiServiceError.associationFailed(describeNetworkSetupFailure(result))
        }
    }

    private static func describeNetworkSetupFailure(_ result: NetworkSetupResult) -> String {
        let message = result.combinedOutput
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "; ")
        return message.isEmpty ? "networksetup 退出码 \(result.exitStatus)" : message
    }

    // MARK: - Scanned network aggregation

    internal struct RawScannedNetwork: Equatable, Sendable {
        internal var ssid: String
        internal var bssid: String?
        internal var rssi: Int
        internal var noise: Int?
        internal var channelNumber: Int?
        internal var channelBand: WiFiChannelBand
        internal var channelWidthMHz: Int?
        internal var security: WiFiSecurityKind

        internal init(
            ssid: String,
            bssid: String? = nil,
            rssi: Int,
            noise: Int? = nil,
            channelNumber: Int? = nil,
            channelBand: WiFiChannelBand = .unknown,
            channelWidthMHz: Int? = nil,
            security: WiFiSecurityKind = .unknown
        ) {
            self.ssid = ssid
            self.bssid = bssid
            self.rssi = rssi
            self.noise = noise
            self.channelNumber = channelNumber
            self.channelBand = channelBand
            self.channelWidthMHz = channelWidthMHz
            self.security = security
        }
    }

    /// Groups raw AP records by SSID, keeps the strongest AP (tie-break preferring 6 GHz > 5 GHz > 2.4 GHz),
    /// and sorts: current first, then saved, then strongest RSSI, then alphabetical SSID.
    internal static func aggregateScannedNetworks(
        _ raw: [RawScannedNetwork],
        savedSSIDs: [String],
        currentSSID: String?
    ) -> [WiFiNetworkSummary] {
        let savedSet = Set(savedSSIDs)

        struct Group {
            var best: RawScannedNetwork
            var apCount: Int
        }
        var groups: [String: Group] = [:]

        for original in raw {
            let ssid = original.ssid.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ssid.isEmpty else { continue }
            var entry = original
            entry.ssid = ssid

            if var group = groups[ssid] {
                if entry.rssi > group.best.rssi
                    || (entry.rssi == group.best.rssi && bandRank(entry.channelBand) > bandRank(group.best.channelBand)) {
                    group.best = entry
                }
                group.apCount += 1
                groups[ssid] = group
            } else {
                groups[ssid] = Group(best: entry, apCount: 1)
            }
        }

        let summaries = groups.values.map { group in
            WiFiNetworkSummary(
                ssid: group.best.ssid,
                bestBSSID: group.best.bssid,
                rssi: group.best.rssi,
                noise: group.best.noise,
                channelNumber: group.best.channelNumber,
                channelBand: group.best.channelBand,
                channelWidthMHz: group.best.channelWidthMHz,
                security: group.best.security,
                isSaved: savedSet.contains(group.best.ssid),
                isCurrent: group.best.ssid == currentSSID,
                apCount: group.apCount
            )
        }
        return summaries.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isSaved != rhs.isSaved { return lhs.isSaved }
            if lhs.rssi != rhs.rssi { return lhs.rssi > rhs.rssi }
            return lhs.ssid < rhs.ssid
        }
    }

    private static func bandRank(_ band: WiFiChannelBand) -> Int {
        switch band {
        case .band6GHz: return 3
        case .band5GHz: return 2
        case .band2GHz: return 1
        case .unknown: return 0
        }
    }

    /// Strongest RSSI wins; ties prefer the higher band so dual-band SSIDs report the faster AP.
    private static func networkPriority(_ lhs: CWNetwork, _ rhs: CWNetwork) -> Bool {
        if lhs.rssiValue != rhs.rssiValue {
            return lhs.rssiValue < rhs.rssiValue
        }
        let lhsRank = bandRank(mapChannelBand(lhs.wlanChannel?.channelBand ?? .bandUnknown))
        let rhsRank = bandRank(mapChannelBand(rhs.wlanChannel?.channelBand ?? .bandUnknown))
        return lhsRank < rhsRank
    }

    private static func rawNetwork(from network: CWNetwork) -> RawScannedNetwork {
        let channel = network.wlanChannel
        let observedNoise = network.noiseMeasurement
        return RawScannedNetwork(
            ssid: network.ssid ?? "",
            bssid: network.bssid,
            rssi: network.rssiValue,
            noise: observedNoise == 0 ? nil : observedNoise,
            channelNumber: channel.flatMap { $0.channelNumber > 0 ? $0.channelNumber : nil },
            channelBand: channel.map { mapChannelBand($0.channelBand) } ?? .unknown,
            channelWidthMHz: channel.flatMap { mapChannelWidth($0.channelWidth) },
            security: mapNetworkSecurity(network)
        )
    }

    /// CWNetwork exposes per-BSS security capabilities through `supportsSecurity(_:)`; evaluate in priority order.
    internal static func mapNetworkSecurity(_ network: CWNetwork) -> WiFiSecurityKind {
        let priorities: [(security: CWSecurity, kind: WiFiSecurityKind)] = [
            (.wpa3Personal, .wpa3Personal),
            (.wpa3Transition, .wpa2Wpa3Transition),
            (.wpa3Enterprise, .enterprise),
            (.wpa2Enterprise, .enterprise),
            (.wpaEnterprise, .enterprise),
            (.wpa2Personal, .wpa2Personal),
            (.wpaPersonal, .wpaPersonal),
            (.WEP, .wep),
            (.none, .open)
        ]
        for candidate in priorities where network.supportsSecurity(candidate.security) {
            return candidate.kind
        }
        return .unknown
    }

    // MARK: - Enum mapping helpers

    internal static func mapPHYMode(_ mode: CWPHYMode) -> String? {
        switch mode {
        case .mode11a: return "802.11a"
        case .mode11b: return "802.11b"
        case .mode11g: return "802.11g"
        case .mode11n: return "802.11n (Wi-Fi 4)"
        case .mode11ac: return "802.11ac (Wi-Fi 5)"
        case .mode11ax: return "802.11ax (Wi-Fi 6)"
        case .modeNone: return nil
        @unknown default: return nil
        }
    }

    internal static func mapChannelBand(_ band: CWChannelBand) -> WiFiChannelBand {
        switch band {
        case .band2GHz: return .band2GHz
        case .band5GHz: return .band5GHz
        case .band6GHz: return .band6GHz
        case .bandUnknown: return .unknown
        @unknown default: return .unknown
        }
    }

    internal static func mapChannelWidth(_ width: CWChannelWidth) -> Int? {
        switch width {
        case .width20MHz: return 20
        case .width40MHz: return 40
        case .width80MHz: return 80
        case .width160MHz: return 160
        case .widthUnknown: return nil
        @unknown default: return nil
        }
    }

    internal static func mapSecurityKind(_ security: CWSecurity) -> WiFiSecurityKind {
        switch security {
        case .none, .OWE, .oweTransition: return .open
        case .WEP: return .wep
        case .dynamicWEP: return .enterprise
        case .wpaPersonal: return .wpaPersonal
        case .wpaPersonalMixed, .wpa2Personal, .personal: return .wpa2Personal
        case .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .enterprise, .wpa3Enterprise:
            return .enterprise
        case .wpa3Personal: return .wpa3Personal
        case .wpa3Transition: return .wpa2Wpa3Transition
        case .unknown: return .unknown
        @unknown default: return .unknown
        }
    }
}

// MARK: - Location Services

/// Retained on the main actor so `CLLocationManager` is only ever instantiated here —
/// reading `authorizationStatus` never prompts, and `requestWhenInUseAuthorization()`
/// is called solely from explicit user actions, never from `fetchStatus()`.
@MainActor
private final class LocationAuthHelper: NSObject, CLLocationManagerDelegate {
    static let shared = LocationAuthHelper()

    private var manager: CLLocationManager?

    private override init() {
        super.init()
    }

    static func currentAuthorization() -> WiFiLocationAuthorization {
        mapAuthorization(CLLocationManager().authorizationStatus)
    }

    static func mapAuthorization(_ status: CLAuthorizationStatus) -> WiFiLocationAuthorization {
        switch status {
        case .authorizedAlways, .authorized:
            return .authorized
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .notDetermined
        }
    }

    func requestAuthorization() {
        let activeManager: CLLocationManager
        if let manager {
            activeManager = manager
        } else {
            let newManager = CLLocationManager()
            newManager.delegate = self
            manager = newManager
            activeManager = newManager
        }
        activeManager.requestWhenInUseAuthorization()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Authorization changes are surfaced through the next fetchStatus(); nothing to observe here.
    }

    func openPrivacyPanel() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") else { return }
        NSWorkspace.shared.open(url)
    }
}
