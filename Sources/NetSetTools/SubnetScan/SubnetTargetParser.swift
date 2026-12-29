import Foundation
import NetSetCore

public enum SubnetTargetError: LocalizedError, Sendable, Equatable {
    case empty
    case invalidFormat(String)
    case reversedRange(String)
    case tooManyHosts(Int, max: Int)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "请输入目标网段或 IP 范围（如 192.168.1.0/24 或 192.168.1.1-50）"
        case .invalidFormat(let raw):
            return "无法识别的目标网段格式：\(raw)"
        case .reversedRange(let raw):
            return "IP 范围起止顺序倒置：\(raw)"
        case .tooManyHosts(let count, let max):
            return "目标主机数（\(count)）超过单次扫描上限（最多 \(max) 台），请缩小网段范围"
        }
    }
}

public struct SubnetScanPlan: Sendable, Equatable {
    public var displayLabel: String
    public var hosts: [String]

    public var isMatrixFriendly: Bool {
        hosts.count <= 256
    }

    public init(displayLabel: String, hosts: [String]) {
        self.displayLabel = displayLabel
        self.hosts = hosts
    }
}

public enum SubnetTargetParser: Sendable {
    public static let maxHosts = 1024

    public static func parse(_ input: String) -> Result<SubnetScanPlan, SubnetTargetError> {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.empty)
        }

        if trimmed.contains("/") {
            return parseCIDR(trimmed)
        }

        if trimmed.contains("-") {
            return parseRange(trimmed)
        }

        return parseSingleIP(trimmed)
    }

    /// Converts an interface IPv4 entry into a scan-friendly network CIDR string.
    /// Prefixes shorter than `/22` (e.g. `/8` or `/16`) are clamped to `/24` around the IP
    /// so one-click chips never exceed `maxHosts`.
    public static func suggestedCIDR(for entry: IPv4AddressEntry) -> String? {
        guard IPv4Validation.isValidIPv4(entry.address),
              let rawPrefix = entry.cidrPrefix else {
            return nil
        }
        let effectivePrefix = rawPrefix < 22 ? 24 : rawPrefix
        return SubnetCalculator.calculate(ip: entry.address, prefixLength: effectivePrefix)?.networkCIDR
    }

    private static func parseCIDR(_ trimmed: String) -> Result<SubnetScanPlan, SubnetTargetError> {
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return .failure(.invalidFormat(trimmed))
        }

        let ipPart = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixPart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)

        guard !prefixPart.isEmpty,
              prefixPart.allSatisfy({ $0.isASCII && $0.isNumber }),
              let prefix = Int(prefixPart),
              (0...32).contains(prefix),
              let calc = SubnetCalculator.calculate(ip: ipPart, prefixLength: prefix) else {
            return .failure(.invalidFormat(trimmed))
        }

        if calc.usableHosts > UInt64(maxHosts) {
            return .failure(.tooManyHosts(Int(clamping: calc.usableHosts), max: maxHosts))
        }

        guard let firstVal = IPv4Validation.ipv4ToUInt32(calc.firstUsableHost),
              let lastVal = IPv4Validation.ipv4ToUInt32(calc.lastUsableHost),
              firstVal <= lastVal else {
            return .failure(.invalidFormat(trimmed))
        }

        let hosts = buildHostList(from: firstVal, to: lastVal)
        return .success(SubnetScanPlan(displayLabel: calc.networkCIDR, hosts: hosts))
    }

    private static func parseRange(_ trimmed: String) -> Result<SubnetScanPlan, SubnetTargetError> {
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return .failure(.invalidFormat(trimmed))
        }

        let leftRaw = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rightRaw = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)

        guard let startValue = IPv4Validation.ipv4ToUInt32(leftRaw), !rightRaw.isEmpty else {
            return .failure(.invalidFormat(trimmed))
        }

        if let endValue = IPv4Validation.ipv4ToUInt32(rightRaw) {
            guard startValue <= endValue else {
                return .failure(.reversedRange(trimmed))
            }
            let countU64 = UInt64(endValue) - UInt64(startValue) + 1
            if countU64 > UInt64(maxHosts) {
                return .failure(.tooManyHosts(Int(clamping: countU64), max: maxHosts))
            }
            let displayLabel = "\(IPv4Validation.uint32ToIPv4(startValue))-\(IPv4Validation.uint32ToIPv4(endValue))"
            return .success(SubnetScanPlan(displayLabel: displayLabel, hosts: buildHostList(from: startValue, to: endValue)))
        }

        if !rightRaw.contains(".") {
            guard rightRaw.count <= 3,
                  rightRaw.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(rightRaw.count > 1 && rightRaw.first == "0"),
                  let endOctet = UInt32(rightRaw),
                  endOctet <= 255 else {
                return .failure(.invalidFormat(trimmed))
            }
            let startOctet = startValue & 0xFF
            guard startOctet <= endOctet else {
                return .failure(.reversedRange(trimmed))
            }
            let endValue = (startValue & 0xFFFF_FF00) | endOctet
            let displayLabel = "\(IPv4Validation.uint32ToIPv4(startValue))-\(endOctet)"
            return .success(SubnetScanPlan(displayLabel: displayLabel, hosts: buildHostList(from: startValue, to: endValue)))
        }

        return .failure(.invalidFormat(trimmed))
    }

    private static func parseSingleIP(_ trimmed: String) -> Result<SubnetScanPlan, SubnetTargetError> {
        guard let ipValue = IPv4Validation.ipv4ToUInt32(trimmed) else {
            return .failure(.invalidFormat(trimmed))
        }
        let canonical = IPv4Validation.uint32ToIPv4(ipValue)
        return .success(SubnetScanPlan(displayLabel: canonical, hosts: [canonical]))
    }

    private static func buildHostList(from start: UInt32, to end: UInt32) -> [String] {
        let count = Int(UInt64(end) - UInt64(start) + 1)
        var hosts: [String] = []
        hosts.reserveCapacity(count)
        for value in UInt64(start)...UInt64(end) {
            hosts.append(IPv4Validation.uint32ToIPv4(UInt32(value)))
        }
        return hosts
    }
}
