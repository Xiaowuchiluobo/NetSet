import SwiftUI
import AppKit
import NetSetCore

public struct NetSetMenuBarRootView: View {
    public let controller: NetSetAppController
    public let openMainWindow: () -> Void

    @State private var showQuickAddForm = false
    @State private var quickIP = ""
    @State private var quickMask = "255.255.255.0"
    @State private var quickLabel = ""
    @State private var hoveredIPID: UUID?

    public init(controller: NetSetAppController, openMainWindow: @escaping () -> Void) {
        self.controller = controller
        self.openMainWindow = openMainWindow
    }

    private var snapshot: NetworkSnapshot? { controller.snapshot }

    private var activeExternalNIC: NetworkInterface? {
        snapshot?.externalDebugInterfaces.first(where: { $0.linkStatus == .connected })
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

    private var quickIPValidationError: String? {
        let ip = quickIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let mask = quickMask.trimmingCharacters(in: .whitespacesAndNewlines)
        if ip.isEmpty { return nil }
        if !IPv4Validation.isValidIPv4(ip) { return "IPv4 地址格式无效" }
        if !IPv4Validation.isValidSubnetMask(mask) { return "子网掩码无效" }
        return nil
    }

    private var canSubmitQuickIP: Bool {
        let ip = quickIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let mask = quickMask.trimmingCharacters(in: .whitespacesAndNewlines)
        return IPv4Validation.isValidIPv4(ip) && IPv4Validation.isValidSubnetMask(mask)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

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
        .animation(.easeInOut(duration: 0.2), value: showQuickAddForm)
        .task {
            if controller.snapshot == nil {
                await controller.refresh()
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
                        Text("原型 A")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                    }
                    if let mode = snapshot?.dataSourceMode {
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

    private var dualStatusStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "wifi")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(wifiNIC?.linkStatus == .connected ? .green : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        (wifiNIC?.linkStatus == .connected ? Color.green : Color.secondary).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text("外网通道 · Wi-Fi")
                            .font(.caption2.weight(.semibold))
                        Circle()
                            .fill(wifiNIC?.linkStatus == .connected ? Color.green : Color.secondary)
                            .frame(width: 5, height: 5)
                    }
                    Text(wifiNIC?.ipv4.primaryAddress?.address ?? "未连接")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("保持在线")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.24), lineWidth: 1)
            )
        }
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

                    Button {
                        showQuickAddForm.toggle()
                    } label: {
                        Image(systemName: showQuickAddForm ? "minus.circle.fill" : "plus.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .help(showQuickAddForm ? "收起快速添加" : "快速追加静态 IP")
                }

                Text("MAC: \(nic.macAddress)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)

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

                if showQuickAddForm {
                    quickAddForm(for: nic)
                }
            }
        }
    }

    private func quickAddForm(for nic: NetworkInterface) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            HStack(spacing: 6) {
                TextField("IP 如 192.168.50.10", text: $quickIP)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                TextField("掩码", text: $quickMask)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 118)
            }
            CIDRMaskPresetRow(currentMask: quickMask) { selected in
                quickMask = selected
            }
            HStack(spacing: 6) {
                TextField("备注标签（可选）", text: $quickLabel)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("添加") {
                    let entry = IPv4AddressEntry(
                        address: quickIP.trimmingCharacters(in: .whitespacesAndNewlines),
                        subnetMask: quickMask.trimmingCharacters(in: .whitespacesAndNewlines),
                        label: quickLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                        isPrimary: false
                    )
                    Task {
                        await controller.addAliasIP(entry, toInterfaceID: nic.id)
                        if controller.errorMessage == nil {
                            quickIP = ""
                            quickLabel = ""
                            showQuickAddForm = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canSubmitQuickIP)
            }
            if let err = quickIPValidationError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(.top, 2)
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
}
