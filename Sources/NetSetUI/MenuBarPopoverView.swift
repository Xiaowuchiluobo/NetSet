import SwiftUI
import AppKit
import NetSetCore

public struct NetSetMenuBarRootView: View {
    @ObservedObject public var controller: NetSetAppController
    public let openMainWindow: () -> Void

    @State private var quickIP = ""
    @State private var quickPrefix = 24
    @State private var hoveredIPID: UUID?
    @State private var isWiFiSwitcherExpanded = false
    @FocusState private var quickIPFocused: Bool

    public init(controller: NetSetAppController, openMainWindow: @escaping () -> Void) {
        self._controller = ObservedObject(wrappedValue: controller)
        self.openMainWindow = openMainWindow
    }

    private var snapshot: NetworkSnapshot? { controller.snapshot }

    private var activeExternalNIC: NetworkInterface? {
        snapshot?.externalDebugInterfaces.first(where: { $0.linkStatus == .connected })
            ?? snapshot?.externalDebugInterfaces.first(where: { $0.isHardwarePresent })
            ?? snapshot?.externalDebugInterfaces.first
    }

    private var wifiNIC: NetworkInterface? {
        snapshot?.wifiInterface
    }

    private var pinnedProfiles: [DeviceProfile] {
        guard let profiles = snapshot?.profiles else { return [] }
        let pinned = profiles.filter(\.isPinned)
        return pinned.isEmpty ? Array(profiles.prefix(4)) : pinned
    }

    private var quickFallbackMask: String {
        IPv4Validation.mask(fromPrefixLength: quickPrefix) ?? "255.255.255.0"
    }

    private var quickParsedResult: Result<(address: String, subnetMask: String), NetworkServiceError>? {
        let raw = quickIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return IPv4Validation.parseQuickIPv4Input(raw, fallbackMask: quickFallbackMask)
    }

    private var quickIPValidationError: String? {
        guard let result = quickParsedResult else { return nil }
        switch result {
        case .success(let parsed):
            if let nic = activeExternalNIC, nic.ipv4.addresses.contains(where: { $0.address == parsed.address }) {
                return "该网卡已存在 \(parsed.address)"
            }
            return nil
        case .failure(let error):
            return error.errorDescription
        }
    }

    private var canSubmitQuickIP: Bool {
        guard case .success(let parsed) = quickParsedResult else { return false }
        if let nic = activeExternalNIC, nic.ipv4.addresses.contains(where: { $0.address == parsed.address }) {
            return false
        }
        return true
    }

    private var quickInputIncludesMask: Bool {
        let raw = quickIP.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.contains("/") || raw.contains(where: \.isWhitespace)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            if snapshot?.dataSourceMode == .live, snapshot?.helperStatus.isReady != true {
                helperSetupStrip
            }

            if let errorMessage = controller.errorMessage {
                ErrorBannerView(message: errorMessage) {
                    controller.clearError()
                }
            }

            dualStatusStrip

            if let extNIC = activeExternalNIC {
                externalNICCard(extNIC)
            }

            profileGridSection

            Divider()
                .padding(.vertical, 2)

            footerBar
        }
        .padding(14)
        .frame(width: 392)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) {
            if let toast = controller.toastMessage {
                ToastOverlayView(message: toast)
                    .padding(.bottom, 48)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: controller.toastMessage)
        .wifiPasswordSheet(controller: controller)
        .task {
            controller.startTrafficMonitoring()
            controller.startObservingChanges()
            if controller.snapshot == nil {
                await controller.refresh()
            } else if controller.wifiStatus == nil {
                await controller.refreshWiFiStatus()
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "network")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(
                        LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        Text("NetSet")
                            .font(.subheadline.weight(.bold))
                        if controller.isExecutingPrivilegedAction {
                            ProgressView()
                                .controlSize(.mini)
                        }
                    }
                    if controller.supportsModeSwitching {
                        HStack(spacing: 6) {
                            modeSwitcherMenu
                            if snapshot?.dataSourceMode == .live, snapshot?.helperStatus.isReady == true {
                                helperReadyPill
                            }
                        }
                    } else if let mode = snapshot?.dataSourceMode {
                        Text(mode == .mock ? "Mock 演示模式" : "实时系统模式")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if let locations = snapshot?.locations, !locations.isEmpty {
                Menu {
                    Section("切换 macOS 系统位置") {
                        ForEach(locations) { loc in
                            Button {
                                Task { await controller.switchLocation(to: loc.id) }
                            } label: {
                                HStack {
                                    Text(loc.name)
                                    if loc.id == snapshot?.activeLocationID {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.caption2)
                        Text(snapshot?.activeLocation?.name ?? "位置")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private var modeSwitcherMenu: some View {
        Menu {
            Button {
                Task { await controller.switchDataSourceMode(to: .live) }
            } label: {
                HStack {
                    Circle().fill(Color.green).frame(width: 5, height: 5)
                    Text("真实网卡")
                    if controller.dataSourceMode == .live {
                        Image(systemName: "checkmark")
                    }
                }
            }
            Button {
                Task { await controller.switchDataSourceMode(to: .mock) }
            } label: {
                HStack {
                    Circle().fill(Color.orange).frame(width: 5, height: 5)
                    Text("Mock 演示")
                    if controller.dataSourceMode == .mock {
                        Image(systemName: "checkmark")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(controller.dataSourceMode == .mock ? Color.orange : Color.green)
                    .frame(width: 5, height: 5)
                Text(controller.dataSourceMode == .mock ? "Mock 演示" : "真实网卡")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("切换数据源模式（真实网卡 / 模拟演示）")
    }

    // MARK: - 免密后台服务（Helper Daemon）

    private var helperReadyPill: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 9, weight: .semibold))
            Text("免密")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(.green)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.green.opacity(0.12), in: Capsule())
        .help("免密后台服务运行中：增删静态 IP、切换方案与修改路由无需再输密码")
    }

    private var helperSetupStripText: String {
        switch snapshot?.helperStatus {
        case .needsUpdate: return "免密服务待升级"
        case .unavailable: return "免密服务异常，点击重装"
        default: return "每次改 IP 需密码"
        }
    }

    private var helperSetupStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.callout)
                .foregroundStyle(.orange)
            Text(helperSetupStripText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                Task { await controller.installPrivilegedHelper() }
            } label: {
                Label("启用免密", systemImage: "checkmark.shield.fill")
                    .font(.caption2.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.4), lineWidth: 1)
        )
        .help("授权一次管理员密码即可启用免密后台服务")
    }

    private var dualStatusStrip: some View {
        let status = controller.wifiStatus
        let isConnected = status?.isConnected ?? (wifiNIC?.linkStatus == .connected)
        let quality: WiFiSignalQuality = {
            if let status { return status.signalQuality }
            return isConnected ? .good : .unavailable
        }()
        let iconColor = WiFiSignalStrengthIcon.color(for: quality)
        let titleText: String = {
            guard let status else { return "外网通道 · Wi-Fi" }
            if !status.isPowerOn { return "Wi-Fi · 已关闭" }
            if let ssid = status.ssid, !ssid.isEmpty { return "Wi-Fi · \(ssid)" }
            return "外网通道 · Wi-Fi"
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                WiFiSignalStrengthIcon(
                    quality: quality,
                    rssi: status?.rssi,
                    snr: status?.snr,
                    size: 13
                )
                .frame(width: 24, height: 24)
                .background(
                    iconColor.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(titleText)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                        Circle()
                            .fill(isConnected ? Color.green : Color.secondary)
                            .frame(width: 5, height: 5)
                        if status?.isSSIDRedactedByLocationPrivacy == true {
                            Button {
                                if status?.locationAuthorization == .notDetermined {
                                    controller.requestWiFiLocationPermission()
                                } else {
                                    controller.openWiFiLocationPrivacySettings()
                                }
                            } label: {
                                Text("显示 SSID")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.blue.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("授权定位服务以显示当前 Wi-Fi 名称")
                        }
                    }
                    Text(wifiNIC?.ipv4.primaryAddress?.address ?? (isConnected ? "已连接" : "未连接"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 3) {
                    if let wifi = wifiNIC {
                        liveSpeedReadout(bsdName: wifi.bsdName)
                    }
                    HStack(spacing: 4) {
                        if controller.wifiService != nil {
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    isWiFiSwitcherExpanded.toggle()
                                }
                                if isWiFiSwitcherExpanded {
                                    Task {
                                        if controller.wifiStatus == nil {
                                            await controller.refreshWiFiStatus()
                                        }
                                        if controller.wifiStatus?.isPowerOn == true && controller.scannedWiFiNetworks.isEmpty {
                                            await controller.scanWiFiNetworks(forceRefresh: false)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 2) {
                                    Text("切换")
                                        .font(.system(size: 9, weight: .semibold))
                                    Image(systemName: isWiFiSwitcherExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 7, weight: .bold))
                                }
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("保持在线")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }

            if let status, status.isConnected,
               (status.rssi != nil || status.formattedTransmitRate != nil || status.channelBand != .unknown) {
                HStack(spacing: 6) {
                    if let rssi = status.rssi, rssi < 0 {
                        Text("RSSI \(rssi) dBm")
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let rate = status.formattedTransmitRate {
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(rate)
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if status.channelBand != .unknown {
                        Text(status.channelBand.compactLabel)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    Spacer(minLength: 0)
                    Text("保持在线")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.green)
                }
            }

            if isWiFiSwitcherExpanded && controller.wifiService != nil {
                Divider()
                MenuBarWiFiSwitcherPanel(controller: controller, openMainWindow: openMainWindow)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder((isConnected ? Color.green : Color.primary).opacity(isConnected ? 0.24 : 0.10), lineWidth: 1)
        )
    }

    private func externalNICCard(_ nic: NetworkInterface) -> some View {
        CardSurface(padding: 12, cornerRadius: 12, highlightColor: nic.linkStatus == .connected ? .blue : nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    HStack(spacing: 8) {
                        Image(systemName: nic.kind.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(nic.linkStatus == .connected ? .blue : .secondary)
                            .frame(width: 28, height: 28)
                            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(nic.displayName)
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(1)
                                Text(nic.bsdName)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                StatusPill(
                                    text: nic.linkStatus.displayTitle,
                                    color: NetSetPalette.linkColor(for: nic.linkStatus),
                                    showDot: true
                                )
                                if let speed = nic.linkSpeed {
                                    Text(speed)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 3) {
                        Text("MAC: \(nic.macAddress)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if nic.linkStatus == .connected {
                            liveSpeedReadout(bsdName: nic.bsdName)
                        }
                    }
                }

                if snapshot?.pendingRestoreInterfaceIDs.contains(nic.id) == true {
                    pendingRestoreBanner(for: nic)
                }

                quickAddBar(for: nic)

                if nic.ipv4.addresses.isEmpty {
                    HStack {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(nic.linkStatus == .connected ? "当前无已配置 IPv4 地址" : "网线未插入或已拔出，点击下方方案或模拟重插恢复")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(spacing: 5) {
                        ForEach(nic.ipv4.addresses) { entry in
                            HStack(spacing: 6) {
                                Button {
                                    controller.copyToClipboard(entry.address, label: entry.address)
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(entry.isPrimary ? "主" : "副")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(entry.isPrimary ? .white : .blue)
                                            .frame(width: 16, height: 16)
                                            .background(entry.isPrimary ? Color.blue : Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                        Text(entry.cidrNotation)
                                            .font(.system(.caption, design: .monospaced).weight(.medium))
                                            .foregroundStyle(.primary)
                                        if !entry.label.isEmpty {
                                            Text(entry.label)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "doc.on.doc")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                            .opacity(hoveredIPID == entry.id ? 1 : 0.45)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("点击复制 \(entry.address)")

                                Button {
                                    Task { await controller.removeIP(entryID: entry.id, fromInterfaceID: nic.id) }
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("移除此 IP")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(hoveredIPID == entry.id ? 0.07 : 0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .onHover { hovering in
                                hoveredIPID = hovering ? entry.id : nil
                            }
                        }
                    }
                }
            }
        }
    }

    private func pendingRestoreBanner(for nic: NetworkInterface) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("检测到方案 IP 或路由缺失")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("该网卡当前 IP / 路由与绑定方案不一致")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                Task { await controller.restoreActiveProfile(onInterfaceID: nic.id) }
            } label: {
                Label("一键恢复", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.caption2.weight(.bold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.orange)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.5), lineWidth: 1.2)
        )
    }

    private func quickAddBar(for nic: NetworkInterface) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.accentColor)

                TextField("快速添加 IP，如 192.168.1.50/24 ↵", text: $quickIP)
                    .textFieldStyle(.plain)
                    .font(.system(.caption, design: .monospaced))
                    .focused($quickIPFocused)
                    .onSubmit {
                        submitQuickIP(for: nic)
                    }

                Menu {
                    ForEach(NetSetPalette.maskPresets, id: \.prefix) { preset in
                        Button {
                            quickPrefix = preset.prefix
                        } label: {
                            HStack {
                                Text("/\(preset.prefix)  (\(preset.mask))")
                                if quickPrefix == preset.prefix {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(quickInputIncludesMask ? "自动" : "/\(quickPrefix)")
                        .font(.system(.caption2, design: .monospaced).weight(.semibold))
                        .foregroundStyle(quickInputIncludesMask ? Color.secondary : Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("默认子网前缀（若输入中包含 /xx 将自动覆盖）")

                Button {
                    submitQuickIP(for: nic)
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                        Text("添加")
                            .font(.caption2.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canSubmitQuickIP)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        quickIPValidationError != nil ? Color.red.opacity(0.6) : Color.accentColor.opacity(0.42),
                        lineWidth: 1.2
                    )
            )

            if let err = quickIPValidationError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.leading, 4)
            }
        }
    }

    /// Compact live `↑ tx / ↓ rx` readout in tabular monospaced digits for one interface.
    private func liveSpeedReadout(bsdName: String) -> some View {
        let rate = controller.trafficSnapshot.perInterface[bsdName] ?? InterfaceTrafficRate()
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 8, weight: .bold))
                Text(TrafficSpeedFormatter.formatCompact(rate.txBytesPerSec))
            }
            HStack(spacing: 2) {
                Image(systemName: "arrow.down")
                    .font(.system(size: 8, weight: .bold))
                Text(TrafficSpeedFormatter.formatCompact(rate.rxBytesPerSec))
            }
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .help("实时网速：↑ 上行 / ↓ 下行")
    }

    private func submitQuickIP(for nic: NetworkInterface) {
        guard case .success(let parsed) = quickParsedResult else { return }
        guard !nic.ipv4.addresses.contains(where: { $0.address == parsed.address }) else { return }
        let entry = IPv4AddressEntry(
            address: parsed.address,
            subnetMask: parsed.subnetMask,
            label: "快捷添加",
            isPrimary: nic.ipv4.addresses.isEmpty
        )
        Task {
            await controller.addAliasIP(entry, toInterfaceID: nic.id)
            if controller.errorMessage == nil {
                quickIP = ""
                quickIPFocused = true
            }
        }
    }

    private var profileGridSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("调试设备方案")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("仅切换外接网卡")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                Spacer()
                if let ext = activeExternalNIC {
                    Button {
                        Task { await controller.resetInterfaceToDHCP(interfaceID: ext.id) }
                    } label: {
                        Label("恢复 DHCP", systemImage: "arrow.counterclockwise")
                            .font(.caption2.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(pinnedProfiles) { profile in
                    let isActive = activeExternalNIC?.activeProfileID == profile.id
                    let accent = NetSetPalette.accentColor(named: profile.accentColorName)
                    Button {
                        Task { await controller.applyDeviceProfile(profile.id, toInterfaceID: activeExternalNIC?.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(accent)
                                    .frame(width: 8, height: 8)
                                Text(profile.category)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if isActive {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                }
                            }
                            Text(profile.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(profile.ipv4.addresses.count) 个 IP")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                if !profile.routes.isEmpty {
                                    Text("\(profile.routes.count) 路由")
                                        .font(.system(size: 10))
                                        .foregroundStyle(accent)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isActive ? accent.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isActive ? accent.opacity(0.65) : Color.primary.opacity(0.08), lineWidth: isActive ? 1.4 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Button {
                openMainWindow()
            } label: {
                Label("打开工作台", systemImage: "macwindow")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Spacer()

            menuBarDisplaySettingsMenu

            Button {
                Task { await controller.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("刷新状态")

            Button("退出") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// 状态栏显示设置：样式（图标 / 图标+实时网速）与网速统计范围。
    private var menuBarDisplaySettingsMenu: some View {
        Menu {
            Section("状态栏样式") {
                ForEach(MenuBarDisplayStyle.allCases) { style in
                    Button {
                        controller.menuBarDisplayStyle = style
                    } label: {
                        HStack {
                            Text(style.displayTitle)
                            if controller.menuBarDisplayStyle == style {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Section("网速统计范围") {
                ForEach(TrafficMonitorScope.allCases) { scope in
                    Button {
                        controller.trafficMonitorScope = scope
                    } label: {
                        HStack {
                            Text(scope.displayTitle)
                            if controller.trafficMonitorScope == scope {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("状态栏显示设置")
    }
}
