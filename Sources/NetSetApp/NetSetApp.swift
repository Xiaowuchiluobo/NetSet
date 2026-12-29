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
        Window("NetSet", id: "main") {
            NetSetMainWindowRootView(controller: controller)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1080, height: 700)

        MenuBarExtra("NetSet", systemImage: "network") {
            NetSetMenuBarRootView(
                controller: controller,
                openMainWindow: {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
            )
        }
        .menuBarExtraStyle(.window)
    }
}
