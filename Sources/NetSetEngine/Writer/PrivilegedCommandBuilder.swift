import Foundation
import NetSetCore

/// 单次提权外部进程的直调描述（不经由 `/bin/sh` 解析）。
public struct PrivilegedProcessInvocation: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    public var ignoreFailure: Bool

    public init(executable: String, arguments: [String], ignoreFailure: Bool = false) {
        self.executable = executable
        self.arguments = arguments
        self.ignoreFailure = ignoreFailure
    }
}

/// 纯函数的提权命令构造器：在生成任何命令或进程参数之前严格校验每一个输入，
/// 保证生成的命令只能作用于合法的网卡 / 服务 / 位置 / IP 参数。
public enum PrivilegedCommandBuilder: Sendable {

    // MARK: - 严格校验

    /// BSD 网卡名仅允许 ASCII 字母与数字（对应 `^[a-zA-Z0-9]+$`），
    /// 从根本上杜绝分号、空格、引号等 shell 注入字符。
    private static func validateBSDName(_ bsdName: String) throws {
        guard !bsdName.isEmpty else {
            throw NetworkServiceError.operationFailed("网卡名称不能为空")
        }
        let isValid = bsdName.allSatisfy { character in
            ("a" ... "z").contains(character)
                || ("A" ... "Z").contains(character)
                || ("0" ... "9").contains(character)
        }
        guard isValid else {
            throw NetworkServiceError.operationFailed("网卡名称只能包含字母和数字：\(bsdName)")
        }
    }

    /// 服务 / 位置名称：trim 后不能为空，且禁止换行、回车与 NUL 字符；
    /// 输出到 shell 字符串时始终经过 POSIX 单引号转义。
    private static func validateName(_ name: String, label: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NetworkServiceError.operationFailed("\(label)名称不能为空")
        }
        if name.contains("\n") || name.contains("\r") || name.contains("\0") {
            throw NetworkServiceError.operationFailed("\(label)名称包含非法的换行或空字符")
        }
    }

    private static func validateIPv4(_ value: String, label: String) throws {
        guard IPv4Validation.isValidIPv4(value) else {
            throw NetworkServiceError.invalidIP(value)
        }
    }

    private static func validateSubnetMask(_ mask: String) throws {
        guard IPv4Validation.isValidSubnetMask(mask) else {
            throw NetworkServiceError.invalidMask(mask)
        }
    }

    private static func validateCIDR(_ cidr: String) throws {
        guard IPv4Validation.isValidCIDR(cidr) else {
            throw NetworkServiceError.invalidCIDR(cidr)
        }
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 进程参数构造（单一真源）

    public static func buildProcessInvocations(for operation: PrivilegedOperation) throws -> [PrivilegedProcessInvocation] {
        switch operation {
        case .setStaticPrimaryIP(let bsdName, let serviceName, let ip, let mask, let router, let dns):
            try validateBSDName(bsdName)
            try validateName(serviceName, label: "服务")
            let cleanIP = trimmed(ip)
            let cleanMask = trimmed(mask)
            try validateIPv4(cleanIP, label: "IP")
            try validateSubnetMask(cleanMask)

            // 仅在明确提供了网关时才追加：省略网关参数会让 networksetup 清空默认网关，
            // 这样直连调试设备时 Wi-Fi 仍可正常上网。
            var manualArguments = ["-setmanual", serviceName, cleanIP, cleanMask]
            if let router, !trimmed(router).isEmpty {
                let cleanRouter = trimmed(router)
                try validateIPv4(cleanRouter, label: "网关")
                manualArguments.append(cleanRouter)
            }

            let validDNS = dns.map { trimmed($0) }.filter { !$0.isEmpty }
            for entry in validDNS {
                try validateIPv4(entry, label: "DNS")
            }
            let dnsArguments = ["-setdnsservers", serviceName] + (validDNS.isEmpty ? ["Empty"] : validDNS)
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: manualArguments,
                    ignoreFailure: false
                ),
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: dnsArguments,
                    ignoreFailure: false
                )
            ]

        case .setDHCP(let bsdName, let serviceName):
            try validateBSDName(bsdName)
            try validateName(serviceName, label: "服务")
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-setdhcp", serviceName],
                    ignoreFailure: false
                )
            ]

        case .addAliasIP(let bsdName, let ip, let mask):
            try validateBSDName(bsdName)
            let cleanIP = trimmed(ip)
            let cleanMask = trimmed(mask)
            try validateIPv4(cleanIP, label: "IP")
            try validateSubnetMask(cleanMask)
            // BSD ifconfig 必须显式指定 `inet` 与 `netmask` 关键字，否则掩码会被误解析为 dest_address，
            // 导致如 1.1.1.1 这样的地址回退成 Class A (/8)。
            return [
                PrivilegedProcessInvocation(
                    executable: "/sbin/ifconfig",
                    arguments: [bsdName, "inet", cleanIP, "netmask", cleanMask, "alias"],
                    ignoreFailure: false
                )
            ]

        case .removeAliasIP(let bsdName, let ip):
            try validateBSDName(bsdName)
            let cleanIP = trimmed(ip)
            try validateIPv4(cleanIP, label: "IP")
            return [
                PrivilegedProcessInvocation(
                    executable: "/sbin/ifconfig",
                    arguments: [bsdName, "inet", cleanIP, "-alias"],
                    ignoreFailure: true
                )
            ]

        case .setInterfaceEnabled(let bsdName, let serviceName, let enabled):
            try validateBSDName(bsdName)
            try validateName(serviceName, label: "服务")
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-setnetworkserviceenabled", serviceName, enabled ? "on" : "off"],
                    ignoreFailure: false
                )
            ]

        case .switchLocation(let name):
            try validateName(name, label: "位置")
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-switchtolocation", name],
                    ignoreFailure: false
                )
            ]

        case .createLocation(let name):
            try validateName(name, label: "位置")
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-createlocation", name, "populate"],
                    ignoreFailure: false
                )
            ]

        case .deleteLocation(let name):
            try validateName(name, label: "位置")
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-deletelocation", name],
                    ignoreFailure: false
                )
            ]

        case .addRoute(let destinationCIDR, let gateway, let interfaceName):
            let targetArgs = try routeTargetArgumentList(
                destinationCIDR: destinationCIDR,
                gateway: gateway,
                interfaceName: interfaceName
            )
            return [
                PrivilegedProcessInvocation(
                    executable: "/sbin/route",
                    arguments: ["-n", "add", "-net"] + targetArgs,
                    ignoreFailure: false
                )
            ]

        case .deleteRoute(let destinationCIDR, let gateway, let interfaceName):
            let targetArgs = try routeTargetArgumentList(
                destinationCIDR: destinationCIDR,
                gateway: gateway,
                interfaceName: interfaceName
            )
            return [
                PrivilegedProcessInvocation(
                    executable: "/sbin/route",
                    arguments: ["-n", "delete", "-net"] + targetArgs,
                    ignoreFailure: true
                )
            ]

        case .reorderServices(let serviceNames):
            guard !serviceNames.isEmpty else {
                throw NetworkServiceError.operationFailed("服务排序列表不能为空")
            }
            for name in serviceNames {
                try validateName(name, label: "服务")
            }
            return [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-ordernetworkservices"] + serviceNames,
                    ignoreFailure: false
                )
            ]
        }
    }

    // MARK: - 命令构造

    public static func buildCommands(for operation: PrivilegedOperation) throws -> [String] {
        try buildProcessInvocations(for: operation).map(formatShellCommand)
    }

    private static func formatShellCommand(_ invocation: PrivilegedProcessInvocation) -> String {
        var tokens: [String] = [invocation.executable]
        let isNetworkSetup = invocation.executable == "/usr/sbin/networksetup"
        let isReorder = isNetworkSetup && invocation.arguments.first == "-ordernetworkservices"

        for (index, argument) in invocation.arguments.enumerated() {
            let forceQuote = (isReorder && index >= 1) || (isNetworkSetup && !isReorder && index == 1)
            if forceQuote || !isSafeBareToken(argument) {
                tokens.append(quotePOSIX(argument))
            } else {
                tokens.append(argument)
            }
        }

        let command = tokens.joined(separator: " ")
        if invocation.ignoreFailure {
            return "{ \(command) 2>/dev/null || true; }"
        }
        return command
    }

    private static func isSafeBareToken(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || v == 0x2E // .
                || v == 0x5F // _
                || v == 0x2F // /
                || v == 0x2D // -
        }
    }

    /// 解析路由的出口参数：优先网关，其次直连网卡；两者都缺失则视为非法操作。
    private static func routeTargetArgumentList(
        destinationCIDR: String,
        gateway: String?,
        interfaceName: String?
    ) throws -> [String] {
        let cleanCIDR = trimmed(destinationCIDR)
        try validateCIDR(cleanCIDR)
        let cleanGateway = trimmed(gateway ?? "")
        let cleanInterface = trimmed(interfaceName ?? "")
        if !cleanGateway.isEmpty {
            try validateIPv4(cleanGateway, label: "网关")
            return [cleanCIDR, cleanGateway]
        }
        if !cleanInterface.isEmpty {
            try validateBSDName(cleanInterface)
            return [cleanCIDR, "-interface", cleanInterface]
        }
        throw NetworkServiceError.operationFailed("路由必须指定网关或出口网卡")
    }

    /// 生成“服务排序”命令（`networksetup -ordernetworkservices`）。
    /// 独立静态方法，避免与 W1-A 的 `reorderServices` 协议改动产生合并冲突。
    public static func buildReorderServicesCommand(serviceNames: [String]) throws -> String {
        try buildCommands(for: .reorderServices(serviceNames: serviceNames))[0]
    }

    /// 将一批操作展开为按序串联的单条 shell 脚本（` && ` 连接），
    /// 这样整批操作只需一次管理员授权。
    public static func buildBatchShellScript(for operations: [PrivilegedOperation]) throws -> String {
        var commands: [String] = []
        for operation in operations {
            commands.append(contentsOf: try buildCommands(for: operation))
        }
        return commands.joined(separator: " && ")
    }

    /// 转义 AppleScript 字符串字面量中的反斜杠与双引号。
    public static func escapeForAppleScript(_ script: String) -> String {
        script
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// POSIX 安全引用：单引号包裹，内部单引号替换为 `'\''`。
    public static func quotePOSIX(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
