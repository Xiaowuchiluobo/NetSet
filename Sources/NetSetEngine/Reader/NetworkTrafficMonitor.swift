import Foundation
import Darwin
import NetSetCore

/// Raw 64-bit kernel byte counters for one interface, as read from the route table.
public struct RawInterfaceCounters: Sendable, Equatable {
    public var rxBytes: UInt64
    public var txBytes: UInt64

    public init(rxBytes: UInt64, txBytes: UInt64) {
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }
}

/// Real-time upload/download byte-rate monitor backed by the macOS kernel route table.
///
/// Reads the interface list via `sysctl([CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0])` and
/// accumulates the 64-bit `if_data64` counters (`ifi_ibytes` / `ifi_obytes`). This needs no
/// root privileges, spawns no shell processes, and a full sample costs well under 0.1 ms.
public final class NetworkTrafficMonitor: Sendable {
    public init() {}

    // MARK: - Interface classification

    /// True for physical traffic-carrying interfaces (`en*`, cellular `pdp_ip*`); false for
    /// loopback, VPN, bridge, AWDL, ANPI and other virtual interfaces so their shared
    /// counters are never double counted.
    public static func isPhysicalTrafficInterface(_ bsdName: String) -> Bool {
        let name = bsdName.lowercased()
        for prefix in ["en", "pdp_ip"] where name.hasPrefix(prefix) {
            let suffix = name.dropFirst(prefix.count)
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) {
                return true
            }
        }
        return false
    }

    // MARK: - Snapshot math

    /// Diffs two raw counter samples into a rate snapshot. Only interfaces present in both
    /// samples contribute; a counter that moved backwards (interface reset or replacement)
    /// contributes zero for that sample instead of a wild negative rate. `totalRx` / `totalTx`
    /// sum physical interfaces only, while `perInterface` retains every matched interface.
    public static func computeSnapshot(
        previous: [String: RawInterfaceCounters],
        current: [String: RawInterfaceCounters],
        elapsedSeconds: Double,
        at sampledAt: Date
    ) -> TrafficSnapshot {
        guard elapsedSeconds.isFinite, elapsedSeconds > 0 else { return .zero }
        var perInterface: [String: InterfaceTrafficRate] = [:]
        var totalRxBytesPerSec = 0.0
        var totalTxBytesPerSec = 0.0
        for (bsdName, previousCounters) in previous {
            guard let currentCounters = current[bsdName] else { continue }
            let rx = bytesPerSecond(from: previousCounters.rxBytes, to: currentCounters.rxBytes, elapsedSeconds: elapsedSeconds)
            let tx = bytesPerSecond(from: previousCounters.txBytes, to: currentCounters.txBytes, elapsedSeconds: elapsedSeconds)
            perInterface[bsdName] = InterfaceTrafficRate(rxBytesPerSec: rx, txBytesPerSec: tx)
            if isPhysicalTrafficInterface(bsdName) {
                totalRxBytesPerSec += rx
                totalTxBytesPerSec += tx
            }
        }
        return TrafficSnapshot(
            totalRxBytesPerSec: totalRxBytesPerSec,
            totalTxBytesPerSec: totalTxBytesPerSec,
            perInterface: perInterface,
            sampledAt: sampledAt
        )
    }

    private static func bytesPerSecond(from previous: UInt64, to current: UInt64, elapsedSeconds: Double) -> Double {
        guard current >= previous else { return 0 }
        return Double(current - previous) / elapsedSeconds
    }

    // MARK: - Kernel counter reads

    /// Reads the current 64-bit byte counters for every interface from the kernel.
    /// Each interface index appears once in `NET_RT_IFLIST2`; a duplicate (never expected)
    /// would simply keep the latest entry.
    public static func readRawCounters() -> [String: RawInterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var bufferSize = 0
        guard sysctl(&mib, u_int(mib.count), nil, &bufferSize, nil, 0) == 0, bufferSize > 0 else { return [:] }
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        guard sysctl(&mib, u_int(mib.count), &buffer, &bufferSize, nil, 0) == 0 else { return [:] }

        var counters: [String: RawInterfaceCounters] = [:]
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + 4 <= bufferSize {
                let messageLength = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard messageLength >= 4, offset + messageLength <= bufferSize else { break }
                defer { offset += messageLength }
                guard raw.loadUnaligned(fromByteOffset: offset + 3, as: UInt8.self) == UInt8(RTM_IFINFO2),
                      messageLength >= MemoryLayout<if_msghdr2>.size else { continue }
                let header: if_msghdr2 = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var nameBuffer = [CChar](repeating: 0, count: 64)
                guard if_indextoname(UInt32(header.ifm_index), &nameBuffer) != nil else { continue }
                let bsdName = String(decoding: nameBuffer.prefix(while: { $0 != 0 }).map(UInt8.init), as: UTF8.self)
                counters[bsdName] = RawInterfaceCounters(
                    rxBytes: header.ifm_data.ifi_ibytes,
                    txBytes: header.ifm_data.ifi_obytes
                )
            }
        }
        return counters
    }

    // MARK: - Live stream

    /// Emits one snapshot every `interval` until the stream is cancelled. The first baseline
    /// is read immediately, so the very first yield after one interval already carries real deltas.
    public func snapshots(interval: Duration = .seconds(1)) -> AsyncStream<TrafficSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                let clock = ContinuousClock()
                var previous = Self.readRawCounters()
                var lastInstant = clock.now
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        break
                    }
                    let instant = clock.now
                    let elapsed = instant - lastInstant
                    lastInstant = instant
                    let current = Self.readRawCounters()
                    let snapshot = Self.computeSnapshot(
                        previous: previous,
                        current: current,
                        elapsedSeconds: Self.durationSeconds(elapsed),
                        at: Date()
                    )
                    previous = current
                    continuation.yield(snapshot)
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }

    private static func durationSeconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
