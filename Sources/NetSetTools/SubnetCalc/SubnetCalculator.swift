import Foundation
import NetSetCore

/// IPv4 地址用途分类，用于子网计算器展示地址范围徽章。
public enum IPv4AddressScope: String, Sendable, Equatable, CaseIterable {
    case privateRFC1918
    case loopback
    case linkLocal
    case carrierGradeNAT
    case multicast
    case reserved
    case publicInternet

    /// 面向界面展示的中文说明标题。
    public var displayTitle: String {
        switch self {
        case .privateRFC1918: return "私网 (RFC 1918)"
        case .loopback: return "回环地址 (Loopback)"
        case .linkLocal: return "链路本地 (APIPA)"
        case .carrierGradeNAT: return "运营商级 NAT (CGNAT)"
        case .multicast: return "多播地址 (Multicast)"
        case .reserved: return "保留 / 特殊用途"
        case .publicInternet: return "公网地址"
        }
    }
}

/// 单次 IPv4 子网计算的完整结果快照。
public struct SubnetCalculationResult: Sendable, Equatable {
    public let inputIP: String
    public let prefixLength: Int
    public let subnetMask: String
    public let wildcardMask: String
    public let networkAddress: String
    public let networkCIDR: String
    public let broadcastAddress: String
    public let firstUsableHost: String
    public let lastUsableHost: String
    public let totalAddresses: UInt64
    public let usableHosts: UInt64
    public let ipBinary: String
    public let maskBinary: String
    public let networkBinary: String
    public let scope: IPv4AddressScope

    public init(
        inputIP: String,
        prefixLength: Int,
        subnetMask: String,
        wildcardMask: String,
        networkAddress: String,
        networkCIDR: String,
        broadcastAddress: String,
        firstUsableHost: String,
        lastUsableHost: String,
        totalAddresses: UInt64,
        usableHosts: UInt64,
        ipBinary: String,
        maskBinary: String,
        networkBinary: String,
        scope: IPv4AddressScope
    ) {
        self.inputIP = inputIP
        self.prefixLength = prefixLength
        self.subnetMask = subnetMask
        self.wildcardMask = wildcardMask
        self.networkAddress = networkAddress
        self.networkCIDR = networkCIDR
        self.broadcastAddress = broadcastAddress
        self.firstUsableHost = firstUsableHost
        self.lastUsableHost = lastUsableHost
        self.totalAddresses = totalAddresses
        self.usableHosts = usableHosts
        self.ipBinary = ipBinary
        self.maskBinary = maskBinary
        self.networkBinary = networkBinary
        self.scope = scope
    }
}

/// 子网划分后的单个子网切片摘要。
public struct SubnetSlice: Identifiable, Sendable, Equatable {
    public let id: String
    public let networkCIDR: String
    public let firstUsable: String
    public let lastUsable: String
    public let broadcast: String
    public let usableHosts: UInt64

    public init(
        id: String,
        networkCIDR: String,
        firstUsable: String,
        lastUsable: String,
        broadcast: String,
        usableHosts: UInt64
    ) {
        self.id = id
        self.networkCIDR = networkCIDR
        self.firstUsable = firstUsable
        self.lastUsable = lastUsable
        self.broadcast = broadcast
        self.usableHosts = usableHosts
    }
}

/// 纯函数、线程安全的 IPv4 子网掩码计算引擎。
///
/// 完整覆盖标准前缀及特殊边界：
/// - `/32`：主机路由，总地址 1、可用主机 1，首尾可用地址与网络号、广播地址均为输入 IP。
/// - `/31`（RFC 3021）：点对点链路，总地址 2、可用主机 2，首尾可用地址分别为网络号与广播地址。
/// - `/0`：全网段，总地址 4,294,967,296、可用主机 4,294,967,294。
public enum SubnetCalculator: Sendable {
    /// 按 IPv4 地址与 CIDR 前缀长度（0...32）计算子网详情。
    public static func calculate(ip: String, prefixLength: Int) -> SubnetCalculationResult? {
        guard (0...32).contains(prefixLength),
              let ipValue = IPv4Validation.ipv4ToUInt32(ip) else {
            return nil
        }

        let canonicalIP = IPv4Validation.uint32ToIPv4(ipValue)
        let maskValue = maskUInt32(for: prefixLength)
        let wildcardValue = ~maskValue
        let networkValue = ipValue & maskValue
        let broadcastValue = networkValue | wildcardValue

        let subnetMask = IPv4Validation.uint32ToIPv4(maskValue)
        let wildcardMask = IPv4Validation.uint32ToIPv4(wildcardValue)
        let networkAddress = IPv4Validation.uint32ToIPv4(networkValue)
        let networkCIDR = "\(networkAddress)/\(prefixLength)"
        let broadcastAddress = IPv4Validation.uint32ToIPv4(broadcastValue)

        let totalAddresses: UInt64 = UInt64(1) << UInt64(32 - prefixLength)
        let firstUsableHost: String
        let lastUsableHost: String
        let usableHosts: UInt64

        switch prefixLength {
        case 32:
            usableHosts = 1
            firstUsableHost = canonicalIP
            lastUsableHost = canonicalIP
        case 31:
            usableHosts = 2
            firstUsableHost = networkAddress
            lastUsableHost = broadcastAddress
        default:
            usableHosts = totalAddresses - 2
            firstUsableHost = IPv4Validation.uint32ToIPv4(networkValue &+ 1)
            lastUsableHost = IPv4Validation.uint32ToIPv4(broadcastValue &- 1)
        }

        return SubnetCalculationResult(
            inputIP: canonicalIP,
            prefixLength: prefixLength,
            subnetMask: subnetMask,
            wildcardMask: wildcardMask,
            networkAddress: networkAddress,
            networkCIDR: networkCIDR,
            broadcastAddress: broadcastAddress,
            firstUsableHost: firstUsableHost,
            lastUsableHost: lastUsableHost,
            totalAddresses: totalAddresses,
            usableHosts: usableHosts,
            ipBinary: binaryString(for: ipValue),
            maskBinary: binaryString(for: maskValue),
            networkBinary: binaryString(for: networkValue),
            scope: addressScope(for: ipValue)
        )
    }

    /// 按 IPv4 地址与点分十进制连续子网掩码计算子网详情。
    public static func calculate(ip: String, mask: String) -> SubnetCalculationResult? {
        guard let prefix = IPv4Validation.prefixLength(fromMask: mask) else {
            return nil
        }
        return calculate(ip: ip, prefixLength: prefix)
    }

    /// 按 CIDR 字符串（如 `"192.168.1.10/24"`）计算子网详情。
    public static func calculate(cidr: String) -> SubnetCalculationResult? {
        let trimmed = cidr.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }

        let ipPart = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixPart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefixPart.isEmpty,
              prefixPart.allSatisfy(\.isNumber),
              let prefix = Int(prefixPart) else {
            return nil
        }
        return calculate(ip: ipPart, prefixLength: prefix)
    }

    /// 分类 32 位主机序 IPv4 地址所属范围。
    public static func addressScope(for ipUInt32: UInt32) -> IPv4AddressScope {
        let o1 = (ipUInt32 >> 24) & 0xFF
        let o2 = (ipUInt32 >> 16) & 0xFF
        let o3 = (ipUInt32 >> 8) & 0xFF

        if o1 == 10 || (o1 == 172 && (16...31).contains(o2)) || (o1 == 192 && o2 == 168) {
            return .privateRFC1918
        }
        if o1 == 127 {
            return .loopback
        }
        if o1 == 169 && o2 == 254 {
            return .linkLocal
        }
        if o1 == 100 && (64...127).contains(o2) {
            return .carrierGradeNAT
        }
        if (224...239).contains(o1) {
            return .multicast
        }
        if o1 == 0
            || o1 >= 240
            || (o1 == 192 && o2 == 0 && (o3 == 0 || o3 == 2))
            || (o1 == 198 && (o2 == 18 || o2 == 19))
            || (o1 == 198 && o2 == 51 && o3 == 100)
            || (o1 == 203 && o2 == 0 && o3 == 113) {
            return .reserved
        }
        return .publicInternet
    }

    /// 将 32 位值格式化为点分 8 位二进制字符串（如 `"11000000.10101000.00000001.00001010"`）。
    public static func binaryString(for value: UInt32) -> String {
        let octets = [
            (value >> 24) & 0xFF,
            (value >> 16) & 0xFF,
            (value >> 8) & 0xFF,
            value & 0xFF
        ]
        return octets.map { octet in
            let raw = String(octet, radix: 2)
            let padding = String(repeating: "0", count: max(0, 8 - raw.count))
            return padding + raw
        }.joined(separator: ".")
    }

    /// 判断两个 IPv4 地址在指定前缀长度下是否属于同一子网。
    /// 若任一 IP 无效或前缀超出 `0...32` 则返回 `nil`。
    public static func areInSameSubnet(ipA: String, ipB: String, prefixLength: Int) -> Bool? {
        guard (0...32).contains(prefixLength),
              let valueA = IPv4Validation.ipv4ToUInt32(ipA),
              let valueB = IPv4Validation.ipv4ToUInt32(ipB) else {
            return nil
        }
        let mask = maskUInt32(for: prefixLength)
        return (valueA & mask) == (valueB & mask)
    }

    /// 将给定基准 CIDR 网段划分为更小的 `targetPrefix` 子网切片，默认最多返回 64 条。
    public static func split(baseCIDR: String, intoPrefix targetPrefix: Int, limit: Int = 64) -> [SubnetSlice] {
        guard limit > 0,
              (0...32).contains(targetPrefix),
              let base = calculate(cidr: baseCIDR),
              targetPrefix > base.prefixLength,
              let baseNetwork = IPv4Validation.ipv4ToUInt32(base.networkAddress) else {
            return []
        }

        let totalSubnets = UInt64(1) << UInt64(targetPrefix - base.prefixLength)
        let step = UInt64(1) << UInt64(32 - targetPrefix)
        let count = Int(min(totalSubnets, UInt64(limit)))

        var slices: [SubnetSlice] = []
        slices.reserveCapacity(count)

        for index in 0..<count {
            let subnetStart = UInt32(UInt64(baseNetwork) + UInt64(index) * step)
            let startIP = IPv4Validation.uint32ToIPv4(subnetStart)
            guard let calc = calculate(ip: startIP, prefixLength: targetPrefix) else {
                continue
            }
            slices.append(
                SubnetSlice(
                    id: calc.networkCIDR,
                    networkCIDR: calc.networkCIDR,
                    firstUsable: calc.firstUsableHost,
                    lastUsable: calc.lastUsableHost,
                    broadcast: calc.broadcastAddress,
                    usableHosts: calc.usableHosts
                )
            )
        }
        return slices
    }

    /// 计算将 `basePrefix` 划分为 `targetPrefix` 时的理论子网总数。
    internal static func totalSplitCount(fromPrefix basePrefix: Int, intoPrefix targetPrefix: Int) -> UInt64? {
        guard (0...32).contains(basePrefix),
              (0...32).contains(targetPrefix),
              targetPrefix > basePrefix else {
            return nil
        }
        return UInt64(1) << UInt64(targetPrefix - basePrefix)
    }

    private static func maskUInt32(for prefixLength: Int) -> UInt32 {
        switch prefixLength {
        case 0: return 0
        case 32: return 0xFFFF_FFFF
        default: return 0xFFFF_FFFF << (32 - prefixLength)
        }
    }
}
