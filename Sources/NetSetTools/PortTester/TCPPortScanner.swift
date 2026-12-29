import Darwin
import Foundation
import os

public enum PortScannerError: LocalizedError, Sendable, Equatable {
    case emptyHost
    case hostResolutionFailed(String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .emptyHost:
            return "请输入目标主机 IPv4 地址或域名"
        case .hostResolutionFailed(let host, let detail):
            return "无法解析主机 \(host)：\(detail)"
        }
    }
}

public enum PortProbeState: Sendable, Equatable {
    case open(latencyMs: Double)
    case refused(latencyMs: Double)
    case timeout
    case error(String)

    public var isOpen: Bool {
        if case .open = self { return true }
        return false
    }

    public var isRefused: Bool {
        if case .refused = self { return true }
        return false
    }

    public var isTimeout: Bool {
        if case .timeout = self { return true }
        return false
    }

    public var latencyMs: Double? {
        switch self {
        case .open(let ms), .refused(let ms):
            return ms
        case .timeout, .error:
            return nil
        }
    }
}

public struct PortScanResult: Identifiable, Sendable, Equatable {
    public var id: UInt16 { port }
    public var port: UInt16
    public var serviceName: String
    public var state: PortProbeState

    public init(port: UInt16, serviceName: String, state: PortProbeState) {
        self.port = port
        self.serviceName = serviceName
        self.state = state
    }
}

public struct TCPPortScanner: Sendable {
    private static let ioQueue = DispatchQueue(
        label: "com.netset.port-tester.io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static func resolveIPv4Host(_ host: String) throws -> in_addr {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PortScannerError.emptyHost
        }

        var directAddr = in_addr()
        if Darwin.inet_pton(AF_INET, trimmed, &directAddr) == 1 {
            return directAddr
        }

        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var resultPtr: UnsafeMutablePointer<addrinfo>?
        let status = Darwin.getaddrinfo(trimmed, nil, &hints, &resultPtr)
        guard status == 0, let first = resultPtr else {
            let detail = status == 0 ? "未返回 IPv4 记录" : String(cString: gai_strerror(status))
            throw PortScannerError.hostResolutionFailed(trimmed, detail: detail)
        }
        defer { Darwin.freeaddrinfo(first) }

        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let current = cursor {
            if current.pointee.ai_family == AF_INET, let sa = current.pointee.ai_addr {
                let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                return sin.sin_addr
            }
            cursor = current.pointee.ai_next
        }

        throw PortScannerError.hostResolutionFailed(trimmed, detail: "未找到可用的 IPv4 地址")
    }

    public static func resolveIPv4HostAsync(_ host: String) async throws -> in_addr {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    let addr = try resolveIPv4Host(host)
                    continuation.resume(returning: addr)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public static func probe(
        targetAddr: in_addr,
        port: UInt16,
        sourceIP: String?,
        timeoutMs: Int
    ) -> PortScanResult {
        probeInternal(
            targetAddr: targetAddr,
            port: port,
            sourceIP: sourceIP,
            timeoutMs: timeoutMs,
            cancelFlag: nil
        ) ?? PortScanResult(
            port: port,
            serviceName: PortSpecParser.serviceName(for: port),
            state: .timeout
        )
    }

    public static func scan(
        host: String,
        ports: [UInt16],
        sourceIP: String?,
        timeoutMs: Int = 1200,
        maxConcurrency: Int = 32
    ) -> AsyncStream<PortScanResult> {
        AsyncStream { continuation in
            let cancelFlag = OSAllocatedUnfairLock(initialState: false)
            let workerTask = Task {
                guard !ports.isEmpty else {
                    continuation.finish()
                    return
                }

                let resolvedAddr: in_addr
                do {
                    resolvedAddr = try await resolveIPv4HostAsync(host)
                } catch {
                    if !Task.isCancelled && !cancelFlag.withLock({ $0 }) {
                        let message = error.localizedDescription
                        for port in ports {
                            if Task.isCancelled || cancelFlag.withLock({ $0 }) { break }
                            continuation.yield(
                                PortScanResult(
                                    port: port,
                                    serviceName: PortSpecParser.serviceName(for: port),
                                    state: .error(message)
                                )
                            )
                        }
                    }
                    continuation.finish()
                    return
                }

                await streamProbes(
                    targetAddr: resolvedAddr,
                    ports: ports,
                    sourceIP: sourceIP,
                    timeoutMs: timeoutMs,
                    maxConcurrency: maxConcurrency,
                    cancelFlag: cancelFlag,
                    continuation: continuation
                )
            }

            continuation.onTermination = { _ in
                cancelFlag.withLock { $0 = true }
                workerTask.cancel()
            }
        }
    }

    public static func scan(
        targetAddr: in_addr,
        ports: [UInt16],
        sourceIP: String?,
        timeoutMs: Int = 1200,
        maxConcurrency: Int = 32
    ) -> AsyncStream<PortScanResult> {
        AsyncStream { continuation in
            let cancelFlag = OSAllocatedUnfairLock(initialState: false)
            let workerTask = Task {
                await streamProbes(
                    targetAddr: targetAddr,
                    ports: ports,
                    sourceIP: sourceIP,
                    timeoutMs: timeoutMs,
                    maxConcurrency: maxConcurrency,
                    cancelFlag: cancelFlag,
                    continuation: continuation
                )
            }

            continuation.onTermination = { _ in
                cancelFlag.withLock { $0 = true }
                workerTask.cancel()
            }
        }
    }

    private static func streamProbes(
        targetAddr: in_addr,
        ports: [UInt16],
        sourceIP: String?,
        timeoutMs: Int,
        maxConcurrency: Int,
        cancelFlag: OSAllocatedUnfairLock<Bool>,
        continuation: AsyncStream<PortScanResult>.Continuation
    ) async {
        defer { continuation.finish() }
        guard !ports.isEmpty else { return }

        let limit = max(1, min(maxConcurrency, ports.count))
        let cleanSourceIP = normalizedSourceIP(sourceIP)

        await withTaskGroup(of: PortScanResult?.self) { group in
            var nextIndex = 0

            func enqueueNext() -> Bool {
                guard nextIndex < ports.count,
                      !Task.isCancelled,
                      !cancelFlag.withLock({ $0 }) else {
                    return false
                }
                let port = ports[nextIndex]
                nextIndex += 1
                group.addTask {
                    await withCheckedContinuation { probeContinuation in
                        ioQueue.async {
                            if cancelFlag.withLock({ $0 }) {
                                probeContinuation.resume(returning: nil)
                                return
                            }
                            let result = probeInternal(
                                targetAddr: targetAddr,
                                port: port,
                                sourceIP: cleanSourceIP,
                                timeoutMs: timeoutMs,
                                cancelFlag: cancelFlag
                            )
                            probeContinuation.resume(returning: result)
                        }
                    }
                }
                return true
            }

            for _ in 0..<limit {
                if !enqueueNext() { break }
            }

            for await result in group {
                if Task.isCancelled || cancelFlag.withLock({ $0 }) {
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

    private static func probeInternal(
        targetAddr: in_addr,
        port: UInt16,
        sourceIP: String?,
        timeoutMs: Int,
        cancelFlag: OSAllocatedUnfairLock<Bool>?
    ) -> PortScanResult? {
        let service = PortSpecParser.serviceName(for: port)
        let effectiveTimeoutMs = max(1, timeoutMs)

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else {
            return PortScanResult(port: port, serviceName: service, state: .error(errnoString(errno)))
        }
        defer { _ = Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        let currentFlags = Darwin.fcntl(fd, F_GETFL, 0)
        guard currentFlags >= 0, Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
            return PortScanResult(port: port, serviceName: service, state: .error(errnoString(errno)))
        }

        if let cleanSource = normalizedSourceIP(sourceIP) {
            var localInAddr = in_addr()
            guard Darwin.inet_pton(AF_INET, cleanSource, &localInAddr) == 1 else {
                return PortScanResult(
                    port: port,
                    serviceName: service,
                    state: .error("源 IP 格式无效：\(cleanSource)")
                )
            }

            var localAddr = sockaddr_in()
            localAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            localAddr.sin_family = sa_family_t(AF_INET)
            localAddr.sin_port = 0
            localAddr.sin_addr = localInAddr

            let bindRC = withUnsafePointer(to: &localAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bindRC != 0 {
                return PortScanResult(
                    port: port,
                    serviceName: service,
                    state: .error("绑定源 IP \(cleanSource) 失败：\(errnoString(errno))")
                )
            }
        }

        var remoteAddr = sockaddr_in()
        remoteAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remoteAddr.sin_family = sa_family_t(AF_INET)
        remoteAddr.sin_port = port.bigEndian
        remoteAddr.sin_addr = targetAddr

        let clock = ContinuousClock()
        let start = clock.now
        let deadline = start.advanced(by: .milliseconds(effectiveTimeoutMs))

        let connectRC = withUnsafePointer(to: &remoteAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectRC == 0 {
            return PortScanResult(
                port: port,
                serviceName: service,
                state: .open(latencyMs: elapsedMilliseconds(since: start, clock: clock))
            )
        }

        let connectErr = errno
        if connectErr == ECONNREFUSED {
            return PortScanResult(
                port: port,
                serviceName: service,
                state: .refused(latencyMs: elapsedMilliseconds(since: start, clock: clock))
            )
        }
        if connectErr != EINPROGRESS && connectErr != EINTR {
            return PortScanResult(port: port, serviceName: service, state: .error(errnoString(connectErr)))
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        while true {
            if cancelFlag?.withLock({ $0 }) == true {
                return nil
            }

            let remainingMs = remainingMilliseconds(until: deadline, clock: clock)
            guard remainingMs > 0 else {
                return PortScanResult(port: port, serviceName: service, state: .timeout)
            }

            let sliceMs: Int32 = cancelFlag != nil ? Int32(min(remainingMs, 100)) : Int32(min(remainingMs, Int(Int32.max)))
            pfd.revents = 0
            let pollRC = Darwin.poll(&pfd, 1, sliceMs)
            if pollRC < 0 {
                if errno == EINTR {
                    continue
                }
                return PortScanResult(port: port, serviceName: service, state: .error(errnoString(errno)))
            }
            if pollRC == 0 {
                continue
            }
            break
        }

        var sockErr: Int32 = 0
        var sockErrLen = socklen_t(MemoryLayout<Int32>.size)
        let optRC = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &sockErrLen)
        guard optRC == 0 else {
            return PortScanResult(port: port, serviceName: service, state: .error(errnoString(errno)))
        }

        let rtt = elapsedMilliseconds(since: start, clock: clock)
        switch sockErr {
        case 0:
            return PortScanResult(port: port, serviceName: service, state: .open(latencyMs: rtt))
        case ECONNREFUSED:
            return PortScanResult(port: port, serviceName: service, state: .refused(latencyMs: rtt))
        case ETIMEDOUT:
            return PortScanResult(port: port, serviceName: service, state: .timeout)
        default:
            return PortScanResult(port: port, serviceName: service, state: .error(errnoString(sockErr)))
        }
    }

    private static func normalizedSourceIP(_ sourceIP: String?) -> String? {
        guard let trimmed = sourceIP?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func elapsedMilliseconds(
        since start: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> Double {
        let duration = start.duration(to: clock.now)
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }

    private static func remainingMilliseconds(
        until deadline: ContinuousClock.Instant,
        clock: ContinuousClock
    ) -> Int {
        let duration = clock.now.duration(to: deadline)
        let components = duration.components
        let totalMs = Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
        guard totalMs > 0 else { return 0 }
        return Int(ceil(totalMs))
    }

    private static func errnoString(_ code: Int32) -> String {
        String(cString: strerror(code))
    }
}
