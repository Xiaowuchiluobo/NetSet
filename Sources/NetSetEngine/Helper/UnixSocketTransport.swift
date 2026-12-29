import Darwin
import Foundation
import Security
import NetSetCore

public enum UnixSocketTransportError: LocalizedError, Sendable {
    case invalidSocketPath(String, maxLength: Int)
    case syscallFailed(String, Int32)
    case messageTooLarge(Int)
    case emptyMessage
    case unexpectedEOF
    case encodingFailed(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSocketPath(let path, let maxLength):
            return "Unix socket 路径无效或超过 \(maxLength) 字节限制：\(path)"
        case .syscallFailed(let operation, let code):
            let message = String(cString: strerror(code))
            return "Unix socket \(operation) 失败 (\(code))：\(message)"
        case .messageTooLarge(let size):
            return "Unix socket 消息大小超限：\(size) bytes"
        case .emptyMessage:
            return "Unix socket 收到空消息帧"
        case .unexpectedEOF:
            return "Unix socket 连接被对端提前关闭"
        case .encodingFailed(let reason):
            return "Unix socket 消息编码失败：\(reason)"
        case .decodingFailed(let reason):
            return "Unix socket 消息解码失败：\(reason)"
        }
    }
}

private enum UnixSocketFraming {
    static func makeSockAddrUn(path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        let maxLength = MemoryLayout.size(ofValue: addr.sun_path) - 1
        let utf8 = Array(path.utf8)
        guard !utf8.isEmpty, utf8.count <= maxLength else {
            throw UnixSocketTransportError.invalidSocketPath(path, maxLength: maxLength)
        }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            rawBuffer.copyBytes(from: utf8)
        }
        return addr
    }

    static func configureSocket(fd: Int32, timeoutSeconds: TimeInterval) {
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        let clamped = max(timeoutSeconds, 0.05)
        let wholeSeconds = Int(clamped)
        let micros = Int32((clamped - Double(wholeSeconds)) * 1_000_000)
        var timeout = timeval(tv_sec: wholeSeconds, tv_usec: micros)
        let tvSize = socklen_t(MemoryLayout<timeval>.size)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, tvSize)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, tvSize)
    }

    static func writeFrame(fd: Int32, data: Data) throws {
        guard !data.isEmpty else {
            throw UnixSocketTransportError.emptyMessage
        }
        guard data.count <= HelperConstants.maxMessageSize else {
            throw UnixSocketTransportError.messageTooLarge(data.count)
        }

        var lengthBE = UInt32(data.count).bigEndian
        var frame = Data(capacity: 4 + data.count)
        withUnsafeBytes(of: &lengthBE) { headerBytes in
            frame.append(contentsOf: headerBytes)
        }
        frame.append(data)

        try frame.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalSent = 0
            let totalBytes = rawBuffer.count
            while totalSent < totalBytes {
                let sent = Darwin.send(fd, baseAddress.advanced(by: totalSent), totalBytes - totalSent, 0)
                if sent > 0 {
                    totalSent += sent
                } else if sent == -1 && errno == EINTR {
                    continue
                } else {
                    throw UnixSocketTransportError.syscallFailed("send", errno)
                }
            }
        }
    }

    static func readFrame(fd: Int32) throws -> Data {
        let header = try readExact(fd: fd, count: 4)
        let length: UInt32 = header.withUnsafeBytes { rawBuffer in
            rawBuffer.loadUnaligned(as: UInt32.self).bigEndian
        }
        let messageSize = Int(length)
        guard messageSize > 0 else {
            throw UnixSocketTransportError.emptyMessage
        }
        guard messageSize <= HelperConstants.maxMessageSize else {
            throw UnixSocketTransportError.messageTooLarge(messageSize)
        }
        return try readExact(fd: fd, count: messageSize)
    }

    private static func readExact(fd: Int32, count: Int) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: count)
        var totalRead = 0
        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            while totalRead < count {
                let bytesRead = Darwin.recv(fd, baseAddress.advanced(by: totalRead), count - totalRead, 0)
                if bytesRead > 0 {
                    totalRead += bytesRead
                } else if bytesRead == 0 {
                    throw UnixSocketTransportError.unexpectedEOF
                } else if errno == EINTR {
                    continue
                } else {
                    throw UnixSocketTransportError.syscallFailed("recv", errno)
                }
            }
        }
        return Data(buffer)
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw UnixSocketTransportError.encodingFailed(error.localizedDescription)
        }
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw UnixSocketTransportError.decodingFailed(error.localizedDescription)
        }
    }
}

public enum UnixSocketClient: Sendable {
    private static let ioQueue = DispatchQueue(
        label: "com.netset.helper.client-io",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static func send(
        request: HelperRequest,
        socketPath: String,
        timeoutSeconds: TimeInterval = 5.0
    ) async throws -> HelperResponse {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    let response = try sendBlocking(
                        request: request,
                        socketPath: socketPath,
                        timeoutSeconds: timeoutSeconds
                    )
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func sendBlocking(
        request: HelperRequest,
        socketPath: String,
        timeoutSeconds: TimeInterval
    ) throws -> HelperResponse {
        var addr = try UnixSocketFraming.makeSockAddrUn(path: socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UnixSocketTransportError.syscallFailed("socket", errno)
        }
        defer { Darwin.close(fd) }

        UnixSocketFraming.configureSocket(fd: fd, timeoutSeconds: timeoutSeconds)

        while true {
            let rc = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if rc == 0 {
                break
            }
            if errno == EINTR {
                continue
            }
            throw UnixSocketTransportError.syscallFailed("connect", errno)
        }

        let payload = try UnixSocketFraming.encodeJSON(request)
        try UnixSocketFraming.writeFrame(fd: fd, data: payload)

        let responseData = try UnixSocketFraming.readFrame(fd: fd)
        return try UnixSocketFraming.decodeJSON(HelperResponse.self, from: responseData)
    }
}

public final class UnixSocketServer: @unchecked Sendable {
    public let socketPath: String
    public let allowedUID: uid_t?
    public let allowedBundleID: String?
    public let verifyBundleID: Bool
    public let ioTimeoutSeconds: TimeInterval

    private let handler: @Sendable (HelperRequest) async -> HelperResponse
    private let stateLock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.netset.helper.accept", qos: .userInitiated)
    private let acceptQueueKey = DispatchSpecificKey<Bool>()
    private let clientQueue = DispatchQueue(
        label: "com.netset.helper.client",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let acceptGroup = DispatchGroup()

    private var isRunning = false
    private var listenFD: Int32 = -1
    private var wakeReadFD: Int32 = -1
    private var wakeWriteFD: Int32 = -1

    public init(
        socketPath: String,
        allowedUID: uid_t? = nil,
        allowedBundleID: String? = nil,
        verifyBundleID: Bool = true,
        ioTimeoutSeconds: TimeInterval = 30.0,
        handler: @escaping @Sendable (HelperRequest) async -> HelperResponse
    ) {
        self.socketPath = socketPath
        self.allowedUID = allowedUID
        self.allowedBundleID = allowedBundleID
        self.verifyBundleID = verifyBundleID
        self.ioTimeoutSeconds = ioTimeoutSeconds
        self.handler = handler
        acceptQueue.setSpecific(key: acceptQueueKey, value: true)
    }

    deinit {
        stop()
    }

    public func start() throws {
        stateLock.lock()
        guard !isRunning else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        var addr = try UnixSocketFraming.makeSockAddrUn(path: socketPath)

        var wakePipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&wakePipe) == 0 else {
            throw UnixSocketTransportError.syscallFailed("pipe", errno)
        }
        let readEnd = wakePipe[0]
        let writeEnd = wakePipe[1]

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            let err = errno
            Darwin.close(readEnd)
            Darwin.close(writeEnd)
            throw UnixSocketTransportError.syscallFailed("socket", err)
        }

        var cleanupSocket = true
        defer {
            if cleanupSocket {
                Darwin.close(fd)
                Darwin.close(readEnd)
                Darwin.close(writeEnd)
            }
        }

        _ = Darwin.unlink(socketPath)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            throw UnixSocketTransportError.syscallFailed("bind", errno)
        }

        if let allowedUID, Darwin.geteuid() == 0 {
            guard Darwin.chown(socketPath, allowedUID, 0) == 0 else {
                let err = errno
                _ = Darwin.unlink(socketPath)
                throw UnixSocketTransportError.syscallFailed("chown", err)
            }
        }

        guard Darwin.chmod(socketPath, 0o600) == 0 else {
            let err = errno
            _ = Darwin.unlink(socketPath)
            throw UnixSocketTransportError.syscallFailed("chmod", err)
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            _ = Darwin.unlink(socketPath)
            throw UnixSocketTransportError.syscallFailed("listen", err)
        }

        stateLock.lock()
        listenFD = fd
        wakeReadFD = readEnd
        wakeWriteFD = writeEnd
        isRunning = true
        stateLock.unlock()

        cleanupSocket = false
        acceptGroup.enter()
        acceptQueue.async { [weak self] in
            defer { self?.acceptGroup.leave() }
            self?.acceptLoop(listenFD: fd, wakeReadFD: readEnd)
        }
    }

    public func stop() {
        let fdsToClose: (listen: Int32, readEnd: Int32, writeEnd: Int32, shouldWait: Bool)
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        isRunning = false
        fdsToClose = (listenFD, wakeReadFD, wakeWriteFD, true)
        listenFD = -1
        wakeReadFD = -1
        wakeWriteFD = -1
        stateLock.unlock()

        if fdsToClose.writeEnd >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(fdsToClose.writeEnd, &byte, 1)
        }

        if fdsToClose.shouldWait && DispatchQueue.getSpecific(key: acceptQueueKey) == nil {
            acceptGroup.wait()
        }

        if fdsToClose.listen >= 0 {
            Darwin.close(fdsToClose.listen)
        }
        if fdsToClose.readEnd >= 0 {
            Darwin.close(fdsToClose.readEnd)
        }
        if fdsToClose.writeEnd >= 0 {
            Darwin.close(fdsToClose.writeEnd)
        }
        _ = Darwin.unlink(socketPath)
    }

    private func acceptLoop(listenFD: Int32, wakeReadFD: Int32) {
        var pollFDs = [
            pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)
        ]

        while checkIsRunning() {
            pollFDs[0].revents = 0
            pollFDs[1].revents = 0

            let ready = Darwin.poll(&pollFDs, nfds_t(pollFDs.count), -1)
            if ready < 0 {
                if errno == EINTR {
                    continue
                }
                break
            }

            if (pollFDs[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                break
            }

            if (pollFDs[0].revents & Int16(POLLIN)) != 0 {
                let clientFD = Darwin.accept(listenFD, nil, nil)
                if clientFD < 0 {
                    if errno == EINTR {
                        continue
                    }
                    if !checkIsRunning() {
                        break
                    }
                    continue
                }
                clientQueue.async { [weak self] in
                    self?.handleConnection(clientFD: clientFD)
                }
            }
        }
    }

    private func checkIsRunning() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isRunning
    }

    private func handleConnection(clientFD: Int32) {
        UnixSocketFraming.configureSocket(fd: clientFD, timeoutSeconds: ioTimeoutSeconds)

        if let rejection = verifyPeer(clientFD: clientFD) {
            Self.sendResponseAndClose(fd: clientFD, response: .error(message: rejection))
            return
        }

        let request: HelperRequest
        do {
            let requestData = try UnixSocketFraming.readFrame(fd: clientFD)
            request = try UnixSocketFraming.decodeJSON(HelperRequest.self, from: requestData)
        } catch {
            Darwin.close(clientFD)
            return
        }

        let handler = self.handler
        let clientQueue = self.clientQueue
        Task {
            let response = await handler(request)
            clientQueue.async {
                Self.sendResponseAndClose(fd: clientFD, response: response)
            }
        }
    }

    private func verifyPeer(clientFD: Int32) -> String? {
        if let allowedUID {
            var cred = xucred()
            var credLen = socklen_t(MemoryLayout<xucred>.size)
            let credRC = Darwin.getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERCRED, &cred, &credLen)
            guard credRC == 0, cred.cr_version == XUCRED_VERSION, cred.cr_uid == allowedUID else {
                return "Unauthorized UID"
            }
        }

        if verifyBundleID, let allowedBundleID {
            var pid: pid_t = 0
            var pidLen = socklen_t(MemoryLayout<pid_t>.size)
            let pidRC = Darwin.getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERPID, &pid, &pidLen)
            guard pidRC == 0, pid > 0 else {
                return "Unauthorized client bundle ID (missing peer PID)"
            }

            let attrs: CFDictionary = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
            var guestCode: SecCode?
            let guestStatus = SecCodeCopyGuestWithAttributes(nil, attrs, SecCSFlags(rawValue: 0), &guestCode)
            guard guestStatus == errSecSuccess, let guestCode else {
                return "Unauthorized client bundle ID (SecCodeCopyGuestWithAttributes status=\(guestStatus))"
            }

            var staticCode: SecStaticCode?
            let staticStatus = SecCodeCopyStaticCode(guestCode, SecCSFlags(rawValue: 0), &staticCode)
            guard staticStatus == errSecSuccess, let staticCode else {
                return "Unauthorized client bundle ID (SecCodeCopyStaticCode status=\(staticStatus))"
            }

            var infoCF: CFDictionary?
            let infoStatus = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: 0), &infoCF)
            guard infoStatus == errSecSuccess,
                  let info = infoCF as? [String: Any],
                  let identifier = info[kSecCodeInfoIdentifier as String] as? String,
                  identifier == allowedBundleID else {
                return "Unauthorized client bundle ID"
            }
        }

        return nil
    }

    private static func sendResponseAndClose(fd: Int32, response: HelperResponse) {
        defer { Darwin.close(fd) }
        guard let data = try? UnixSocketFraming.encodeJSON(response) else {
            return
        }
        try? UnixSocketFraming.writeFrame(fd: fd, data: data)
    }
}
