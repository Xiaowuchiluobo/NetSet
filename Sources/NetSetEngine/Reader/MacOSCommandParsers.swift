import Foundation
import Darwin
import NetSetCore

public struct ParsedNetworkService: Equatable, Hashable, Sendable {
    public var order: Int
    public var serviceName: String
    public var hardwarePort: String
    public var device: String?
    public var isEnabled: Bool

    public init(
        order: Int,
        serviceName: String,
        hardwarePort: String,
        device: String?,
        isEnabled: Bool
    ) {
        self.order = order
        self.serviceName = serviceName
        self.hardwarePort = hardwarePort
        self.device = device
        self.isEnabled = isEnabled
    }
}

public struct ParsedHardwarePort: Equatable, Hashable, Sendable {
    public var hardwarePort: String
    public var bsdName: String
    public var macAddress: String?

    public init(
        hardwarePort: String,
        bsdName: String,
        macAddress: String?
    ) {
        self.hardwarePort = hardwarePort
        self.bsdName = bsdName
        self.macAddress = macAddress
    }
}

public struct ParsedServiceIPv4Info: Equatable, Hashable, Sendable {
    public var mode: IPv4Mode
    public var ipAddress: String?
    public var subnetMask: String?
    public var router: String?
    public var macAddress: String?

    public init(
        mode: IPv4Mode,
        ipAddress: String? = nil,
        subnetMask: String? = nil,
        router: String? = nil,
        macAddress: String? = nil
    ) {
        self.mode = mode
        self.ipAddress = ipAddress
        self.subnetMask = subnetMask
        self.router = router
        self.macAddress = macAddress
    }
}

public struct ParsedIfconfigIPv4: Equatable, Hashable, Sendable {
    public var address: String
    public var subnetMask: String

    public init(address: String, subnetMask: String) {
        self.address = address
        self.subnetMask = subnetMask
    }
}

public struct ParsedIfconfigInterface: Equatable, Hashable, Sendable {
    public var bsdName: String
    public var mtu: Int
    public var macAddress: String?
    public var ipv4Addresses: [ParsedIfconfigIPv4]
    public var linkSpeed: String?
    public var isUp: Bool
    public var isRunning: Bool
    public var isActive: Bool

    public init(
        bsdName: String,
        mtu: Int = 1500,
        macAddress: String? = nil,
        ipv4Addresses: [ParsedIfconfigIPv4] = [],
        linkSpeed: String? = nil,
        isUp: Bool = false,
        isRunning: Bool = false,
        isActive: Bool = false
    ) {
        self.bsdName = bsdName
        self.mtu = mtu
        self.macAddress = macAddress
        self.ipv4Addresses = ipv4Addresses
        self.linkSpeed = linkSpeed
        self.isUp = isUp
        self.isRunning = isRunning
        self.isActive = isActive
    }
}

public enum MacOSCommandParsers {
    public static func parseNetworkServiceOrder(_ output: String) -> [ParsedNetworkService] {
        var results: [ParsedNetworkService] = []
        var pending: (order: Int, serviceName: String, isEnabled: Bool)?
        var nextOrder = 1

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("An asterisk (*)") {
                continue
            }

            if trimmed.hasPrefix("(Hardware Port:") && trimmed.hasSuffix(")") {
                guard let current = pending else { continue }
                let inner = String(trimmed.dropFirst().dropLast())
                let hardwarePort: String
                let device: String?

                if let deviceRange = inner.range(of: ", Device:", options: .backwards) {
                    let portPart = inner[..<deviceRange.lowerBound]
                    let devicePart = inner[deviceRange.upperBound...]
                    let portPrefix = "Hardware Port:"
                    if portPart.hasPrefix(portPrefix) {
                        hardwarePort = portPart.dropFirst(portPrefix.count)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        hardwarePort = portPart.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    device = normalizeNullable(String(devicePart))
                } else {
                    let portPrefix = "Hardware Port:"
                    if inner.hasPrefix(portPrefix) {
                        hardwarePort = inner.dropFirst(portPrefix.count)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        hardwarePort = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    device = nil
                }

                results.append(
                    ParsedNetworkService(
                        order: current.order,
                        serviceName: current.serviceName,
                        hardwarePort: hardwarePort.isEmpty ? current.serviceName : hardwarePort,
                        device: device,
                        isEnabled: current.isEnabled
                    )
                )
                pending = nil
                continue
            }

            if trimmed.hasPrefix("("), !trimmed.hasPrefix("(Hardware Port:"),
               let closeIdx = trimmed.firstIndex(of: ")") {
                let tokenStart = trimmed.index(after: trimmed.startIndex)
                let token = trimmed[tokenStart..<closeIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                let nameStart = trimmed.index(after: closeIdx)
                let serviceName = trimmed[nameStart...].trimmingCharacters(in: .whitespacesAndNewlines)

                let isEnabled: Bool
                let resolvedOrder: Int
                if token == "*" {
                    isEnabled = false
                    resolvedOrder = nextOrder
                } else if let parsedOrder = Int(token) {
                    isEnabled = true
                    resolvedOrder = max(nextOrder, parsedOrder)
                } else {
                    continue
                }

                if let leftover = pending {
                    results.append(
                        ParsedNetworkService(
                            order: leftover.order,
                            serviceName: leftover.serviceName,
                            hardwarePort: leftover.serviceName,
                            device: nil,
                            isEnabled: leftover.isEnabled
                        )
                    )
                }

                nextOrder = max(nextOrder, resolvedOrder) + 1
                pending = (order: resolvedOrder, serviceName: serviceName, isEnabled: isEnabled)
            }
        }

        if let leftover = pending {
            results.append(
                ParsedNetworkService(
                    order: leftover.order,
                    serviceName: leftover.serviceName,
                    hardwarePort: leftover.serviceName,
                    device: nil,
                    isEnabled: leftover.isEnabled
                )
            )
        }

        return results
    }

    public static func parseHardwarePorts(_ output: String) -> [String: ParsedHardwarePort] {
        var result: [String: ParsedHardwarePort] = [:]
        var currentPort: String?
        var currentDevice: String?
        var currentMAC: String?

        func flush() {
            if let port = currentPort, !port.isEmpty,
               let device = currentDevice, !device.isEmpty {
                result[device] = ParsedHardwarePort(
                    hardwarePort: port,
                    bsdName: device,
                    macAddress: currentMAC
                )
            }
            currentPort = nil
            currentDevice = nil
            currentMAC = nil
        }

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("VLAN Configurations") || trimmed.hasPrefix("===================") {
                break
            }
            if trimmed.isEmpty {
                flush()
                continue
            }

            if trimmed.hasPrefix("Hardware Port:") {
                if currentPort != nil {
                    flush()
                }
                let value = trimmed.dropFirst("Hardware Port:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                currentPort = value
            } else if trimmed.hasPrefix("Device:") {
                let value = trimmed.dropFirst("Device:".count)
                currentDevice = normalizeNullable(String(value))
            } else if trimmed.hasPrefix("Ethernet Address:") {
                let value = trimmed.dropFirst("Ethernet Address:".count)
                currentMAC = normalizeNullable(String(value))
            }
        }

        flush()
        return result
    }

    public static func parseNetworkSetupGetInfo(_ output: String) -> ParsedServiceIPv4Info {
        var detectedMode: IPv4Mode?
        var ipAddress: String?
        var subnetMask: String?
        var router: String?
        var macAddress: String?

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let lower = trimmed.lowercased()
            if lower.contains("dhcp with manual") {
                detectedMode = .staticManual
                continue
            }
            if lower == "dhcp configuration" || lower == "bootp configuration" {
                detectedMode = .dhcp
                continue
            }
            if lower == "manual configuration" {
                detectedMode = .staticManual
                continue
            }
            if lower == "ipv4: off" || lower == "disabled" {
                detectedMode = .disabled
                continue
            }

            guard let colonIdx = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colonIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(trimmed[trimmed.index(after: colonIdx)...])

            switch key {
            case "ip address":
                ipAddress = normalizeNullable(value)
            case "subnet mask":
                subnetMask = normalizeNullable(value)
            case "router":
                router = normalizeNullable(value)
            case "ethernet address", "wi-fi id", "wi-fi address":
                if let mac = normalizeNullable(value) {
                    macAddress = mac
                }
            default:
                continue
            }
        }

        let resolvedMode = detectedMode ?? (ipAddress != nil ? .staticManual : .disabled)
        return ParsedServiceIPv4Info(
            mode: resolvedMode,
            ipAddress: ipAddress,
            subnetMask: subnetMask,
            router: router,
            macAddress: macAddress
        )
    }

    public static func parseDNSServers(_ output: String) -> [String] {
        var servers: [String] = []

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let lower = trimmed.lowercased()
            if lower.hasPrefix("there aren't any dns servers") || trimmed.hasPrefix("**") {
                continue
            }

            if IPv4Validation.isValidIPv4(trimmed) || isValidIPv6(trimmed) {
                servers.append(trimmed)
            }
        }

        return servers
    }

    public static func parseIfconfig(_ output: String) -> [String: ParsedIfconfigInterface] {
        var result: [String: ParsedIfconfigInterface] = [:]
        var current: ParsedIfconfigInterface?

        func flush() {
            if let item = current {
                result[item.bsdName] = item
                current = nil
            }
        }

        for rawLine in output.components(separatedBy: .newlines) {
            guard let firstChar = rawLine.first else { continue }

            if !firstChar.isWhitespace, let colonIdx = rawLine.firstIndex(of: ":") {
                flush()
                let bsdName = rawLine[..<colonIdx].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bsdName.isEmpty else { continue }

                var isUp = false
                var isRunning = false
                if let flagsRange = rawLine.range(of: "flags="),
                   let openAngle = rawLine[flagsRange.upperBound...].firstIndex(of: "<"),
                   let closeAngle = rawLine[openAngle...].firstIndex(of: ">") {
                    let flagsText = rawLine[rawLine.index(after: openAngle)..<closeAngle]
                    let flagSet = Set(flagsText.split(separator: ",").map { String($0) })
                    isUp = flagSet.contains("UP")
                    isRunning = flagSet.contains("RUNNING")
                }

                var mtu = 1500
                let tokens = rawLine.split(whereSeparator: \.isWhitespace).map(String.init)
                if let mtuIdx = tokens.firstIndex(of: "mtu"), mtuIdx + 1 < tokens.count,
                   let parsedMTU = Int(tokens[mtuIdx + 1]) {
                    mtu = parsedMTU
                }

                current = ParsedIfconfigInterface(
                    bsdName: bsdName,
                    mtu: mtu,
                    macAddress: nil,
                    ipv4Addresses: [],
                    linkSpeed: nil,
                    isUp: isUp,
                    isRunning: isRunning,
                    isActive: false
                )
                continue
            }

            guard current != nil else { continue }
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("ether ") {
                let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                if tokens.count >= 2, !tokens[1].isEmpty {
                    current?.macAddress = tokens[1]
                }
            } else if trimmed.hasPrefix("inet ") {
                let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                guard tokens.count >= 2 else { continue }
                let ip = tokens[1]
                guard IPv4Validation.isValidIPv4(ip) else { continue }

                let mask: String
                if let maskIdx = tokens.firstIndex(of: "netmask"), maskIdx + 1 < tokens.count {
                    mask = parseNetmaskToken(tokens[maskIdx + 1])
                } else {
                    mask = "255.255.255.255"
                }

                current?.ipv4Addresses.append(ParsedIfconfigIPv4(address: ip, subnetMask: mask))
            } else if trimmed.hasPrefix("media:") {
                let value = trimmed.dropFirst("media:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                current?.linkSpeed = parseMediaLinkSpeed(value)
            } else if trimmed.hasPrefix("status:") {
                let statusValue = trimmed.dropFirst("status:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if statusValue == "active" {
                    current?.isActive = true
                } else if statusValue == "inactive" {
                    current?.isActive = false
                }
            }
        }

        flush()
        return result
    }

    public static func parseScselectLocations(_ output: String) -> [NetworkLocation] {
        var locations: [NetworkLocation] = []

        for rawLine in output.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.lowercased().hasPrefix("defined sets include") {
                continue
            }

            let isActive: Bool
            if line.hasPrefix("*") {
                isActive = true
                line = line.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                isActive = false
            }

            guard let openIdx = line.firstIndex(of: "("),
                  let closeIdx = line.lastIndex(of: ")"),
                  openIdx < closeIdx else {
                continue
            }

            let id = line[..<openIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            let nameStart = line.index(after: openIdx)
            let name = line[nameStart..<closeIdx].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !name.isEmpty else { continue }

            locations.append(
                NetworkLocation(
                    id: id,
                    name: name,
                    isActive: isActive,
                    interfaceSummary: ""
                )
            )
        }

        return locations
    }

    public static func parseNetstatRoutes(_ output: String, version: IPVersion) -> [RouteEntry] {
        var routes: [RouteEntry] = []
        var seenCounts: [String: Int] = [:]

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty ||
                trimmed == "Routing tables" ||
                trimmed == "Internet:" ||
                trimmed == "Internet6:" ||
                trimmed.hasPrefix("Destination") {
                continue
            }

            let cols = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count >= 4 else { continue }

            let destination = cols[0]
            let gateway = cols[1]
            let flags = cols[2]
            let interfaceName = cols[3]
            let isDefaultRoute = (destination == "default")
            let isSystemNoise = isNoiseRoute(
                destination: destination,
                gateway: gateway,
                flags: flags,
                interfaceName: interfaceName
            )

            let baseID = "\(version.rawValue)|\(destination)|\(gateway)|\(interfaceName)|\(flags)"
            let count = seenCounts[baseID, default: 0]
            seenCounts[baseID] = count + 1
            let uniqueID = count == 0 ? baseID : "\(baseID)#\(count)"

            routes.append(
                RouteEntry(
                    id: uniqueID,
                    destination: destination,
                    gateway: gateway,
                    flags: flags,
                    interfaceName: interfaceName,
                    ipVersion: version,
                    isDefaultRoute: isDefaultRoute,
                    isSystemNoise: isSystemNoise,
                    managedByNetSet: false,
                    sourceProfileID: nil
                )
            )
        }

        return routes
    }

    private static func normalizeNullable(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "(null)", "none", "n/a":
            return nil
        default:
            return trimmed
        }
    }

    private static func isValidIPv6(_ address: String) -> Bool {
        var addr6 = in6_addr()
        return address.withCString { cString in
            Darwin.inet_pton(AF_INET6, cString, &addr6) == 1
        }
    }

    private static func parseNetmaskToken(_ token: String) -> String {
        let lower = token.lowercased()
        if lower.hasPrefix("0x") {
            let hex = String(lower.dropFirst(2))
            if let value = UInt32(hex, radix: 16) {
                return IPv4Validation.uint32ToIPv4(value)
            }
        } else if IPv4Validation.isValidSubnetMask(token) {
            return token
        }
        return "255.255.255.255"
    }

    private static func parseMediaLinkSpeed(_ raw: String) -> String? {
        guard !raw.isEmpty else { return nil }

        let candidate: String
        if let openIdx = raw.firstIndex(of: "("),
           let closeIdx = raw[openIdx...].firstIndex(of: ")"),
           openIdx < closeIdx {
            let innerStart = raw.index(after: openIdx)
            candidate = String(raw[innerStart..<closeIdx])
        } else {
            candidate = raw
        }

        let beforeAngle = candidate.split(separator: "<", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let beforeComma = beforeAngle.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let cleaned = beforeComma.trimmingCharacters(in: .whitespacesAndNewlines)

        switch cleaned.lowercased() {
        case "", "none", "autoselect", "<unknown type>":
            return nil
        default:
            return cleaned
        }
    }

    private static func isNoiseRoute(
        destination: String,
        gateway: String,
        flags: String,
        interfaceName: String
    ) -> Bool {
        let lowerDest = destination.lowercased()
        let lowerGateway = gateway.lowercased()

        if interfaceName == "lo0" {
            return true
        }
        let noisyPrefixes = ["utun", "bridge", "awdl", "llw", "anpi", "gif", "stf"]
        if noisyPrefixes.contains(where: { interfaceName.hasPrefix($0) }) {
            return true
        }
        if lowerGateway.hasPrefix("link#") {
            return true
        }
        if lowerDest == "127" || lowerDest.hasPrefix("127.") || lowerDest.hasPrefix("127/") {
            return true
        }
        if lowerDest == "224" || lowerDest.hasPrefix("224.") || lowerDest.hasPrefix("255.255.255.255") {
            return true
        }
        if lowerDest.hasPrefix("fe80::") || lowerGateway.hasPrefix("fe80::") {
            return true
        }
        if lowerDest == "::1" ||
            lowerDest.hasPrefix("ff00::") ||
            lowerDest.hasPrefix("ff01::") ||
            lowerDest.hasPrefix("ff02::") {
            return true
        }
        if flags.contains("L") && flags.contains("W") {
            return true
        }
        return false
    }
}
