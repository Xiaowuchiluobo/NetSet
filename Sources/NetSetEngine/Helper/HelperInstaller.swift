import Darwin
import Foundation
import NetSetCore

public protocol HelperManaging: Sendable {
    func status() async -> HelperDaemonStatus
    func install() async throws
    func uninstall() async throws
}

public struct HelperInstaller: HelperManaging {
    private let helperClient: HelperClient
    private let adminExecutor: AdminScriptExecutor
    private let appBundleURL: URL

    public init(
        helperClient: HelperClient = HelperClient(),
        adminExecutor: AdminScriptExecutor = AdminScriptExecutor(),
        appBundleURL: URL = Bundle.main.bundleURL
    ) {
        self.helperClient = helperClient
        self.adminExecutor = adminExecutor
        self.appBundleURL = appBundleURL
    }

    public static func buildLaunchDaemonPlist(
        binaryPath: String,
        socketPath: String,
        allowedUID: uid_t,
        allowedBundleID: String
    ) -> String {
        let logPath = "/var/log/com.netset.helper.log"
        let plistObject: [String: Any] = [
            "Label": HelperConstants.label,
            "ProgramArguments": [
                binaryPath,
                "--socket",
                socketPath,
                "--allowed-uid",
                "\(allowedUID)",
                "--allowed-bundle-id",
                allowedBundleID
            ],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardErrorPath": logPath,
            "StandardOutPath": logPath
        ]
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: plistObject,
            format: .xml,
            options: 0
        ) else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func status() async -> HelperDaemonStatus {
        await helperClient.status()
    }

    public func install() async throws {
        let bundledHelperURL = appBundleURL.appendingPathComponent(HelperConstants.bundledRelativePath)
        guard FileManager.default.fileExists(atPath: bundledHelperURL.path) else {
            throw NetworkServiceError.operationFailed("未在应用包内找到免密后台服务组件")
        }

        let plistContent = Self.buildLaunchDaemonPlist(
            binaryPath: HelperConstants.installedBinaryPath,
            socketPath: HelperConstants.socketPath,
            allowedUID: Darwin.getuid(),
            allowedBundleID: HelperConstants.expectedClientBundleID
        )
        guard let plistData = plistContent.data(using: .utf8), !plistData.isEmpty else {
            throw NetworkServiceError.operationFailed("无法生成免密后台服务 LaunchDaemon 配置")
        }

        let tempPlistURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.netset.helper-\(UUID().uuidString).plist")
        try plistData.write(to: tempPlistURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempPlistURL) }

        let qBundled = PrivilegedCommandBuilder.quotePOSIX(bundledHelperURL.path)
        let qInstalled = PrivilegedCommandBuilder.quotePOSIX(HelperConstants.installedBinaryPath)
        let qTempPlist = PrivilegedCommandBuilder.quotePOSIX(tempPlistURL.path)
        let qInstalledPlist = PrivilegedCommandBuilder.quotePOSIX(HelperConstants.launchDaemonPlistPath)
        let qServiceTarget = PrivilegedCommandBuilder.quotePOSIX("system/\(HelperConstants.label)")

        let steps = [
            "/bin/mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons",
            "/bin/cp \(qBundled) \(qInstalled)",
            "/usr/sbin/chown root:wheel \(qInstalled)",
            "/bin/chmod 755 \(qInstalled)",
            "/bin/cp \(qTempPlist) \(qInstalledPlist)",
            "/usr/sbin/chown root:wheel \(qInstalledPlist)",
            "/bin/chmod 644 \(qInstalledPlist)",
            "{ /bin/launchctl bootout \(qServiceTarget) 2>/dev/null || true; }",
            "/bin/launchctl bootstrap system \(qInstalledPlist)"
        ]
        try await adminExecutor.executeShellScript(steps.joined(separator: " && "))

        let maxAttempts = 15
        for attempt in 0 ..< maxAttempts {
            if await helperClient.status().isReady {
                return
            }
            if attempt + 1 < maxAttempts {
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        throw NetworkServiceError.operationFailed("免密服务安装后未就绪，请检查 /var/log/com.netset.helper.log")
    }

    public func uninstall() async throws {
        let qServiceTarget = PrivilegedCommandBuilder.quotePOSIX("system/\(HelperConstants.label)")
        let qInstalledPlist = PrivilegedCommandBuilder.quotePOSIX(HelperConstants.launchDaemonPlistPath)
        let qInstalledBinary = PrivilegedCommandBuilder.quotePOSIX(HelperConstants.installedBinaryPath)
        let qSocketPath = PrivilegedCommandBuilder.quotePOSIX(HelperConstants.socketPath)
        let script = "{ /bin/launchctl bootout \(qServiceTarget) 2>/dev/null || true; } && /bin/rm -f \(qInstalledPlist) \(qInstalledBinary) \(qSocketPath)"
        try await adminExecutor.executeShellScript(script)
    }
}
