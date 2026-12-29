import XCTest
import NetSetCore
import NetSetEngine

final class NetworkTrafficMonitorTests: XCTestCase {
    // MARK: - Helpers

    private func counters(rx: UInt64, tx: UInt64) -> RawInterfaceCounters {
        RawInterfaceCounters(rxBytes: rx, txBytes: tx)
    }

    // MARK: - TrafficSpeedFormatter.formatCompact

    func testFormatCompactByteTier() {
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(0), "0 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(1), "1 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(840), "840 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(999), "999 B/s")
    }

    func testFormatCompactKiloTier() {
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(1_000), "1.0 K/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(12_400), "12.4 K/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(100_000), "100 K/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(980_000), "980 K/s")
    }

    func testFormatCompactMegaTier() {
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(1_000_000), "1.00 M/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(1_280_000), "1.28 M/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(12_400_000), "12.4 M/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(125_000_000), "125 M/s")
    }

    func testFormatCompactGigaTier() {
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(1_000_000_000), "1.00 G/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(1_050_000_000), "1.05 G/s")
    }

    func testFormatCompactClampsInvalidValuesToZero() {
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(-42), "0 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(-0.5), "0 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(.nan), "0 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatCompact(.infinity), "0 B/s")
    }

    // MARK: - TrafficSpeedFormatter.formatDetailed

    func testFormatDetailed() {
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(0), "0 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(840), "840 B/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(12_400), "12.4 KB/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(100_000), "100 KB/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(1_280_000), "1.28 MB/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(12_400_000), "12.4 MB/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(125_000_000), "125 MB/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(1_050_000_000), "1.05 GB/s")
        XCTAssertEqual(TrafficSpeedFormatter.formatDetailed(-7), "0 B/s")
    }

    // MARK: - isPhysicalTrafficInterface

    func testPhysicalInterfacesAreAccepted() {
        XCTAssertTrue(NetworkTrafficMonitor.isPhysicalTrafficInterface("en0"))
        XCTAssertTrue(NetworkTrafficMonitor.isPhysicalTrafficInterface("en7"))
        XCTAssertTrue(NetworkTrafficMonitor.isPhysicalTrafficInterface("pdp_ip0"))
        XCTAssertTrue(NetworkTrafficMonitor.isPhysicalTrafficInterface("pdp_ip12"))
    }

    func testVirtualInterfacesAreExcluded() {
        for name in ["lo0", "utun5", "bridge0", "awdl0", "llw0", "gif0", "stf0", "anpi0", "ap1", "enx1a2b3c4d5e6f"] {
            XCTAssertFalse(NetworkTrafficMonitor.isPhysicalTrafficInterface(name), "\(name) must not count as physical traffic")
        }
    }

    // MARK: - computeSnapshot

    func testComputeSnapshotNormalDelta() {
        let sampledAt = Date(timeIntervalSince1970: 1_700_000_123)
        let snapshot = NetworkTrafficMonitor.computeSnapshot(
            previous: ["en0": counters(rx: 1_000, tx: 500)],
            current: ["en0": counters(rx: 3_000, tx: 700)],
            elapsedSeconds: 2,
            at: sampledAt
        )
        XCTAssertEqual(snapshot.perInterface["en0"]?.rxBytesPerSec ?? -1, 1_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.perInterface["en0"]?.txBytesPerSec ?? -1, 100, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalRxBytesPerSec, 1_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalTxBytesPerSec, 100, accuracy: 0.001)
        XCTAssertEqual(snapshot.sampledAt, sampledAt)
    }

    func testComputeSnapshotCounterResetDropsToZero() {
        let snapshot = NetworkTrafficMonitor.computeSnapshot(
            previous: ["en0": counters(rx: 50_000, tx: 40_000)],
            current: ["en0": counters(rx: 10, tx: 20)],
            elapsedSeconds: 1,
            at: Date()
        )
        XCTAssertEqual(snapshot.perInterface["en0"]?.rxBytesPerSec, 0)
        XCTAssertEqual(snapshot.perInterface["en0"]?.txBytesPerSec, 0)
        XCTAssertEqual(snapshot.totalRxBytesPerSec, 0)
        XCTAssertEqual(snapshot.totalTxBytesPerSec, 0)
    }

    func testComputeSnapshotExcludesVirtualFromTotalsButKeepsPerInterface() {
        let snapshot = NetworkTrafficMonitor.computeSnapshot(
            previous: [
                "en0": counters(rx: 1_000, tx: 2_000),
                "utun5": counters(rx: 10_000, tx: 20_000)
            ],
            current: [
                "en0": counters(rx: 3_000, tx: 4_000),
                "utun5": counters(rx: 12_000, tx: 22_000)
            ],
            elapsedSeconds: 1,
            at: Date()
        )
        XCTAssertEqual(snapshot.perInterface["utun5"]?.rxBytesPerSec ?? -1, 2_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.perInterface["utun5"]?.txBytesPerSec ?? -1, 2_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalRxBytesPerSec, 2_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalTxBytesPerSec, 2_000, accuracy: 0.001)
    }

    func testComputeSnapshotNonPositiveElapsedReturnsZero() {
        let previous = ["en0": counters(rx: 1_000, tx: 1_000)]
        let current = ["en0": counters(rx: 5_000, tx: 5_000)]
        for elapsed in [0.0, -1.0, .nan] {
            let snapshot = NetworkTrafficMonitor.computeSnapshot(
                previous: previous,
                current: current,
                elapsedSeconds: elapsed,
                at: Date()
            )
            XCTAssertEqual(snapshot, .zero, "elapsed \(elapsed) must yield the zero snapshot")
        }
    }

    func testComputeSnapshotSkipsInterfacesMissingFromOneSample() {
        let snapshot = NetworkTrafficMonitor.computeSnapshot(
            previous: ["en0": counters(rx: 1_000, tx: 1_000)],
            current: ["en0": counters(rx: 3_000, tx: 3_000), "en9": counters(rx: 9_999, tx: 9_999)],
            elapsedSeconds: 1,
            at: Date()
        )
        XCTAssertNil(snapshot.perInterface["en9"])
        XCTAssertEqual(snapshot.totalRxBytesPerSec, 2_000, accuracy: 0.001)
        XCTAssertEqual(snapshot.totalTxBytesPerSec, 2_000, accuracy: 0.001)
    }

    // MARK: - readRawCounters (live, non-destructive)

    func testReadRawCountersReturnsLiveKernelData() {
        let counters = NetworkTrafficMonitor.readRawCounters()
        XCTAssertFalse(counters.isEmpty, "expected kernel interface counters")
        XCTAssertTrue(
            counters.keys.contains { $0.hasPrefix("en") },
            "expected at least one en* interface, got: \(counters.keys.sorted().joined(separator: ", "))"
        )
    }

    // MARK: - Configuration enums

    func testMenuBarDisplayStyleEnum() throws {
        XCTAssertEqual(MenuBarDisplayStyle.allCases, [.iconAndSpeed, .iconOnly])
        XCTAssertEqual(MenuBarDisplayStyle.iconAndSpeed.displayTitle, "图标 + 实时网速")
        XCTAssertEqual(MenuBarDisplayStyle.iconOnly.displayTitle, "仅图标")
        XCTAssertEqual(MenuBarDisplayStyle.iconAndSpeed.id, "iconAndSpeed")
        let data = try JSONEncoder().encode(MenuBarDisplayStyle.iconAndSpeed)
        XCTAssertEqual(try JSONDecoder().decode(MenuBarDisplayStyle.self, from: data), .iconAndSpeed)
    }

    func testTrafficMonitorScopeEnum() throws {
        XCTAssertEqual(TrafficMonitorScope.allCases, [.allPhysical, .externalDebug, .wifiOnly])
        XCTAssertEqual(TrafficMonitorScope.allPhysical.displayTitle, "全部物理网卡")
        XCTAssertEqual(TrafficMonitorScope.externalDebug.displayTitle, "仅外接调试口")
        XCTAssertEqual(TrafficMonitorScope.wifiOnly.displayTitle, "仅 Wi-Fi")
        let data = try JSONEncoder().encode(TrafficMonitorScope.wifiOnly)
        XCTAssertEqual(try JSONDecoder().decode(TrafficMonitorScope.self, from: data), .wifiOnly)
    }

    func testTrafficSnapshotCodableRoundTrip() throws {
        let snapshot = TrafficSnapshot(
            totalRxBytesPerSec: 1024.5,
            totalTxBytesPerSec: 512.25,
            perInterface: [
                "en0": InterfaceTrafficRate(rxBytesPerSec: 1_000, txBytesPerSec: 500),
                "utun5": InterfaceTrafficRate(rxBytesPerSec: 24.5, txBytesPerSec: 12.25)
            ],
            sampledAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(TrafficSnapshot.self, from: data), snapshot)
    }
}
