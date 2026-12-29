import SwiftUI
import NetSetCore

// MARK: - Live ARP Table Tool Module

public struct LiveArpTableToolModule: NetToolModule {
    public let id = "arp-table"
    public let title = "ARP 邻居表"
    public let subtitle = "快速发现直连设备 IP 与 MAC 地址，辅助定位未知出厂地址设备"
    public let systemImage = "network"
    public let category: ToolCategory = .routing
    public let phaseNote = "已就绪"
    public let isImplemented = true

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(ArpTableToolView(context: context))
    }
}

// MARK: - ARP Table View

struct ArpTableToolView: View {
    let context: ToolLaunchContext

    @State private var entries: [ArpEntry] = []
    @State private var isLoading = false
    @State private var statusMessage: String?
    @State private var statusIsError = true
    @State private var interfaceFilter: String = "全部"
    @State private var searchText = ""
    @State private var hideIncomplete = false
    @State private var hideLocalPermanent = false
    @State private var isSweeping = false
    @State private var sweepCompleted = 0
    @State private var sweepTask: Task<Void, Never>?

    private let sweepTotal = 254
    private let allInterfacesOption = "全部"

    private var interfaceFilterOptions: [String] {
        let names = context.interfaces
            .sorted { $0.serviceOrder < $1.serviceOrder }
            .map(\.bsdName)
        var seen = Set<String>()
        return [allInterfacesOption] + names.filter { seen.insert($0).inserted }
    }

    private var localIPv4Addresses: Set<String> {
        Set(context.interfaces.flatMap { $0.ipv4.addresses.map(\.address) })
    }

    private var filteredEntries: [ArpEntry] {
        entries.filter { entry in
            if interfaceFilter != allInterfacesOption, entry.interfaceName != interfaceFilter {
                return false
            }
            if hideIncomplete && entry.isIncomplete {
                return false
            }
            if hideLocalPermanent && entry.isPermanent && localIPv4Addresses.contains(entry.ipAddress) {
                return false
            }
            if !searchText.isEmpty {
                let query = searchText.lowercased()
                let haystacks = [entry.ipAddress, entry.macAddress, entry.interfaceName, entry.vendor ?? ""]
                if !haystacks.contains(where: { $0.lowercased().contains(query) }) {
                    return false
                }
            }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            filterBar

            if isSweeping {
                sweepProgressView
            }

            if let message = statusMessage {
                statusBanner(message)
            }

            tableHeader

            tableBody
        }
        .padding(20)
        .task {
            await loadArpTable()
        }
        .onDisappear {
            sweepTask?.cancel()
        }
    }

    // MARK: Filter Bar

    private var filterBar: some View {
        HStack(spacing: 12) {
            Picker("网卡", selection: $interfaceFilter) {
                ForEach(interfaceFilterOptions, id: \.self) { option in
                    Text(option).tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 150)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索 IP / MAC / 厂商", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.callout)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .frame(width: 250)

            Toggle("隐藏不完整", isOn: $hideIncomplete)
            Toggle("隐藏本机永久项", isOn: $hideLocalPermanent)

            Spacer(minLength: 8)

            if isSweeping {
                Button {
                    sweepTask?.cancel()
                } label: {
                    Label("停止发现", systemImage: "stop.fill")
                }
                .tint(.red)
            } else {
                Button {
                    startSweep()
                } label: {
                    Label("网段发现", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.borderedProminent)
            }

            Button {
                Task { await loadArpTable() }
            } label: {
                Label("刷新 ARP", systemImage: "arrow.clockwise")
            }
            .disabled(isLoading)
        }
    }

    // MARK: Sweep Progress

    private var sweepProgressView: some View {
        HStack(spacing: 10) {
            ProgressView(value: Double(sweepCompleted), total: Double(sweepTotal))
                .frame(maxWidth: 320)
            Text("\(sweepCompleted)/\(sweepTotal) 已探测")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if sweepCompleted >= sweepTotal {
                Text("探测完成，正在刷新 ARP 表…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func statusBanner(_ message: String) -> some View {
        let color: Color = statusIsError ? .red : .green
        return HStack(spacing: 8) {
            Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(color)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Table

    private var tableHeader: some View {
        HStack(spacing: 10) {
            columnLabel("IP 地址", width: 140)
            columnLabel("MAC 地址", width: 160)
            columnLabel("厂商", width: 100)
            columnLabel("网卡", width: 80)
            columnLabel("标志", width: 150)
            columnLabel("操作", width: 130)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func columnLabel(_ title: String, width: CGFloat) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: .leading)
    }

    private var tableBody: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if filteredEntries.isEmpty {
                    Text(isLoading ? "正在读取 ARP 表…" : "没有匹配的 ARP 邻居")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
                } else {
                    ForEach(filteredEntries) { entry in
                        entryRow(entry)
                        Divider().opacity(0.5)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.6),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func entryRow(_ entry: ArpEntry) -> some View {
        HStack(spacing: 10) {
            Button {
                context.onCopyText?(entry.ipAddress, "IP 地址 \(entry.ipAddress)")
            } label: {
                Text(entry.ipAddress)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .help("点击复制 IP")
            .frame(width: 140, alignment: .leading)

            Button {
                context.onCopyText?(entry.macAddress, "MAC 地址 \(entry.macAddress)")
            } label: {
                Text(entry.macAddress)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(entry.isIncomplete ? Color.secondary : Color.accentColor)
            }
            .buttonStyle(.plain)
            .help("点击复制 MAC")
            .frame(width: 160, alignment: .leading)

            Group {
                if let vendor = entry.vendor {
                    Text(vendor)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                } else {
                    Text(entry.isIncomplete ? "—" : "未知厂商")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 100, alignment: .leading)

            Text(entry.interfaceName)
                .font(.caption.monospaced().weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.gray.opacity(0.16), in: Capsule())
                .frame(width: 80, alignment: .leading)

            HStack(spacing: 4) {
                if entry.isPermanent {
                    flagPill("永久", color: .orange)
                }
                if entry.isIncomplete {
                    flagPill("不完整", color: .red)
                }
                flagPill(entry.linkType, color: .secondary)
            }
            .frame(width: 150, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    context.onOpenTool?("ping-tool", entry.ipAddress)
                } label: {
                    Label("Ping", systemImage: "waveform.path.ecg")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    context.onOpenTool?("port-tester", entry.ipAddress)
                } label: {
                    Label("测端口", systemImage: "bolt.horizontal.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(width: 130, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    private func flagPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
            .foregroundStyle(color)
    }

    // MARK: Actions

    private func loadArpTable() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let table = try await ArpScanner.readArpTable()
            entries = table
            if table.isEmpty {
                setStatus("ARP 表为空，网卡可能尚未与其他设备通信", isError: false)
            } else {
                statusMessage = nil
            }
        } catch {
            setStatus("读取 ARP 表失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func startSweep() {
        guard !isSweeping else { return }
        guard let nic = context.selectedInterface else {
            setStatus("未选择出口网卡，无法执行网段发现", isError: true)
            return
        }
        guard let baseIP = nic.ipv4.primaryAddress?.address else {
            setStatus("网卡 \(nic.bsdName) 没有可用 IPv4 地址，无法执行网段发现", isError: true)
            return
        }

        let bsd = nic.bsdName
        isSweeping = true
        sweepCompleted = 0
        setStatus("正在对 \(baseIP)/24 所在网段逐台探测（出口 \(bsd)），完成后自动刷新 ARP 表", isError: false)

        let progressSink: @Sendable (Int, Int) -> Void = { done, total in
            Task { @MainActor in
                if total == sweepTotal {
                    sweepCompleted = done
                }
            }
        }

        sweepTask = Task { @MainActor in
            await ArpScanner.sweepSubnet24(
                baseIP: baseIP,
                interfaceBSDName: bsd,
                onProgress: progressSink
            )
            if Task.isCancelled {
                setStatus("网段发现已停止", isError: false)
            } else {
                await loadArpTable()
                setStatus("网段发现完成，ARP 表已刷新", isError: false)
            }
            isSweeping = false
        }
    }

    private func setStatus(_ message: String, isError: Bool) {
        statusMessage = message
        statusIsError = isError
    }
}
