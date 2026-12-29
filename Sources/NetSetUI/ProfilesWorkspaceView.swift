import SwiftUI
import NetSetCore

struct ProfilesWorkspaceView: View {
    let controller: NetSetAppController

    @State private var searchText = ""
    @State private var selectedCategory = "全部"
    @State private var editingProfile: DeviceProfile?
    @State private var isCreatingNew = false

    private var profiles: [DeviceProfile] {
        controller.snapshot?.profiles ?? []
    }

    private var categories: [String] {
        let unique = Array(Set(profiles.map(\.category))).sorted()
        return ["全部"] + unique
    }

    private var filteredProfiles: [DeviceProfile] {
        profiles.filter { profile in
            let matchesCategory = (selectedCategory == "全部" || profile.category == selectedCategory)
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesSearch = q.isEmpty
                || profile.name.lowercased().contains(q)
                || profile.category.lowercased().contains(q)
                || profile.ipv4.addresses.contains(where: { $0.address.contains(q) })
            return matchesCategory && matchesSearch
        }
    }

    private var connectedExternalNIC: NetworkInterface? {
        controller.snapshot?.externalDebugInterfaces.first(where: { $0.linkStatus == .connected })
            ?? controller.snapshot?.externalDebugInterfaces.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    TextField("搜索方案名称、分类或 IP…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 280)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(categories, id: \.self) { category in
                                let active = selectedCategory == category
                                Button {
                                    selectedCategory = category
                                } label: {
                                    Text(category)
                                        .font(.caption.weight(active ? .semibold : .regular))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            active ? Color.accentColor : Color.primary.opacity(0.06),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(active ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Spacer()

                    Button {
                        isCreatingNew = true
                        editingProfile = DeviceProfile(
                            name: "",
                            category: "通用调试",
                            accentColorName: "teal",
                            isPinned: true,
                            target: .anyConnectedExternalEthernet,
                            ipv4: IPv4Configuration(
                                mode: .staticManual,
                                addresses: [
                                    IPv4AddressEntry(address: "192.168.10.2", subnetMask: "255.255.255.0", label: "主调试口", isPrimary: true)
                                ],
                                router: nil,
                                dnsServers: []
                            ),
                            routes: [],
                            notes: ""
                        )
                    } label: {
                        Label("新建方案", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }

                if filteredProfiles.isEmpty {
                    ContentUnavailableView("无匹配设备方案", systemImage: "square.stack.3d.up.slash", description: Text("尝试调整筛选条件，或点击右上角新建方案"))
                        .padding(.top, 40)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 340), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(filteredProfiles) { profile in
                            profileCard(profile)
                        }
                    }
                }
            }
            .padding(20)
        }
        .sheet(item: $editingProfile) { draft in
            ProfileEditorSheet(
                initialProfile: draft,
                isNew: isCreatingNew,
                availableInterfaces: controller.snapshot?.externalDebugInterfaces ?? [],
                onSave: { saved in
                    Task { await controller.saveDeviceProfile(saved) }
                    editingProfile = nil
                },
                onCancel: {
                    editingProfile = nil
                }
            )
        }
    }

    private func profileCard(_ profile: DeviceProfile) -> some View {
        let accent = NetSetPalette.accentColor(named: profile.accentColorName)
        let isActive = connectedExternalNIC?.activeProfileID == profile.id

        return CardSurface(padding: 0, cornerRadius: 14, highlightColor: isActive ? accent : nil) {
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(height: 4)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(profile.name)
                                    .font(.headline)
                                if isActive {
                                    StatusPill(text: "当前生效", color: .green, systemImage: "checkmark.circle.fill")
                                }
                            }
                            HStack(spacing: 6) {
                                StatusPill(text: profile.category, color: accent)
                                Text(profile.target.displayTitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        Button {
                            var updated = profile
                            updated.isPinned.toggle()
                            Task { await controller.saveDeviceProfile(updated) }
                        } label: {
                            Image(systemName: profile.isPinned ? "pin.fill" : "pin")
                                .font(.caption)
                                .foregroundStyle(profile.isPinned ? accent : .secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(profile.isPinned ? "取消置顶菜单栏" : "置顶到菜单栏")
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("静态 IP (\(profile.ipv4.addresses.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        FlowChipsView(items: profile.ipv4.addresses.map(\.cidrNotation), accent: accent)
                    }

                    HStack(spacing: 12) {
                        Label("\(profile.routes.count) 条关联路由", systemImage: "point.3.connected.trianglepath.dotted")
                            .font(.caption2)
                            .foregroundStyle(profile.routes.isEmpty ? Color.secondary : accent)
                        if let router = profile.ipv4.router, !router.isEmpty {
                            Label("网关 \(router)", systemImage: "arrow.triangle.branch")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        } else {
                            Label("无默认网关（保 Wi-Fi）", systemImage: "wifi")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }

                    if !profile.notes.isEmpty {
                        Text(profile.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Divider()

                    HStack {
                        Button {
                            Task { await controller.applyDeviceProfile(profile.id, toInterfaceID: connectedExternalNIC?.id) }
                        } label: {
                            Label(isActive ? "重新应用" : "一键应用", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                        .controlSize(.small)

                        Spacer()

                        Button {
                            isCreatingNew = false
                            editingProfile = profile
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            Task { await controller.deleteDeviceProfile(profile.id) }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("删除方案")
                    }
                }
                .padding(14)
            }
        }
    }
}

private struct FlowChipsView: View {
    let items: [String]
    let accent: Color

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                Text(item)
                    .font(.system(.caption2, design: .monospaced).weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
    }
}

struct ProfileEditorSheet: View {
    let isNew: Bool
    let availableInterfaces: [NetworkInterface]
    let onSave: (DeviceProfile) -> Void
    let onCancel: () -> Void

    @State private var draft: DeviceProfile
    @State private var targetMode: TargetMode = .anyExternal
    @State private var selectedTargetMAC = ""

    @State private var newIP = ""
    @State private var newMask = "255.255.255.0"
    @State private var newLabel = ""

    @State private var newRouteCIDR = ""
    @State private var newRouteGW = ""
    @State private var newRouteDirect = false
    @State private var newRouteNote = ""

    private enum TargetMode: Hashable {
        case anyExternal
        case specific
    }

    init(
        initialProfile: DeviceProfile,
        isNew: Bool,
        availableInterfaces: [NetworkInterface],
        onSave: @escaping (DeviceProfile) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.isNew = isNew
        self.availableInterfaces = availableInterfaces
        self.onSave = onSave
        self.onCancel = onCancel
        _draft = State(initialValue: initialProfile)

        switch initialProfile.target {
        case .anyConnectedExternalEthernet:
            _targetMode = State(initialValue: .anyExternal)
            _selectedTargetMAC = State(initialValue: availableInterfaces.first?.macAddress ?? "")
        case .specificInterface(let mac, _):
            _targetMode = State(initialValue: .specific)
            _selectedTargetMAC = State(initialValue: mac)
        }
    }

    private var canAddIP: Bool {
        IPv4Validation.isValidIPv4(newIP.trimmingCharacters(in: .whitespacesAndNewlines))
            && IPv4Validation.isValidSubnetMask(newMask.trimmingCharacters(in: .whitespacesAndNewlines))
            && !draft.ipv4.addresses.contains(where: { $0.address == newIP.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    private var canAddRoute: Bool {
        let cidrOK = IPv4Validation.isValidCIDR(newRouteCIDR.trimmingCharacters(in: .whitespacesAndNewlines))
        let gw = newRouteGW.trimmingCharacters(in: .whitespacesAndNewlines)
        let gwOK = newRouteDirect || gw.isEmpty || IPv4Validation.isValidIPv4(gw)
        return cidrOK && gwOK
    }

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.ipv4.addresses.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isNew ? "新建设备方案" : "编辑设备方案")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("保存方案") {
                    var final = draft
                    final.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if targetMode == .anyExternal {
                        final.target = .anyConnectedExternalEthernet
                    } else if let nic = availableInterfaces.first(where: { $0.macAddress == selectedTargetMAC }) {
                        final.target = .specificInterface(macAddress: nic.macAddress, fallbackName: nic.displayName)
                    }
                    if !final.ipv4.addresses.isEmpty, !final.ipv4.addresses.contains(where: \.isPrimary) {
                        final.ipv4.addresses[0].isPrimary = true
                    }
                    onSave(final)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
            .padding(18)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    CardSurface(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("基本信息").font(.headline)
                            HStack(spacing: 12) {
                                TextField("方案名称（如：华为核心交换机）", text: $draft.name)
                                    .textFieldStyle(.roundedBorder)
                                TextField("分类", text: $draft.category)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 150)
                            }

                            HStack(spacing: 10) {
                                Text("标识色").font(.caption).foregroundStyle(.secondary)
                                ForEach(DeviceProfile.availableAccentColors, id: \.self) { colorName in
                                    let selected = draft.accentColorName == colorName
                                    Button {
                                        draft.accentColorName = colorName
                                    } label: {
                                        Circle()
                                            .fill(NetSetPalette.accentColor(named: colorName))
                                            .frame(width: 20, height: 20)
                                            .overlay(
                                                Circle()
                                                    .strokeBorder(Color.primary, lineWidth: selected ? 2 : 0)
                                                    .padding(-3)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .help(NetSetPalette.colorDisplayName(named: colorName))
                                }
                                Spacer()
                                Toggle("置顶到状态栏", isOn: $draft.isPinned)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                            }

                            HStack(spacing: 10) {
                                Picker("目标网卡", selection: $targetMode) {
                                    Text("任意已插入外接网卡").tag(TargetMode.anyExternal)
                                    Text("绑定指定网卡 (MAC)").tag(TargetMode.specific)
                                }
                                .frame(maxWidth: 280)

                                if targetMode == .specific {
                                    Picker("选择网卡", selection: $selectedTargetMAC) {
                                        ForEach(availableInterfaces) { nic in
                                            Text("\(nic.displayName) (\(nic.macAddress))").tag(nic.macAddress)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    CardSurface(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("静态多 IP 列表（至少 1 条）").font(.headline)
                            ForEach(draft.ipv4.addresses) { entry in
                                HStack {
                                    Text(entry.isPrimary ? "主" : "副")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(entry.isPrimary ? .white : .blue)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(entry.isPrimary ? Color.blue : Color.blue.opacity(0.14), in: Capsule())
                                    Text(entry.cidrNotation)
                                        .font(.system(.callout, design: .monospaced))
                                    Text(entry.label)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if !entry.isPrimary {
                                        Button("设为主 IP") {
                                            for idx in draft.ipv4.addresses.indices {
                                                draft.ipv4.addresses[idx].isPrimary = (draft.ipv4.addresses[idx].id == entry.id)
                                            }
                                        }
                                        .controlSize(.mini)
                                    }
                                    Button(role: .destructive) {
                                        draft.ipv4.addresses.removeAll { $0.id == entry.id }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }

                            HStack(spacing: 8) {
                                TextField("IPv4 地址", text: $newIP)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.caption, design: .monospaced))
                                TextField("子网掩码", text: $newMask)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.caption, design: .monospaced))
                                    .frame(width: 135)
                                TextField("标签", text: $newLabel)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 110)
                                Button("添加") {
                                    draft.ipv4.addresses.append(
                                        IPv4AddressEntry(
                                            address: newIP.trimmingCharacters(in: .whitespacesAndNewlines),
                                            subnetMask: newMask.trimmingCharacters(in: .whitespacesAndNewlines),
                                            label: newLabel.trimmingCharacters(in: .whitespacesAndNewlines),
                                            isPrimary: draft.ipv4.addresses.isEmpty
                                        )
                                    )
                                    newIP = ""
                                    newLabel = ""
                                }
                                .disabled(!canAddIP)
                            }
                            CIDRMaskPresetRow(currentMask: newMask) { newMask = $0 }
                        }
                    }

                    CardSurface(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("关联静态路由（随方案切换自动增删）").font(.headline)
                            ForEach(draft.routes) { rule in
                                HStack {
                                    Text(rule.destinationCIDR)
                                        .font(.system(.callout, design: .monospaced).weight(.medium))
                                    Text(rule.useInterfaceDirectly ? "→ 直连出口" : "→ \(rule.gateway ?? "—")")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text(rule.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button(role: .destructive) {
                                        draft.routes.removeAll { $0.id == rule.id }
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }

                            HStack(spacing: 8) {
                                TextField("目标网段 10.20.0.0/16", text: $newRouteCIDR)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.caption, design: .monospaced))
                                if !newRouteDirect {
                                    TextField("网关 10.10.1.1", text: $newRouteGW)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(.caption, design: .monospaced))
                                        .frame(width: 130)
                                }
                                Toggle("直连", isOn: $newRouteDirect)
                                    .controlSize(.small)
                                TextField("备注", text: $newRouteNote)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 110)
                                Button("添加") {
                                    let gw = newRouteGW.trimmingCharacters(in: .whitespacesAndNewlines)
                                    draft.routes.append(
                                        ProfileRouteRule(
                                            destinationCIDR: newRouteCIDR.trimmingCharacters(in: .whitespacesAndNewlines),
                                            gateway: newRouteDirect || gw.isEmpty ? nil : gw,
                                            useInterfaceDirectly: newRouteDirect,
                                            note: newRouteNote.trimmingCharacters(in: .whitespacesAndNewlines)
                                        )
                                    )
                                    newRouteCIDR = ""
                                    newRouteGW = ""
                                    newRouteNote = ""
                                }
                                .disabled(!canAddRoute)
                            }
                        }
                    }

                    CardSurface(padding: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("备注说明").font(.headline)
                            TextField("记录设备默认账户、调试注意事项等…", text: $draft.notes, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(2...4)
                        }
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 680, height: 610)
    }
}
