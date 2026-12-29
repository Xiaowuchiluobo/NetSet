import SwiftUI
import NetSetCore

struct WiFiPasswordPromptItem: Identifiable, Hashable {
    let ssid: String
    var id: String { ssid }
}

extension View {
    func wifiPasswordSheet(controller: NetSetAppController) -> some View {
        sheet(
            item: Binding(
                get: { controller.pendingWiFiPasswordSSID.map { WiFiPasswordPromptItem(ssid: $0) } },
                set: { if $0 == nil { controller.pendingWiFiPasswordSSID = nil } }
            )
        ) { item in
            WiFiPasswordSheet(controller: controller, ssid: item.ssid) {
                controller.pendingWiFiPasswordSSID = nil
            }
        }
    }
}

func resolvedWiFiNetworkList(
    scanned: [WiFiNetworkSummary],
    status: WiFiStatusSnapshot?
) -> [WiFiNetworkSummary] {
    if !scanned.isEmpty {
        return scanned
    }
    guard let status, !status.savedSSIDs.isEmpty else {
        return []
    }
    var seen = Set<String>()
    var fallback: [WiFiNetworkSummary] = []
    for raw in status.savedSSIDs {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
        fallback.append(
            WiFiNetworkSummary(
                ssid: trimmed,
                rssi: 0,
                security: .unknown,
                isSaved: true,
                isCurrent: status.isConnected && status.ssid == trimmed
            )
        )
    }
    return fallback.sorted { lhs, rhs in
        if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
        return lhs.ssid.localizedCaseInsensitiveCompare(rhs.ssid) == .orderedAscending
    }
}

struct WiFiSignalStrengthIcon: View {
    let quality: WiFiSignalQuality
    var rssi: Int? = nil
    var snr: Int? = nil
    var size: CGFloat = 14

    static func color(for quality: WiFiSignalQuality) -> Color {
        switch quality {
        case .excellent, .good: return .green
        case .fair: return .orange
        case .weak: return .red
        case .unavailable: return .secondary
        }
    }

    private var variableValue: Double {
        switch quality {
        case .excellent: return 1.0
        case .good: return 0.9
        case .fair: return 0.67
        case .weak: return 0.34
        case .unavailable: return 0.0
        }
    }

    private var tooltipText: String {
        var parts = ["信号\(quality.displayTitle)"]
        if let rssi, rssi < 0 {
            parts.append("\(rssi) dBm")
        }
        if let snr {
            parts.append("SNR \(snr) dB")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Group {
            if quality == .unavailable {
                Image(systemName: "wifi.slash")
            } else {
                Image(systemName: "wifi", variableValue: variableValue)
            }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(Self.color(for: quality))
        .help(tooltipText)
    }
}

struct WiFiPasswordSheet: View {
    @ObservedObject var controller: NetSetAppController
    let ssid: String
    let onDismiss: () -> Void

    @State private var password = ""
    @State private var revealPassword = false
    @State private var localError: String?
    @FocusState private var isPasswordFocused: Bool

    private var displayedError: String? {
        localError ?? controller.errorMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "wifi")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 40, height: 40)
                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("加入 Wi-Fi 网络")
                        .font(.headline)
                    Text("输入「\(ssid)」的密码以连接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Group {
                        if revealPassword {
                            TextField("请输入 Wi-Fi 密码", text: $password)
                        } else {
                            SecureField("请输入 Wi-Fi 密码", text: $password)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($isPasswordFocused)
                    .onSubmit {
                        submit()
                    }

                    Button {
                        revealPassword.toggle()
                    } label: {
                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(revealPassword ? "隐藏密码" : "显示密码")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(displayedError != nil ? Color.red.opacity(0.55) : Color.primary.opacity(0.16), lineWidth: 1)
                )

                if let err = displayedError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack(spacing: 10) {
                Spacer()

                Button("取消") {
                    controller.clearError()
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(controller.isJoiningWiFi)

                Button {
                    submit()
                } label: {
                    HStack(spacing: 6) {
                        if controller.isJoiningWiFi {
                            ProgressView()
                                .controlSize(.mini)
                            Text("连接中…")
                        } else {
                            Text("连接")
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || controller.isJoiningWiFi)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            localError = nil
            controller.clearError()
            isPasswordFocused = true
        }
        .onChange(of: password) { _ in
            if localError != nil {
                localError = nil
            }
            if controller.errorMessage != nil {
                controller.clearError()
            }
        }
    }

    private func submit() {
        guard !password.isEmpty, !controller.isJoiningWiFi else { return }
        localError = nil
        controller.clearError()
        let submittedPassword = password
        Task {
            let success = await controller.connectWiFi(ssid: ssid, password: submittedPassword)
            if success {
                onDismiss()
            } else {
                localError = controller.errorMessage ?? "密码错误或无法连接到「\(ssid)」，请重试"
            }
        }
    }
}

struct WiFiLocationAuthBanner: View {
    let status: WiFiStatusSnapshot
    @ObservedObject var controller: NetSetAppController

    private var isNotDetermined: Bool {
        status.locationAuthorization == .notDetermined
    }

    private var accent: Color {
        isNotDetermined ? .blue : .orange
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isNotDetermined ? "location.circle.fill" : "location.slash.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(accent)

            Text("受 macOS 隐私限制，需授权定位服务才可显示当前 Wi-Fi 名称（信号强度与速率已实时显示）")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Button {
                if isNotDetermined {
                    controller.requestWiFiLocationPermission()
                } else {
                    controller.openWiFiLocationPrivacySettings()
                }
            } label: {
                Text(isNotDetermined ? "授权定位" : "前往系统设置开启")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(accent)

            Button {
                Task { await controller.refreshWiFiStatus() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("重新检查定位授权与 SSID 状态")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.35), lineWidth: 1)
        )
    }
}

struct WiFiDetailAndSwitcherCard: View {
    @ObservedObject var controller: NetSetAppController

    private enum NetworkFilter: String, CaseIterable {
        case all = "全部"
        case saved = "已保存"
    }

    @State private var searchText = ""
    @State private var filterMode: NetworkFilter = .all
    @State private var enterpriseNoticeSSID: String?
    @State private var hoveredSSID: String?

    private var status: WiFiStatusSnapshot? {
        controller.wifiStatus
    }

    private var resolvedNetworks: [WiFiNetworkSummary] {
        resolvedWiFiNetworkList(scanned: controller.scannedWiFiNetworks, status: status)
    }

    private var filteredNetworks: [WiFiNetworkSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return resolvedNetworks.filter { net in
            if filterMode == .saved && !net.isSaved {
                return false
            }
            if query.isEmpty {
                return true
            }
            return net.ssid.lowercased().contains(query)
        }
    }

    private var headerTitle: String {
        guard let status else { return "Wi-Fi 状态读取中…" }
        if !status.isPowerOn {
            return "Wi-Fi 已关闭"
        }
        if status.isConnected {
            if let ssid = status.ssid, !ssid.isEmpty {
                return ssid
            }
            return "已连接（未授权显示名称）"
        }
        return "未连接 Wi-Fi"
    }

    private var statusPillInfo: (text: String, color: Color) {
        guard let status else { return ("读取中", .secondary) }
        if !status.isPowerOn { return ("已关闭", .red) }
        if status.isConnected { return ("已连接", .green) }
        return ("未连接", .secondary)
    }

    var body: some View {
        CardSurface(highlightColor: status?.isConnected == true ? .green : nil) {
            if controller.wifiService == nil {
                HStack(spacing: 12) {
                    Image(systemName: "wifi.slash")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wi-Fi 控制服务未接入")
                            .font(.headline)
                        Text("当前运行环境未注入 WiFiService，无法读取射频参数或切换无线网络。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开系统 Wi-Fi 设置") {
                        controller.openSystemWiFiSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    cardHeader

                    if let status, status.isSSIDRedactedByLocationPrivacy {
                        WiFiLocationAuthBanner(status: status, controller: controller)
                    }

                    telemetryGrid

                    if let entSSID = enterpriseNoticeSSID {
                        enterpriseNoticeBanner(ssid: entSSID)
                    }

                    Divider()

                    switcherSection

                    HStack(spacing: 6) {
                        Image(systemName: "shield.checkmark")
                            .font(.caption2)
                            .foregroundStyle(.teal)
                        Text("切换 Wi-Fi 仅影响无线外网通道，不会改动外接调试网卡的静态多 IP 与路由")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: controller.dataSourceMode) {
            guard controller.wifiService != nil else { return }
            if controller.wifiStatus == nil {
                await controller.refreshWiFiStatus()
            }
            if controller.wifiStatus?.isPowerOn == true && controller.scannedWiFiNetworks.isEmpty {
                await controller.scanWiFiNetworks(forceRefresh: false)
            }
        }
    }

    private var cardHeader: some View {
        let currentStatus = status
        let signalColor = WiFiSignalStrengthIcon.color(for: currentStatus?.signalQuality ?? .unavailable)

        return HStack(spacing: 12) {
            WiFiSignalStrengthIcon(
                quality: currentStatus?.signalQuality ?? .unavailable,
                rssi: currentStatus?.rssi,
                snr: currentStatus?.snr,
                size: 18
            )
            .frame(width: 36, height: 36)
            .background(signalColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(headerTitle)
                        .font(.headline)
                        .lineLimit(1)
                    StatusPill(text: statusPillInfo.text, color: statusPillInfo.color, showDot: true)
                    if let currentStatus, currentStatus.isConnected, currentStatus.channelBand != .unknown {
                        Text(currentStatus.channelBand.compactLabel)
                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.12), in: Capsule())
                    }
                    if controller.isJoiningWiFi {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
                Text(headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                Task { await controller.scanWiFiNetworks(forceRefresh: true) }
            } label: {
                HStack(spacing: 5) {
                    if controller.isScanningWiFi {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.caption)
                    }
                    Text(controller.isScanningWiFi ? "扫描中…" : "扫描附近网络")
                        .font(.caption.weight(.medium))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(currentStatus?.isPowerOn != true || controller.isScanningWiFi)

            Toggle(isOn: Binding(
                get: { currentStatus?.isPowerOn ?? false },
                set: { newValue in
                    Task { await controller.setWiFiPower(newValue) }
                }
            )) {
                Text(currentStatus?.isPowerOn == true ? "开启" : "关闭")
                    .font(.caption.weight(.medium))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }

    private var headerSubtitle: String {
        guard let status else { return "正在获取无线网卡状态" }
        var parts = ["接口 \(status.interfaceName)"]
        if let phy = status.phyMode, !phy.isEmpty {
            parts.append(phy)
        }
        if !status.savedSSIDs.isEmpty {
            parts.append("已保存 \(status.savedSSIDs.count) 个网络")
        }
        return parts.joined(separator: " · ")
    }

    private var telemetryGrid: some View {
        let s = status
        let rssiText = (s?.isConnected == true ? s?.rssi : nil).map { "\($0) dBm" } ?? "—"
        let txText = s?.isConnected == true ? (s?.formattedTransmitRate ?? "—") : "—"
        let phyHint = s?.isConnected == true ? (s?.phyMode ?? "PHY 未知") : "未关联接入点"
        let channelText = s?.isConnected == true ? (s?.channelSummary ?? "—") : "—"
        let channelHint = (s?.isConnected == true && s?.channelNumber != nil) ? "接口 \(s?.interfaceName ?? "en0")" : "未分配信道"
        let noiseSNRText: String = {
            guard let s, s.isConnected else { return "—" }
            var parts: [String] = []
            if let noise = s.noise, noise < 0 {
                parts.append("\(noise) dBm")
            }
            if let snr = s.snr {
                parts.append("SNR \(snr) dB")
            }
            return parts.isEmpty ? "—" : parts.joined(separator: " · ")
        }()
        let snrHint: String = {
            guard let snr = s?.snr, s?.isConnected == true else { return "信噪比不可用" }
            if snr >= 40 { return "信噪比极佳" }
            if snr >= 25 { return "信噪比良好" }
            if snr >= 15 { return "存在轻微干扰" }
            return "环境干扰较强"
        }()
        let securityText = s?.isConnected == true ? (s?.security.displayTitle ?? "—") : "—"
        let securityHint: String = {
            guard let s, s.isConnected else { return "未建立加密链路" }
            return s.security.requiresPassword ? "受保护无线网络" : "无需密码"
        }()

        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
            spacing: 10
        ) {
            telemetryTile(title: "信号强度 RSSI", value: rssiText) {
                StatusPill(
                    text: s?.signalQuality.displayTitle ?? "无信号",
                    color: WiFiSignalStrengthIcon.color(for: s?.signalQuality ?? .unavailable),
                    showDot: true
                )
            }

            telemetryTile(title: "协商速率", value: txText) {
                Text(phyHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            telemetryTile(title: "信道与频宽", value: channelText) {
                Text(channelHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            telemetryTile(title: "噪底与信噪比", value: noiseSNRText) {
                Text(snrHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            telemetryTile(title: "安全协议", value: securityText) {
                Text(securityHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            bssidTelemetryTile(bssid: s?.isConnected == true ? s?.bssid : nil, countryCode: s?.countryCode)
        }
    }

    private func telemetryTile<Footer: View>(
        title: String,
        value: String,
        @ViewBuilder footer: () -> Footer
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.callout, design: .monospaced).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            footer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func bssidTelemetryTile(bssid: String?, countryCode: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("BSSID / 国家码")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if let bssid, !bssid.isEmpty {
                Button {
                    controller.copyToClipboard(bssid, label: "BSSID \(bssid)")
                } label: {
                    HStack(spacing: 5) {
                        Text(bssid)
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击复制 BSSID：\(bssid)")
            } else {
                Text("—")
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .foregroundStyle(.primary)
            }

            Text("国家码：\(countryCode ?? "—")")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func enterpriseNoticeBanner(ssid: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "building.2.crop.circle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
            Text("「\(ssid)」为企业 802.1X 网络，请先在系统设置中首次连接保存后再切回 NetSet 一键切换。")
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("打开系统 Wi-Fi 设置") {
                controller.openSystemWiFiSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.orange)
            Button {
                enterpriseNoticeSSID = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private var switcherSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionHeaderLabel(
                    title: "附近与已保存 Wi-Fi",
                    subtitle: resolvedNetworks.isEmpty ? nil : "共 \(filteredNetworks.count) 个网络",
                    systemImage: "wifi.router"
                )
                Spacer()
                Button {
                    Task { await controller.scanWiFiNetworks(forceRefresh: true) }
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(status?.isPowerOn != true || controller.isScanningWiFi)
            }

            HStack(spacing: 8) {
                TextField("搜索 SSID…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)

                HStack(spacing: 4) {
                    ForEach(NetworkFilter.allCases, id: \.self) { mode in
                        let isSelected = filterMode == mode
                        Button {
                            filterMode = mode
                        } label: {
                            Text(mode.rawValue)
                                .font(.caption2.weight(isSelected ? .semibold : .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                if controller.scannedWiFiNetworks.isEmpty && !(status?.savedSSIDs.isEmpty ?? true) {
                    Text("当前显示已保存列表")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if status?.isPowerOn != true {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.slash")
                        .foregroundStyle(.secondary)
                    Text("Wi-Fi 当前已关闭，开启后可扫描并切换附近网络")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("开启 Wi-Fi") {
                        Task { await controller.setWiFiPower(true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(12)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if filteredNetworks.isEmpty {
                HStack(spacing: 8) {
                    if controller.isScanningWiFi {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在扫描附近 Wi-Fi 网络…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "tray")
                            .foregroundStyle(.secondary)
                        Text(searchText.isEmpty ? "暂未发现匹配的网络，点击「重新扫描」刷新" : "未找到包含「\(searchText)」的网络")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 6) {
                    ForEach(filteredNetworks) { net in
                        networkRow(net)
                    }
                }
            }
        }
    }

    private func networkRow(_ net: WiFiNetworkSummary) -> some View {
        let isHovered = hoveredSSID == net.ssid
        let displayQuality: WiFiSignalQuality = net.rssi < 0 ? net.signalQuality : (net.isCurrent ? .good : .unavailable)
        let rowBG = net.isCurrent
            ? Color.green.opacity(0.09)
            : Color.primary.opacity(isHovered ? 0.065 : 0.03)

        return HStack(spacing: 10) {
            WiFiSignalStrengthIcon(
                quality: displayQuality,
                rssi: net.rssi < 0 ? net.rssi : nil,
                size: 13
            )
            .frame(width: 20)

            Text(net.rssi < 0 ? "\(net.rssi) dBm" : "已保存")
                .font(.system(.caption2, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)

            HStack(spacing: 6) {
                Text(net.ssid)
                    .font(.callout.weight(net.isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if net.isCurrent {
                    StatusPill(text: "当前连接", color: .green, showDot: true)
                } else if net.isSaved {
                    Text("已保存")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }

                if net.channelBand != .unknown {
                    Text(net.channelBand.compactLabel)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(net.channelBand == .band5GHz || net.channelBand == .band6GHz ? .blue : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (net.channelBand == .band5GHz || net.channelBand == .band6GHz ? Color.blue : Color.secondary).opacity(0.11),
                            in: Capsule()
                        )
                }

                if net.apCount > 1 {
                    Text("\(net.apCount) AP")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }

                if net.security.requiresPassword {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help(net.security.displayTitle)
                }
            }

            Spacer(minLength: 8)

            if net.isCurrent {
                Label("已连接", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button(net.isSaved ? "切换" : "连接") {
                    handleSelectNetwork(net)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(controller.isJoiningWiFi)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(rowBG, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(net.isCurrent ? Color.green.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredSSID = hovering ? net.ssid : (hoveredSSID == net.ssid ? nil : hoveredSSID)
        }
        .onTapGesture {
            guard !net.isCurrent, !controller.isJoiningWiFi else { return }
            handleSelectNetwork(net)
        }
    }

    private func handleSelectNetwork(_ net: WiFiNetworkSummary) {
        if net.isSaved || !net.security.requiresPassword {
            enterpriseNoticeSSID = nil
            Task { await controller.connectWiFi(ssid: net.ssid, password: nil) }
        } else if net.security.isEnterprise {
            enterpriseNoticeSSID = net.ssid
        } else {
            enterpriseNoticeSSID = nil
            controller.pendingWiFiPasswordSSID = net.ssid
        }
    }
}

struct MenuBarWiFiSwitcherPanel: View {
    @ObservedObject var controller: NetSetAppController
    let openMainWindow: () -> Void

    @State private var enterpriseNoticeSSID: String?

    private var status: WiFiStatusSnapshot? {
        controller.wifiStatus
    }

    private var networks: [WiFiNetworkSummary] {
        Array(resolvedWiFiNetworkList(scanned: controller.scannedWiFiNetworks, status: status).prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { status?.isPowerOn ?? false },
                    set: { newValue in
                        Task { await controller.setWiFiPower(newValue) }
                    }
                )) {
                    Text("Wi-Fi")
                        .font(.caption2.weight(.semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                Button {
                    Task { await controller.scanWiFiNetworks(forceRefresh: true) }
                } label: {
                    HStack(spacing: 3) {
                        if controller.isScanningWiFi {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        Text("扫描")
                            .font(.caption2.weight(.medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(status?.isPowerOn != true || controller.isScanningWiFi)

                Spacer()

                Button {
                    openMainWindow()
                } label: {
                    Text("打开工作台查看更多")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if let entSSID = enterpriseNoticeSSID {
                HStack(spacing: 6) {
                    Image(systemName: "building.2.crop.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("「\(entSSID)」需先在系统设置中完成 802.1X 连接")
                        .font(.system(size: 10))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("打开系统设置") {
                        controller.openSystemWiFiSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            if status?.isPowerOn != true {
                Text("Wi-Fi 已关闭，开启上方开关即可扫描切换。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else if networks.isEmpty {
                HStack(spacing: 6) {
                    if controller.isScanningWiFi {
                        ProgressView()
                            .controlSize(.mini)
                        Text("正在扫描附近网络…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("暂无可切换网络，点击「扫描」刷新")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(networks) { net in
                            compactNetworkRow(net)
                        }
                    }
                }
                .frame(maxHeight: 185)
            }
        }
        .padding(.top, 4)
    }

    private func compactNetworkRow(_ net: WiFiNetworkSummary) -> some View {
        let quality: WiFiSignalQuality = net.rssi < 0 ? net.signalQuality : (net.isCurrent ? .good : .unavailable)
        return Button {
            guard !net.isCurrent, !controller.isJoiningWiFi else { return }
            if net.isSaved || !net.security.requiresPassword {
                enterpriseNoticeSSID = nil
                Task { await controller.connectWiFi(ssid: net.ssid, password: nil) }
            } else if net.security.isEnterprise {
                enterpriseNoticeSSID = net.ssid
            } else {
                enterpriseNoticeSSID = nil
                controller.pendingWiFiPasswordSSID = net.ssid
            }
        } label: {
            HStack(spacing: 6) {
                WiFiSignalStrengthIcon(
                    quality: quality,
                    rssi: net.rssi < 0 ? net.rssi : nil,
                    size: 12
                )
                .frame(width: 16)

                Text(net.ssid)
                    .font(.caption.weight(net.isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if net.rssi < 0 {
                    Text("\(net.rssi) dBm")
                        .font(.system(size: 9, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if net.channelBand != .unknown {
                    Text(net.channelBand.compactLabel)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.blue.opacity(0.10), in: Capsule())
                }

                if net.security.requiresPassword {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .help(net.security.displayTitle)
                }

                if net.isSaved && !net.isCurrent {
                    Text("已保存")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                if net.isCurrent {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                } else {
                    Text(net.isSaved ? "切换" : "连接")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                net.isCurrent ? Color.green.opacity(0.10) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(controller.isJoiningWiFi)
    }
}
