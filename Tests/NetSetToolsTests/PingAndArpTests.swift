import XCTest
@testable import NetSetCore
@testable import NetSetTools

final class PingAndArpTests: XCTestCase {
    // MARK: - PingLineParser

    func testPingReplyParsing() {
        let line = "64 bytes from 32.1.20.1: icmp_seq=0 ttl=128 time=1.776 ms"
        guard case .reply(let seq, let bytes, let from, let ttl, let rttMs, let raw) = PingLineParser.parse(line) else {
            XCTFail("Expected .reply for: \(line)")
            return
        }
        XCTAssertEqual(seq, 0)
        XCTAssertEqual(bytes, 64)
        XCTAssertEqual(from, "32.1.20.1")
        XCTAssertEqual(ttl, 128)
        XCTAssertEqual(rttMs, 1.776, accuracy: 0.0001)
        XCTAssertEqual(raw, line)
    }

    func testPingReplyParsingDecimalRTT() {
        let line = "64 bytes from 127.0.0.1: icmp_seq=15 ttl=64 time=0.040 ms"
        guard case .reply(let seq, let bytes, let from, let ttl, let rttMs, _) = PingLineParser.parse(line) else {
            XCTFail("Expected .reply for: \(line)")
            return
        }
        XCTAssertEqual(seq, 15)
        XCTAssertEqual(bytes, 64)
        XCTAssertEqual(from, "127.0.0.1")
        XCTAssertEqual(ttl, 64)
        XCTAssertEqual(rttMs, 0.04, accuracy: 0.0001)
    }

    func testPingTimeoutParsing() {
        let line = "Request timeout for icmp_seq 0"
        guard case .timeout(let seq, let raw) = PingLineParser.parse(line) else {
            XCTFail("Expected .timeout for: \(line)")
            return
        }
        XCTAssertEqual(seq, 0)
        XCTAssertEqual(raw, line)
    }

    func testPingTimeoutParsingHighSeq() {
        guard case .timeout(let seq, _) = PingLineParser.parse("Request timeout for icmp_seq 137") else {
            XCTFail("Expected .timeout for icmp_seq 137")
            return
        }
        XCTAssertEqual(seq, 137)
    }

    func testPingErrorLines() {
        let lines = [
            "ping: sendto: No route to host",
            "No route to host",
            "ping: Host is down",
            "ping: cannot resolve gateway.debug.lan: Unknown host",
            "ping: sendto: Host is down"
        ]
        for line in lines {
            guard case .error(let message) = PingLineParser.parse(line) else {
                XCTFail("Expected .error for: \(line)")
                return
            }
            XCTAssertEqual(message, line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func testPingInfoFallback() {
        let infoLines = [
            "PING 127.0.0.1 (127.0.0.1): 56 data bytes",
            "--- 127.0.0.1 ping statistics ---",
            "2 packets transmitted, 2 packets received, 0.0% packet loss",
            "round-trip min/avg/max/stddev = 0.040/0.066/0.092/0.026 ms"
        ]
        for line in infoLines {
            guard case .info(let raw) = PingLineParser.parse(line) else {
                XCTFail("Expected .info for: \(line)")
                return
            }
            XCTAssertEqual(raw, line)
        }
    }

    // MARK: - PingStats

    func testPingStatsAccumulationAndLossRate() {
        var stats = PingStats()
        stats.apply(PingLineParser.parse("64 bytes from 10.0.0.1: icmp_seq=0 ttl=64 time=2.000 ms"))
        stats.apply(PingLineParser.parse("64 bytes from 10.0.0.1: icmp_seq=1 ttl=64 time=4.000 ms"))
        stats.apply(PingLineParser.parse("Request timeout for icmp_seq 2"))
        stats.apply(PingLineParser.parse("ping: sendto: No route to host"))

        XCTAssertEqual(stats.sentCount, 3)
        XCTAssertEqual(stats.receivedCount, 2)
        XCTAssertEqual(stats.timeoutCount, 1)
        XCTAssertEqual(stats.errorCount, 1)
        XCTAssertEqual(stats.lossRatePercent, 33.33, accuracy: 0.01)
        XCTAssertEqual(stats.minRTTMs ?? 0, 2.0, accuracy: 0.0001)
        XCTAssertEqual(stats.maxRTTMs ?? 0, 4.0, accuracy: 0.0001)
        XCTAssertEqual(stats.avgRTTMs ?? 0, 3.0, accuracy: 0.0001)
    }

    func testPingStatsEmpty() {
        let stats = PingStats()
        XCTAssertEqual(stats.lossRatePercent, 0)
        XCTAssertNil(stats.minRTTMs)
        XCTAssertNil(stats.avgRTTMs)
        XCTAssertNil(stats.maxRTTMs)
    }

    // MARK: - PingRunner validation

    func testPingRunnerHostValidation() {
        XCTAssertTrue(PingRunner.isValidHost("32.1.20.1"))
        XCTAssertTrue(PingRunner.isValidHost("device.local"))
        XCTAssertTrue(PingRunner.isValidHost(" 32.1.20.1 "))

        XCTAssertFalse(PingRunner.isValidHost(""))
        XCTAssertFalse(PingRunner.isValidHost("   "))
        XCTAssertFalse(PingRunner.isValidHost("bad host"))
        XCTAssertFalse(PingRunner.isValidHost("-c 9999"))
        XCTAssertFalse(PingRunner.isValidHost("host\twith\ttabs"))
    }

    func testPingRunnerBSDNameValidation() {
        XCTAssertTrue(PingRunner.isValidBSDName("en0"))
        XCTAssertTrue(PingRunner.isValidBSDName("bridge100"))

        XCTAssertFalse(PingRunner.isValidBSDName(""))
        XCTAssertFalse(PingRunner.isValidBSDName("en;rm-rf"))
        XCTAssertFalse(PingRunner.isValidBSDName("en 0"))
    }

    // MARK: - ArpTableParser

    func testArpNormalEntry() {
        let line = "? (192.168.2.16) at d8:bc:38:47:ef:50 on en0 ifscope [ethernet]"
        guard let entry = ArpTableParser.parseLine(line) else {
            XCTFail("Failed to parse: \(line)")
            return
        }
        XCTAssertEqual(entry.ipAddress, "192.168.2.16")
        XCTAssertEqual(entry.macAddress, "d8:bc:38:47:ef:50")
        XCTAssertEqual(entry.interfaceName, "en0")
        XCTAssertEqual(entry.linkType, "ethernet")
        XCTAssertFalse(entry.isIncomplete)
        XCTAssertFalse(entry.isPermanent)
        XCTAssertEqual(entry.id, "192.168.2.16@en0")
    }

    func testArpShortMACZeroPadding() {
        let line = "? (192.168.2.1) at 0:74:9c:96:6e:d on en0 ifscope [ethernet]"
        guard let entry = ArpTableParser.parseLine(line) else {
            XCTFail("Failed to parse: \(line)")
            return
        }
        XCTAssertEqual(entry.macAddress, "00:74:9c:96:6e:0d")
    }

    func testArpMACNormalizationDirect() {
        XCTAssertEqual(ArpTableParser.normalizeMACAddress("0:74:9c:96:6e:d"), "00:74:9c:96:6e:0d")
        XCTAssertEqual(ArpTableParser.normalizeMACAddress("46:77:5:db:d8:49"), "46:77:05:db:d8:49")
        XCTAssertEqual(ArpTableParser.normalizeMACAddress("b0:7b:25:c:c3:bb"), "b0:7b:25:0c:c3:bb")
        XCTAssertEqual(
            ArpTableParser.normalizeMACAddress("FA:73:DF:90:4F:64"),
            "fa:73:df:90:4f:64"
        )
    }

    func testArpPermanentFlag() {
        let line = "? (1.1.1.2) at 68:da:73:a2:b8:f6 on en7 ifscope permanent [ethernet]"
        guard let entry = ArpTableParser.parseLine(line) else {
            XCTFail("Failed to parse: \(line)")
            return
        }
        XCTAssertTrue(entry.isPermanent)
        XCTAssertFalse(entry.isIncomplete)
        XCTAssertEqual(entry.linkType, "ethernet")
    }

    func testArpIncompleteEntry() {
        let line = "? (1.1.1.1) at (incomplete) on en7 ifscope [ethernet]"
        guard let entry = ArpTableParser.parseLine(line) else {
            XCTFail("Failed to parse: \(line)")
            return
        }
        XCTAssertTrue(entry.isIncomplete)
        XCTAssertEqual(entry.macAddress, "(incomplete)")
        XCTAssertEqual(entry.interfaceName, "en7")
        XCTAssertNil(entry.vendor)
    }

    func testArpBridgeLinkType() {
        let line = "? (192.168.2.1) at fa:73:df:90:4f:64 on bridge100 ifscope permanent [bridge]"
        guard let entry = ArpTableParser.parseLine(line) else {
            XCTFail("Failed to parse: \(line)")
            return
        }
        XCTAssertEqual(entry.linkType, "bridge")
        XCTAssertEqual(entry.interfaceName, "bridge100")
        XCTAssertTrue(entry.isPermanent)
    }

    func testArpEntryWithoutIfscopeFlag() {
        let line = "? (169.254.207.41) at f8:4d:89:8c:b7:63 on en0 [ethernet]"
        guard let entry = ArpTableParser.parseLine(line) else {
            XCTFail("Failed to parse line without ifscope: \(line)")
            return
        }
        XCTAssertEqual(entry.ipAddress, "169.254.207.41")
        XCTAssertEqual(entry.interfaceName, "en0")
        XCTAssertEqual(entry.linkType, "ethernet")
    }

    func testArpGarbageLinesReturnNil() {
        XCTAssertNil(ArpTableParser.parseLine(""))
        XCTAssertNil(ArpTableParser.parseLine("random junk without parens"))
        XCTAssertNil(ArpTableParser.parseLine("--- statistics ---"))
    }

    func testArpParseLines() {
        let dump = """
        ? (1.1.1.1) at (incomplete) on en7 ifscope [ethernet]
        ? (1.1.1.2) at 68:da:73:a2:b8:f6 on en7 ifscope permanent [ethernet]
        ? (192.168.2.1) at 0:74:9c:96:6e:d on en0 ifscope [ethernet]
        """
        let entries = ArpTableParser.parseLines(dump)
        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries.contains { $0.ipAddress == "1.1.1.1" && $0.isIncomplete })
        XCTAssertTrue(entries.contains { $0.ipAddress == "1.1.1.2" && $0.isPermanent })
        XCTAssertTrue(entries.contains { $0.macAddress == "00:74:9c:96:6e:0d" })
    }

    // MARK: - OUIVendorLookup

    func testOUIKnownVendorMatch() {
        XCTAssertEqual(OUIVendorLookup.vendorName(forMACAddress: "0:74:9c:96:6e:d"), "Ruijie")
        XCTAssertEqual(OUIVendorLookup.vendorName(forMACAddress: "00:50:56:c0:00:08"), "VMware")
        XCTAssertEqual(OUIVendorLookup.vendorName(forMACAddress: "b8:27:eb:11:22:33"), "Raspberry Pi")
        XCTAssertEqual(OUIVendorLookup.vendorName(forMACAddress: "a4:83:e7:1a:2b:3c"), "Apple")
    }

    func testOUIUnknownVendorReturnsNil() {
        XCTAssertNil(OUIVendorLookup.vendorName(forMACAddress: "de:ad:be:ef:00:01"))
        XCTAssertNil(OUIVendorLookup.vendorName(forMACAddress: "(incomplete)"))
        XCTAssertNil(OUIVendorLookup.vendorName(forMACAddress: "not-a-mac"))
        XCTAssertNil(OUIVendorLookup.vendorName(forMACAddress: ""))
    }

    // MARK: - PingRunner (loopback smoke tests)

    func testPingRunnerStreamsLocalReplies() async {
        let runner = PingRunner(
            configuration: PingRunner.Configuration(
                host: "127.0.0.1",
                intervalSeconds: 0.2,
                timeoutMs: 500,
                count: 3
            )
        )
        var events: [PingEvent] = []
        for await event in runner.start() {
            events.append(event)
        }
        let replies = events.compactMap { event -> Int? in
            if case .reply(let seq, _, _, _, _, _) = event { return seq } else { return nil }
        }
        XCTAssertEqual(replies.count, 3, "Expected 3 replies from loopback ping, events: \(events.map(\.displayText))")
    }

    func testPingRunnerStopTerminatesContinuousPing() async {
        let runner = PingRunner(
            configuration: PingRunner.Configuration(
                host: "127.0.0.1",
                intervalSeconds: 0.2,
                timeoutMs: 500
            )
        )
        var eventCount = 0
        for await _ in runner.start() {
            eventCount += 1
            if eventCount >= 3 {
                runner.stop()
            }
        }
        // Reaching here proves the stream finished: stop() terminated the child
        // process instead of the continuous ping running forever.
        XCTAssertGreaterThanOrEqual(eventCount, 3)
    }

    // MARK: - ArpScanner (read-only smoke test)

    func testArpScannerReadsLiveTable() async throws {
        let entries = try await ArpScanner.readArpTable()
        // The local machine may have an empty cache, but the command must not fail
        // and every returned entry must carry an IP and an interface.
        for entry in entries {
            XCTAssertFalse(entry.ipAddress.isEmpty)
            XCTAssertFalse(entry.interfaceName.isEmpty)
            XCTAssertFalse(entry.macAddress.isEmpty)
        }
    }
}
