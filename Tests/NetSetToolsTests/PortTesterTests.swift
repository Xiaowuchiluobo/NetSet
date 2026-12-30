import Darwin
import XCTest
@testable import NetSetCore
@testable import NetSetTools

final class PortTesterTests: XCTestCase {
    // MARK: - PortSpecParser

    func testParseSingleAndBoundaryPorts() {
        XCTAssertEqual(PortSpecParser.parse("22"), .success([22]))
        XCTAssertEqual(PortSpecParser.parse("1"), .success([1]))
        XCTAssertEqual(PortSpecParser.parse("65535"), .success([65535]))
        XCTAssertEqual(PortSpecParser.parse("  443  "), .success([443]))
    }

    func testParseSeparatorsRangesDedupAndSort() {
        XCTAssertEqual(
            PortSpecParser.parse("443,22，80; 8080\n8000-8002\t22 8001"),
            .success([22, 80, 443, 8000, 8001, 8002, 8080])
        )
        XCTAssertEqual(
            PortSpecParser.parse("8000-8000, 8000"),
            .success([8000])
        )
        XCTAssertEqual(
            PortSpecParser.parse("9000；3000，80"),
            .success([80, 3000, 9000])
        )
    }

    func testParseErrors() {
        XCTAssertEqual(PortSpecParser.parse(""), .failure(.empty))
        XCTAssertEqual(PortSpecParser.parse("   , ， ; \n\t "), .failure(.empty))

        XCTAssertEqual(PortSpecParser.parse("abc"), .failure(.invalidToken("abc")))
        XCTAssertEqual(PortSpecParser.parse("80-"), .failure(.invalidToken("80-")))
        XCTAssertEqual(PortSpecParser.parse("-80"), .failure(.invalidToken("-80")))
        XCTAssertEqual(PortSpecParser.parse("1-2-3"), .failure(.invalidToken("1-2-3")))
        XCTAssertEqual(PortSpecParser.parse("22,foo"), .failure(.invalidToken("foo")))

        XCTAssertEqual(PortSpecParser.parse("0"), .failure(.portOutOfRange(0)))
        XCTAssertEqual(PortSpecParser.parse("65536"), .failure(.portOutOfRange(65536)))
        XCTAssertEqual(PortSpecParser.parse("0-10"), .failure(.portOutOfRange(0)))
        XCTAssertEqual(PortSpecParser.parse("65530-65540"), .failure(.portOutOfRange(65540)))

        XCTAssertEqual(PortSpecParser.parse("8010-8000"), .failure(.reversedRange("8010-8000")))
    }

    func testParseMaxPortsCap() {
        let exact = PortSpecParser.parse("1-512")
        if case .success(let ports) = exact {
            XCTAssertEqual(ports.count, 512)
            XCTAssertEqual(ports.first, 1)
            XCTAssertEqual(ports.last, 512)
        } else {
            XCTFail("Expected 512 ports to succeed, got \(exact)")
        }

        let overlapping = PortSpecParser.parse("1-300, 200-512")
        if case .success(let ports) = overlapping {
            XCTAssertEqual(ports.count, 512)
        } else {
            XCTFail("Expected deduplicated 512 ports to succeed, got \(overlapping)")
        }

        XCTAssertEqual(
            PortSpecParser.parse("1-513"),
            .failure(.tooManyPorts(513, max: PortSpecParser.maxPorts))
        )
    }

    func testServiceNameLookupAndPresets() {
        XCTAssertEqual(PortSpecParser.serviceName(for: 22), "SSH")
        XCTAssertEqual(PortSpecParser.serviceName(for: 80), "HTTP")
        XCTAssertEqual(PortSpecParser.serviceName(for: 102), "S7/PLC")
        XCTAssertEqual(PortSpecParser.serviceName(for: 443), "HTTPS")
        XCTAssertEqual(PortSpecParser.serviceName(for: 502), "Modbus")
        XCTAssertEqual(PortSpecParser.serviceName(for: 623), "IPMI")
        XCTAssertEqual(PortSpecParser.serviceName(for: 830), "NETCONF")
        XCTAssertEqual(PortSpecParser.serviceName(for: 2222), "EtherNet/IP")
        XCTAssertEqual(PortSpecParser.serviceName(for: 4840), "OPC-UA")
        XCTAssertEqual(PortSpecParser.serviceName(for: 44818), "EtherNet/IP")
        XCTAssertEqual(PortSpecParser.serviceName(for: 12345), "—")

        XCTAssertEqual(
            PortSpecParser.presets.map(\.title),
            ["网络设备", "工控/PLC", "服务器/带外", "常用 Web"]
        )
        for preset in PortSpecParser.presets {
            switch PortSpecParser.parse(preset.portsText) {
            case .success(let ports):
                XCTAssertFalse(ports.isEmpty, "Preset \(preset.title) should not be empty")
                XCTAssertEqual(ports, ports.sorted(), "Preset \(preset.title) should be sorted")
            case .failure(let error):
                XCTFail("Preset \(preset.title) failed to parse: \(error)")
            }
        }
    }

    // MARK: - TCPPortScanner (Loopback)

    func testResolveIPv4Host() throws {
        let numeric = try TCPPortScanner.resolveIPv4Host("127.0.0.1")
        var expected = in_addr()
        XCTAssertEqual(Darwin.inet_pton(AF_INET, "127.0.0.1", &expected), 1)
        XCTAssertEqual(numeric.s_addr, expected.s_addr)

        let localhost = try TCPPortScanner.resolveIPv4Host("localhost")
        XCTAssertEqual(localhost.s_addr, expected.s_addr)

        XCTAssertThrowsError(try TCPPortScanner.resolveIPv4Host("   ")) { error in
            XCTAssertEqual(error as? PortScannerError, .emptyHost)
        }
    }

    func testLoopbackProbeWithAndWithoutSourceIPBinding() throws {
        let listener = try LoopbackTCPListener()
        let port = listener.port
        let loopback = try TCPPortScanner.resolveIPv4Host("127.0.0.1")

        let autoResult = TCPPortScanner.probe(
            targetAddr: loopback,
            port: port,
            sourceIP: nil,
            timeoutMs: 1000
        )
        XCTAssertEqual(autoResult.port, port)
        if case .open(let latencyMs) = autoResult.state {
            XCTAssertGreaterThanOrEqual(latencyMs, 0)
        } else {
            XCTFail("Expected .open for auto source probe, got \(autoResult.state)")
        }

        let boundResult = TCPPortScanner.probe(
            targetAddr: loopback,
            port: port,
            sourceIP: "127.0.0.1",
            timeoutMs: 1000
        )
        XCTAssertEqual(boundResult.port, port)
        if case .open(let latencyMs) = boundResult.state {
            XCTAssertGreaterThanOrEqual(latencyMs, 0)
        } else {
            XCTFail("Expected .open for bound 127.0.0.1 probe, got \(boundResult.state)")
        }

        let invalidSource = TCPPortScanner.probe(
            targetAddr: loopback,
            port: port,
            sourceIP: "999.999.999.999",
            timeoutMs: 1000
        )
        if case .error = invalidSource.state {
            // Expected invalid source IP error.
        } else {
            XCTFail("Expected .error for invalid sourceIP, got \(invalidSource.state)")
        }

        listener.close()

        let closedResult = TCPPortScanner.probe(
            targetAddr: loopback,
            port: port,
            sourceIP: "127.0.0.1",
            timeoutMs: 1000
        )
        if case .refused(let latencyMs) = closedResult.state {
            XCTAssertGreaterThanOrEqual(latencyMs, 0)
        } else {
            XCTFail("Expected .refused after closing listener, got \(closedResult.state)")
        }
    }

    func testLoopbackScanStreamsAllRequestedPorts() async throws {
        let listener1 = try LoopbackTCPListener()
        let listener2 = try LoopbackTCPListener()
        let closedListener = try LoopbackTCPListener()
        let closedPort = closedListener.port
        closedListener.close()
        defer {
            listener1.close()
            listener2.close()
        }

        let requested = [listener1.port, closedPort, listener2.port]
        var collected: [UInt16: PortScanResult] = [:]
        for await result in TCPPortScanner.scan(
            host: "127.0.0.1",
            ports: requested,
            sourceIP: "127.0.0.1",
            timeoutMs: 1000,
            maxConcurrency: 4
        ) {
            collected[result.port] = result
        }

        XCTAssertEqual(Set(collected.keys), Set(requested))
        XCTAssertEqual(collected[listener1.port]?.state.isOpen, true)
        XCTAssertEqual(collected[listener2.port]?.state.isOpen, true)
        XCTAssertEqual(collected[closedPort]?.state.isRefused, true)
    }

    @MainActor
    func testLivePortTesterToolModuleMetadata() {
        let module = LivePortTesterToolModule()
        XCTAssertEqual(module.id, "port-tester")
        XCTAssertEqual(module.title, "端口测试")
        XCTAssertEqual(module.category, .diagnostics)
        XCTAssertEqual(module.phaseNote, "已就绪")
        XCTAssertTrue(module.isImplemented)

        let context = ToolLaunchContext(interfaces: [], routes: [])
        _ = module.makeView(context: context)
    }

    // MARK: - TCPing

    func testTCPingStatsAndEventFormatting() {
        var stats = TCPingStats()
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000.250)

        let open1 = TCPingEvent(sequence: 1, timestamp: fixedDate, host: "127.0.0.1", port: 80, state: .open(latencyMs: 2.0), timeoutMs: 1000)
        let open2 = TCPingEvent(sequence: 2, timestamp: fixedDate, host: "127.0.0.1", port: 80, state: .open(latencyMs: 6.0), timeoutMs: 1000)
        let refused = TCPingEvent(sequence: 3, timestamp: fixedDate, host: "127.0.0.1", port: 80, state: .refused(latencyMs: 1.5), timeoutMs: 1000)
        let timeout = TCPingEvent(sequence: 4, timestamp: fixedDate, host: "127.0.0.1", port: 80, state: .timeout, timeoutMs: 1000)
        let error = TCPingEvent(sequence: 5, timestamp: fixedDate, host: "127.0.0.1", port: 80, state: .error("bad host"), timeoutMs: 1000)

        for event in [open1, open2, refused, timeout, error] {
            stats.record(event)
        }

        XCTAssertEqual(stats.sentCount, 5)
        XCTAssertEqual(stats.openCount, 2)
        XCTAssertEqual(stats.refusedCount, 1)
        XCTAssertEqual(stats.timeoutCount, 1)
        XCTAssertEqual(stats.errorCount, 1)
        XCTAssertEqual(stats.failedCount, 2)
        XCTAssertEqual(stats.successRatePercent, 40.0, accuracy: 0.001)
        XCTAssertEqual(stats.lossRatePercent, 60.0, accuracy: 0.001)
        XCTAssertEqual(stats.minLatencyMs ?? -1, 2.0, accuracy: 0.001)
        XCTAssertEqual(stats.avgLatencyMs ?? -1, 4.0, accuracy: 0.001)
        XCTAssertEqual(stats.maxLatencyMs ?? -1, 6.0, accuracy: 0.001)
        XCTAssertNil(stats.lastLatencyMs)

        XCTAssertTrue(open1.displayText.contains("OPEN"))
        XCTAssertTrue(open1.displayText.contains("#1"))
        XCTAssertTrue(open1.displayText.contains("127.0.0.1:80"))
        XCTAssertTrue(refused.displayText.contains("REFUSED"))
        XCTAssertTrue(timeout.displayText.contains("TIMEOUT"))
        XCTAssertTrue(error.displayText.contains("ERROR"))
    }

    func testLoopbackTCPingStreamsBoundedCountAndStops() async throws {
        let listener = try LoopbackTCPListener()
        defer { listener.close() }

        var events: [TCPingEvent] = []
        for await event in TCPPortScanner.tcpPing(
            host: "127.0.0.1",
            port: listener.port,
            sourceIP: nil,
            intervalMs: 100,
            timeoutMs: 1000,
            maxCount: 3
        ) {
            events.append(event)
        }

        XCTAssertEqual(events.map(\.sequence), [1, 2, 3])
        for event in events {
            XCTAssertTrue(event.state.isOpen, "Expected .open on loopback listener, got \(event.state)")
            XCTAssertGreaterThanOrEqual(event.state.latencyMs ?? -1, 0)
        }
    }

    func testLoopbackTCPingCancellationTerminatesCleanly() async throws {
        let listener = try LoopbackTCPListener()
        defer { listener.close() }

        let clock = ContinuousClock()
        let start = clock.now
        let port = listener.port
        let task = Task { () -> Int in
            var received = 0
            for await _ in TCPPortScanner.tcpPing(
                host: "127.0.0.1",
                port: port,
                sourceIP: nil,
                intervalMs: 100,
                timeoutMs: 1000,
                maxCount: nil
            ) {
                received += 1
                if received >= 2 {
                    break
                }
            }
            return received
        }
        let received = await task.value
        let elapsed = start.duration(to: clock.now)
        XCTAssertEqual(received, 2)
        XCTAssertLessThan(elapsed, .seconds(1), "Cancelled continuous TCPing should stop promptly")
    }
}

private final class LoopbackTCPListener {
    private var fd: Int32
    let port: UInt16

    init() throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard sock >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        var loopback = in_addr()
        guard Darwin.inet_pton(AF_INET, "127.0.0.1", &loopback) == 1 else {
            Darwin.close(sock)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EINVAL))
        }
        addr.sin_addr = loopback

        let bindRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRC == 0 else {
            let err = errno
            Darwin.close(sock)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        guard Darwin.listen(sock, 16) == 0 else {
            let err = errno
            Darwin.close(sock)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRC = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(sock, sockPtr, &len)
            }
        }
        guard nameRC == 0 else {
            let err = errno
            Darwin.close(sock)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }

        self.fd = sock
        self.port = UInt16(bigEndian: boundAddr.sin_port)
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    deinit {
        close()
    }
}
