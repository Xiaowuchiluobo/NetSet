import Foundation

public enum PortSpecError: LocalizedError, Sendable, Equatable {
    case empty
    case invalidToken(String)
    case portOutOfRange(Int)
    case reversedRange(String)
    case tooManyPorts(Int, max: Int)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "请输入至少一个端口或端口范围（例如 22,80,443,8000-8010）"
        case .invalidToken(let token):
            return "无效的端口表达式：\(token)"
        case .portOutOfRange(let port):
            return "端口超出有效范围（1–65535）：\(port)"
        case .reversedRange(let range):
            return "端口范围起止顺序倒置：\(range)"
        case .tooManyPorts(let count, let max):
            return "单次探测端口数（\(count)）超过上限（最多 \(max) 个）"
        }
    }
}

public struct PortPreset: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let portsText: String

    public init(id: String, title: String, portsText: String) {
        self.id = id
        self.title = title
        self.portsText = portsText
    }
}

public enum PortSpecParser: Sendable {
    public static let maxPorts = 512

    public static let presets: [PortPreset] = [
        PortPreset(id: "network-devices", title: "网络设备", portsText: "22,23,80,161,443,830,8080"),
        PortPreset(id: "plc-ics", title: "工控/PLC", portsText: "80,102,443,502,2222,4840,44818"),
        PortPreset(id: "server-oob", title: "服务器/带外", portsText: "22,80,443,623,3389,5900,8080"),
        PortPreset(id: "common-web", title: "常用 Web", portsText: "80,443,3000,5000,8000,8080,8443,9000")
    ]

    private static let separators = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: ",，;；"))

    public static func parse(_ input: String) -> Result<[UInt16], PortSpecError> {
        let tokens = input
            .components(separatedBy: separators)
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else {
            return .failure(.empty)
        }

        var seen = [Bool](repeating: false, count: 65536)
        var uniqueCount = 0

        for token in tokens {
            if token.contains("-") {
                let parts = token.split(separator: "-", omittingEmptySubsequences: false)
                guard parts.count == 2,
                      let start = parseASCIIDigits(parts[0]),
                      let end = parseASCIIDigits(parts[1]) else {
                    return .failure(.invalidToken(token))
                }
                guard (1...65535).contains(start) else {
                    return .failure(.portOutOfRange(start))
                }
                guard (1...65535).contains(end) else {
                    return .failure(.portOutOfRange(end))
                }
                guard start <= end else {
                    return .failure(.reversedRange(token))
                }
                for port in start...end where !seen[port] {
                    seen[port] = true
                    uniqueCount += 1
                }
            } else {
                guard let value = parseASCIIDigits(token[...]) else {
                    return .failure(.invalidToken(token))
                }
                guard (1...65535).contains(value) else {
                    return .failure(.portOutOfRange(value))
                }
                if !seen[value] {
                    seen[value] = true
                    uniqueCount += 1
                }
            }
        }

        if uniqueCount > maxPorts {
            return .failure(.tooManyPorts(uniqueCount, max: maxPorts))
        }

        var ports: [UInt16] = []
        ports.reserveCapacity(uniqueCount)
        for port in 1...65535 where seen[port] {
            ports.append(UInt16(port))
        }
        return .success(ports)
    }

    public static func serviceName(for port: UInt16) -> String {
        switch port {
        case 21: return "FTP"
        case 22: return "SSH"
        case 23: return "Telnet"
        case 53: return "DNS"
        case 80: return "HTTP"
        case 102: return "S7/PLC"
        case 123: return "NTP"
        case 161: return "SNMP"
        case 443: return "HTTPS"
        case 445: return "SMB"
        case 502: return "Modbus"
        case 554: return "RTSP"
        case 623: return "IPMI"
        case 830: return "NETCONF"
        case 1883: return "MQTT"
        case 2222: return "EtherNet/IP"
        case 3000: return "Dev HTTP"
        case 3306: return "MySQL"
        case 3389: return "RDP"
        case 4840: return "OPC-UA"
        case 5432: return "PostgreSQL"
        case 5900: return "VNC"
        case 6379: return "Redis"
        case 8000: return "HTTP-Alt"
        case 8080: return "HTTP-Proxy"
        case 8443: return "HTTPS-Alt"
        case 9000: return "App"
        case 44818: return "EtherNet/IP"
        default: return "—"
        }
    }

    private static func parseASCIIDigits(_ slice: Substring) -> Int? {
        guard !slice.isEmpty, slice.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            return nil
        }
        return Int(slice)
    }
}
