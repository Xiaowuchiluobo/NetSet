import Foundation
import NetSetCore

public final class HelperClient: PrivilegedExecutorProtocol, Sendable {
    public let mode: ExecutorMode = .privilegedHelper
    public let socketPath: String
    public let expectedVersion: String

    public init(
        socketPath: String = HelperConstants.socketPath,
        expectedVersion: String = HelperConstants.version
    ) {
        self.socketPath = socketPath
        self.expectedVersion = expectedVersion
    }

    public func status() async -> HelperDaemonStatus {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            return .notInstalled
        }

        do {
            let response = try await UnixSocketClient.send(
                request: .ping,
                socketPath: socketPath,
                timeoutSeconds: 1.5
            )
            switch response {
            case .pong(let version):
                if version == expectedVersion {
                    return .running(version: version)
                }
                return .needsUpdate(installedVersion: version, bundledVersion: expectedVersion)
            case .error(let message):
                return .unavailable(reason: message)
            case .ok:
                return .unavailable(reason: "免密服务返回了意外的握手响应")
            }
        } catch {
            return .unavailable(reason: error.localizedDescription)
        }
    }

    public func execute(batch: [PrivilegedOperation]) async throws {
        guard !batch.isEmpty else { return }

        let response: HelperResponse
        do {
            response = try await UnixSocketClient.send(
                request: .execute(operations: batch),
                socketPath: socketPath,
                timeoutSeconds: 30.0
            )
        } catch {
            throw NetworkServiceError.operationFailed("免密服务通信失败：\(error.localizedDescription)")
        }

        switch response {
        case .ok:
            return
        case .error(let message):
            throw NetworkServiceError.operationFailed(message)
        case .pong:
            throw NetworkServiceError.operationFailed("免密服务返回了意外的执行响应")
        }
    }
}
