import Foundation
import NetSetCore

public enum HelperConstants: Sendable {
    public static let version = "1.0.0"
    public static let label = "com.netset.helper"
    public static let socketPath = "/var/run/com.netset.helper.sock"
    public static let installedBinaryPath = "/Library/PrivilegedHelperTools/com.netset.helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.netset.helper.plist"
    public static let bundledRelativePath = "Contents/Library/HelperTools/com.netset.helper"
    public static let expectedClientBundleID = "com.netset.app"
    public static let maxMessageSize = 1_048_576
}

public enum HelperRequest: Codable, Sendable, Equatable {
    case ping
    case execute(operations: [PrivilegedOperation])
}

public enum HelperResponse: Codable, Sendable, Equatable {
    case pong(version: String)
    case ok
    case error(message: String)
}
