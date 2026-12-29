import Foundation
import NetSetCore

// MARK: - Ping Events

/// One parsed line from `/sbin/ping` output.
public enum PingEvent: Sendable, Equatable {
    /// `64 bytes from 32.1.20.1: icmp_seq=0 ttl=128 time=1.776 ms`
    case reply(seq: Int, bytes: Int, from: String, ttl: Int, rttMs: Double, raw: String)
    /// `Request timeout for icmp_seq 0`
    case timeout(seq: Int, raw: String)
    /// `ping: sendto: No route to host` and friends.
    case error(message: String)
    /// Any other output line (banner, statistics footer, ...).
    case info(raw: String)

    /// Monospaced log text for UI rendering.
    public var displayText: String {
        switch self {
        case .reply(_, _, _, _, _, let raw): return raw
        case .timeout(_, let raw): return raw
        case .error(let message): return message
        case .info(let raw): return raw
        }
    }
}

// MARK: - Ping Stats

/// Rolling counters accumulated from a live ping session.
public struct PingStats: Sendable, Equatable {
    public var sentCount: Int = 0
    public var receivedCount: Int = 0
    public var timeoutCount: Int = 0
    public var errorCount: Int = 0
    public private(set) var rttSamples: [Double] = []

    public init() {}

    /// 已发与已收的差值比例（%），无样本时为 0。
    public var lossRatePercent: Double {
        guard sentCount > 0 else { return 0 }
        return Double(sentCount - receivedCount) / Double(sentCount) * 100
    }

    public var minRTTMs: Double? { rttSamples.min() }
    public var maxRTTMs: Double? { rttSamples.max() }

    public var avgRTTMs: Double? {
        guard !rttSamples.isEmpty else { return nil }
        return rttSamples.reduce(0, +) / Double(rttSamples.count)
    }

    public mutating func apply(_ event: PingEvent) {
        switch event {
        case .reply(_, _, _, _, let rttMs, _):
            sentCount += 1
            receivedCount += 1
            rttSamples.append(rttMs)
        case .timeout:
            sentCount += 1
            timeoutCount += 1
        case .error:
            errorCount += 1
        case .info:
            break
        }
    }
}

// MARK: - Line Parser

/// Pure parser for macOS `/sbin/ping` output lines.
public enum PingLineParser: Sendable {
    private static let replyRegex = try? NSRegularExpression(
        pattern: #"^(\d+)\s+bytes\s+from\s+([^:\s]+):\s+icmp_seq=(\d+)\s+ttl=(\d+)\s+time=([0-9]+(?:\.[0-9]+)?)\s*ms"#,
        options: []
    )
    private static let timeoutRegex = try? NSRegularExpression(
        pattern: #"^Request timeout for icmp_seq\s+(\d+)"#,
        options: []
    )

    private static let errorKeywords: [String] = [
        "No route to host",
        "Host is down",
        "cannot resolve",
        "Unknown host",
        "ping: sendto:"
    ]

    public static func parse(_ line: String) -> PingEvent {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

        if errorKeywords.contains(where: { trimmed.contains($0) }) {
            return .error(message: trimmed)
        }
        if let timeout = parseTimeout(trimmed, raw: line) {
            return timeout
        }
        if let reply = parseReply(trimmed, raw: line) {
            return reply
        }
        return .info(raw: line)
    }

    private static func parseTimeout(_ line: String, raw: String) -> PingEvent? {
        guard let regex = timeoutRegex,
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              match.numberOfRanges > 1,
              let seqRange = Range(match.range(at: 1), in: line),
              let seq = Int(line[seqRange]) else {
            return nil
        }
        return .timeout(seq: seq, raw: raw)
    }

    private static func parseReply(_ line: String, raw: String) -> PingEvent? {
        guard let regex = replyRegex,
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              match.numberOfRanges > 5 else {
            return nil
        }
        let capture: (Int) -> String? = { index in
            guard let range = Range(match.range(at: index), in: line) else { return nil }
            return String(line[range])
        }
        guard let bytesText = capture(1), let bytes = Int(bytesText),
              let from = capture(2),
              let seqText = capture(3), let seq = Int(seqText),
              let ttlText = capture(4), let ttl = Int(ttlText),
              let rttText = capture(5), let rttMs = Double(rttText) else {
            return nil
        }
        return .reply(seq: seq, bytes: bytes, from: from, ttl: ttl, rttMs: rttMs, raw: raw)
    }
}

// MARK: - Runner

/// Launches `/sbin/ping` as a child process (argument array, zero shell) and streams
/// parsed events. One runner drives one ping session; call `stop()` to terminate early.
public final class PingRunner: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var host: String
        public var interfaceBSDName: String?
        public var sourceIP: String?
        public var intervalSeconds: Double
        public var timeoutMs: Int
        public var count: Int?

        public init(
            host: String,
            interfaceBSDName: String? = nil,
            sourceIP: String? = nil,
            intervalSeconds: Double = 1.0,
            timeoutMs: Int = 1000,
            count: Int? = nil
        ) {
            self.host = host
            self.interfaceBSDName = interfaceBSDName
            self.sourceIP = sourceIP
            self.intervalSeconds = intervalSeconds
            self.timeoutMs = timeoutMs
            self.count = count
        }
    }

    /// Internal Sendable wrapper so Process/Pipe handles can cross concurrency boundaries.
    private final class PingSession: @unchecked Sendable {
        let process: Process
        let stdoutPipe: Pipe
        let stderrPipe: Pipe

        init(process: Process, stdoutPipe: Pipe, stderrPipe: Pipe) {
            self.process = process
            self.stdoutPipe = stdoutPipe
            self.stderrPipe = stderrPipe
        }
    }

    private static let pingExecutablePath = "/sbin/ping"

    private let configuration: Configuration
    private let lock = NSLock()
    private var activeSession: PingSession?

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    deinit {
        // Best effort: a continuous ping must never outlive the runner.
        lock.lock()
        if let session = activeSession, session.process.isRunning {
            session.process.terminate()
        }
        activeSession = nil
        lock.unlock()
    }

    // MARK: Validation

    /// Strict host validation: non-empty, no whitespace/control characters, no option injection.
    public static func isValidHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard trimmed.rangeOfCharacter(from: forbidden) == nil else { return false }
        guard !trimmed.hasPrefix("-") else { return false }
        return true
    }

    /// BSD interface names such as `en0` / `bridge100`: alphanumeric only.
    public static func isValidBSDName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy { $0.isLetter || $0.isNumber }
    }

    // MARK: Lifecycle

    /// Starts the ping session and returns the event stream. The child process is
    /// terminated inside `continuation.onTermination`, so releasing the stream stops ping.
    public func start() -> AsyncStream<PingEvent> {
        AsyncStream { continuation in
            continuation.onTermination = { [weak self] _ in
                self?.stop()
            }
            Task.detached(priority: .userInitiated) { [weak self] in
                await self?.run(continuation: continuation)
            }
        }
    }

    /// Terminates the child ping process (idempotent).
    public func stop() {
        let session: PingSession? = lock.withLock {
            let session = activeSession
            activeSession = nil
            return session
        }
        if let session, session.process.isRunning {
            session.process.terminate()
        }
    }

    private func run(continuation: AsyncStream<PingEvent>.Continuation) async {
        let host = configuration.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PingRunner.isValidHost(host) else {
            continuation.yield(.error(message: "目标主机无效：\(configuration.host)"))
            continuation.finish()
            return
        }
        if let bsd = configuration.interfaceBSDName {
            guard PingRunner.isValidBSDName(bsd) else {
                continuation.yield(.error(message: "出口网卡名称无效：\(bsd)"))
                continuation.finish()
                return
            }
        }
        if let sourceIP = configuration.sourceIP {
            guard IPv4Validation.isValidIPv4(sourceIP) else {
                continuation.yield(.error(message: "源 IP 地址无效：\(sourceIP)"))
                continuation.finish()
                return
            }
        }
        guard configuration.intervalSeconds > 0, configuration.timeoutMs > 0 else {
            continuation.yield(.error(message: "探测间隔与超时时间必须为正数"))
            continuation.finish()
            return
        }
        if let count = configuration.count {
            guard count > 0 else {
                continuation.yield(.error(message: "探测次数必须为正整数"))
                continuation.finish()
                return
            }
        }

        var argv: [String] = []
        if let bsd = configuration.interfaceBSDName {
            argv += ["-b", bsd]
        }
        if let sourceIP = configuration.sourceIP {
            argv += ["-S", sourceIP]
        }
        argv += ["-i", String(format: "%.1f", configuration.intervalSeconds)]
        argv += ["-W", String(configuration.timeoutMs)]
        if let count = configuration.count {
            argv += ["-c", String(count)]
        }
        argv.append(host)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: PingRunner.pingExecutablePath)
        process.arguments = argv
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let session = PingSession(process: process, stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)
        lock.withLock { activeSession = session }

        do {
            try process.run()
        } catch {
            continuation.yield(.error(message: "无法启动 ping：\(error.localizedDescription)"))
            continuation.finish()
            lock.withLock { activeSession = nil }
            return
        }

        // Read stdout to EOF first, then drain stderr. Two concurrent FileHandle
        // AsyncBytes pipe readers deadlock (stdout never wakes), so stderr — which
        // only carries error output that accompanies an imminent ping exit — is
        // read strictly after stdout finishes.
        do {
            for try await line in session.stdoutPipe.fileHandleForReading.bytes.lines {
                guard !Task.isCancelled else { break }
                continuation.yield(PingLineParser.parse(line))
            }
        } catch {
            continuation.yield(.error(message: "读取 ping 输出失败：\(error.localizedDescription)"))
        }
        do {
            for try await line in session.stderrPipe.fileHandleForReading.bytes.lines {
                guard !Task.isCancelled else { break }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                continuation.yield(.error(message: trimmed))
            }
        } catch {
            // stderr read failures are not fatal to the ping session.
        }
        session.process.waitUntilExit()

        lock.withLock { activeSession = nil }
        continuation.finish()
    }
}
