import Foundation
import NetSetCore
import os

public enum HostProbeState: Hashable, Sendable {
    case pending
    case online(rttMs: Double?)
    case offline

    public var isOnline: Bool {
        if case .online = self { return true }
        return false
    }

    public var isOffline: Bool {
        if case .offline = self { return true }
        return false
    }

    public var isPending: Bool {
        if case .pending = self { return true }
        return false
    }

    public var rttMs: Double? {
        if case .online(let rtt) = self { return rtt }
        return nil
    }
}

public struct SubnetHostResult: Identifiable, Hashable, Sendable {
    public var id: String { ipAddress }
    public var ipAddress: String
    public var lastOctet: Int
    public var state: HostProbeState
    public var macAddress: String?
    public var vendor: String?
    public var isLocalInterfaceIP: Bool

    public init(
        ipAddress: String,
        lastOctet: Int,
        state: HostProbeState,
        macAddress: String? = nil,
        vendor: String? = nil,
        isLocalInterfaceIP: Bool = false
    ) {
        self.ipAddress = ipAddress
        self.lastOctet = lastOctet
        self.state = state
        self.macAddress = macAddress
        self.vendor = vendor
        self.isLocalInterfaceIP = isLocalInterfaceIP
    }
}

public enum SubnetEgressBinding: Hashable, Sendable {
    case automatic
    case interface(bsdName: String)
    case sourceIP(String)
}

public enum SubnetScanner: Sendable {
    private static let pingExecutablePath = "/sbin/ping"
    private static let ioQueue = DispatchQueue(
        label: "com.netset.subnet-scan.io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private final class ProbeProcessBox: @unchecked Sendable {
        private struct State {
            var process: Process?
            var isCancelled = false
            var isFinished = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var isCancelled: Bool {
            state.withLock { $0.isCancelled }
        }

        func attachIfActive(_ process: Process) -> Bool {
            state.withLock { current in
                guard !current.isCancelled else { return false }
                current.process = process
                return true
            }
        }

        func markFinished() {
            state.withLock { current in
                current.isFinished = true
                current.process = nil
            }
        }

        func cancel() {
            let processToTerminate: Process? = state.withLock { current in
                current.isCancelled = true
                guard !current.isFinished else { return nil }
                return current.process
            }
            if let processToTerminate, processToTerminate.isRunning {
                processToTerminate.terminate()
            }
        }
    }

    internal static func buildPingArguments(
        ip: String,
        egress: SubnetEgressBinding,
        timeoutMs: Int,
        probeCount: Int = 2
    ) -> [String]? {
        let trimmedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard IPv4Validation.isValidIPv4(trimmedIP) else {
            return nil
        }

        let clampedTimeout = max(50, min(timeoutMs, 10_000))
        let clampedCount = max(1, min(probeCount, 5))
        // -n avoids reverse-DNS delays; -o exits immediately once any reply arrives;
        // sending >= 2 packets with a 150ms interval avoids false offline results when
        // Wi-Fi APs, VPN filters, or cold ARP caches drop icmp_seq 0.
        var argv: [String] = ["-n", "-o", "-c", String(clampedCount)]
        if clampedCount > 1 {
            argv += ["-i", "0.15"]
        }
        argv += ["-W", String(clampedTimeout)]

        switch egress {
        case .automatic:
            break
        case .interface(let bsdName):
            let cleanBSD = bsdName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PingRunner.isValidBSDName(cleanBSD) else {
                return nil
            }
            argv += ["-b", cleanBSD]
        case .sourceIP(let src):
            let cleanSource = src.trimmingCharacters(in: .whitespacesAndNewlines)
            guard IPv4Validation.isValidIPv4(cleanSource) else {
                return nil
            }
            argv += ["-S", cleanSource]
        }
        argv.append(trimmedIP)
        return argv
    }

    public static func probeSingleHost(
        ip: String,
        egress: SubnetEgressBinding,
        timeoutMs: Int,
        probeCount: Int = 2
    ) async -> HostProbeState {
        guard let argv = buildPingArguments(
            ip: ip,
            egress: egress,
            timeoutMs: timeoutMs,
            probeCount: probeCount
        ) else {
            return .offline
        }

        guard !Task.isCancelled else {
            return .offline
        }

        let box = ProbeProcessBox()
        let finalArguments = argv

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                ioQueue.async {
                    let result = runPingSync(arguments: finalArguments, box: box)
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    public static func scan(
        hosts: [String],
        localIPs: Set<String>,
        egress: SubnetEgressBinding,
        timeoutMs: Int = 400,
        probeCount: Int = 2,
        maxConcurrency: Int = 32
    ) -> AsyncStream<SubnetHostResult> {
        let concurrency = max(1, min(64, maxConcurrency))
        return AsyncStream { continuation in
            let workerTask = Task {
                defer { continuation.finish() }
                guard !hosts.isEmpty else { return }

                await withTaskGroup(of: SubnetHostResult?.self) { group in
                    var nextIndex = 0

                    func enqueueNext() -> Bool {
                        guard nextIndex < hosts.count, !Task.isCancelled else {
                            return false
                        }
                        let ip = hosts[nextIndex]
                        nextIndex += 1
                        let isLocal = localIPs.contains(ip)
                        let lastOctet = extractLastOctet(from: ip)
                        group.addTask {
                            guard !Task.isCancelled else { return nil }
                            let probeState = await probeSingleHost(
                                ip: ip,
                                egress: egress,
                                timeoutMs: timeoutMs,
                                probeCount: probeCount
                            )
                            guard !Task.isCancelled else { return nil }
                            return SubnetHostResult(
                                ipAddress: ip,
                                lastOctet: lastOctet,
                                state: probeState,
                                isLocalInterfaceIP: isLocal
                            )
                        }
                        return true
                    }

                    let initialCount = min(concurrency, hosts.count)
                    for _ in 0..<initialCount {
                        if !enqueueNext() { break }
                    }

                    while let result = await group.next() {
                        if Task.isCancelled {
                            group.cancelAll()
                            break
                        }
                        if let result {
                            continuation.yield(result)
                        }
                        _ = enqueueNext()
                    }
                }
            }

            continuation.onTermination = { _ in
                workerTask.cancel()
            }
        }
    }

    public static func enrichWithARP(
        results: [SubnetHostResult],
        preferredInterface: String?
    ) async -> [SubnetHostResult] {
        let entries = (try? await ArpScanner.readArpTable()) ?? []
        return mergeARP(entries: entries, into: results, preferredInterface: preferredInterface)
    }

    internal static func mergeARP(
        entries: [ArpEntry],
        into results: [SubnetHostResult],
        preferredInterface: String?
    ) -> [SubnetHostResult] {
        let preferred = preferredInterface?.trimmingCharacters(in: .whitespacesAndNewlines)
        var byIP: [String: ArpEntry] = [:]

        for entry in entries where !entry.isIncomplete {
            if let existing = byIP[entry.ipAddress] {
                if let preferred, !preferred.isEmpty,
                   entry.interfaceName == preferred,
                   existing.interfaceName != preferred {
                    byIP[entry.ipAddress] = entry
                }
            } else {
                byIP[entry.ipAddress] = entry
            }
        }

        return results.map { item in
            guard let arp = byIP[item.ipAddress] else { return item }
            var updated = item
            updated.macAddress = arp.macAddress
            updated.vendor = arp.vendor ?? OUIVendorLookup.vendorName(forMACAddress: arp.macAddress)
            return updated
        }
    }

    private static func runPingSync(arguments: [String], box: ProbeProcessBox) -> HostProbeState {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pingExecutablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        guard box.attachIfActive(process) else {
            closePipe(stdoutPipe)
            closePipe(stderrPipe)
            return .offline
        }

        defer {
            box.markFinished()
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
        }

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForWriting.close()
            return .offline
        }

        if box.isCancelled && process.isRunning {
            process.terminate()
        }

        // Drain stdout and stderr strictly sequentially to avoid Foundation's
        // concurrent AsyncBytes pipe reader deadlock on macOS.
        let stdoutData = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
        _ = try? stderrPipe.fileHandleForReading.readToEnd()
        process.waitUntilExit()

        guard !box.isCancelled, process.terminationStatus == 0 else {
            return .offline
        }

        let output = String(data: stdoutData, encoding: .utf8) ?? ""
        var rttMs: Double?
        for line in output.split(whereSeparator: \.isNewline) {
            if case .reply(_, _, _, _, let parsedRTT, _) = PingLineParser.parse(String(line)) {
                rttMs = parsedRTT
                break
            }
        }
        return .online(rttMs: rttMs)
    }

    private static func closePipe(_ pipe: Pipe) {
        try? pipe.fileHandleForReading.close()
        try? pipe.fileHandleForWriting.close()
    }

    private static func extractLastOctet(from ip: String) -> Int {
        if let value = IPv4Validation.ipv4ToUInt32(ip) {
            return Int(value & 0xFF)
        }
        return 0
    }
}
