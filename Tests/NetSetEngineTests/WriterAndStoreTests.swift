import XCTest

@testable import NetSetCore
@testable import NetSetEngine

/// W1-B：PrivilegedCommandBuilder / AdminScriptExecutor / NetSetConfigStore 的行为与安全校验测试。
/// 全部走注入的 fake runner 与隔离的临时文件，绝不触发真实 osascript 或密码弹窗。
final class WriterAndStoreTests: XCTestCase {

    // MARK: - 工具

    /// 记录 runner 调用次数与收到的脚本，线程安全以便在 @Sendable 闭包中使用。
    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []

        func record(_ script: String) {
            lock.lock()
            calls.append(script)
            lock.unlock()
        }

        var recordedCalls: [String] {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }
    }

    private func makeSuccessfulRunner(counter: CallCounter) -> AdminScriptExecutor.ScriptRunner {
        { script in
            counter.record(script)
            return CommandExecutionResult(exitCode: 0, stdout: "", stderr: "")
        }
    }

    private func assertThrowsNetworkError(
        _ message: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ body: () throws -> Void
    ) {
        XCTAssertThrowsError(try body(), message, file: file, line: line) { error in
            XCTAssertTrue(error is NetworkServiceError, "期望 NetworkServiceError，实际：\(error)", file: file, line: line)
        }
    }

    private func makeTempConfigURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NetSetEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("config.json")
    }

    // MARK: - PrivilegedCommandBuilder：setStaticPrimaryIP

    func testSetStaticPrimaryIPWithoutRouterAndWithEmptyDNS() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .setStaticPrimaryIP(
            bsdName: "en7",
            serviceName: "USB 10/100/1000 LAN",
            ip: "192.168.50.10",
            mask: "255.255.255.0",
            router: nil,
            dns: []
        ))
        XCTAssertEqual(commands.count, 2)
        // 省略网关参数，直连调试时默认网关被清空、Wi-Fi 保持上网。
        XCTAssertEqual(commands[0], "/usr/sbin/networksetup -setmanual 'USB 10/100/1000 LAN' 192.168.50.10 255.255.255.0")
        XCTAssertEqual(commands[1], "/usr/sbin/networksetup -setdnsservers 'USB 10/100/1000 LAN' Empty")
    }

    func testSetStaticPrimaryIPWithRouterAndDNS() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .setStaticPrimaryIP(
            bsdName: "en7",
            serviceName: "USB LAN",
            ip: "192.168.50.10",
            mask: "255.255.255.0",
            router: "192.168.50.1",
            dns: ["8.8.8.8", "1.1.1.1"]
        ))
        XCTAssertEqual(commands[0], "/usr/sbin/networksetup -setmanual 'USB LAN' 192.168.50.10 255.255.255.0 192.168.50.1")
        XCTAssertEqual(commands[1], "/usr/sbin/networksetup -setdnsservers 'USB LAN' 8.8.8.8 1.1.1.1")
    }

    func testSetStaticPrimaryIPTreatsEmptyRouterStringAsAbsent() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .setStaticPrimaryIP(
            bsdName: "en7",
            serviceName: "USB LAN",
            ip: "10.10.10.5",
            mask: "255.255.255.0",
            router: "",
            dns: ["", "  ", "8.8.8.8"]
        ))
        XCTAssertEqual(commands[0], "/usr/sbin/networksetup -setmanual 'USB LAN' 10.10.10.5 255.255.255.0")
        XCTAssertEqual(commands[1], "/usr/sbin/networksetup -setdnsservers 'USB LAN' 8.8.8.8")
    }

    func testSetStaticPrimaryIPWithOnlyBlankDNSUsesEmpty() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .setStaticPrimaryIP(
            bsdName: "en7",
            serviceName: "USB LAN",
            ip: "10.10.10.5",
            mask: "255.255.255.0",
            router: nil,
            dns: ["", "   "]
        ))
        XCTAssertEqual(commands[1], "/usr/sbin/networksetup -setdnsservers 'USB LAN' Empty")
    }

    // MARK: - PrivilegedCommandBuilder：其余操作

    func testSetDHCP() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .setDHCP(bsdName: "en7", serviceName: "USB LAN"))
        XCTAssertEqual(commands, ["/usr/sbin/networksetup -setdhcp 'USB LAN'"])
    }

    func testAddAliasIP() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .addAliasIP(bsdName: "en7", ip: "10.10.10.5", mask: "255.255.255.0"))
        XCTAssertEqual(commands, ["/sbin/ifconfig en7 inet 10.10.10.5 netmask 255.255.255.0 alias"])
    }

    func testRemoveAliasIPNeverAborts() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .removeAliasIP(bsdName: "en7", ip: "10.10.10.5"))
        XCTAssertEqual(commands, ["{ /sbin/ifconfig en7 inet 10.10.10.5 -alias 2>/dev/null || true; }"])
    }

    func testSetInterfaceEnabledOnAndOff() throws {
        let on = try PrivilegedCommandBuilder.buildCommands(for: .setInterfaceEnabled(bsdName: "en7", serviceName: "Wi-Fi", enabled: true))
        let off = try PrivilegedCommandBuilder.buildCommands(for: .setInterfaceEnabled(bsdName: "en7", serviceName: "Wi-Fi", enabled: false))
        XCTAssertEqual(on, ["/usr/sbin/networksetup -setnetworkserviceenabled 'Wi-Fi' on"])
        XCTAssertEqual(off, ["/usr/sbin/networksetup -setnetworkserviceenabled 'Wi-Fi' off"])
    }

    func testLocationCommandsWithCJKSpacesAndSingleQuotes() throws {
        let switchCommand = try PrivilegedCommandBuilder.buildCommands(for: .switchLocation(name: "办公's 网络"))
        XCTAssertEqual(switchCommand, ["/usr/sbin/networksetup -switchtolocation '办公'\\''s 网络'"])

        let createCommand = try PrivilegedCommandBuilder.buildCommands(for: .createLocation(name: "未命名 2"))
        XCTAssertEqual(createCommand, ["/usr/sbin/networksetup -createlocation '未命名 2' populate"])

        let deleteCommand = try PrivilegedCommandBuilder.buildCommands(for: .deleteLocation(name: "机房离线调试"))
        XCTAssertEqual(deleteCommand, ["/usr/sbin/networksetup -deletelocation '机房离线调试'"])
    }

    func testAddRouteWithGateway() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .addRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil))
        XCTAssertEqual(commands, ["/sbin/route -n add -net 10.20.0.0/16 10.10.1.1"])
    }

    func testAddRouteViaInterfaceDirect() throws {
        let commands = try PrivilegedCommandBuilder.buildCommands(for: .addRoute(destinationCIDR: "172.16.8.0/24", gateway: nil, interfaceName: "en7"))
        XCTAssertEqual(commands, ["/sbin/route -n add -net 172.16.8.0/24 -interface en7"])
    }

    func testAddRouteWithoutGatewayOrInterfaceThrows() {
        assertThrowsNetworkError("缺少网关与网卡时应抛错") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .addRoute(destinationCIDR: "10.20.0.0/16", gateway: nil, interfaceName: nil))
        }
    }

    func testDeleteRouteMirrorsAddRouteAndNeverAborts() throws {
        let viaGateway = try PrivilegedCommandBuilder.buildCommands(for: .deleteRoute(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", interfaceName: nil))
        XCTAssertEqual(viaGateway, ["{ /sbin/route -n delete -net 10.20.0.0/16 10.10.1.1 2>/dev/null || true; }"])

        let viaInterface = try PrivilegedCommandBuilder.buildCommands(for: .deleteRoute(destinationCIDR: "172.16.8.0/24", gateway: nil, interfaceName: "en7"))
        XCTAssertEqual(viaInterface, ["{ /sbin/route -n delete -net 172.16.8.0/24 -interface en7 2>/dev/null || true; }"])
    }

    func testBuildReorderServicesCommand() throws {
        let command = try PrivilegedCommandBuilder.buildReorderServicesCommand(serviceNames: ["Wi-Fi", "USB LAN", "雷雳", "办公's"])
        XCTAssertEqual(command, "/usr/sbin/networksetup -ordernetworkservices 'Wi-Fi' 'USB LAN' '雷雳' '办公'\\''s'")
        let viaOperation = try PrivilegedCommandBuilder.buildCommands(for: .reorderServices(serviceNames: ["Wi-Fi", "AX88179A"]))
        XCTAssertEqual(viaOperation, ["/usr/sbin/networksetup -ordernetworkservices 'Wi-Fi' 'AX88179A'"])
        assertThrowsNetworkError("空列表应抛错") {
            _ = try PrivilegedCommandBuilder.buildReorderServicesCommand(serviceNames: [])
        }
    }

    func testBuildBatchShellScriptJoinsWithAndAnd() throws {
        let script = try PrivilegedCommandBuilder.buildBatchShellScript(for: [
            .setDHCP(bsdName: "en7", serviceName: "USB LAN"),
            .switchLocation(name: "机房离线调试"),
        ])
        XCTAssertEqual(
            script,
            "/usr/sbin/networksetup -setdhcp 'USB LAN' && /usr/sbin/networksetup -switchtolocation '机房离线调试'"
        )
    }

    func testEscapeForAppleScript() {
        XCTAssertEqual(PrivilegedCommandBuilder.escapeForAppleScript("he said \"go\" \\ now"), "he said \\\"go\\\" \\\\ now")
        XCTAssertEqual(PrivilegedCommandBuilder.escapeForAppleScript("plain"), "plain")
    }

    func testQuotePOSIX() {
        XCTAssertEqual(PrivilegedCommandBuilder.quotePOSIX("ab'cd"), "'ab'\\''cd'")
        XCTAssertEqual(PrivilegedCommandBuilder.quotePOSIX(""), "''")
    }

    // MARK: - PrivilegedCommandBuilder：安全拒绝

    func testRejectsInjectedBSDName() {
        assertThrowsNetworkError("网卡名注入分号命令应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .addAliasIP(bsdName: "en7; rm -rf /", ip: "10.0.0.5", mask: "255.255.255.0"))
        }
        assertThrowsNetworkError("网卡名含空格应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .setDHCP(bsdName: "en7 /tmp", serviceName: "USB LAN"))
        }
    }

    func testRejectsInjectedIPv4() {
        assertThrowsNetworkError("IP 注入分号命令应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .addAliasIP(bsdName: "en7", ip: "1.2.3.4; id", mask: "255.255.255.0"))
        }
        assertThrowsNetworkError("非法网关应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .setStaticPrimaryIP(
                bsdName: "en7", serviceName: "USB LAN", ip: "10.0.0.5", mask: "255.255.255.0", router: "8.8.8; rm", dns: []
            ))
        }
        assertThrowsNetworkError("非法 DNS 应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .setStaticPrimaryIP(
                bsdName: "en7", serviceName: "USB LAN", ip: "10.0.0.5", mask: "255.255.255.0", router: nil, dns: ["1.2.3.4; id"]
            ))
        }
    }

    func testRejectsNonContiguousSubnetMask() {
        assertThrowsNetworkError("非连续掩码应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .addAliasIP(bsdName: "en7", ip: "10.0.0.5", mask: "255.0.255.0"))
        }
    }

    func testRejectsInvalidCIDR() {
        assertThrowsNetworkError("前缀超 32 的 CIDR 应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .addRoute(destinationCIDR: "10.0.0.0/33", gateway: "10.10.1.1", interfaceName: nil))
        }
        assertThrowsNetworkError("缺前缀的 CIDR 应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .addRoute(destinationCIDR: "10.0.0.0/x", gateway: nil, interfaceName: "en7"))
        }
    }

    func testRejectsControlCharactersInServiceName() {
        assertThrowsNetworkError("换行注入应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .setDHCP(bsdName: "en7", serviceName: "bad\nname"))
        }
        assertThrowsNetworkError("NUL 注入应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .setDHCP(bsdName: "en7", serviceName: "bad\u{0}name"))
        }
        assertThrowsNetworkError("回车注入应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .switchLocation(name: "bad\rname"))
        }
        assertThrowsNetworkError("空服务名应被拒绝") {
            _ = try PrivilegedCommandBuilder.buildCommands(for: .setDHCP(bsdName: "en7", serviceName: "   "))
        }
    }

    // MARK: - AdminScriptExecutor（注入 fake runner）

    func testEmptyBatchSkipsRunner() async throws {
        let counter = CallCounter()
        let executor = AdminScriptExecutor(runner: makeSuccessfulRunner(counter: counter))
        try await executor.execute(batch: [])
        XCTAssertEqual(counter.recordedCalls.count, 0)
    }

    func testMultiOpBatchCallsRunnerExactlyOnce() async throws {
        let counter = CallCounter()
        let executor = AdminScriptExecutor(runner: makeSuccessfulRunner(counter: counter))
        try await executor.execute(batch: [
            .setDHCP(bsdName: "en7", serviceName: "USB LAN"),
            .switchLocation(name: "机房离线调试"),
        ])
        let calls = counter.recordedCalls
        XCTAssertEqual(calls.count, 1, "整批操作必须只触发一次授权")
        XCTAssertEqual(
            calls.first,
            "/usr/sbin/networksetup -setdhcp 'USB LAN' && /usr/sbin/networksetup -switchtolocation '机房离线调试'"
        )
        XCTAssertEqual(executor.mode, .adminPrompt)
    }

    func testAppleScriptWrapperEscapesQuotesAndBackslashes() {
        let appleScript = AdminScriptExecutor.makeAdministratorAppleScript(for: "echo \"hi\" | grep h")
        XCTAssertEqual(appleScript, "do shell script \"echo \\\"hi\\\" | grep h\" with administrator privileges")
    }

    func testCancellationMarkersMapToCancelledAuthorization() async throws {
        for stderr in [
            "script error: User canceled. (-128)",
            "execution error: -128",
            "用户已取消",
        ] {
            let executor = AdminScriptExecutor(runner: { _ in
                CommandExecutionResult(exitCode: 1, stdout: "", stderr: stderr)
            })
            do {
                try await executor.execute(batch: [.setDHCP(bsdName: "en7", serviceName: "USB LAN")])
                XCTFail("非零退出码必须抛错：\(stderr)")
            } catch let error as NetworkServiceError {
                XCTAssertEqual(error, .operationFailed("已取消管理员授权"), "stderr: \(stderr)")
            }
        }
    }

    func testGenericFailurePreservesStderrDetails() async throws {
        let executor = AdminScriptExecutor(runner: { _ in
            CommandExecutionResult(exitCode: 2, stdout: "", stderr: "networksetup: The service name was invalid.")
        })
        do {
            try await executor.execute(batch: [.setDHCP(bsdName: "en7", serviceName: "USB LAN")])
            XCTFail("非零退出码必须抛错")
        } catch let error as NetworkServiceError {
            guard case .operationFailed(let reason) = error else {
                return XCTFail("期望 operationFailed，实际：\(error)")
            }
            XCTAssertTrue(reason.contains("networksetup: The service name was invalid."))
            XCTAssertTrue(reason.contains("exitCode=2"))
        }
    }

    func testExecuteShellScriptRunsThroughRunner() async throws {
        let counter = CallCounter()
        let executor = AdminScriptExecutor(runner: makeSuccessfulRunner(counter: counter))
        try await executor.executeShellScript(try PrivilegedCommandBuilder.buildReorderServicesCommand(serviceNames: ["Wi-Fi", "USB LAN"]))
        XCTAssertEqual(counter.recordedCalls, ["/usr/sbin/networksetup -ordernetworkservices 'Wi-Fi' 'USB LAN'"])
    }

    // MARK: - NetSetConfigStore

    func testFirstLoadSeedsFourDefaultProfilesAndWritesFile() async throws {
        let fileURL = try makeTempConfigURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let store = NetSetConfigStore(fileURL: fileURL)
        let seeded = try await store.loadConfig()
        XCTAssertEqual(seeded.schemaVersion, 1)
        XCTAssertTrue(seeded.autoRestoreOnReplug)
        XCTAssertEqual(seeded.profiles.map(\.name), [
            "华为核心交换机",
            "产线 PLC 直连",
            "摄像头 / 嵌入式出厂",
            "机房带外 BMC / IPMI",
        ])

        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path), "首次加载应原子写出 config.json")
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(NetSetPersistedConfig.self, from: data)
        XCTAssertEqual(decoded, seeded)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"schemaVersion\""))

        // 同一文件的全新实例读取到相同内容（数据来自磁盘而非内存缓存）。
        let secondStore = NetSetConfigStore(fileURL: fileURL)
        let reloaded = try await secondStore.profiles()
        XCTAssertEqual(reloaded.count, 4)
    }

    func testProfileCreateUpdateDeletePersistsAcrossInstances() async throws {
        let fileURL = try makeTempConfigURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let store = NetSetConfigStore(fileURL: fileURL)
        let seeded = try await store.profiles()

        // 更新内置方案
        var updated = seeded[0]
        updated.notes = "更新后的备注"
        try await store.saveProfile(updated)

        // 新建方案
        let created = DeviceProfile(name: "测试新方案", category: "测试", accentColorName: "red")
        try await store.saveProfile(created)

        let secondStore = NetSetConfigStore(fileURL: fileURL)
        let reloaded = try await secondStore.profiles()
        XCTAssertEqual(reloaded.count, seeded.count + 1)
        XCTAssertTrue(reloaded.contains(where: { $0.id == updated.id && $0.notes == "更新后的备注" }))
        XCTAssertTrue(reloaded.contains(where: { $0.id == created.id && $0.name == "测试新方案" }))

        // 删除并落到第三个全新实例验证
        try await secondStore.deleteProfile(id: updated.id)
        let thirdStore = NetSetConfigStore(fileURL: fileURL)
        let afterDelete = try await thirdStore.profiles()
        XCTAssertEqual(afterDelete.count, seeded.count)
        XCTAssertFalse(afterDelete.contains(where: { $0.id == updated.id }))

        // 删除不存在的方案应抛 profileNotFound
        do {
            try await thirdStore.deleteProfile(id: updated.id)
            XCTFail("删除不存在的方案必须抛错")
        } catch let error as NetworkServiceError {
            XCTAssertEqual(error, .profileNotFound(updated.id))
        }
    }

    func testAliasPersistenceAcrossInstances() async throws {
        let fileURL = try makeTempConfigURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let store = NetSetConfigStore(fileURL: fileURL)
        try await store.setAlias("调试口 A", forKey: "aa:bb:cc:dd:ee:ff")

        let secondStore = NetSetConfigStore(fileURL: fileURL)
        let alias = try await secondStore.alias(forKey: "aa:bb:cc:dd:ee:ff")
        XCTAssertEqual(alias, "调试口 A")
        let all = try await secondStore.allAliases()
        XCTAssertEqual(all, ["aa:bb:cc:dd:ee:ff": "调试口 A"])

        // 清空别名并跨实例验证
        try await secondStore.setAlias(nil, forKey: "aa:bb:cc:dd:ee:ff")
        let thirdStore = NetSetConfigStore(fileURL: fileURL)
        let cleared = try await thirdStore.alias(forKey: "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(cleared)
    }

    func testActiveProfileIDPersistenceAcrossInstances() async throws {
        let fileURL = try makeTempConfigURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let store = NetSetConfigStore(fileURL: fileURL)
        let seeded = try await store.profiles()
        let firstID = try XCTUnwrap(seeded.first?.id)
        try await store.setActiveProfileID(firstID, forKey: "en7")

        let secondStore = NetSetConfigStore(fileURL: fileURL)
        let active = try await secondStore.activeProfileID(forKey: "en7")
        XCTAssertEqual(active, firstID)
        let allIDs = try await secondStore.allActiveProfileIDs()
        XCTAssertEqual(allIDs, ["en7": firstID])

        // 清空后，全新实例不应再读到该激活方案
        try await secondStore.setActiveProfileID(nil, forKey: "en7")
        let thirdStore = NetSetConfigStore(fileURL: fileURL)
        let cleared = try await thirdStore.activeProfileID(forKey: "en7")
        XCTAssertNil(cleared)
    }

    func testManagedRoutesPersistenceAcrossInstances() async throws {
        let fileURL = try makeTempConfigURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let store = NetSetConfigStore(fileURL: fileURL)
        let rules = [
            ProfileRouteRule(destinationCIDR: "10.20.0.0/16", gateway: "10.10.1.1", useInterfaceDirectly: false, note: "互联段"),
            ProfileRouteRule(destinationCIDR: "172.16.8.0/24", gateway: nil, useInterfaceDirectly: true, note: "直连段"),
        ]
        try await store.setManagedRoutes(rules, forBSDName: "en7")

        let secondStore = NetSetConfigStore(fileURL: fileURL)
        let loaded = try await secondStore.managedRoutes(forBSDName: "en7")
        XCTAssertEqual(loaded, rules)
        let all = try await secondStore.allManagedRoutes()
        XCTAssertEqual(all, ["en7": rules])

        // 置空即清空托管路由，跨实例验证
        try await secondStore.setManagedRoutes([], forBSDName: "en7")
        let thirdStore = NetSetConfigStore(fileURL: fileURL)
        let cleared = try await thirdStore.managedRoutes(forBSDName: "en7")
        XCTAssertEqual(cleared, [])
    }

    func testAutoRestoreOnReplugTogglePersistsAcrossInstances() async throws {
        let fileURL = try makeTempConfigURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let store = NetSetConfigStore(fileURL: fileURL)
        let initial = try await store.autoRestoreOnReplug()
        XCTAssertTrue(initial)

        try await store.setAutoRestoreOnReplug(false)
        let secondStore = NetSetConfigStore(fileURL: fileURL)
        let toggledOff = try await secondStore.autoRestoreOnReplug()
        XCTAssertFalse(toggledOff)

        try await secondStore.setAutoRestoreOnReplug(true)
        let thirdStore = NetSetConfigStore(fileURL: fileURL)
        let toggledBack = try await thirdStore.autoRestoreOnReplug()
        XCTAssertTrue(toggledBack)
    }
}
