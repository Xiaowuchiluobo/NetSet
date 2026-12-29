import Foundation

// MARK: - ARP Entry Model

/// One neighbor entry from `/usr/sbin/arp -an`.
public struct ArpEntry: Identifiable, Hashable, Sendable {
    /// `"<ipAddress>@<interfaceName>"`, stable per neighbor per interface.
    public var id: String
    public var ipAddress: String
    /// Normalized zero-padded lowercase MAC such as `"00:74:9c:96:6e:0d"`, or `"(incomplete)"`.
    public var macAddress: String
    public var interfaceName: String
    public var isIncomplete: Bool
    public var isPermanent: Bool
    /// Bracketed link type from arp output: `ethernet`, `bridge`, ...
    public var linkType: String
    public var vendor: String?

    public init(
        ipAddress: String,
        macAddress: String,
        interfaceName: String,
        isIncomplete: Bool = false,
        isPermanent: Bool = false,
        linkType: String = "ethernet",
        vendor: String? = nil
    ) {
        self.ipAddress = ipAddress
        self.macAddress = macAddress
        self.interfaceName = interfaceName
        self.isIncomplete = isIncomplete
        self.isPermanent = isPermanent
        self.linkType = linkType
        self.vendor = vendor
        self.id = "\(ipAddress)@\(interfaceName)"
    }
}

// MARK: - OUI Vendor Lookup

/// Maps 3-octet OUI prefixes to friendly vendor names for common debugging gear.
public enum OUIVendorLookup: Sendable {
    private static let vendorsByOUI: [String: String] = [
        // Apple
        "00:03:93": "Apple",
        "00:16:CB": "Apple",
        "00:1B:63": "Apple",
        "00:1E:52": "Apple",
        "00:25:00": "Apple",
        "8C:85:90": "Apple",
        "F0:18:98": "Apple",
        "A4:83:E7": "Apple",
        "AC:BC:32": "Apple",
        // Realtek
        "00:E0:4C": "Realtek",
        // Intel
        "00:1B:21": "Intel",
        "00:1E:64": "Intel",
        // Huawei / H3C / Ruijie
        "00:18:82": "Huawei",
        "00:25:9E": "Huawei",
        "00:0F:E2": "H3C",
        "00:74:9C": "Ruijie",
        // Cisco
        "00:1B:0D": "Cisco",
        "00:1D:70": "Cisco",
        "00:23:04": "Cisco",
        // Hikvision / Dahua
        "44:19:B6": "Hikvision",
        "44:47:CC": "Hikvision",
        "3C:EF:8C": "Dahua",
        "E0:50:8B": "Dahua",
        // TP-Link
        "00:27:19": "TP-Link",
        "50:C7:BF": "TP-Link",
        "C0:25:E9": "TP-Link",
        // Siemens
        "08:00:06": "Siemens",
        // Ubiquiti
        "04:18:D6": "Ubiquiti",
        "24:5A:4C": "Ubiquiti",
        "DC:9F:DB": "Ubiquiti",
        // ASIX (USB NIC chips)
        "00:0E:C6": "ASIX",
        // Dell / HP
        "00:14:22": "Dell",
        "00:21:70": "Dell",
        "00:1F:29": "HP",
        "00:25:64": "HP",
        "3C:D9:2B": "HP",
        // Xiaomi
        "28:6C:07": "Xiaomi",
        "64:09:80": "Xiaomi",
        // Espressif (IoT / ESP32)
        "24:0A:C4": "Espressif",
        "5C:CF:7F": "Espressif",
        "30:AE:A4": "Espressif",
        // Raspberry Pi
        "B8:27:EB": "Raspberry Pi",
        "DC:A6:32": "Raspberry Pi",
        // VMware / QEMU / VirtualBox / Hyper-V
        "00:50:56": "VMware",
        "00:0C:29": "VMware",
        "00:05:69": "VMware",
        "52:54:00": "QEMU",
        "08:00:27": "VirtualBox",
        "00:15:5D": "Hyper-V",
        // Broadcom / MediaTek
        "00:10:18": "Broadcom",
        "00:0C:E7": "MediaTek",
        "00:0C:43": "MediaTek",
        // Netgear / Atheros
        "00:09:5B": "Netgear",
        "00:03:7F": "Atheros",
        // Samsung
        "00:16:32": "Samsung",
        // Foxconn (Hon Hai)
        "D4:6A:6A": "Foxconn",
        // Tuya smart devices
        "68:57:2D": "Tuya"
    ]

    /// Returns the friendly vendor name for a MAC string (any separator form,
    /// zero-padded internally), or `nil` for unknown/incomplete addresses.
    public static func vendorName(forMACAddress macAddress: String) -> String? {
        let parts = macAddress.split(separator: ":").map(String.init)
        guard parts.count >= 3 else { return nil }
        guard parts.prefix(3).allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isHexDigit) }) else {
            return nil
        }
        let oui = parts.prefix(3)
            .map { String(repeating: "0", count: 2 - $0.count) + $0.uppercased() }
            .joined(separator: ":")
        return vendorsByOUI[oui]
    }
}

// MARK: - Parser

/// Pure parser for macOS `arp -an` output lines, e.g.
/// `? (192.168.2.1) at 0:74:9c:96:6e:d on en0 ifscope [ethernet]`.
public enum ArpTableParser: Sendable {
    /// Parses one `arp -an` line; returns `nil` for lines that don't describe a neighbor.
    public static func parseLine(_ line: String) -> ArpEntry? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // IP address: text between the first "(" and its matching ")".
        guard let openRange = trimmed.range(of: "("),
              let closeRange = trimmed.range(of: ")", range: openRange.upperBound..<trimmed.endIndex) else {
            return nil
        }
        let ipAddress = String(trimmed[openRange.upperBound..<closeRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ipAddress.isEmpty else { return nil }

        // MAC address: text between " at " and " on ".
        guard let atRange = trimmed.range(of: " at ", range: closeRange.upperBound..<trimmed.endIndex),
              let onRange = trimmed.range(of: " on ", range: atRange.upperBound..<trimmed.endIndex) else {
            return nil
        }
        let macRaw = String(trimmed[atRange.upperBound..<onRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !macRaw.isEmpty else { return nil }
        let isIncomplete = macRaw == "(incomplete)"

        // Interface name: first token after " on "; flags follow, bracketed link type last.
        let afterOn = String(trimmed[onRange.upperBound...])
        let tokens = afterOn.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let interfaceName = tokens.first else { return nil }
        let flagTokens = tokens.dropFirst()
        let isPermanent = flagTokens.contains {
            $0.caseInsensitiveCompare("permanent") == .orderedSame
        }

        var linkType = "ethernet"
        if let bracketOpen = afterOn.range(of: "["),
           let bracketClose = afterOn.range(of: "]", range: bracketOpen.upperBound..<afterOn.endIndex) {
            let parsed = String(afterOn[bracketOpen.upperBound..<bracketClose.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !parsed.isEmpty {
                linkType = parsed
            }
        }

        var vendor: String?
        if !isIncomplete {
            vendor = OUIVendorLookup.vendorName(forMACAddress: macRaw)
        }
        let macAddress = isIncomplete ? macRaw : normalizeMACAddress(macRaw)

        return ArpEntry(
            ipAddress: ipAddress,
            macAddress: macAddress,
            interfaceName: interfaceName,
            isIncomplete: isIncomplete,
            isPermanent: isPermanent,
            linkType: linkType,
            vendor: vendor
        )
    }

    /// Parses a whole `arp -an` output dump, one entry per line.
    public static func parseLines(_ text: String) -> [ArpEntry] {
        text.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { parseLine(String($0)) }
    }

    /// Normalizes a raw MAC such as `"0:74:9c:96:6e:d"` into zero-padded lowercase
    /// `"00:74:9c:96:6e:0d"`. Unrecognized input is returned as-is.
    public static func normalizeMACAddress(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = trimmed.split(separator: ":").map(String.init)
        guard parts.count == 6 else { return trimmed }
        guard parts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isHexDigit) }) else {
            return trimmed
        }
        return parts
            .map { String(repeating: "0", count: 2 - $0.count) + $0 }
            .joined(separator: ":")
    }
}
