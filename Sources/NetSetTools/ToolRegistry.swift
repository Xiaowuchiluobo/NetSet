import SwiftUI
import NetSetCore

@MainActor
public enum NetSetToolRegistry {
    public static var defaultModules: [any NetToolModule] {
        [
            LiveSubnetCalcToolModule(),
            LiveRouteManagerToolModule(),
            LivePortTesterToolModule(),
            LivePingToolModule(),
            LiveSubnetScanToolModule(),
            LiveArpTableToolModule()
        ]
    }
}
