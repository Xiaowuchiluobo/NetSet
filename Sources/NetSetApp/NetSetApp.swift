import SwiftUI
import AppKit
import NetSetCore
import NetSetMock
import NetSetTools
import NetSetUI

final class NetSetAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct NetSetApp: App {
    @NSApplicationDelegateAdaptor(NetSetAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var controller = NetSetAppController(
        service: MockNetworkService(),
        tools: NetSetToolRegistry.defaultModules
    )

    var body: some Scene {
        Window("NetSet · 原型 A（原生卡片工作台）", id: "main") {
            NetSetMainWindowRootView(controller: controller)
                .frame(minWidth: 1020, minHeight: 650)
        }
        .defaultSize(width: 1140, height: 740)

        MenuBarExtra {
            NetSetMenuBarRootView(
                controller: controller,
                openMainWindow: {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
            )
        } label: {
            Label("NetSet A", systemImage: "network")
        }
        .menuBarExtraStyle(.window)
    }
}
