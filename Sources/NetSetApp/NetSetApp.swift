import SwiftUI
import AppKit
import NetSetCore
import NetSetEngine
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
    @StateObject private var controller = NetSetAppController(
        liveService: MacOSNetworkService(),
        mockService: MockNetworkService(),
        initialMode: .live,
        tools: NetSetToolRegistry.defaultModules,
        trafficStreamProvider: { NetworkTrafficMonitor().snapshots(interval: .seconds(1)) },
        liveWiFiService: MacOSWiFiService(),
        mockWiFiService: MockWiFiService()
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
            // The controller auto-starts traffic monitoring in its initializer (provider is
            // non-nil), so these rates are already live the moment the label first renders —
            // no user click needed and no SwiftUI state mutation during body evaluation.
            let rate = controller.displayedMenuBarRate
            Image(nsImage: MenuBarStatusRenderer.renderStatusImage(
                displayStyle: controller.menuBarDisplayStyle,
                rxBytesPerSec: rate.rxBytesPerSec,
                txBytesPerSec: rate.txBytesPerSec,
                hasConnectedExternalNIC: controller.hasConnectedExternalDebugNIC
            ))
            .accessibilityLabel("NetSet")
        }
        .menuBarExtraStyle(.window)
    }
}
