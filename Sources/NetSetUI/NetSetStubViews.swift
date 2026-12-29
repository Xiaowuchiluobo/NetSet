import SwiftUI
import NetSetCore

public struct NetSetMenuBarRootView: View {
    public let controller: NetSetAppController
    public let openMainWindow: () -> Void

    public init(controller: NetSetAppController, openMainWindow: @escaping () -> Void) {
        self.controller = controller
        self.openMainWindow = openMainWindow
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("NetSet")
                .font(.headline)
            Text("Stage 0 底座占位视图")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("打开主窗口", action: openMainWindow)
        }
        .padding(16)
        .frame(width: 280)
        .task {
            if controller.snapshot == nil {
                await controller.refresh()
            }
        }
    }
}

public struct NetSetMainWindowRootView: View {
    public let controller: NetSetAppController

    public init(controller: NetSetAppController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 12) {
            Text("NetSet Stage 0 Foundation")
                .font(.title2.weight(.semibold))
            Text("已加载模块：\(controller.tools.count) 个工具")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if controller.snapshot == nil {
                await controller.refresh()
            }
        }
    }
}
