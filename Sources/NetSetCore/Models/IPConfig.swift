import Foundation

public struct IPv4AddressEntry: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var address: String
    public var subnetMask: String
    public var label: String
    public var isPrimary: Bool

    public init(
        id: UUID = UUID(),
        address: String,
        subnetMask: String = "255.255.255.0",
        label: String = "",
        isPrimary: Bool = false
    ) {
        self.id = id
        self.address = address
        self.subnetMask = subnetMask
        self.label = label
        self.isPrimary = isPrimary
    }

    public var cidrPrefix: Int? {
        IPv4Validation.prefixLength(fromMask: subnetMask)
    }

    public var cidrNotation: String {
        if let prefix = cidrPrefix {
            return "\(address)/\(prefix)"
        }
        return "\(address) (\(subnetMask))"
    }
}

public enum IPv4Mode: String, CaseIterable, Hashable, Codable, Sendable, Identifiable {
    case staticManual
    case dhcp
    case disabled

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .staticManual: return "纯静态多 IP"
        case .dhcp: return "DHCP 自动获取"
        case .disabled: return "已停用"
        }
    }
}

public struct IPv4Configuration: Hashable, Codable, Sendable {
    public var mode: IPv4Mode
    public var addresses: [IPv4AddressEntry]
    public var router: String?
    public var dnsServers: [String]

    public init(
        mode: IPv4Mode = .dhcp,
        addresses: [IPv4AddressEntry] = [],
        router: String? = nil,
        dnsServers: [String] = []
    ) {
        self.mode = mode
        self.addresses = addresses
        self.router = router
        self.dnsServers = dnsServers
    }

    public var primaryAddress: IPv4AddressEntry? {
        addresses.first(where: { $0.isPrimary }) ?? addresses.first
    }
}

public enum IPv4Validation {
    public static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber) else {
                return nil
            }
            if part.count > 1, part.first == "0" {
                return nil
            }
            guard let octet = UInt32(part), octet <= 255 else {
                return nil
            }
            value = (value << 8) | octet
        }
        return value
    }

    public static func uint32ToIPv4(_ value: UInt32) -> String {
        let b1 = (value >> 24) & 0xFF
        let b2 = (value >> 16) & 0xFF
        let b3 = (value >> 8) & 0xFF
        let b4 = value & 0xFF
        return "\(b1).\(b2).\(b3).\(b4)"
    }

    public static func isValidIPv4(_ ip: String) -> Bool {
        ipv4ToUInt32(ip) != nil
    }

    public static func isValidSubnetMask(_ mask: String) -> Bool {
        prefixLength(fromMask: mask) != nil
    }

    public static func prefixLength(fromMask mask: String) -> Int? {
        guard let value = ipv4ToUInt32(mask) else { return nil }
        if value == 0 { return 0 }
        let inverted = ~value
        // Valid subnet masks have contiguous 1s followed by contiguous 0s,
        // so (~mask) is of the form 2^k - 1 -> (~mask) & ((~mask) + 1) == 0.
        guard (inverted & (inverted &+ 1)) == 0 else { return nil }
        return value.nonzeroBitCount
    }

    public static func mask(fromPrefixLength prefix: Int) -> String? {
        guard (0...32).contains(prefix) else { return nil }
        if prefix == 0 { return "0.0.0.0" }
        let value: UInt32 = prefix == 32 ? 0xFFFF_FFFF : (0xFFFF_FFFF << (32 - prefix))
        return uint32ToIPv4(value)
    }

    public static func isValidCIDR(_ cidr: String) -> Bool {
        let trimmed = cidr.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        guard isValidIPv4(String(parts[0])) else { return false }
        let prefixStr = String(parts[1])
        guard !prefixStr.isEmpty, prefixStr.allSatisfy(\.isNumber),
              let prefix = Int(prefixStr), (0...32).contains(prefix) else {
            return false
        }
        return true
    }

    /// Parses quick static IP input such as "192.168.50.10/24", "192.168.50.10 255.255.0.0",
    /// or plain "192.168.50.10" (using `fallbackMask`).
    public static func parseQuickIPv4Input(
        _ raw: String,
        fallbackMask: String = "255.255.255.0"
    ) -> Result<(address: String, subnetMask: String), NetworkServiceError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFallback = fallbackMask.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.contains("/") {
            let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                return .failure(.invalidCIDR(trimmed))
            }
            let ip = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            let prefixStr = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidIPv4(ip) else {
                return .failure(.invalidIP(ip))
            }
            guard !prefixStr.isEmpty, prefixStr.allSatisfy(\.isNumber),
                  let prefix = Int(prefixStr), let resolvedMask = mask(fromPrefixLength: prefix) else {
                return .failure(.invalidCIDR(trimmed))
            }
            return .success((address: ip, subnetMask: resolvedMask))
        }

        let wsParts = trimmed.split(whereSeparator: \.isWhitespace)
        if wsParts.count >= 2 {
            let ip = String(wsParts[0])
            let explicitMask = String(wsParts[1])
            guard wsParts.count == 2 else {
                return .failure(.invalidIP(trimmed))
            }
            guard isValidIPv4(ip) else {
                return .failure(.invalidIP(ip))
            }
            guard isValidSubnetMask(explicitMask) else {
                return .failure(.invalidMask(explicitMask))
            }
            return .success((address: ip, subnetMask: explicitMask))
        }

        guard isValidIPv4(trimmed) else {
            return .failure(.invalidIP(trimmed))
        }
        guard isValidSubnetMask(cleanFallback) else {
            return .failure(.invalidMask(cleanFallback))
        }
        return .success((address: trimmed, subnetMask: cleanFallback))
    }
}
