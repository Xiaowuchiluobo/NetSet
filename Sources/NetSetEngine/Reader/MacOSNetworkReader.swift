import Foundation
import os
import NetSetCore

public protocol NetworkSystemReading: Sendable {
    func readInterfaces() async throws -> [NetworkInterface]
    func readLocations() async throws -> (locations: [NetworkLocation], activeLocationID: String?)
    func readRoutes() async throws -> [RouteEntry]
}

public struct MacOSNetworkReader: NetworkSystemReading {
    private static let processQueue = DispatchQueue(
        label: "com.netset.reader.process",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private struct CommandOutput: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private struct ServiceDetails: Sendable {
        let index: Int
        let info: ParsedServiceIPv4Info?
        let dnsServers: [String]
    }

    public init() {}

    public func readInterfaces() async throws -> [NetworkInterface] {
        async let serviceOrderResult = runCommand(
            executable: "/usr/sbin/networksetup",
            arguments: ["-listnetworkserviceorder"],
            allowFailure: false
        )
        async let hardwarePortsResult = runCommand(
            executable: "/usr/sbin/networksetup",
            arguments: ["-listallhardwareports"],
            allowFailure: false
        )
        async let ifconfigResult = runCommand(
            executable: "/sbin/ifconfig",
            arguments: ["-a"],
            allowFailure: false
        )

        let (serviceOrderOut, hardwarePortsOut, ifconfigOut) = try await (
            serviceOrderResult,
            hardwarePortsResult,
            ifconfigResult
        )

        let services = MacOSCommandParsers.parseNetworkServiceOrder(serviceOrderOut.stdout)
        let hardwarePorts = MacOSCommandParsers.parseHardwarePorts(hardwarePortsOut.stdout)
        let ifconfigMap = MacOSCommandParsers.parseIfconfig(ifconfigOut.stdout)

        let detailsByIndex = await withTaskGroup(of: ServiceDetails.self) { group in
            for (index, service) in services.enumerated() {
                group.addTask {
                    async let infoOut = try? Self.runCommand(
                        executable: "/usr/sbin/networksetup",
                        arguments: ["-getinfo", service.serviceName],
                        allowFailure: true
                    )
                    async let dnsOut = try? Self.runCommand(
                        executable: "/usr/sbin/networksetup",
                        arguments: ["-getdnsservers", service.serviceName],
                        allowFailure: true
                    )

                    let resolvedInfo = await infoOut
                    let resolvedDNS = await dnsOut

                    let parsedInfo: ParsedServiceIPv4Info?
                    if let resolvedInfo, resolvedInfo.exitCode == 0 {
                        parsedInfo = MacOSCommandParsers.parseNetworkSetupGetInfo(resolvedInfo.stdout)
                    } else {
                        parsedInfo = nil
                    }

                    let parsedDNS: [String]
                    if let resolvedDNS, resolvedDNS.exitCode == 0 {
                        parsedDNS = MacOSCommandParsers.parseDNSServers(resolvedDNS.stdout)
                    } else {
                        parsedDNS = []
                    }

                    return ServiceDetails(
                        index: index,
                        info: parsedInfo,
                        dnsServers: parsedDNS
                    )
                }
            }

            var map: [Int: ServiceDetails] = [:]
            for await detail in group {
                map[detail.index] = detail
            }
            return map
        }

        var interfaces: [NetworkInterface] = []
        var usedIDs = Set<String>()
        var coveredDevices = Set<String>()
        var maxOrder = 0

        for (index, service) in services.enumerated() {
            maxOrder = max(maxOrder, service.order)

            let bsdName = service.device ?? ""
            if !bsdName.isEmpty {
                coveredDevices.insert(bsdName)
            }

            let baseID: String
            if let device = service.device, !device.isEmpty {
                baseID = device
            } else {
                baseID = "svc:\(service.serviceName)"
            }
            let uniqueID: String
            if usedIDs.insert(baseID).inserted {
                uniqueID = baseID
            } else {
                let fallback = "\(baseID)#\(service.order)"
                usedIDs.insert(fallback)
                uniqueID = fallback
            }

            let hwPort = bsdName.isEmpty ? nil : hardwarePorts[bsdName]
            let ifInfo = bsdName.isEmpty ? nil : ifconfigMap[bsdName]
            let detail = detailsByIndex[index]
            let getInfo = detail?.info
            let dnsServers = detail?.dnsServers ?? []

            let resolvedPortForClass = hwPort?.hardwarePort ?? service.hardwarePort
            let kind = Self.classifyInterfaceKind(
                bsdName: bsdName,
                hardwarePort: resolvedPortForClass,
                serviceName: service.serviceName
            )

            let hardwarePortName: String
            if kind == .virtual && (service.hardwarePort.contains(".") || service.hardwarePort.isEmpty) {
                hardwarePortName = service.serviceName
            } else {
                hardwarePortName = hwPort?.hardwarePort ?? (
                    service.hardwarePort.isEmpty ? service.serviceName : service.hardwarePort
                )
            }

            let macAddress = hwPort?.macAddress ?? getInfo?.macAddress ?? ifInfo?.macAddress ?? "—"

            let addresses = Self.mergeIPv4Addresses(
                ifconfigAddresses: ifInfo?.ipv4Addresses ?? [],
                getInfo: getInfo
            )

            let ipv4Mode: IPv4Mode
            if !service.isEnabled {
                ipv4Mode = .disabled
            } else {
                ipv4Mode = getInfo?.mode ?? (addresses.isEmpty ? .dhcp : .staticManual)
            }

            let linkStatus: LinkStatus
            if !service.isEnabled {
                linkStatus = .disabled
            } else if ifInfo?.isActive == true {
                linkStatus = .connected
            } else if kind == .virtual && ifInfo?.isUp == true && ifInfo?.isRunning == true && !addresses.isEmpty {
                linkStatus = .connected
            } else {
                linkStatus = .disconnected
            }

            interfaces.append(
                NetworkInterface(
                    id: uniqueID,
                    bsdName: bsdName,
                    hardwarePortName: hardwarePortName,
                    customAlias: nil,
                    macAddress: macAddress,
                    kind: kind,
                    linkStatus: linkStatus,
                    linkSpeed: ifInfo?.linkSpeed,
                    mtu: ifInfo?.mtu ?? 1500,
                    serviceOrder: service.order,
                    isEnabled: service.isEnabled,
                    ipv4: IPv4Configuration(
                        mode: ipv4Mode,
                        addresses: addresses,
                        router: getInfo?.router,
                        dnsServers: dnsServers
                    ),
                    activeProfileID: nil,
                    serviceName: service.serviceName,
                    isHardwarePresent: ifInfo != nil
                )
            )
        }

        let extraUtunNames = ifconfigMap.keys
            .filter { name in
                name.hasPrefix("utun") &&
                    !coveredDevices.contains(name) &&
                    !usedIDs.contains(name) &&
                    !Self.isSkippedOrphanInterface(name)
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        for name in extraUtunNames {
            guard let ifInfo = ifconfigMap[name],
                  ifInfo.isUp,
                  ifInfo.isRunning,
                  !ifInfo.ipv4Addresses.isEmpty else {
                continue
            }

            maxOrder += 1
            usedIDs.insert(name)
            let addresses = Self.mergeIPv4Addresses(
                ifconfigAddresses: ifInfo.ipv4Addresses,
                getInfo: nil
            )

            interfaces.append(
                NetworkInterface(
                    id: name,
                    bsdName: name,
                    hardwarePortName: "\(name) (系统隧道)",
                    customAlias: nil,
                    macAddress: ifInfo.macAddress ?? "—",
                    kind: .virtual,
                    linkStatus: .connected,
                    linkSpeed: ifInfo.linkSpeed,
                    mtu: ifInfo.mtu,
                    serviceOrder: maxOrder,
                    isEnabled: true,
                    ipv4: IPv4Configuration(
                        mode: .staticManual,
                        addresses: addresses,
                        router: nil,
                        dnsServers: []
                    ),
                    activeProfileID: nil,
                    serviceName: nil,
                    isHardwarePresent: true
                )
            )
        }

        return interfaces.sorted { $0.serviceOrder < $1.serviceOrder }
    }

    public func readLocations() async throws -> (locations: [NetworkLocation], activeLocationID: String?) {
        let output = try await runCommand(
            executable: "/usr/sbin/scselect",
            arguments: [],
            allowFailure: false
        )
        let locations = MacOSCommandParsers.parseScselectLocations(output.stdout)
        let activeLocationID = locations.first(where: \.isActive)?.id
        return (locations: locations, activeLocationID: activeLocationID)
    }

    public func readRoutes() async throws -> [RouteEntry] {
        async let inetResult = runCommand(
            executable: "/usr/sbin/netstat",
            arguments: ["-rn", "-f", "inet"],
            allowFailure: false
        )
        async let inet6Result = runCommand(
            executable: "/usr/sbin/netstat",
            arguments: ["-rn", "-f", "inet6"],
            allowFailure: false
        )

        let (inetOut, inet6Out) = try await (inetResult, inet6Result)
        let ipv4Routes = MacOSCommandParsers.parseNetstatRoutes(inetOut.stdout, version: .ipv4)
        let ipv6Routes = MacOSCommandParsers.parseNetstatRoutes(inet6Out.stdout, version: .ipv6)
        return ipv4Routes + ipv6Routes
    }

    static func classifyInterfaceKind(
        bsdName: String,
        hardwarePort: String,
        serviceName: String
    ) -> InterfaceKind {
        let lowerPort = hardwarePort.lowercased()
        let lowerService = serviceName.lowercased()
        let combined = "\(lowerPort) \(lowerService)"

        if combined.contains("thunderbolt bridge") {
            return .thunderboltBridge
        }
        if combined.contains("wi-fi") || combined.contains("airport") {
            return .wifi
        }

        let virtualDevicePrefixes = [
            "utun", "bridge", "awdl", "llw", "lo", "gif", "stf", "anpi", "ap", "ppp", "ipsec"
        ]
        if bsdName.isEmpty ||
            virtualDevicePrefixes.contains(where: { bsdName.hasPrefix($0) }) ||
            lowerPort.contains("com.") ||
            combined.contains("vpn") ||
            combined.contains("wireguard") ||
            combined.contains("tailscale") ||
            combined.contains("zerotier") ||
            combined.contains("trustaccess") {
            return .virtual
        }

        if combined.contains("iphone") || combined.contains("ipad") {
            return .other
        }

        let externalTokens = [
            "usb", "ax88", "lan", "ethernet adapter", "rtl", "asix", "realtek",
            "belkin", "anker", "ugreen", "dock", "dongle", "10/100/1000",
            "2.5g", "5g", "gigabit", "thunderbolt ethernet"
        ]
        if externalTokens.contains(where: { combined.contains($0) }) {
            return .externalEthernet
        }

        if combined.contains("ethernet") {
            return .builtInEthernet
        }

        return .other
    }

    private static func isSkippedOrphanInterface(_ bsdName: String) -> Bool {
        let skippedPrefixes = [
            "lo", "gif", "stf", "ap", "awdl", "llw", "anpi", "XHC", "VHC", "iptap", "pktap"
        ]
        return skippedPrefixes.contains(where: { bsdName.hasPrefix($0) })
    }

    private static func mergeIPv4Addresses(
        ifconfigAddresses: [ParsedIfconfigIPv4],
        getInfo: ParsedServiceIPv4Info?
    ) -> [IPv4AddressEntry] {
        if !ifconfigAddresses.isEmpty {
            var deduplicated: [ParsedIfconfigIPv4] = []
            var seen = Set<String>()
            for entry in ifconfigAddresses where seen.insert(entry.address).inserted {
                deduplicated.append(entry)
            }

            let primaryIP = getInfo?.ipAddress
            if let primaryIP, let primaryIdx = deduplicated.firstIndex(where: { $0.address == primaryIP }) {
                var ordered: [IPv4AddressEntry] = []
                let primary = deduplicated[primaryIdx]
                ordered.append(
                    IPv4AddressEntry(
                        address: primary.address,
                        subnetMask: primary.subnetMask,
                        label: "",
                        isPrimary: true
                    )
                )
                for (index, item) in deduplicated.enumerated() where index != primaryIdx {
                    ordered.append(
                        IPv4AddressEntry(
                            address: item.address,
                            subnetMask: item.subnetMask,
                            label: "",
                            isPrimary: false
                        )
                    )
                }
                return ordered
            }

            return deduplicated.enumerated().map { index, item in
                IPv4AddressEntry(
                    address: item.address,
                    subnetMask: item.subnetMask,
                    label: "",
                    isPrimary: index == 0
                )
            }
        }

        if let ip = getInfo?.ipAddress, IPv4Validation.isValidIPv4(ip) {
            return [
                IPv4AddressEntry(
                    address: ip,
                    subnetMask: getInfo?.subnetMask ?? "255.255.255.0",
                    label: "",
                    isPrimary: true
                )
            ]
        }

        return []
    }

    private func runCommand(
        executable: String,
        arguments: [String],
        allowFailure: Bool
    ) async throws -> CommandOutput {
        try await Self.runCommand(executable: executable, arguments: arguments, allowFailure: allowFailure)
    }

    private static func runCommand(
        executable: String,
        arguments: [String],
        allowFailure: Bool
    ) async throws -> CommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            processQueue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    try? outPipe.fileHandleForReading.close()
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForWriting.close()
                    continuation.resume(
                        throwing: NetworkServiceError.operationFailed(
                            "无法执行 \(executable): \(error.localizedDescription)"
                        )
                    )
                    return
                }

                // Close parent-side write descriptors so readDataToEndOfFile() observes EOF cleanly.
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()

                let outDataBox = OSAllocatedUnfairLock(initialState: Data())
                let errDataBox = OSAllocatedUnfairLock(initialState: Data())
                let drainGroup = DispatchGroup()

                drainGroup.enter()
                processQueue.async {
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    try? outPipe.fileHandleForReading.close()
                    outDataBox.withLock { $0 = data }
                    drainGroup.leave()
                }

                drainGroup.enter()
                processQueue.async {
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    try? errPipe.fileHandleForReading.close()
                    errDataBox.withLock { $0 = data }
                    drainGroup.leave()
                }

                process.waitUntilExit()
                drainGroup.wait()

                let outData = outDataBox.withLock { $0 }
                let errData = errDataBox.withLock { $0 }
                let stdout = String(decoding: outData, as: UTF8.self)
                let stderr = String(decoding: errData, as: UTF8.self)
                let exitCode = process.terminationStatus

                if !allowFailure &&
                    exitCode != 0 &&
                    stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let reason = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    let details = reason.isEmpty ? "exit code \(exitCode)" : reason
                    continuation.resume(
                        throwing: NetworkServiceError.operationFailed(
                            "命令失败 \(executable) \(arguments.joined(separator: " ")): \(details)"
                        )
                    )
                    return
                }

                continuation.resume(
                    returning: CommandOutput(stdout: stdout, stderr: stderr, exitCode: exitCode)
                )
            }
        }
    }
}
