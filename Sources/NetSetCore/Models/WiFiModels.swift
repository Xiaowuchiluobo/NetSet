import Foundation

public enum WiFiLocationAuthorization: String, Codable, Hashable, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted

    public var isAuthorized: Bool { self == .authorized }

    public var displayTitle: String {
        switch self {
        case .authorized: return "已授权"
        case .notDetermined: return "未授权定位"
        case .denied: return "定位权限已拒绝"
        case .restricted: return "定位权限受限"
        }
    }
}

public enum WiFiChannelBand: String, Codable, Hashable, Sendable {
    case band2GHz = "2.4 GHz"
    case band5GHz = "5 GHz"
    case band6GHz = "6 GHz"
    case unknown = "未知频段"

    public var compactLabel: String {
        switch self {
        case .band2GHz: return "2.4G"
        case .band5GHz: return "5G"
        case .band6GHz: return "6G"
        case .unknown: return "—"
        }
    }
}

public enum WiFiSignalQuality: String, Codable, Hashable, Sendable {
    case excellent
    case good
    case fair
    case weak
    case unavailable

    public var displayTitle: String {
        switch self {
        case .excellent: return "极佳"
        case .good: return "良好"
        case .fair: return "一般"
        case .weak: return "较弱"
        case .unavailable: return "无信号"
        }
    }

    /// 0...3 bar count for compact Wi-Fi signal indicators.
    public var signalBars: Int {
        switch self {
        case .excellent: return 3
        case .good: return 3
        case .fair: return 2
        case .weak: return 1
        case .unavailable: return 0
        }
    }

    public static func from(rssi: Int?) -> WiFiSignalQuality {
        guard let rssi, rssi < 0 else { return .unavailable }
        switch rssi {
        case (-55)...(-1): return .excellent
        case (-67)...(-56): return .good
        case (-77)...(-68): return .fair
        default: return .weak
        }
    }
}

public enum WiFiSecurityKind: String, Codable, Hashable, Sendable {
    case open
    case wep
    case wpaPersonal
    case wpa2Personal
    case wpa3Personal
    case wpa2Wpa3Transition
    case enterprise
    case unknown

    public var displayTitle: String {
        switch self {
        case .open: return "开放网络"
        case .wep: return "WEP"
        case .wpaPersonal: return "WPA 个人"
        case .wpa2Personal: return "WPA2 个人"
        case .wpa3Personal: return "WPA3 个人"
        case .wpa2Wpa3Transition: return "WPA2/WPA3"
        case .enterprise: return "企业认证 (802.1X)"
        case .unknown: return "未知加密"
        }
    }

    public var requiresPassword: Bool {
        switch self {
        case .open, .unknown: return false
        case .wep, .wpaPersonal, .wpa2Personal, .wpa3Personal, .wpa2Wpa3Transition, .enterprise:
            return true
        }
    }

    public var isEnterprise: Bool { self == .enterprise }
}

public struct WiFiStatusSnapshot: Codable, Hashable, Sendable {
    public var interfaceName: String
    public var isPowerOn: Bool
    public var isConnected: Bool
    public var ssid: String?
    public var bssid: String?
    public var rssi: Int?
    public var noise: Int?
    public var transmitRateMbps: Double?
    public var phyMode: String?
    public var channelNumber: Int?
    public var channelBand: WiFiChannelBand
    public var channelWidthMHz: Int?
    public var security: WiFiSecurityKind
    public var countryCode: String?
    public var savedSSIDs: [String]
    public var locationAuthorization: WiFiLocationAuthorization
    public var updatedAt: Date

    public init(
        interfaceName: String = "en0",
        isPowerOn: Bool = false,
        isConnected: Bool = false,
        ssid: String? = nil,
        bssid: String? = nil,
        rssi: Int? = nil,
        noise: Int? = nil,
        transmitRateMbps: Double? = nil,
        phyMode: String? = nil,
        channelNumber: Int? = nil,
        channelBand: WiFiChannelBand = .unknown,
        channelWidthMHz: Int? = nil,
        security: WiFiSecurityKind = .unknown,
        countryCode: String? = nil,
        savedSSIDs: [String] = [],
        locationAuthorization: WiFiLocationAuthorization = .notDetermined,
        updatedAt: Date = Date()
    ) {
        self.interfaceName = interfaceName
        self.isPowerOn = isPowerOn
        self.isConnected = isConnected
        self.ssid = ssid
        self.bssid = bssid
        self.rssi = rssi
        self.noise = noise
        self.transmitRateMbps = transmitRateMbps
        self.phyMode = phyMode
        self.channelNumber = channelNumber
        self.channelBand = channelBand
        self.channelWidthMHz = channelWidthMHz
        self.security = security
        self.countryCode = countryCode
        self.savedSSIDs = savedSSIDs
        self.locationAuthorization = locationAuthorization
        self.updatedAt = updatedAt
    }

    public var snr: Int? {
        guard let rssi, let noise, rssi < 0, noise < 0 else { return nil }
        return rssi - noise
    }

    public var signalQuality: WiFiSignalQuality {
        isConnected ? WiFiSignalQuality.from(rssi: rssi) : .unavailable
    }

    public var channelSummary: String? {
        guard let channelNumber, channelNumber > 0 else { return nil }
        var parts: [String] = ["Ch \(channelNumber)"]
        if channelBand != .unknown {
            parts.append(channelBand.rawValue)
        }
        if let width = channelWidthMHz, width > 0 {
            parts.append("\(width) MHz")
        }
        return parts.joined(separator: " · ")
    }

    public var formattedTransmitRate: String? {
        guard let rate = transmitRateMbps, rate > 0 else { return nil }
        if rate.rounded() == rate {
            return "\(Int(rate)) Mbps"
        }
        return String(format: "%.1f Mbps", rate)
    }

    public var isSSIDRedactedByLocationPrivacy: Bool {
        isConnected && (ssid == nil || ssid?.isEmpty == true) && !locationAuthorization.isAuthorized
    }
}

public struct WiFiNetworkSummary: Identifiable, Codable, Hashable, Sendable {
    public var id: String { ssid }
    public var ssid: String
    public var bestBSSID: String?
    public var rssi: Int
    public var noise: Int?
    public var channelNumber: Int?
    public var channelBand: WiFiChannelBand
    public var channelWidthMHz: Int?
    public var security: WiFiSecurityKind
    public var isSaved: Bool
    public var isCurrent: Bool
    public var apCount: Int

    public init(
        ssid: String,
        bestBSSID: String? = nil,
        rssi: Int,
        noise: Int? = nil,
        channelNumber: Int? = nil,
        channelBand: WiFiChannelBand = .unknown,
        channelWidthMHz: Int? = nil,
        security: WiFiSecurityKind = .unknown,
        isSaved: Bool = false,
        isCurrent: Bool = false,
        apCount: Int = 1
    ) {
        self.ssid = ssid
        self.bestBSSID = bestBSSID
        self.rssi = rssi
        self.noise = noise
        self.channelNumber = channelNumber
        self.channelBand = channelBand
        self.channelWidthMHz = channelWidthMHz
        self.security = security
        self.isSaved = isSaved
        self.isCurrent = isCurrent
        self.apCount = max(1, apCount)
    }

    public var signalQuality: WiFiSignalQuality {
        WiFiSignalQuality.from(rssi: rssi)
    }
}

public enum WiFiServiceError: LocalizedError, Sendable, Equatable {
    case interfaceUnavailable
    case wifiPoweredOff
    case networkNotFound(String)
    case passwordRequired(String)
    case enterpriseUnsupportedInApp(String)
    case associationFailed(String)
    case scanFailed(String)
    case powerToggleFailed(String)

    public var errorDescription: String? {
        switch self {
        case .interfaceUnavailable:
            return "未检测到可用的 macOS Wi-Fi 网卡"
        case .wifiPoweredOff:
            return "Wi-Fi 当前已关闭，请先开启 Wi-Fi"
        case .networkNotFound(let ssid):
            return "未在附近扫描到 Wi-Fi 网络「\(ssid)」"
        case .passwordRequired(let ssid):
            return "连接「\(ssid)」需要输入 Wi-Fi 密码"
        case .enterpriseUnsupportedInApp(let ssid):
            return "「\(ssid)」为企业 802.1X 网络，请先在系统设置中首次连接保存后再切回 NetSet 切换"
        case .associationFailed(let reason):
            return "切换 Wi-Fi 失败：\(reason)"
        case .scanFailed(let reason):
            return "扫描附近 Wi-Fi 失败：\(reason)"
        case .powerToggleFailed(let reason):
            return "切换 Wi-Fi 电源状态失败：\(reason)"
        }
    }
}
