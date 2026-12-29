import Foundation
import NetSetCore

public final class AutoPrivilegedExecutor: PrivilegedExecutorProtocol, Sendable {
    public let mode: ExecutorMode = .privilegedHelper

    private let helperClient: HelperClient
    private let fallbackExecutor: any PrivilegedExecutorProtocol

    public init(
        helperClient: HelperClient = HelperClient(),
        fallbackExecutor: any PrivilegedExecutorProtocol = AdminScriptExecutor()
    ) {
        self.helperClient = helperClient
        self.fallbackExecutor = fallbackExecutor
    }

    public func execute(batch: [PrivilegedOperation]) async throws {
        guard !batch.isEmpty else { return }
        if await helperClient.status().isReady {
            try await helperClient.execute(batch: batch)
        } else {
            try await fallbackExecutor.execute(batch: batch)
        }
    }
}
