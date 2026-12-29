import SwiftUI
import NetSetCore

struct InterfacesWorkspaceView: View {
    @ObservedObject var controller: NetSetAppController
    @Binding var selectedInterfaceID: String?

    @State private var showVirtualInterfaces = false
    @State private var aliasDraft = ""
    @State private var gatewayDraft = ""
    @State private var dnsDraft = ""
    @State private var selectedMode: IPv4Mode = .staticManual

    @State private var newIPAddress = ""
    @State private var newIPMask = "255.255.255.0"
    @State private var newIPLabel = ""
    @FocusState private var focusedIPField: IPInputField?

    private enum IPInputField: Hashable {
        case ip, mask, label
    }

    private var allInterfaces: [NetworkInterface] {
        (controller.snapshot?.interfaces ?? []).sorted { $0.serviceOrder < $1.serviceOrder }
    }

    private var visibleInterfaces: [NetworkInterface] {
        allInterfaces.filter { showVirtualInterfaces || !$0.isVirtual }
    }

    private var selectedInterface: NetworkInterface? {
        if let id = selectedInterfaceID,
           let match = allInterfaces.first(where: { $0.id == id }) {
            return match
        }
        return visibleInterfaces.first(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })
            ?? visibleInterfaces.first(where: { $0.isExternalDebugCandidate && $0.isHardwarePresent })
            ?? visibleInterfaces.first(where: { $0.isHardwarePresent && $0.linkStatus == .connected })
            ?? visibleInterfaces.first(where: { $0.isHardwarePresent })
            ?? visibleInterfaces.first
    }

    private var parsedNewIP: Result<(address: String, subnetMask: String), NetworkServiceError>? {
        let raw = newIPAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return IPv4Validation.parseQuickIPv4Input(raw, fallbackMask: newIPMask)
    }

    private var newIPInputHasInlineMask: Bool {
        let raw = newIPAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.contains("/") || raw.contains(where: \.isWhitespace)
    }

    private var newIPValidationError: String? {
        guard let result = parsedNewIP else { return nil }
        switch result {
        case .success(let parsed):
            if let nic = selectedInterface, nic.ipv4.addresses.contains(where: { $0.address == parsed.address }) {
                return "该网卡已存在相同的 IP"
            }
            return nil
        case .failure(let error):
            return error.errorDescription
        }
    }

    private var canAddNewIP: Bool {
        guard case .success(let parsed) = parsedNewIP else { return false }
        if let nic = selectedInterface, nic.ipv4.addresses.contains(where: { $0.address == parsed.address }) {
            return false
        }
        return true
    }

    private var gatewayValidationError: String? {
        let gw = gatewayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if gw.isEmpty { return nil }
        return IPv4Validation.isValidIPv4(gw) ? nil : "网关 IPv4 格式无效"
    }

    private var dnsValidationError: String? {
        let tokens = parseDNSInput(dnsDraft)
        for token in tokens where !IPv4Validation.isValidIPv4(token) {
            return "DNS 地址无效：\(token)"
        }
        return nil
    }

    var body: some View {
        HSplitView {
            interfaceListPane
                .frame(minWidth: 270, idealWidth: 300, maxWidth: 350)

            Group {
                if let nic = selectedInterface {
                    interfaceInspectorPane(nic)
                } else {
                    EmptyStateView(title: "请选择一张网卡", systemImage: "network", description: "在左侧卡片列表中选择需要调试或配置的网卡")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selectedInterfaceID == nil {
                selectedInterfaceID = selectedInterface?.id
            }
            syncDrafts(with: selectedInterface)
        }
        .onChange(of: selectedInterface?.id) { _ in
            syncDrafts(with: selectedInterface)
        }
        .onChange(of: selectedInterface?.ipv4.mode) { newValue in
            if let newValue { selectedMode = newValue }
        }
        .wifiPasswordSheet(controller: controller)
        .task {
            if controller.wifiStatus == nil, controller.wifiService != nil {
                await controller.refreshWiFiStatus()
            }
        }
    }

    private var interfaceListPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("网络接口")
                    .font(.headline)
                Spacer()
                Toggle("显示虚拟口", isOn: $showVirtualInterfaces)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(Array(visibleInterfaces.enumerated()), id: \.element.id) { index, nic in
                        interfaceCard(nic: nic, index: index)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func interfaceCard(nic: NetworkInterface, index: Int) -> some View {
        let isSelected = selectedInterface?.id == nic.id
        let isExternalActive = nic.isExternalDebugCandidate && nic.linkStatus == .connected
        let activeProfileName = controller.snapshot?.profiles.first(where: { $0.id == nic.activeProfileID })?.name
        let accent: Color = nic.kind == .wifi ? .green : (isExternalActive ? .blue : .secondary)

        return Button {
            selectedInterfaceID = nic.id
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: nic.kind.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 30, height: 30)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(nic.displayName)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if nic.kind == .wifi {
                                Text("外网")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.14), in: Capsule())
                            }
                        }
                        HStack(spacing: 6) {
                            Text(nic.bsdName)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Text("·")
                                .foregroundStyle(.secondary)
                            Text("优先级 #\(nic.serviceOrder)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    VStack(spacing: 2) {
                        Button {
                            moveInterface(at: index, offset: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(index > 0 ? .secondary : .quaternary)
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                        .help("提升优先级")

                        Button {
                            moveInterface(at: index, offset: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(index < visibleInterfaces.count - 1 ? .secondary : .quaternary)
                        }
                        .buttonStyle(.plain)
                        .disabled(index >= visibleInterfaces.count - 1)
                        .help("降低优先级")
                    }
                }

                HStack(spacing: 6) {
                    StatusPill(
                        text: nic.effectiveStatusTitle,
                        color: NetSetPalette.linkColor(for: nic.linkStatus),
                        showDot: true
                    )
                    if let speed = nic.linkSpeed {
                        Text(speed)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !nic.ipv4.addresses.isEmpty {
                        Text("\(nic.ipv4.addresses.count) IP")
                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(accent)
                    }
                }

                if let activeProfileName {
                    HStack(spacing: 5) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.blue)
                        Text("方案：\(activeProfileName)")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.blue)
                            .lineLimit(1)
                    }
                } else if let primary = nic.ipv4.primaryAddress {
                    Text(primary.cidrNotation)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                if nic.kind == .wifi, let wifiStatus = controller.wifiStatus {
                    HStack(spacing: 5) {
                        WiFiSignalStrengthIcon(
                            quality: wifiStatus.signalQuality,
                            rssi: wifiStatus.rssi,
                            snr: wifiStatus.snr,
                            size: 10
                        )
                        Text(wifiCardPreviewText(wifiStatus))
                            .font(.system(.caption2, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if nic.isExternalDebugCandidate {
                    HStack(spacing: 8) {
                        if controller.snapshot?.pendingRestoreInterfaceIDs.contains(nic.id) == true {
                            Text("待恢复")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.14), in: Capsule())
                        }
                        Spacer()
                        if controller.snapshot?.dataSourceMode == .mock {
                            Button {
                                Task { await controller.simulateExternalNICPlugToggle(interfaceID: nic.id) }
                            } label: {
                                Label(nic.linkStatus == .connected ? "模拟拔出" : "模拟重插", systemImage: nic.linkStatus == .connected ? "eject" : "cable.connector")
                                    .font(.caption2.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.10) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? accent.opacity(0.75) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.6 : 1)
            )
            .opacity(!nic.isHardwarePresent && !nic.isVirtual && nic.isEnabled ? 0.72 : 1.0)
        }
        .buttonStyle(.plain)
    }

    private func interfaceInspectorPane(_ nic: NetworkInterface) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if controller.snapshot?.pendingRestoreInterfaceIDs.contains(nic.id) == true {
                    pendingRestoreWarningCard(nic)
                }
                basicInfoCard(nic)
                if nic.kind == .wifi {
                    WiFiDetailAndSwitcherCard(controller: controller)
                }
                if nic.isEnabled && !nic.isHardwarePresent && !nic.isVirtual {
                    unpluggedHardwareBanner(nic)
                }
                ipv4MultiAddressCard(nic)
                gatewayAndDNSCard(nic)
            }
            .padding(20)
        }
    }

    private func unpluggedHardwareBanner(_ nic: NetworkInterface) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cable.connector.slash")
                .font(.callout)
                .foregroundStyle(.orange)
            Text("该网卡（\(nic.bsdName)）当前未插入电脑：可修改系统主 IP 或恢复 DHCP，但需插上对应物理网卡后才能添加多个静态副 IP。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private func pendingRestoreWarningCard(_ nic: NetworkInterface) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("检测到方案 IP / 路由缺失，等待恢复")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text("该外接网卡当前生效的 IP 与路由与其绑定方案不一致（常见于 USB 网卡重新插拔或系统睡眠唤醒后），可一键恢复方案内的全部静态 IP 与关联路由。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Spacer()
                Button {
                    Task { await controller.restoreActiveProfile(onInterfaceID: nic.id) }
                } label: {
                    Label("一键恢复方案 IP", systemImage: "arrow.uturn.backward.circle.fill")
                        .font(.callout.weight(.bold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.orange)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.55), lineWidth: 1.4)
        )
    }

    private func basicInfoCard(_ nic: NetworkInterface) -> some View {
        CardSurface(highlightColor: nic.isExternalDebugCandidate && nic.linkStatus == .connected ? .blue : nil) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    HStack(spacing: 12) {
                        Image(systemName: nic.kind.symbolName)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(nic.kind == .wifi ? .green : .blue)
                            .frame(width: 48, height: 48)
                            .background((nic.kind == .wifi ? Color.green : Color.blue).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(nic.displayName)
                                    .font(.title3.weight(.semibold))
                                StatusPill(
                                    text: nic.effectiveStatusTitle,
                                    color: NetSetPalette.linkColor(for: nic.linkStatus),
                                    showDot: true
                                )
                            }
                            Text("\(nic.hardwarePortName) · \(nic.kind.displayTitle)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    Toggle(isOn: Binding(
                        get: { nic.isEnabled },
                        set: { newValue in
                            Task { await controller.setInterfaceEnabled(newValue, interfaceID: nic.id) }
                        }
                    )) {
                        Text(nic.isEnabled ? "已启用" : "已停用")
                            .font(.caption.weight(.medium))
                    }
                    .toggleStyle(.switch)
                }

                HStack(spacing: 8) {
                    Text("备注名")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("如：绿联 USB-C 千兆口", text: $aliasDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    Button("保存备注") {
                        Task { await controller.setInterfaceAlias(aliasDraft, interfaceID: nic.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    if nic.isExternalDebugCandidate, controller.snapshot?.dataSourceMode == .live {
                        Toggle(isOn: Binding(
                            get: { controller.snapshot?.autoRestoreOnReplug ?? true },
                            set: { newValue in
                                Task { await controller.setAutoRestoreOnReplug(newValue) }
                            }
                        )) {
                            Text("重插自动恢复")
                                .font(.caption.weight(.medium))
                        }
                        .toggleStyle(.switch)
                        .help("网卡重新插入或唤醒后，自动恢复绑定方案的静态 IP 与关联路由")
                    }

                    if nic.isExternalDebugCandidate {
                        Button {
                            Task { await controller.resetInterfaceToDHCP(interfaceID: nic.id) }
                        } label: {
                            Label("恢复 DHCP", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 10) {
                    infoChip(title: "BSD 名", value: nic.bsdName)
                    if let svc = nic.serviceName, !svc.isEmpty, svc != nic.hardwarePortName {
                        infoChip(title: "服务名", value: svc)
                    }
                    infoChip(title: "MAC 地址", value: nic.macAddress)
                    infoChip(title: "速率", value: nic.linkSpeed ?? "—")
                    infoChip(title: "MTU", value: "\(nic.mtu)")
                    infoChip(title: "服务顺序", value: "#\(nic.serviceOrder)")
                }
            }
        }
    }

    private func infoChip(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced).weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func ipv4MultiAddressCard(_ nic: NetworkInterface) -> some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeaderLabel(
                        title: "IPv4 地址配置",
                        subtitle: "支持单网卡绑定多个纯静态调试 IP",
                        systemImage: "number.square"
                    )
                    Spacer()
                    Picker("模式", selection: $selectedMode) {
                        ForEach(IPv4Mode.allCases) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 320)
                    .onChange(of: selectedMode) { newMode in
                        guard newMode != nic.ipv4.mode else { return }
                        var updated = nic.ipv4
                        updated.mode = newMode
                        Task { await controller.applyIPv4Configuration(updated, toInterfaceID: nic.id) }
                    }
                }

                prominentAddStaticIPBox(for: nic)

                if nic.ipv4.addresses.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "tray")
                            .foregroundStyle(.secondary)
                        Text(nic.ipv4.mode == .disabled ? "当前接口 IPv4 已停用" : "暂无 IPv4 地址，在上方输入框输入并按回车即可添加")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    VStack(spacing: 8) {
                        ForEach(nic.ipv4.addresses) { entry in
                            HStack(spacing: 12) {
                                Text(entry.isPrimary ? "主 IP" : "别名")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(entry.isPrimary ? .white : .blue)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(entry.isPrimary ? Color.blue : Color.blue.opacity(0.14), in: Capsule())

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(entry.cidrNotation)
                                            .font(.system(.body, design: .monospaced).weight(.semibold))
                                        if !entry.label.isEmpty {
                                            Text(entry.label)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.primary.opacity(0.05), in: Capsule())
                                        }
                                    }
                                    Text("子网掩码：\(entry.subnetMask)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button {
                                    controller.copyToClipboard(entry.address, label: entry.address)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                                .help("复制 IP")

                                if !entry.isPrimary {
                                    Button("设为主 IP") {
                                        Task { await controller.setPrimaryIP(entryID: entry.id, onInterfaceID: nic.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }

                                Button(role: .destructive) {
                                    Task { await controller.removeIP(entryID: entry.id, fromInterfaceID: nic.id) }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.red.opacity(0.85))
                                .help("删除此 IP")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private func prominentAddStaticIPBox(for nic: NetworkInterface) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("快速新增静态 IP")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("支持 192.168.50.10 或 192.168.50.10/24 · 按 ↵ 回车自动添加")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("IP 地址 / CIDR，如 192.168.50.10/24", text: $newIPAddress)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .frame(minWidth: 165)
                    .focused($focusedIPField, equals: .ip)
                    .onSubmit { submitNewIP(for: nic) }

                TextField("子网掩码", text: $newIPMask)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .frame(width: 136)
                    .disabled(newIPInputHasInlineMask)
                    .opacity(newIPInputHasInlineMask ? 0.55 : 1)
                    .focused($focusedIPField, equals: .mask)
                    .onSubmit { submitNewIP(for: nic) }

                TextField("标签（如 管理口）", text: $newIPLabel)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 116)
                    .focused($focusedIPField, equals: .label)
                    .onSubmit { submitNewIP(for: nic) }

                Button {
                    submitNewIP(for: nic)
                } label: {
                    Label("添加 ↵", systemImage: "plus.circle.fill")
                        .font(.callout.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .fixedSize()
                .disabled(!canAddNewIP)
            }

            HStack(spacing: 10) {
                subnetPrefixBadge

                CIDRMaskPresetRow(currentMask: effectiveNewIPMask ?? "") { mask in
                    newIPMask = mask
                }

                Spacer()

                if let err = newIPValidationError {
                    Text(err)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    newIPValidationError != nil ? Color.red.opacity(0.55) : Color.accentColor.opacity(0.45),
                    lineWidth: 1.5
                )
        )
    }

    /// The subnet mask that will actually be applied: an inline `/xx` (or space-separated mask)
    /// in the IP input wins over the mask field.
    private var effectiveNewIPMask: String? {
        if newIPInputHasInlineMask, case .success(let parsed) = parsedNewIP {
            return parsed.subnetMask
        }
        return newIPMask
    }

    /// Crisp badge telling the user exactly which mask prefix will be applied when submitting
    /// the IP field: `将应用掩码 /xx` for a plain IP, `已识别掩码 /xx (mask)` when inline `/xx` is typed.
    @ViewBuilder
    private var subnetPrefixBadge: some View {
        if newIPInputHasInlineMask, case .success(let parsed) = parsedNewIP {
            let prefix = IPv4Validation.prefixLength(fromMask: parsed.subnetMask) ?? 0
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                Text("已识别掩码 /\(prefix) (\(parsed.subnetMask))")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
            }
            .foregroundStyle(.blue)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.blue.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.blue.opacity(0.45), lineWidth: 1))
            .help("输入中已包含 /xx，将忽略掩码输入框并直接应用该掩码")
        } else if let prefix = IPv4Validation.prefixLength(fromMask: newIPMask) {
            HStack(spacing: 5) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 10, weight: .semibold))
                Text("将应用掩码 /\(prefix)")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1))
            .help("输入纯 IP（不含 /xx）时将套用该掩码；点击右侧 /xx 快捷片可切换")
        } else {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text("掩码无效")
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
            }
            .foregroundStyle(.red)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.red.opacity(0.14), in: Capsule())
            .help("子网掩码无效（需为连续掩码），请修正掩码输入框")
        }
    }

    private func submitNewIP(for nic: NetworkInterface) {
        guard case .success(let parsed) = parsedNewIP else { return }
        guard !nic.ipv4.addresses.contains(where: { $0.address == parsed.address }) else { return }
        let entry = IPv4AddressEntry(
            address: parsed.address,
            subnetMask: parsed.subnetMask,
            label: newIPLabel.trimmingCharacters(in: .whitespacesAndNewlines),
            isPrimary: nic.ipv4.addresses.isEmpty
        )
        Task {
            await controller.addAliasIP(entry, toInterfaceID: nic.id)
            if controller.errorMessage == nil {
                newIPAddress = ""
                newIPLabel = ""
                focusedIPField = .ip
            }
        }
    }

    private func gatewayAndDNSCard(_ nic: NetworkInterface) -> some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeaderLabel(
                    title: "网关与 DNS",
                    subtitle: "按需配置，直连调试默认留空",
                    systemImage: "arrow.triangle.branch"
                )

                HStack(spacing: 8) {
                    Image(systemName: "shield.checkmark")
                        .foregroundStyle(.teal)
                    Text("留空防断网：直连调试不设默认网关，可避免劫持 Wi-Fi 默认路由导致无法访问外网。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                    GridRow {
                        Text("默认网关")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .trailing)
                        HStack(spacing: 8) {
                            TextField("留空（推荐）", text: $gatewayDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                                .frame(maxWidth: 240)
                            if !gatewayDraft.isEmpty {
                                Button("清空") {
                                    gatewayDraft = ""
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if let err = gatewayValidationError {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    GridRow {
                        Text("DNS 服务器")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 72, alignment: .trailing)
                        HStack(spacing: 8) {
                            TextField("多个以逗号分隔，如 223.5.5.5, 114.114.114.114", text: $dnsDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.callout, design: .monospaced))
                            if let err = dnsValidationError {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button {
                        let gw = gatewayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        let updated = IPv4Configuration(
                            mode: selectedMode,
                            addresses: nic.ipv4.addresses,
                            router: gw.isEmpty ? nil : gw,
                            dnsServers: parseDNSInput(dnsDraft)
                        )
                        Task { await controller.applyIPv4Configuration(updated, toInterfaceID: nic.id) }
                    } label: {
                        Label("应用配置", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(gatewayValidationError != nil || dnsValidationError != nil)
                }
            }
        }
    }

    private func syncDrafts(with nic: NetworkInterface?) {
        guard let nic else { return }
        aliasDraft = nic.customAlias ?? ""
        selectedMode = nic.ipv4.mode
        gatewayDraft = nic.ipv4.router ?? ""
        dnsDraft = nic.ipv4.dnsServers.joined(separator: ", ")
    }

    private func moveInterface(at index: Int, offset: Int) {
        var ids = allInterfaces.map(\.id)
        let currentNIC = visibleInterfaces[index]
        let targetNIC = visibleInterfaces[index + offset]
        guard let fromIdx = ids.firstIndex(of: currentNIC.id),
              let toIdx = ids.firstIndex(of: targetNIC.id) else { return }
        ids.swapAt(fromIdx, toIdx)
        Task { await controller.reorderInterfaces(orderedIDs: ids) }
    }

    private func wifiCardPreviewText(_ status: WiFiStatusSnapshot) -> String {
        if !status.isPowerOn { return "Wi-Fi 已关闭" }
        guard status.isConnected else { return "未连接 Wi-Fi" }
        var parts: [String] = []
        if let ssid = status.ssid, !ssid.isEmpty {
            parts.append(ssid)
        }
        if let rssi = status.rssi, rssi < 0 {
            parts.append("\(rssi) dBm")
        }
        if let rate = status.formattedTransmitRate {
            parts.append(rate)
        }
        return parts.isEmpty ? "已连接" : parts.joined(separator: " · ")
    }

    private func parseDNSInput(_ raw: String) -> [String] {
        raw.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " || $0 == ";" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
