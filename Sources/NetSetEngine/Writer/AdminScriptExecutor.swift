import Foundation
import NetSetCore

/// 一次命令执行的完整结果：退出码与两路输出。
public struct CommandExecutionResult: Sendable, Equatable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// 通过 `osascript` 的 `do shell script ... with administrator privileges` 执行提权命令：
/// 整批操作合并为一条脚本，因此每批只需一次 Touch ID / 密码授权。
public final class AdminScriptExecutor: PrivilegedExecutorProtocol, Sendable {
    public let mode: ExecutorMode = .adminPrompt

    public typealias ScriptRunner = @Sendable (String) async throws -> CommandExecutionResult

    private let runner: ScriptRunner

    public init(runner: ScriptRunner? = nil) {
        self.runner = runner ?? Self.defaultRunner
    }

    /// osascript / macOS 在用户拒绝授权时的特征文本（含错误码 -128 与本地化文案）。
    private static let cancellationMarkers = ["-128", "User canceled", "用户已取消"]

    /// 执行一整批提权操作：合并为单条脚本，只调用一次 runner（即一次授权）。
    public func execute(batch: [PrivilegedOperation]) async throws {
        guard !batch.isEmpty else { return }
        let script = try PrivilegedCommandBuilder.buildBatchShellScript(for: batch)
        let result = try await runner(script)
        if result.exitCode != 0 {
            throw Self.failureError(for: result)
        }
    }

    /// 执行任意一段 shell 脚本（例如 Wave 2 之前先跑服务排序命令）。
    public func executeShellScript(_ shellScript: String) async throws {
        let result = try await runner(shellScript)
        if result.exitCode != 0 {
            throw Self.failureError(for: result)
        }
    }

    /// 将非零退出码映射为领域错误；用户取消授权时给出明确文案。
    private static func failureError(for result: CommandExecutionResult) -> NetworkServiceError {
        let trimmedStderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if cancellationMarkers.contains(where: { trimmedStderr.contains($0) }) {
            return .operationFailed("已取消管理员授权")
        }
        var details: [String] = []
        if !trimmedStderr.isEmpty { details.append("stderr: \(trimmedStderr)") }
        if !trimmedStdout.isEmpty { details.append("stdout: \(trimmedStdout)") }
        let reason = details.isEmpty
            ? "exitCode=\(result.exitCode)"
            : "exitCode=\(result.exitCode)，\(details.joined(separator: " | "))"
        return .operationFailed(reason)
    }

    /// 把 shell 脚本包进 `do shell script ... with administrator privileges`。
    /// internal 以便测试直接验证转义结果。
    static func makeAdministratorAppleScript(for shellScript: String) -> String {
        "do shell script \"\(PrivilegedCommandBuilder.escapeForAppleScript(shellScript))\" with administrator privileges"
    }

    /// 默认 runner：在后台线程用 `Process` 运行 osascript，绝不阻塞主线程。
    private static func defaultRunner(_ shellScript: String) async throws -> CommandExecutionResult {
        let appleScript = makeAdministratorAppleScript(for: shellScript)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                Self.launchOsascript(appleScript: appleScript, continuation: continuation)
            }
        }
    }

    /// 启动 osascript 并顺序排空 stdout / stderr（osascript 的输出通常只有几行，
    /// 远小于管道缓冲区，顺序排空不会死锁），最后再等待退出并恢复 continuation。
    private static func launchOsascript(
        appleScript: String,
        continuation: CheckedContinuation<CommandExecutionResult, Error>
    ) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            continuation.resume(throwing: error)
            return
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        continuation.resume(returning: CommandExecutionResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        ))
    }
}
