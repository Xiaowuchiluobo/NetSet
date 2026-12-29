import Foundation
import Observation
import AppKit
import NetSetCore

@MainActor
@Observable
public final class NetSetAppController {
    public let service: any NetworkServiceProtocol
    public let tools: [any NetToolModule]

    public var snapshot: NetworkSnapshot?
    public var isLoading: Bool = false
    public var errorMessage: String?
    public var toastMessage: String?

    private var toastClearTask: Task<Void, Never>?

    public init(service: any NetworkServiceProtocol, tools: [any NetToolModule]) {
        self.service = service
        self.tools = tools
    }

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            snapshot = try await service.fetchSnapshot()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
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

    public func makeToolContext(selectedInterfaceID: String? = nil) -> ToolLaunchContext {
        ToolLaunchContext(
            interfaces: snapshot?.interfaces ?? [],
            routes: snapshot?.routes ?? [],
            selectedInterfaceID: selectedInterfaceID,
            onApplyIPToInterface: { [weak self] interfaceID, entry in
                guard let self else { return }
                Task { @MainActor in
                    await self.addAliasIP(entry, toInterfaceID: interfaceID)
                }
            },
            onOpenTool: nil
        )
    }

    private func perform(_ successMessage: String, action: () async throws -> NetworkSnapshot) async {
        do {
            snapshot = try await action()
            errorMessage = nil
            showToast(successMessage)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
