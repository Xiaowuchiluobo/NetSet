import Foundation

public protocol WiFiServiceProtocol: Sendable {
    /// Returns the current Wi-Fi RF status, saved SSIDs, and Location Services status (fast, non-blocking).
    func fetchStatus() async -> WiFiStatusSnapshot

    /// Scans nearby Wi-Fi networks, deduplicated by SSID and sorted (current -> saved -> strongest RSSI).
    func scanNetworks(forceRefresh: Bool) async throws -> [WiFiNetworkSummary]

    /// Connects or switches to the specified SSID. Pass `nil` password for open or already-saved networks.
    func connect(ssid: String, password: String?) async throws -> WiFiStatusSnapshot

    /// Turns the Wi-Fi hardware power on or off.
    func setPower(_ on: Bool) async throws -> WiFiStatusSnapshot

    /// Triggers macOS Location Services authorization request (only called on explicit user action).
    @MainActor func requestLocationAuthorization()

    /// Opens macOS System Settings -> Privacy & Security -> Location Services.
    @MainActor func openLocationPrivacySettings()
}
