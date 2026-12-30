import SwiftUI
import NetSetCore

struct ToolHostView: View {
    @ObservedObject var controller: NetSetAppController
    let tool: any NetToolModule
    @Binding var selectedInterfaceID: String?
    var prefillHost: String? = nil
    var onOpenTool: (@MainActor @Sendable (String, String?) -> Void)? = nil

    private var interfaces: [NetworkInterface] {
        (controller.snapshot?.interfaces ?? []).sorted { $0.serviceOrder < $1.serviceOrder }
    }

    private var effectiveInterfaceID: String? {
        if let id = selectedInterfaceID, interfaces.contains(where: { $0.id == id }) {
            return id
        }
        return interfaces.first(where: { $0.isExternalDebugCandidate && $0.linkStatus == .connected })?.id
            ?? interfaces.first(where: { $0.isExternalDebugCandidate && $0.isHardwarePresent })?.id
            ?? interfaces.first(where: { $0.isHardwarePresent && $0.linkStatus == .connected })?.id
            ?? interfaces.first(where: { $0.isHardwarePresent })?.id
            ?? interfaces.first?.id
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: tool.systemImage)
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(tool.title)
                            .font(.subheadline.weight(.semibold))
                        StatusPill(text: tool.category.displayTitle, color: .blue)
                    }
                    Text(tool.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))

            Divider()

            tool.makeView(context: controller.makeToolContext(
                selectedInterfaceID: effectiveInterfaceID,
                prefillHost: prefillHost,
                onOpenTool: onOpenTool
            ))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
