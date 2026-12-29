import Foundation

// MARK: - ARP Scanner

/// Runs the real macOS binaries (`/usr/sbin/arp`, `/sbin/ping`) and turns their
/// output into typed data. All subprocess work happens off the cooperative thread pool.
public enum ArpScanner: Sendable {
    private static let arpExecutablePath = "/usr/sbin/arp"
    private static let pingExecutablePath = "/sbin/ping"
    private static let sweepMaxConcurrency = 24
    private static let sweepProbeTimeoutMs = 200

    enum ArpCommandError: LocalizedError {
        case launchFailed(String)
        case nonZeroExit(path: String, code: Int32)

        var errorDescription: String? {
            switch self {
            case .launchFailed(let message):
                return "无法启动命令：\(message)"
            case .nonZeroExit(let path, let code):
                return "\(path) 退出状态码 \(code)"
            }
        }
    }

    /// Reads the live system ARP neighbor cache via `/usr/sbin/arp -an`.
    public static func readArpTable() async throws -> [ArpEntry] {
        let output = try await runBufferedCommand(
            executablePath: arpExecutablePath,
            arguments: ["-an"]
        )
        return ArpTableParser.parseLines(output)
    }

    /// Bounded-concurrency (max 24) fast `/24` discovery sweep: one 200 ms probe per
    /// host across `.1`...`.254` on the given interface so every active neighbor
    /// lands in the ARP cache. Callers refresh `readArpTable()` afterwards.
    /// `onProgress(done, total)` reports completion; honours `Task.isCancelled`.
    public static func sweepSubnet24(
        baseIP: String,
        interfaceBSDName: String,
        onProgress: @Sendable (Int, Int) -> Void
    ) async {
        let total = 254
        guard let prefix = subnetPrefix(fromBaseIP: baseIP),
              PingRunner.isValidBSDName(interfaceBSDName) else {
            onProgress(total, total)
            return
        }

        var completed = 0
        await withTaskGroup(of: Void.self) { group in
            var nextHost = 1
            var inFlight = 0
            var draining = false

            while true {
                if Task.isCancelled {
                    draining = true
                }

                while !draining, nextHost <= total, inFlight < sweepMaxConcurrency {
                    let hostIP = "\(prefix).\(nextHost)"
                    let bsd = interfaceBSDName
                    let timeoutMs = sweepProbeTimeoutMs
                    group.addTask {
                        await probe(hostIP, interfaceBSDName: bsd, timeoutMs: timeoutMs)
                    }
                    inFlight += 1
                    nextHost += 1
                }

                if inFlight == 0 {
                    break
                }

                if await group.next() != nil {
                    inFlight -= 1
                    completed += 1
                    onProgress(completed, total)
                } else {
                    break
                }
            }

            group.cancelAll()
        }
    }

    /// Single quick probe; result output is ignored because the goal is only to
    /// populate the system ARP cache for the subsequent refresh.
    private static func probe(_ ip: String, interfaceBSDName: String, timeoutMs: Int) async {
        guard !Task.isCancelled else { return }
        _ = try? await runBufferedCommand(
            executablePath: pingExecutablePath,
            arguments: ["-c", "1", "-W", String(timeoutMs), "-b", interfaceBSDName, ip]
        )
    }

    /// Extracts the `a.b.c` prefix from an `a.b.c.d` base IP.
    private static func subnetPrefix(fromBaseIP baseIP: String) -> String? {
        let parts = baseIP.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 4 else { return nil }
        guard parts.allSatisfy({ (1...3).contains($0.count) && $0.allSatisfy(\.isNumber) }),
              parts.allSatisfy({ (0...255).contains(Int($0) ?? -1) }) else {
            return nil
        }
        return parts.prefix(3).joined(separator: ".")
    }

    // MARK: Subprocess plumbing

    private static func runBufferedCommand(
        executablePath: String,
        arguments: [String]
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let output = try runBufferedCommandSync(
                        executablePath: executablePath,
                        arguments: arguments
                    )
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func runBufferedCommandSync(
        executablePath: String,
        arguments: [String]
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = Pipe()

        do {
            try process.run()
        } catch {
            throw ArpCommandError.launchFailed(error.localizedDescription)
        }

        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw ArpCommandError.nonZeroExit(path: executablePath, code: process.terminationStatus)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
