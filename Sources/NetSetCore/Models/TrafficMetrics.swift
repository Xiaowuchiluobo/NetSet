import Foundation

/// Real-time receive/transmit rate of a single interface (or an aggregate), in bytes per second.
public struct InterfaceTrafficRate: Hashable, Codable, Sendable {
    public var rxBytesPerSec: Double
    public var txBytesPerSec: Double

    public init(rxBytesPerSec: Double = 0, txBytesPerSec: Double = 0) {
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
    }
}

/// Point-in-time traffic rates computed by the engine's traffic monitor.
/// Kept in `NetSetCore` so `NetSetUI` stays decoupled from `NetSetEngine`.
public struct TrafficSnapshot: Hashable, Codable, Sendable {
    public var totalRxBytesPerSec: Double
    public var totalTxBytesPerSec: Double
    public var perInterface: [String: InterfaceTrafficRate]
    public var sampledAt: Date

    public init(
        totalRxBytesPerSec: Double,
        totalTxBytesPerSec: Double,
        perInterface: [String: InterfaceTrafficRate],
        sampledAt: Date
    ) {
        self.totalRxBytesPerSec = totalRxBytesPerSec
        self.totalTxBytesPerSec = totalTxBytesPerSec
        self.perInterface = perInterface
        self.sampledAt = sampledAt
    }

    /// Empty baseline used before the first real sample arrives.
    public static let zero = TrafficSnapshot(totalRxBytesPerSec: 0, totalTxBytesPerSec: 0, perInterface: [:], sampledAt: .distantPast)
}

/// What the menu bar status item shows: the network glyph alone, or glyph plus live speed digits.
public enum MenuBarDisplayStyle: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case iconAndSpeed
    case iconOnly

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .iconAndSpeed: return "图标 + 实时网速"
        case .iconOnly: return "仅图标"
        }
    }
}

/// Which interfaces' traffic the menu bar rate reflects.
public enum TrafficMonitorScope: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case allPhysical
    case externalDebug
    case wifiOnly

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .allPhysical: return "全部物理网卡"
        case .externalDebug: return "仅外接调试口"
        case .wifiOnly: return "仅 Wi-Fi"
        }
    }
}

/// Fixed-width-feel byte-rate strings sized for the narrow menu bar line.
public enum TrafficSpeedFormatter: Sendable {
    /// Compact tier labels (`B/s`, `K/s`, `M/s`, `G/s`) for the menu bar digits.
    public static func formatCompact(_ bytesPerSecond: Double) -> String {
        format(bytesPerSecond, compact: true)
    }

    /// Detailed tier labels (`B/s`, `KB/s`, `MB/s`, `GB/s`) for popover surfaces.
    public static func formatDetailed(_ bytesPerSecond: Double) -> String {
        format(bytesPerSecond, compact: false)
    }

    private static func format(_ rawValue: Double, compact: Bool) -> String {
        // Clamp negative / non-finite input to zero so the status line never garbles.
        let value = rawValue.isFinite && rawValue > 0 ? rawValue : 0

        let unit: String
        let scaled: Double
        let decimals: Int
        if value < 1_000 {
            unit = "B/s"
            scaled = value
            decimals = 0
        } else if value < 1_000_000 {
            unit = compact ? "K/s" : "KB/s"
            scaled = value / 1_000
            decimals = scaled < 100 ? 1 : 0
        } else if value < 1_000_000_000 {
            unit = compact ? "M/s" : "MB/s"
            scaled = value / 1_000_000
            decimals = scaled < 10 ? 2 : (scaled < 100 ? 1 : 0)
        } else {
            unit = compact ? "G/s" : "GB/s"
            scaled = value / 1_000_000_000
            decimals = scaled < 10 ? 2 : (scaled < 100 ? 1 : 0)
        }
        return String(format: "%.\(decimals)f %@", scaled, unit)
    }
}
