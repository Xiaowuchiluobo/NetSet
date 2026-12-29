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
        // WAVE2_INTEGRATION: replace liveService with MacOSNetworkService() and initialMode: .live
        liveService: MockNetworkService(),
        mockService: MockNetworkService(),
        initialMode: .mock,
        tools: NetSetToolRegistry.defaultModules
    )

    var body: some Scene {
        Window("NetSet", id: "main") {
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
            Label("NetSet", systemImage: "network")
        }
        .menuBarExtraStyle(.window)
    }
}
