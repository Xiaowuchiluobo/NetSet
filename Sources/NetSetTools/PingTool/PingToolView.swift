import SwiftUI
import NetSetCore

// MARK: - Live Ping Tool Module

public struct LivePingToolModule: NetToolModule {
    public let id = "ping-tool"
    public let title = "Ping 诊断"
    public let subtitle = "连续 Ping 探测与 RTT 波动统计，支持指定出口网卡"
    public let systemImage = "waveform.path.ecg"
    public let category: ToolCategory = .diagnostics
    public let phaseNote = "已就绪"
    public let isImplemented = true

    public init() {}

    public func makeView(context: ToolLaunchContext) -> AnyView {
        AnyView(PingToolView(context: context))
    }
}

// MARK: - Chart Sample

/// One RTT sample for the native bar chart: a reply latency or a timeout stub.
struct PingRTTSample: Identifiable, Sendable {
    let id: UUID
    let rttMs: Double?

    var isTimeout: Bool { rttMs == nil }

    init(rttMs: Double?) {
        self.id = UUID()
        self.rttMs = rttMs
    }
}

// MARK: - Ping Tool View

struct PingToolView: View {
    let context: ToolLaunchContext

    private enum PingCountChoice: Hashable, CaseIterable, Identifiable {
        case continuous
        case four
        case ten
        case twenty

        var id: Self { self }

        var label: String {
            switch self {
            case .continuous: return "持续"
            case .four: return "4"
            case .ten: return "10"
            case .twenty: return "20"
            }
        }

        var count: Int? {
            switch self {
            case .continuous: return nil
            case .four: return 4
            case .ten: return 10
            case .twenty: return 20
            }
        }
    }

    private enum PingIntervalChoice: Hashable, CaseIterable, Identifiable {
        case halfSecond
        case oneSecond

        var id: Self { self }

        var label: String {
            switch self {
            case .halfSecond: return "0.5s"
            case .oneSecond: return "1.0s"
            }
        }

        var seconds: Double {
            switch self {
            case .halfSecond: return 0.5
            case .oneSecond: return 1.0
            }
        }
    }

    private enum PingEgressMode: Hashable, CaseIterable, Identifiable {
        case auto
        case bindInterface
        case sourceIP

        var id: Self { self }

        var label: String {
            switch self {
            case .auto: return "自动"
            case .bindInterface: return "绑定网卡 (-b)"
            case .sourceIP: return "指定源 IP (-S)"
            }
        }
    }

    @State private var host: String = ""
    @State private var countChoice: PingCountChoice = .continuous
    @State private var intervalChoice: PingIntervalChoice = .oneSecond
    @State private var egressMode: PingEgressMode = .auto
    @State private var bindBSDName: String = ""
    @State private var sourceIP: String = ""
    @State private var isRunning = false
    @State private var runner: PingRunner?
    @State private var consumeTask: Task<Void, Never>?
    @State private var logEvents: [PingEvent] = []
    @State private var stats = PingStats()
    @State private var rttSamples: [PingRTTSample] = []

    private let maxLogLines = 400
    private let maxChartSamples = 40

    private var bindCandidates: [NetworkInterface] {
        context.interfaces
            .filter { $0.kind != .virtual }
            .sorted { $0.serviceOrder < $1.serviceOrder }
    }

    private var sourceIPCandidates: [String] {
        var seen = Set<String>()
        return context.interfaces
            .sorted { $0.serviceOrder < $1.serviceOrder }
            .flatMap { $0.ipv4.addresses.map(\.address) }
            .filter { seen.insert($0).inserted }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                controlSection
                statCards
                chartSection
                logSection
            }
            .padding(20)
        }
        .onAppear(perform: applyDefaultsAndPrefill)
        .onChange(of: context.prefillHost) { _, newValue in
            applyPrefill(newValue)
        }
        .onDisappear {
            stopPing()
        }
    }

    // MARK: Controls

    private var controlSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("目标主机")
                    .font(.subheadline.weight(.medium))
                TextField("如 32.1.20.1 或 device.local", text: $host)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit {
                        startPing()
                    }
                if isRunning {
                    Button {
                        stopPing()
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button {
                        startPing()
                    } label: {
                        Label("开始 Ping", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!PingRunner.isValidHost(host))
                }
            }

            HStack(spacing: 10) {
                Text("探测次数")
                    .font(.subheadline.weight(.medium))
                Picker("探测次数", selection: $countChoice) {
                    ForEach(PingCountChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)

                Text("间隔")
                    .font(.subheadline.weight(.medium))
                Picker("间隔", selection: $intervalChoice) {
                    ForEach(PingIntervalChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 140)

                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Text("出口方式")
                    .font(.subheadline.weight(.medium))
                Picker("出口方式", selection: $egressMode) {
                    ForEach(PingEgressMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                switch egressMode {
                case .auto:
                    EmptyView()
                case .bindInterface:
                    Picker("绑定网卡", selection: $bindBSDName) {
                        Text("自动选择").tag("")
                        ForEach(bindCandidates) { nic in
                            Text("\(nic.displayName) (\(nic.bsdName))").tag(nic.bsdName)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                case .sourceIP:
                    Picker("源 IP", selection: $sourceIP) {
                        Text("自动选择").tag("")
                        ForEach(sourceIPCandidates, id: \.self) { candidate in
                            Text(candidate).tag(candidate)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 180)
                }

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: Stats

    private var statCards: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 130), spacing: 10)],
            spacing: 10
        ) {
            PingStatCard(title: "已发", value: "\(stats.sentCount)")
            PingStatCard(title: "已收", value: "\(stats.receivedCount)", color: .green)
            PingStatCard(
                title: "丢包率 (%)",
                value: String(format: "%.1f%%", stats.lossRatePercent),
                color: stats.lossRatePercent > 0 ? .orange : .green
            )
            PingStatCard(title: "最小 RTT (ms)", value: formatRTT(stats.minRTTMs))
            PingStatCard(title: "平均 RTT (ms)", value: formatRTT(stats.avgRTTMs))
            PingStatCard(title: "最大 RTT (ms)", value: formatRTT(stats.maxRTTMs))
        }
    }

    private func formatRTT(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.2f", value)
    }

    // MARK: Chart

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("RTT 波动")
                    .font(.headline)
                Text("最近 \(rttSamples.count) 个样本")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    legendDot(color: .green, label: "回复")
                    legendDot(color: .red, label: "超时")
                }
            }
            if rttSamples.isEmpty {
                Text("尚无探测样本，开始 Ping 后此处显示时延波动")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .center)
            } else {
                rttBarChart
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var rttBarChart: some View {
        let windowMaxRTT = rttSamples.compactMap(\.rttMs).max() ?? 1
        let scale = max(windowMaxRTT, 1.0)
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(rttSamples) { sample in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(sample.isTimeout ? Color.red : Color.green)
                    .frame(width: 7, height: barHeight(for: sample, scale: scale))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .bottomLeading)
    }

    private func barHeight(for sample: PingRTTSample, scale: Double) -> CGFloat {
        if sample.isTimeout {
            return 56
        }
        let rtt = sample.rttMs ?? 0
        return max(3, CGFloat((rtt / scale) * 52))
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 8, height: 12)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Log

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Ping 输出日志")
                    .font(.headline)
                if stats.errorCount > 0 {
                    Text("错误 \(stats.errorCount)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                }
                Spacer(minLength: 0)
                Button {
                    copyLog()
                } label: {
                    Label("复制日志", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(logEvents.isEmpty)

                Button {
                    openPortTester()
                } label: {
                    Label("测端口", systemImage: "bolt.horizontal.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!PingRunner.isValidHost(host))
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(logEvents.enumerated()), id: \.offset) { index, event in
                            Text(event.displayText)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(logColor(for: event))
                                .textSelection(.enabled)
                                .id(index)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 180, maxHeight: 280)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .onChange(of: logEvents.count) { _, count in
                    if count > 0 {
                        proxy.scrollTo(count - 1, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func logColor(for event: PingEvent) -> Color {
        switch event {
        case .reply: return .green
        case .timeout: return .orange
        case .error: return .red
        case .info: return .secondary
        }
    }

    private func copyLog() {
        let text = logEvents.map(\.displayText).joined(separator: "\n")
        guard !text.isEmpty else { return }
        context.onCopyText?(text, "Ping 日志")
    }

    private func openPortTester() {
        let target = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        context.onOpenTool?("port-tester", target)
    }

    // MARK: Actions

    private func applyDefaultsAndPrefill() {
        if host.isEmpty {
            applyPrefill(context.prefillHost)
        }
        if bindBSDName.isEmpty {
            bindBSDName = context.selectedInterface?.bsdName ?? bindCandidates.first?.bsdName ?? ""
        }
        if sourceIP.isEmpty {
            sourceIP = context.selectedInterface?.ipv4.primaryAddress?.address ?? sourceIPCandidates.first ?? ""
        }
    }

    private func applyPrefill(_ value: String?) {
        guard let value, !value.isEmpty else { return }
        if host != value {
            host = value
        }
    }

    private func startPing() {
        guard !isRunning else { return }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PingRunner.isValidHost(trimmedHost) else {
            appendLog(.error(message: "目标主机无效，请输入 IP 或主机名"))
            return
        }

        var config = PingRunner.Configuration(
            host: trimmedHost,
            intervalSeconds: intervalChoice.seconds,
            timeoutMs: 1000,
            count: countChoice.count
        )
        switch egressMode {
        case .auto:
            break
        case .bindInterface:
            let bsd = bindBSDName.trimmingCharacters(in: .whitespaces)
            guard PingRunner.isValidBSDName(bsd) else {
                appendLog(.error(message: "出口网卡名称无效，请重新选择"))
                return
            }
            config.interfaceBSDName = bsd
        case .sourceIP:
            let ip = sourceIP.trimmingCharacters(in: .whitespaces)
            guard IPv4Validation.isValidIPv4(ip) else {
                appendLog(.error(message: "源 IP 地址无效，请重新选择"))
                return
            }
            config.sourceIP = ip
        }

        logEvents = []
        stats = PingStats()
        rttSamples = []
        isRunning = true

        let newRunner = PingRunner(configuration: config)
        runner = newRunner
        consumeTask = Task {
            for await event in newRunner.start() {
                guard !Task.isCancelled else { break }
                handlePingEvent(event)
            }
            isRunning = false
        }
    }

    private func stopPing() {
        runner?.stop()
        consumeTask?.cancel()
        consumeTask = nil
        runner = nil
        isRunning = false
    }

    private func handlePingEvent(_ event: PingEvent) {
        stats.apply(event)
        switch event {
        case .reply(_, _, _, _, let rttMs, _):
            rttSamples.append(PingRTTSample(rttMs: rttMs))
        case .timeout:
            rttSamples.append(PingRTTSample(rttMs: nil))
        case .error, .info:
            break
        }
        logEvents.append(event)

        if rttSamples.count > maxChartSamples {
            rttSamples.removeFirst(rttSamples.count - maxChartSamples)
        }
        if logEvents.count > maxLogLines {
            logEvents.removeFirst(logEvents.count - maxLogLines)
        }
    }

    private func appendLog(_ event: PingEvent) {
        logEvents.append(event)
        if logEvents.count > maxLogLines {
            logEvents.removeFirst(logEvents.count - maxLogLines)
        }
    }
}

// MARK: - Stat Card

private struct PingStatCard: View {
    let title: String
    let value: String
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.92), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
