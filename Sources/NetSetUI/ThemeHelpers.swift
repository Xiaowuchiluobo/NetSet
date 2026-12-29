import SwiftUI
import NetSetCore

enum NetSetPalette {
    static func accentColor(named name: String) -> Color {
        switch name.lowercased() {
        case "blue": return .blue
        case "green": return .green
        case "orange": return .orange
        case "purple": return .purple
        case "teal": return .teal
        case "red": return .red
        default: return .accentColor
        }
    }

    static func colorDisplayName(named name: String) -> String {
        switch name.lowercased() {
        case "blue": return "海蓝"
        case "green": return "翠绿"
        case "orange": return "琥珀"
        case "purple": return "紫罗兰"
        case "teal": return "青碧"
        case "red": return "绯红"
        default: return name
        }
    }

    static func linkColor(for status: LinkStatus) -> Color {
        switch status {
        case .connected: return .green
        case .disconnected: return .secondary
        case .disabled: return .red
        }
    }

    static let maskPresets: [(prefix: Int, mask: String)] = [
        (24, "255.255.255.0"),
        (16, "255.255.0.0"),
        (30, "255.255.255.252"),
        (28, "255.255.255.240"),
        (8, "255.0.0.0")
    ]
}

struct StatusPill: View {
    let text: String
    let color: Color
    var systemImage: String? = nil
    var showDot: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.12), in: Capsule())
    }
}

struct CardSurface<Content: View>: View {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 14
    var highlightColor: Color? = nil
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        highlightColor?.opacity(0.55) ?? Color.primary.opacity(0.08),
                        lineWidth: highlightColor == nil ? 1 : 1.5
                    )
            )
            .shadow(color: .black.opacity(0.03), radius: 6, y: 2)
    }
}

struct CIDRMaskPresetRow: View {
    let currentMask: String
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("常用掩码:")
                .font(.caption2)
                .foregroundStyle(.secondary)
            ForEach(NetSetPalette.maskPresets, id: \.prefix) { preset in
                let isSelected = currentMask.trimmingCharacters(in: .whitespacesAndNewlines) == preset.mask
                Button {
                    onSelect(preset.mask)
                } label: {
                    Text("/\(preset.prefix)")
                        .font(.system(.caption2, design: .monospaced).weight(isSelected ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                            in: Capsule()
                        )
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ErrorBannerView: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.red.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.red.opacity(0.3), lineWidth: 1)
        )
    }
}

struct ToastOverlayView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
    }
}

struct SectionHeaderLabel: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct EmptyStateView: View {
    let title: String
    let systemImage: String
    var description: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let description {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
