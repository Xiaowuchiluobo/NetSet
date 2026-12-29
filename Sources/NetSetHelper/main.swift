import Darwin
import Foundation
import os
import NetSetCore
import NetSetEngine

private enum HelperDaemonMain {
    private static let processQueue = DispatchQueue(
        label: "com.netset.helper.process",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private struct Config {
        var socketPath: String = HelperConstants.socketPath
        var allowedUID: uid_t?
        var allowedBundleID: String? = HelperConstants.expectedClientBundleID
        var verifyBundleID: Bool = true
    }

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func logError(_ message: String) {
        let line = "[NetSetHelper] \(message)\n"
        if let data = line.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    private static func parseArgs(_ args: [String]) -> Config? {
        var config = Config()
        var index = 1
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--socket":
                guard index + 1 < args.count else {
                    logError("Missing value for --socket")
                    return nil
                }
                config.socketPath = args[index + 1]
                index += 2
            case "--allowed-uid":
                guard index + 1 < args.count, let parsedUID = uid_t(args[index + 1]) else {
                    logError("Invalid or missing value for --allowed-uid")
                    return nil
                }
                config.allowedUID = parsedUID
                index += 2
            case "--allowed-bundle-id":
                guard index + 1 < args.count else {
                    logError("Missing value for --allowed-bundle-id")
                    return nil
                }
                config.allowedBundleID = args[index + 1]
                index += 2
            case "--skip-bundle-check":
                config.verifyBundleID = false
                index += 1
            default:
                logError("Unknown argument: \(flag)")
                return nil
            }
        }
        return config
    }

    private static func runProcess(_ invocation: PrivilegedProcessInvocation) async -> Result<ProcessResult, Error> {
        await withCheckedContinuation { continuation in
            processQueue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: invocation.executable)
                process.arguments = invocation.arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    try? outPipe.fileHandleForReading.close()
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForWriting.close()
                    continuation.resume(returning: .failure(error))
                    return
                }

                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()

                let outDataBox = OSAllocatedUnfairLock(initialState: Data())
                let errDataBox = OSAllocatedUnfairLock(initialState: Data())
                let drainGroup = DispatchGroup()

                drainGroup.enter()
                processQueue.async {
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    try? outPipe.fileHandleForReading.close()
                    outDataBox.withLock { $0 = data }
                    drainGroup.leave()
                }

                drainGroup.enter()
                processQueue.async {
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    try? errPipe.fileHandleForReading.close()
                    errDataBox.withLock { $0 = data }
                    drainGroup.leave()
                }

                process.waitUntilExit()
                drainGroup.wait()

                let outData = outDataBox.withLock { $0 }
                let errData = errDataBox.withLock { $0 }
                continuation.resume(
                    returning: .success(
                        ProcessResult(
                            exitCode: process.terminationStatus,
                            stdout: String(decoding: outData, as: UTF8.self),
                            stderr: String(decoding: errData, as: UTF8.self)
                        )
                    )
                )
            }
        }
    }

    private static func handleRequest(_ request: HelperRequest) async -> HelperResponse {
        switch request {
        case .ping:
            return .pong(version: HelperConstants.version)

        case .execute(let operations):
            var invocations: [PrivilegedProcessInvocation] = []
            do {
                for operation in operations {
                    invocations.append(contentsOf: try PrivilegedCommandBuilder.buildProcessInvocations(for: operation))
                }
            } catch {
                return .error(message: error.localizedDescription)
            }

            for invocation in invocations {
                let result = await runProcess(invocation)
                switch result {
                case .failure(let error):
                    if !invocation.ignoreFailure {
                        return .error(message: "无法启动 \(invocation.executable)：\(error.localizedDescription)")
                    }
                case .success(let output):
                    if !invocation.ignoreFailure && output.exitCode != 0 {
                        let stderrText = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                        let stdoutText = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                        var details: [String] = []
                        if !stderrText.isEmpty { details.append("stderr: \(stderrText)") }
                        if !stdoutText.isEmpty { details.append("stdout: \(stdoutText)") }
                        let joined = details.isEmpty ? "exitCode=\(output.exitCode)" : "exitCode=\(output.exitCode)，\(details.joined(separator: " | "))"
                        return .error(message: "\(invocation.executable) 执行失败（\(joined)）")
                    }
                }
            }
            return .ok
        }
    }

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        guard let config = parseArgs(CommandLine.arguments) else {
            exit(2)
        }

        let server = UnixSocketServer(
            socketPath: config.socketPath,
            allowedUID: config.allowedUID,
            allowedBundleID: config.allowedBundleID,
            verifyBundleID: config.verifyBundleID,
            handler: { request in
                await handleRequest(request)
            }
        )

        do {
            try server.start()
        } catch {
            logError("Failed to start server: \(error.localizedDescription)")
            exit(1)
        }

        let signalQueue = DispatchQueue(label: "com.netset.helper.signals")
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)

        termSource.setEventHandler {
            server.stop()
            exit(0)
        }
        intSource.setEventHandler {
            server.stop()
            exit(0)
        }
        termSource.resume()
        intSource.resume()

        withExtendedLifetime((server, termSource, intSource)) {
            dispatchMain()
        }
    }
}

HelperDaemonMain.run()
