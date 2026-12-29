import Foundation
import Combine
import AppKit
import NetSetCore

@MainActor
public final class NetSetAppController: ObservableObject {
    public let tools: [any NetToolModule]

    private let liveService: any NetworkServiceProtocol
    private let mockService: any NetworkServiceProtocol
    private let liveWiFiService: (any WiFiServiceProtocol)?
    private let mockWiFiService: (any WiFiServiceProtocol)?

    @Published public var snapshot: NetworkSnapshot?
    @Published public var isLoading: Bool = false
    @Published public var errorMessage: String?
    @Published public var toastMessage: String?

    /// The service backing the currently selected data source mode.
    public var service: any NetworkServiceProtocol {
        switch dataSourceMode {
        case .live: return liveService
        case .mock: return mockService
        }
    }

    /// The Wi-Fi service backing the currently selected data source mode, if configured.
    public var wifiService: (any WiFiServiceProtocol)? {
        switch dataSourceMode {
        case .live: return liveWiFiService
        case .mock: return mockWiFiService
        }
    }

    @Published public private(set) var wifiStatus: WiFiStatusSnapshot?
    @Published public private(set) var scannedWiFiNetworks: [WiFiNetworkSummary] = []
    @Published public private(set) var isScanningWiFi: Bool = false
    @Published public private(set) var isJoiningWiFi: Bool = false
    @Published public var pendingWiFiPasswordSSID: String?

    @Published public private(set) var dataSourceMode: DataSourceMode
    public let supportsModeSwitching: Bool

    /// True while any write mutation is in flight, so the UI can show a subtle loading spinner.
    @Published public private(set) var isExecutingPrivilegedAction: Bool = false

    /// Latest live upload/download rates; fed by `trafficStreamProvider` at ~1 Hz.
    @Published public private(set) var trafficSnapshot: TrafficSnapshot = .zero
    /// What the menu bar item shows: glyph only, or glyph plus live speed digits.
    @Published public var menuBarDisplayStyle: MenuBarDisplayStyle = .iconAndSpeed {
        didSet { UserDefaults.standard.set(menuBarDisplayStyle.rawValue, forKey: Self.menuBarDisplayStyleKey) }
    }
    /// Which interfaces' traffic the menu bar rate reflects.
    @Published public var trafficMonitorScope: TrafficMonitorScope = .allPhysical {
        didSet { UserDefaults.standard.set(trafficMonitorScope.rawValue, forKey: Self.trafficMonitorScopeKey) }
    }

    private let trafficStreamProvider: (@Sendable () -> AsyncStream<TrafficSnapshot>)?
    private var trafficTask: Task<Void, Never>?

    private static let menuBarDisplayStyleKey = "netset.menuBarDisplayStyle"
    private static let trafficMonitorScopeKey = "netset.trafficMonitorScope"

    private var toastClearTask: Task<Void, Never>?
    private var changeObserverTask: Task<Void, Never>?
    private var wifiLocationRefreshTask: Task<Void, Never>?
    private var lastObservedPendingRestoreIDs: Set<String> = []
    private var attemptedAutoRestoreIDs: Set<String> = []
    private var hasDeferredChangeEvents = false

    /// Legacy single-service initializer: mode switching is disabled and the controller stays on
    /// `.mock` until the first snapshot reports the service's actual data source mode.
    public init(
        service: any NetworkServiceProtocol,
        tools: [any NetToolModule],
        trafficStreamProvider: (@Sendable () -> AsyncStream<TrafficSnapshot>)? = nil,
        wifiService: (any WiFiServiceProtocol)? = nil
    ) {
        self.liveService = service
        self.mockService = service
        self.liveWiFiService = wifiService
        self.mockWiFiService = wifiService
        self.tools = tools
        self._dataSourceMode = Published(initialValue: .mock)
        self.supportsModeSwitching = false
        self.trafficStreamProvider = trafficStreamProvider
        configureTrafficMonitoring()
    }

    public init(
        liveService: any NetworkServiceProtocol,
        mockService: any NetworkServiceProtocol,
        initialMode: DataSourceMode = .live,
        tools: [any NetToolModule],
        trafficStreamProvider: (@Sendable () -> AsyncStream<TrafficSnapshot>)? = nil,
        liveWiFiService: (any WiFiServiceProtocol)? = nil,
        mockWiFiService: (any WiFiServiceProtocol)? = nil
    ) {
        self.liveService = liveService
        self.mockService = mockService
        self.liveWiFiService = liveWiFiService
        self.mockWiFiService = mockWiFiService
        self.tools = tools
        self._dataSourceMode = Published(initialValue: initialMode)
        self.supportsModeSwitching = true
        self.trafficStreamProvider = trafficStreamProvider
        configureTrafficMonitoring()
    }

    /// Loads persisted menu-bar preferences and, when a traffic stream provider is supplied,
    /// starts live monitoring immediately so menu bar speeds are live from launch.
    private func configureTrafficMonitoring() {
        self.menuBarDisplayStyle = Self.loadStoredDisplayStyle()
        self.trafficMonitorScope = Self.loadStoredTrafficMonitorScope()
        startTrafficMonitoring()
    }

    private static func loadStoredDisplayStyle() -> MenuBarDisplayStyle {
        guard let raw = UserDefaults.standard.string(forKey: menuBarDisplayStyleKey) else { return .iconAndSpeed }
        return MenuBarDisplayStyle(rawValue: raw) ?? .iconAndSpeed
    }

    private static func loadStoredTrafficMonitorScope() -> TrafficMonitorScope {
        guard let raw = UserDefaults.standard.string(forKey: trafficMonitorScopeKey) else { return .allPhysical }
        return TrafficMonitorScope(rawValue: raw) ?? .allPhysical
    }

    /// Starts consuming the traffic stream on a cancellable task (idempotent); each snapshot
    /// lands on the main actor so SwiftUI observation picks it up.
    public func startTrafficMonitoring() {
        guard trafficTask == nil, let provider = trafficStreamProvider else { return }
        trafficTask = Task { [weak self] in
            for await snapshot in provider() {
                self?.trafficSnapshot = snapshot
            }
        }
    }

    /// The upload/download rate the menu bar should display under the current scope.
    public var displayedMenuBarRate: InterfaceTrafficRate {
        MenuBarStatusRenderer.resolvedRate(
            from: snapshot?.interfaces ?? [],
            scope: trafficMonitorScope,
            snapshot: trafficSnapshot
        )
    }

    /// True when an external debug NIC is currently plugged in and connected (drives the
    /// accent badge dot on the menu bar glyph).
    public var hasConnectedExternalDebugNIC: Bool {
        snapshot?.interfaces.contains { $0.isExternalDebugCandidate && $0.linkStatus == .connected } ?? false
    }

    public func refresh() async {
        await refreshInternal(triggerAutoRestore: false)
    }

    private func refreshInternal(triggerAutoRestore: Bool) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let newSnapshot = try await service.fetchSnapshot()
            snapshot = newSnapshot
            errorMessage = nil
            // Legacy single-service mode follows whatever the service reports.
            if !supportsModeSwitching {
                dataSourceMode = newSnapshot.dataSourceMode
            }
            await refreshWiFiStatus()
            if triggerAutoRestore {
                await processPendingRestoreDetection()
            } else {
                // Record baseline without ambushing the user with a password prompt
                // on cold launch, manual refresh, or mode switch.
                let pending = newSnapshot.pendingRestoreInterfaceIDs
                lastObservedPendingRestoreIDs = pending
                attemptedAutoRestoreIDs.formIntersection(pending)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func switchDataSourceMode(to mode: DataSourceMode) async {
        guard supportsModeSwitching, mode != dataSourceMode else { return }
        changeObserverTask?.cancel()
        changeObserverTask = nil
        wifiLocationRefreshTask?.cancel()
        wifiLocationRefreshTask = nil
        dataSourceMode = mode
        errorMessage = nil
        scannedWiFiNetworks = []
        pendingWiFiPasswordSSID = nil
        wifiStatus = nil
        isScanningWiFi = false
        isJoiningWiFi = false
        // A mode switch breaks the "continuously pending" continuity, so both guard
        // bookkeeping sets start fresh for the new data source.
        lastObservedPendingRestoreIDs = []
        attemptedAutoRestoreIDs = []
        hasDeferredChangeEvents = false
        startObservingChanges()
        await refresh()
        showToast(mode == .live ? "已切换至真实网卡模式" : "已切换至模拟演示模式")
    }

    public func startObservingChanges() {
        guard changeObserverTask == nil else { return }
        let activeService = service
        changeObserverTask = Task { [weak self] in
            for await _ in activeService.observeChanges() {
                guard !Task.isCancelled else { break }
                await self?.handleChangeEvent()
            }
        }
    }

    // MARK: - Wi-Fi Status, Scanning & Switching

    public func refreshWiFiStatus() async {
        guard let wifiService else {
            wifiStatus = nil
            return
        }
        let modeAtStart = dataSourceMode
        let status = await wifiService.fetchStatus()
        guard !Task.isCancelled, dataSourceMode == modeAtStart else { return }
        wifiStatus = status
        if !scannedWiFiNetworks.isEmpty {
            updateScannedWiFiSelection(
                connectedSSID: status.isConnected ? status.ssid : nil,
                savedSSIDs: status.savedSSIDs
            )
        }
    }

    public func scanWiFiNetworks(forceRefresh: Bool = false) async {
        guard let wifiService else { return }
        let modeAtStart = dataSourceMode
        isScanningWiFi = true
        defer {
            if dataSourceMode == modeAtStart {
                isScanningWiFi = false
            }
        }
        do {
            let networks = try await wifiService.scanNetworks(forceRefresh: forceRefresh)
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return }
            scannedWiFiNetworks = networks
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return }
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func connectWiFi(ssid: String, password: String? = nil) async -> Bool {
        guard let wifiService else { return false }
        let modeAtStart = dataSourceMode
        isJoiningWiFi = true
        defer {
            if dataSourceMode == modeAtStart {
                isJoiningWiFi = false
            }
        }
        do {
            let updatedStatus = try await wifiService.connect(ssid: ssid, password: password)
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return false }
            wifiStatus = updatedStatus
            pendingWiFiPasswordSSID = nil
            errorMessage = nil
            if !scannedWiFiNetworks.isEmpty {
                updateScannedWiFiSelection(
                    connectedSSID: updatedStatus.ssid ?? ssid,
                    savedSSIDs: updatedStatus.savedSSIDs
                )
            }
            await refresh()
            showToast("已切换 Wi-Fi 至「\(ssid)」")
            return true
        } catch let wifiError as WiFiServiceError {
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return false }
            if case .passwordRequired(let target) = wifiError {
                pendingWiFiPasswordSSID = target
                errorMessage = nil
                return false
            }
            errorMessage = wifiError.errorDescription
            return false
        } catch is CancellationError {
            return false
        } catch {
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return false }
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func setWiFiPower(_ on: Bool) async {
        guard let wifiService else { return }
        let modeAtStart = dataSourceMode
        do {
            let updatedStatus = try await wifiService.setPower(on)
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return }
            wifiStatus = updatedStatus
            errorMessage = nil
            if !on {
                scannedWiFiNetworks = []
                pendingWiFiPasswordSSID = nil
            }
            await refresh()
            showToast(on ? "已开启 Wi-Fi" : "已关闭 Wi-Fi")
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, dataSourceMode == modeAtStart else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func requestWiFiLocationPermission() {
        wifiService?.requestLocationAuthorization()
        wifiLocationRefreshTask?.cancel()
        wifiLocationRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled, let self else { return }
            await self.refreshWiFiStatus()
            if self.wifiStatus?.locationAuthorization.isAuthorized != true {
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled else { return }
                await self.refreshWiFiStatus()
            }
        }
    }

    public func openWiFiLocationPrivacySettings() {
        wifiService?.openLocationPrivacySettings()
    }

    public func openSystemWiFiSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private func updateScannedWiFiSelection(connectedSSID: String?, savedSSIDs: [String]) {
        let savedSet = Set(savedSSIDs)
        scannedWiFiNetworks = scannedWiFiNetworks.map { net in
            var copy = net
            copy.isCurrent = (connectedSSID != nil && net.ssid == connectedSSID)
            if savedSet.contains(net.ssid) {
                copy.isSaved = true
            }
            return copy
        }.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isSaved != rhs.isSaved { return lhs.isSaved }
            return lhs.rssi > rhs.rssi
        }
    }

    public func restoreActiveProfile(onInterfaceID: String) async {
        await perform("已恢复方案多 IP 与关联路由") {
            try await service.restoreActiveProfile(onInterfaceID: onInterfaceID)
        }
    }

    public func setAutoRestoreOnReplug(_ enabled: Bool) async {
        await perform(enabled ? "已开启重插自动恢复" : "已关闭重插自动恢复") {
            try await service.setAutoRestoreOnReplug(enabled)
        }
    }

    public func installPrivilegedHelper() async {
        await perform("免密后台服务已启用，后续操作无需再输密码") {
            try await service.installPrivilegedHelper()
        }
    }

    public func uninstallPrivilegedHelper() async {
        await perform("已卸载免密后台服务（将回退为单次密码授权）") {
            try await service.uninstallPrivilegedHelper()
        }
    }

    public func applyIPv4Configuration(_ config: IPv4Configuration, toInterfaceID: String) async {
        await perform("已更新网卡 IPv4 配置") {
            try await service.applyIPv4Configuration(config, toInterfaceID: toInterfaceID)
        }
    }

    public func addAliasIP(_ entry: IPv4AddressEntry, toInterfaceID: String) async {
        await perform("已添加 IP：\(entry.cidrNotation)") {
            try await service.addAliasIP(entry, toInterfaceID: toInterfaceID)
        }
    }

    public func removeIP(entryID: UUID, fromInterfaceID: String) async {
        await perform("已移除 IP 地址") {
            try await service.removeIP(entryID: entryID, fromInterfaceID: fromInterfaceID)
        }
    }

    public func setPrimaryIP(entryID: UUID, onInterfaceID: String) async {
        await perform("已设为主 IP") {
            try await service.setPrimaryIP(entryID: entryID, onInterfaceID: onInterfaceID)
        }
    }

    public func setInterfaceEnabled(_ enabled: Bool, interfaceID: String) async {
        await perform(enabled ? "已启用网卡" : "已停用网卡") {
            try await service.setInterfaceEnabled(enabled, interfaceID: interfaceID)
        }
    }

    public func setInterfaceAlias(_ alias: String?, interfaceID: String) async {
        await perform("已更新网卡备注名称") {
            try await service.setInterfaceAlias(alias, interfaceID: interfaceID)
        }
    }

    public func reorderInterfaces(orderedIDs: [String]) async {
        await perform("已更新网卡优先级顺序") {
            try await service.reorderInterfaces(orderedIDs: orderedIDs)
        }
    }

    public func applyDeviceProfile(_ profileID: UUID, toInterfaceID: String? = nil) async {
        let name = snapshot?.profiles.first(where: { $0.id == profileID })?.name ?? "设备方案"
        await perform("已切换至「\(name)」（Wi-Fi 保持不变）") {
            try await service.applyDeviceProfile(profileID, toInterfaceID: toInterfaceID)
        }
    }

    public func resetInterfaceToDHCP(interfaceID: String) async {
        await perform("已恢复 DHCP 并清理方案附加路由") {
            try await service.resetInterfaceToDHCP(interfaceID: interfaceID)
        }
    }

    public func saveDeviceProfile(_ profile: DeviceProfile) async {
        await perform("已保存方案「\(profile.name)」") {
            try await service.saveDeviceProfile(profile)
        }
    }

    /// Appends a route rule to an existing device profile, skipping duplicate destinations.
    public func saveRouteToProfile(profileID: UUID, rule: ProfileRouteRule) async {
        guard let snapshot, let index = snapshot.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        var updated = snapshot.profiles[index]
        guard !updated.routes.contains(where: { $0.destinationCIDR == rule.destinationCIDR }) else {
            showToast("方案「\(updated.name)」已存在网段 \(rule.destinationCIDR) 的路由，未重复添加")
            return
        }
        updated.routes.append(rule)
        let profileName = updated.name
        await saveDeviceProfile(updated)
        showToast("已将路由 \(rule.destinationCIDR) 保存到「\(profileName)」")
    }

    public func deleteDeviceProfile(_ profileID: UUID) async {
        await perform("已删除设备方案") {
            try await service.deleteDeviceProfile(profileID)
        }
    }

    public func switchLocation(to locationID: String) async {
        let name = snapshot?.locations.first(where: { $0.id == locationID })?.name ?? "位置"
        await perform("已切换系统位置至「\(name)」") {
            try await service.switchLocation(to: locationID)
        }
    }

    public func createLocation(name: String) async {
        await perform("已创建位置「\(name)」") {
            try await service.createLocation(name: name)
        }
    }

    public func deleteLocation(id locationID: String) async {
        await perform("已删除系统位置") {
            try await service.deleteLocation(id: locationID)
        }
    }

    public func addRoute(_ rule: ProfileRouteRule, interfaceName: String?) async {
        await perform("已添加路由 \(rule.destinationCIDR)") {
            try await service.addRoute(rule, interfaceName: interfaceName)
        }
    }

    public func deleteRoute(id routeID: String) async {
        await perform("已删除路由") {
            try await service.deleteRoute(id: routeID)
        }
    }

    public func simulateExternalNICPlugToggle(interfaceID: String) async {
        let isCurrentlyConnected = snapshot?.interfaces.first(where: { $0.id == interfaceID })?.linkStatus == .connected
        let message = isCurrentlyConnected ? "模拟拔出外接网卡" : "模拟重新插入外接网卡（已自动恢复方案 IP）"
        await perform(message) {
            try await service.simulateExternalNICPlugToggle(interfaceID: interfaceID)
        }
    }

    public func copyToClipboard(_ text: String, label: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("已复制：\(label ?? text)")
    }

    public func showToast(_ message: String) {
        toastMessage = message
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    public func clearError() {
        errorMessage = nil
    }

    public func makeToolContext(
        selectedInterfaceID: String? = nil,
        prefillHost: String? = nil,
        prefillMask: String? = nil,
        onOpenTool: (@MainActor @Sendable (String, String?) -> Void)? = nil
    ) -> ToolLaunchContext {
        ToolLaunchContext(
            interfaces: snapshot?.interfaces ?? [],
            routes: snapshot?.routes ?? [],
            profiles: snapshot?.profiles ?? [],
            selectedInterfaceID: selectedInterfaceID,
            prefillHost: prefillHost,
            prefillMask: prefillMask,
            onApplyIPToInterface: { [weak self] interfaceID, entry in
                guard let self else { return }
                Task { @MainActor in
                    await self.addAliasIP(entry, toInterfaceID: interfaceID)
                }
            },
            onAddRoute: { [weak self] rule, interfaceName in
                guard let self else { return }
                Task { @MainActor in
                    await self.addRoute(rule, interfaceName: interfaceName)
                }
            },
            onDeleteRoute: { [weak self] routeID in
                guard let self else { return }
                Task { @MainActor in
                    await self.deleteRoute(id: routeID)
                }
            },
            onRefreshRoutes: { [weak self] in
                guard let self else { return }
                Task { @MainActor in
                    await self.refresh()
                }
            },
            onSaveRouteToProfile: { [weak self] profileID, rule in
                guard let self else { return }
                Task { @MainActor in
                    await self.saveRouteToProfile(profileID: profileID, rule: rule)
                }
            },
            onCopyText: { [weak self] text, label in
                guard let self else { return }
                self.copyToClipboard(text, label: label)
            },
            onOpenTool: onOpenTool
        )
    }

    private func perform(_ successMessage: String, action: () async throws -> NetworkSnapshot) async {
        isExecutingPrivilegedAction = true
        defer { isExecutingPrivilegedAction = false }
        do {
            snapshot = try await action()
            errorMessage = nil
            showToast(successMessage)
            // Change events observed mid-flight were skipped to avoid clobbering this
            // write's snapshot; replay one refresh now that the action has settled.
            if hasDeferredChangeEvents {
                hasDeferredChangeEvents = false
                await refresh()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        // Detect newly pending restore targets right after any mutation, including ones
        // caused by unplug/replug state transitions.
        await processPendingRestoreDetection()
    }

    private func handleChangeEvent() async {
        if isExecutingPrivilegedAction {
            // Don't refresh or trigger restore guards while a privileged write is in flight;
            // the completion path replays this event instead.
            hasDeferredChangeEvents = true
            return
        }
        await refreshInternal(triggerAutoRestore: true)
    }

    /// Auto-restore guard: for every interface that *newly* appears in
    /// `pendingRestoreInterfaceIDs` while `autoRestoreOnReplug` is enabled, attempt a restore
    /// exactly once. An ID stays blocked in `attemptedAutoRestoreIDs` while it remains pending
    /// (so a cancelled Touch ID prompt can't loop), and is unblocked once it leaves the set.
    private func processPendingRestoreDetection() async {
        guard let snapshot else { return }
        let pending = snapshot.pendingRestoreInterfaceIDs
        let newlyPending = pending.subtracting(lastObservedPendingRestoreIDs)
        lastObservedPendingRestoreIDs = pending
        attemptedAutoRestoreIDs.formIntersection(pending)

        guard snapshot.autoRestoreOnReplug else { return }
        for interfaceID in newlyPending.sorted() where !attemptedAutoRestoreIDs.contains(interfaceID) {
            attemptedAutoRestoreIDs.insert(interfaceID)
            await restoreActiveProfile(onInterfaceID: interfaceID)
        }
    }
}
