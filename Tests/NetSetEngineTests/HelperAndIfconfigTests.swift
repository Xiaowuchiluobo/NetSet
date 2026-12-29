import Darwin
import Foundation
import XCTest

@testable import NetSetCore
@testable import NetSetEngine

final class HelperAndIfconfigTests: XCTestCase {

    // MARK: - Helpers

    private final class CallRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var recordedBatches: [[PrivilegedOperation]] = []
        private var recordedScripts: [String] = []

        func recordBatch(_ batch: [PrivilegedOperation]) {
            lock.withLock { recordedBatches.append(batch) }
        }

        func recordScript(_ script: String) {
            lock.withLock { recordedScripts.append(script) }
        }

        var batches: [[PrivilegedOperation]] {
            lock.withLock { recordedBatches }
        }

        var scripts: [String] {
            lock.withLock { recordedScripts }
        }
    }

    private final class FakeHelperManager: HelperManaging, @unchecked Sendable {
        private let lock = NSLock()
        private var currentStatus: HelperDaemonStatus
        private(set) var installCallCount = 0
        private(set) var uninstallCallCount = 0

        init(status: HelperDaemonStatus) {
            self.currentStatus = status
        }

        func status() async -> HelperDaemonStatus {
            lock.withLock { currentStatus }
        }

        func install() async throws {
            lock.withLock {
                installCallCount += 1
                currentStatus = .running(version: HelperConstants.version)
            }
        }

        func uninstall() async throws {
            lock.withLock {
                uninstallCallCount += 1
                currentStatus = .notInstalled
            }
        }

        var counts: (install: Int, uninstall: Int) {
            lock.withLock { (installCallCount, uninstallCallCount) }
        }
    }

    private final class StubReader: NetworkSystemReading, @unchecked Sendable {
        func readInterfaces() async throws -> [NetworkInterface] { [] }
        func readLocations() async throws -> (locations: [NetworkLocation], activeLocationID: String?) { ([], nil) }
        func readRoutes() async throws -> [RouteEntry] { [] }
    }

    private final class StubMonitor: NetworkChangeMonitoring, @unchecked Sendable {
        func events() -> AsyncStream<Void> {
            AsyncStream { $0.finish() }
        }
    }

    private func makeShortSocketPath() -> String {
        let shortID = UUID().uuidString.prefix(8)
        return "/tmp/ns-\(shortID).sock"
    }

    // MARK: - ifconfig /8 Regression & All 11 Process Invocations

    func testIfconfigAliasRegressionUsesExplicitInetAndNetmaskKeywords() throws {
        let addOp = PrivilegedOperation.addAliasIP(bsdName: "en7", ip: "1.1.1.1", mask: "255.255.255.0")
        let addInvocations = try PrivilegedCommandBuilder.buildProcessInvocations(for: addOp)
        XCTAssertEqual(addInvocations, [
            PrivilegedProcessInvocation(
                executable: "/sbin/ifconfig",
                arguments: ["en7", "inet", "1.1.1.1", "netmask", "255.255.255.0", "alias"],
                ignoreFailure: false
            )
        ])
        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildCommands(for: addOp),
            ["/sbin/ifconfig en7 inet 1.1.1.1 netmask 255.255.255.0 alias"]
        )

        let removeOp = PrivilegedOperation.removeAliasIP(bsdName: "en7", ip: "1.1.1.1")
        let removeInvocations = try PrivilegedCommandBuilder.buildProcessInvocations(for: removeOp)
        XCTAssertEqual(removeInvocations, [
            PrivilegedProcessInvocation(
                executable: "/sbin/ifconfig",
                arguments: ["en7", "inet", "1.1.1.1", "-alias"],
                ignoreFailure: true
            )
        ])
        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildCommands(for: removeOp),
            ["{ /sbin/ifconfig en7 inet 1.1.1.1 -alias 2>/dev/null || true; }"]
        )
    }

    func testBuildProcessInvocationsCoversAllElevenOperations() throws {
        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(
                for: .setStaticPrimaryIP(
                    bsdName: "en7",
                    serviceName: "USB LAN",
                    ip: "192.168.10.2",
                    mask: "255.255.255.0",
                    router: "192.168.10.1",
                    dns: ["8.8.8.8"]
                )
            ),
            [
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-setmanual", "USB LAN", "192.168.10.2", "255.255.255.0", "192.168.10.1"]
                ),
                PrivilegedProcessInvocation(
                    executable: "/usr/sbin/networksetup",
                    arguments: ["-setdnsservers", "USB LAN", "8.8.8.8"]
                )
            ]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .setDHCP(bsdName: "en7", serviceName: "USB LAN")),
            [PrivilegedProcessInvocation(executable: "/usr/sbin/networksetup", arguments: ["-setdhcp", "USB LAN"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .addAliasIP(bsdName: "en7", ip: "10.0.0.2", mask: "255.255.255.0")),
            [PrivilegedProcessInvocation(executable: "/sbin/ifconfig", arguments: ["en7", "inet", "10.0.0.2", "netmask", "255.255.255.0", "alias"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .removeAliasIP(bsdName: "en7", ip: "10.0.0.2")),
            [PrivilegedProcessInvocation(executable: "/sbin/ifconfig", arguments: ["en7", "inet", "10.0.0.2", "-alias"], ignoreFailure: true)]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .setInterfaceEnabled(bsdName: "en7", serviceName: "USB LAN", enabled: false)),
            [PrivilegedProcessInvocation(executable: "/usr/sbin/networksetup", arguments: ["-setnetworkserviceenabled", "USB LAN", "off"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .switchLocation(name: "Lab Bench")),
            [PrivilegedProcessInvocation(executable: "/usr/sbin/networksetup", arguments: ["-switchtolocation", "Lab Bench"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .createLocation(name: "Lab Bench")),
            [PrivilegedProcessInvocation(executable: "/usr/sbin/networksetup", arguments: ["-createlocation", "Lab Bench", "populate"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .deleteLocation(name: "Lab Bench")),
            [PrivilegedProcessInvocation(executable: "/usr/sbin/networksetup", arguments: ["-deletelocation", "Lab Bench"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .addRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil)),
            [PrivilegedProcessInvocation(executable: "/sbin/route", arguments: ["-n", "add", "-net", "10.20.0.0/16", "10.10.1.1"])]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .deleteRoute(destinationCIDR: "172.16.0.0/16", gateway: nil, interfaceName: "en7")),
            [PrivilegedProcessInvocation(executable: "/sbin/route", arguments: ["-n", "delete", "-net", "172.16.0.0/16", "-interface", "en7"], ignoreFailure: true)]
        )

        XCTAssertEqual(
            try PrivilegedCommandBuilder.buildProcessInvocations(for: .reorderServices(serviceNames: ["Wi-Fi", "USB LAN"])),
            [PrivilegedProcessInvocation(executable: "/usr/sbin/networksetup", arguments: ["-ordernetworkservices", "Wi-Fi", "USB LAN"])]
        )
    }

    // MARK: - LaunchDaemon Plist

    func testBuildLaunchDaemonPlistProducesValidXML() throws {
        let plistXML = HelperInstaller.buildLaunchDaemonPlist(
            binaryPath: HelperConstants.installedBinaryPath,
            socketPath: HelperConstants.socketPath,
            allowedUID: 501,
            allowedBundleID: HelperConstants.expectedClientBundleID
        )
        let data = try XCTUnwrap(plistXML.data(using: .utf8))
        var format = PropertyListSerialization.PropertyListFormat.xml
        let raw = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        let dict = try XCTUnwrap(raw as? [String: Any])

        XCTAssertEqual(format, .xml)
        XCTAssertEqual(dict["Label"] as? String, HelperConstants.label)
        XCTAssertEqual(
            dict["ProgramArguments"] as? [String],
            [
                HelperConstants.installedBinaryPath,
                "--socket",
                HelperConstants.socketPath,
                "--allowed-uid",
                "501",
                "--allowed-bundle-id",
                HelperConstants.expectedClientBundleID
            ]
        )
        XCTAssertEqual(dict["RunAtLoad"] as? Bool, true)
        XCTAssertEqual(dict["KeepAlive"] as? Bool, true)
        XCTAssertEqual(dict["StandardOutPath"] as? String, "/var/log/com.netset.helper.log")
        XCTAssertEqual(dict["StandardErrorPath"] as? String, "/var/log/com.netset.helper.log")
    }

    // MARK: - UnixSocketServer & HelperClient Roundtrip

    func testUnixSocketServerAndHelperClientRoundtripAndErrors() async throws {
        let socketPath = makeShortSocketPath()
        let recorder = CallRecorder()

        let server = UnixSocketServer(
            socketPath: socketPath,
            allowedUID: Darwin.getuid(),
            allowedBundleID: nil,
            verifyBundleID: false,
            handler: { request in
                switch request {
                case .ping:
                    return .pong(version: HelperConstants.version)
                case .execute(let operations):
                    recorder.recordBatch(operations)
                    if operations.count == 2 {
                        return .error(message: "simulated helper failure")
                    }
                    return .ok
                }
            }
        )
        try server.start()
        defer { server.stop() }

        let client = HelperClient(socketPath: socketPath, expectedVersion: HelperConstants.version)
        let status = await client.status()
        XCTAssertEqual(status, .running(version: HelperConstants.version))
        XCTAssertTrue(status.isReady)

        let okOp: [PrivilegedOperation] = [.addAliasIP(bsdName: "en7", ip: "1.1.1.1", mask: "255.255.255.0")]
        try await client.execute(batch: okOp)
        XCTAssertEqual(recorder.batches, [okOp])

        let failOps: [PrivilegedOperation] = [
            .addAliasIP(bsdName: "en7", ip: "1.1.1.1", mask: "255.255.255.0"),
            .removeAliasIP(bsdName: "en7", ip: "1.1.1.1")
        ]
        do {
            try await client.execute(batch: failOps)
            XCTFail("Expected helper error to propagate")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .operationFailed("simulated helper failure"))
        }
    }

    func testUnixSocketServerRejectsMismatchedUID() async throws {
        let socketPath = makeShortSocketPath()
        let wrongUID = Darwin.getuid() &+ 1

        let server = UnixSocketServer(
            socketPath: socketPath,
            allowedUID: wrongUID,
            allowedBundleID: nil,
            verifyBundleID: false,
            handler: { _ in .pong(version: HelperConstants.version) }
        )
        try server.start()
        defer { server.stop() }

        let client = HelperClient(socketPath: socketPath, expectedVersion: HelperConstants.version)
        let status = await client.status()
        XCTAssertEqual(status, .unavailable(reason: "Unauthorized UID"))
        XCTAssertFalse(status.isReady)
    }

    func testHelperClientDetectsNeedsUpdateWhenVersionDiffers() async throws {
        let socketPath = makeShortSocketPath()
        let server = UnixSocketServer(
            socketPath: socketPath,
            allowedUID: Darwin.getuid(),
            allowedBundleID: nil,
            verifyBundleID: false,
            handler: { _ in .pong(version: "0.9.0") }
        )
        try server.start()
        defer { server.stop() }

        let client = HelperClient(socketPath: socketPath, expectedVersion: "1.0.0")
        let status = await client.status()
        XCTAssertEqual(status, .needsUpdate(installedVersion: "0.9.0", bundledVersion: "1.0.0"))
        XCTAssertFalse(status.isReady)

        // When needsUpdate, AutoPrivilegedExecutor must fall back instead of calling the stale helper.
        let fallbackRecorder = CallRecorder()
        let fallback = AdminScriptExecutor { script in
            fallbackRecorder.recordScript(script)
            return CommandExecutionResult(exitCode: 0, stdout: "", stderr: "")
        }
        let auto = AutoPrivilegedExecutor(helperClient: client, fallbackExecutor: fallback)
        try await auto.execute(batch: [.addAliasIP(bsdName: "en7", ip: "1.1.1.1", mask: "255.255.255.0")])
        XCTAssertEqual(fallbackRecorder.scripts, ["/sbin/ifconfig en7 inet 1.1.1.1 netmask 255.255.255.0 alias"])
    }

    // MARK: - AutoPrivilegedExecutor Routing

    func testAutoPrivilegedExecutorRoutesToHelperOrFallback() async throws {
        let socketPath = makeShortSocketPath()
        let helperRecorder = CallRecorder()
        let fallbackRecorder = CallRecorder()

        let server = UnixSocketServer(
            socketPath: socketPath,
            allowedUID: Darwin.getuid(),
            allowedBundleID: nil,
            verifyBundleID: false,
            handler: { request in
                switch request {
                case .ping:
                    return .pong(version: HelperConstants.version)
                case .execute(let operations):
                    helperRecorder.recordBatch(operations)
                    return .ok
                }
            }
        )
        try server.start()

        let fallback = AdminScriptExecutor { script in
            fallbackRecorder.recordScript(script)
            return CommandExecutionResult(exitCode: 0, stdout: "", stderr: "")
        }
        let runningExecutor = AutoPrivilegedExecutor(
            helperClient: HelperClient(socketPath: socketPath, expectedVersion: HelperConstants.version),
            fallbackExecutor: fallback
        )
        let batch: [PrivilegedOperation] = [.addAliasIP(bsdName: "en7", ip: "1.1.1.1", mask: "255.255.255.0")]

        try await runningExecutor.execute(batch: batch)
        XCTAssertEqual(helperRecorder.batches, [batch])
        XCTAssertTrue(fallbackRecorder.scripts.isEmpty, "Helper 就绪时不得回退到管理员弹窗")

        server.stop()

        let missingSocketExecutor = AutoPrivilegedExecutor(
            helperClient: HelperClient(socketPath: socketPath, expectedVersion: HelperConstants.version),
            fallbackExecutor: fallback
        )
        try await missingSocketExecutor.execute(batch: batch)
        XCTAssertEqual(fallbackRecorder.scripts, ["/sbin/ifconfig en7 inet 1.1.1.1 netmask 255.255.255.0 alias"])
    }

    // MARK: - HelperInstaller Uninstall & MacOSNetworkService Delegation

    func testHelperInstallerUninstallUsesSingleShellScript() async throws {
        let recorder = CallRecorder()
        let admin = AdminScriptExecutor { script in
            recorder.recordScript(script)
            return CommandExecutionResult(exitCode: 0, stdout: "", stderr: "")
        }
        let installer = HelperInstaller(
            helperClient: HelperClient(socketPath: makeShortSocketPath()),
            adminExecutor: admin
        )
        try await installer.uninstall()

        XCTAssertEqual(recorder.scripts.count, 1)
        let script = recorder.scripts[0]
        XCTAssertTrue(script.contains("/bin/launchctl bootout"))
        XCTAssertTrue(script.contains("system/com.netset.helper"))
        XCTAssertTrue(script.contains("/bin/rm -f"))
        XCTAssertTrue(script.contains(HelperConstants.launchDaemonPlistPath))
        XCTAssertTrue(script.contains(HelperConstants.installedBinaryPath))
        XCTAssertTrue(script.contains(HelperConstants.socketPath))
    }

    func testMacOSNetworkServiceExposesHelperStatusAndDelegatesInstallUninstall() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NetSetHelperServiceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let helperManager = FakeHelperManager(status: .notInstalled)
        let service = MacOSNetworkService(
            reader: StubReader(),
            executor: AdminScriptExecutor { _ in CommandExecutionResult(exitCode: 0, stdout: "", stderr: "") },
            store: NetSetConfigStore(fileURL: dir.appendingPathComponent("config.json")),
            monitor: StubMonitor(),
            helperManager: helperManager
        )

        let initial = try await service.fetchSnapshot()
        XCTAssertEqual(initial.helperStatus, .notInstalled)

        let installed = try await service.installPrivilegedHelper()
        XCTAssertEqual(installed.helperStatus, .running(version: HelperConstants.version))
        XCTAssertEqual(helperManager.counts.install, 1)

        let uninstalled = try await service.uninstallPrivilegedHelper()
        XCTAssertEqual(uninstalled.helperStatus, .notInstalled)
        XCTAssertEqual(helperManager.counts.uninstall, 1)
    }
}
