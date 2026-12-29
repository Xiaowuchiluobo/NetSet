import AppKit
import NetSetCore

/// Renders the NetSet menu bar status item image: a crisp vector network glyph with an
/// optional two-line live upload/download digit column.
///
/// The image is a macOS template image (`isTemplate == true`), so the menu bar recolors it
/// automatically for light/dark appearance and wallpaper tint. The numeric column is
/// right-aligned inside a fixed-width slot so the digits never jitter horizontally.
public enum MenuBarStatusRenderer {
    // Canvas geometry (points, bottom-left origin, 22pt menu bar line).
    private static let canvasHeight: CGFloat = 22
    private static let glyphSize: CGFloat = 16
    private static let glyphTopInset: CGFloat = 3
    private static let iconOnlyCanvasWidth: CGFloat = 20
    private static let iconAndSpeedLeadingInset: CGFloat = 1
    private static let glyphToTextGap: CGFloat = 4
    private static let textColumnWidth: CGFloat = 54
    private static let iconAndSpeedTrailingInset: CGFloat = 1
    private static let iconAndSpeedCanvasWidth: CGFloat = iconAndSpeedLeadingInset + glyphSize + glyphToTextGap + textColumnWidth + iconAndSpeedTrailingInset

    // MARK: - Rate resolution

    /// Resolves the rate the menu bar should display for the active monitoring scope.
    public static func resolvedRate(
        from interfaces: [NetworkInterface],
        scope: TrafficMonitorScope,
        snapshot: TrafficSnapshot
    ) -> InterfaceTrafficRate {
        switch scope {
        case .allPhysical:
            return InterfaceTrafficRate(
                rxBytesPerSec: snapshot.totalRxBytesPerSec,
                txBytesPerSec: snapshot.totalTxBytesPerSec
            )
        case .externalDebug:
            let candidates = interfaces.filter(\.isExternalDebugCandidate)
            let nic = candidates.first(where: { $0.linkStatus == .connected }) ?? candidates.first
            guard let bsdName = nic?.bsdName else { return InterfaceTrafficRate() }
            return snapshot.perInterface[bsdName] ?? InterfaceTrafficRate()
        case .wifiOnly:
            guard let wifi = interfaces.first(where: { $0.kind == .wifi }) else { return InterfaceTrafficRate() }
            return snapshot.perInterface[wifi.bsdName] ?? InterfaceTrafficRate()
        }
    }

    // MARK: - Status image

    private struct CacheKey: Equatable {
        let displayStyle: MenuBarDisplayStyle
        let topLine: String
        let bottomLine: String
        let showsBadge: Bool
    }

    @MainActor private static var cachedImage: (key: CacheKey, image: NSImage)?

    /// Builds the menu bar `NSImage`. Called ~1 Hz from `MenuBarExtra`; identical renders
    /// (unchanged formatted digits / style / badge) reuse the cached image instead of redrawing.
    @MainActor public static func renderStatusImage(
        displayStyle: MenuBarDisplayStyle,
        rxBytesPerSec: Double,
        txBytesPerSec: Double,
        hasConnectedExternalNIC: Bool
    ) -> NSImage {
        let topLine = "↑ \(TrafficSpeedFormatter.formatCompact(txBytesPerSec))"
        let bottomLine = "↓ \(TrafficSpeedFormatter.formatCompact(rxBytesPerSec))"
        let key = CacheKey(
            displayStyle: displayStyle,
            topLine: topLine,
            bottomLine: bottomLine,
            showsBadge: hasConnectedExternalNIC
        )
        if let cached = cachedImage, cached.key == key {
            return cached.image
        }
        let image = makeStatusImage(
            displayStyle: displayStyle,
            topLine: topLine,
            bottomLine: bottomLine,
            showsBadge: hasConnectedExternalNIC
        )
        cachedImage = (key, image)
        return image
    }

    @MainActor private static func makeStatusImage(
        displayStyle: MenuBarDisplayStyle,
        topLine: String,
        bottomLine: String,
        showsBadge: Bool
    ) -> NSImage {
        let canvasWidth: CGFloat
        let glyphRect: CGRect
        let textColumn: CGRect?
        switch displayStyle {
        case .iconOnly:
            canvasWidth = iconOnlyCanvasWidth
            glyphRect = glyphFrame(canvasWidth: canvasWidth)
            textColumn = nil
        case .iconAndSpeed:
            canvasWidth = iconAndSpeedCanvasWidth
            glyphRect = CGRect(
                x: iconAndSpeedLeadingInset,
                y: glyphTopInset,
                width: glyphSize,
                height: glyphSize
            )
            textColumn = CGRect(
                x: glyphRect.maxX + glyphToTextGap,
                y: 0,
                width: textColumnWidth,
                height: canvasHeight
            )
        }

        let image = NSImage(size: CGSize(width: canvasWidth, height: canvasHeight), flipped: false) { _ in
            drawNetworkGlyph(in: glyphRect, showsBadge: showsBadge)
            if let column = textColumn {
                drawSpeedColumn(topLine: topLine, bottomLine: bottomLine, in: column)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func glyphFrame(canvasWidth: CGFloat) -> CGRect {
        CGRect(x: (canvasWidth - glyphSize) / 2, y: glyphTopInset, width: glyphSize, height: glyphSize)
    }

    // MARK: - Glyph

    /// Minimalist network hub: a rounded hexagonal hub with three spokes reaching endpoint
    /// nodes (multi-IP switching). Endpoints sit at 30°/150°/270° so the bottom-right corner
    /// stays free for the external-NIC accent badge dot.
    private static func drawNetworkGlyph(in rect: CGRect, showsBadge: Bool) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let spokeAngles: [CGFloat] = [30, 150, 270].map { $0 * .pi / 180 }
        let hubRadius: CGFloat = 2.9
        let dotRadius: CGFloat = 1.3
        let dotCenterRadius: CGFloat = 6.3

        NSBezierPath.defaultLineWidth = 1.35
        NSBezierPath.defaultLineJoinStyle = .round
        NSBezierPath.defaultLineCapStyle = .round

        // Hub: pointy-top hexagon; round joins soften the corners at menu bar sizes.
        let hub = NSBezierPath()
        for index in 0..<6 {
            let angle = .pi / 2 + CGFloat(index) * .pi / 3
            let vertex = point(on: center, radius: hubRadius, angle: angle)
            if index == 0 {
                hub.move(to: vertex)
            } else {
                hub.line(to: vertex)
            }
        }
        hub.close()
        hub.lineJoinStyle = .round
        NSColor.black.setStroke()
        hub.stroke()

        // Spokes from the hub edge out to each endpoint node.
        let spokes = NSBezierPath()
        for angle in spokeAngles {
            spokes.move(to: point(on: center, radius: hubRadius + 0.3, angle: angle))
            spokes.line(to: point(on: center, radius: dotCenterRadius - dotRadius - 0.15, angle: angle))
        }
        spokes.lineCapStyle = .round
        NSColor.black.setStroke()
        spokes.stroke()

        // Endpoint nodes.
        for angle in spokeAngles {
            let dotCenter = point(on: center, radius: dotCenterRadius, angle: angle)
            let dot = NSBezierPath(
                ovalIn: CGRect(
                    x: dotCenter.x - dotRadius,
                    y: dotCenter.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
            )
            NSColor.black.setFill()
            dot.fill()
        }

        // Accent badge dot marking a connected external debug NIC.
        if showsBadge {
            let badgeCenter = CGPoint(x: rect.maxX - 1.7, y: rect.minY + 1.7)
            let badge = NSBezierPath(ovalIn: CGRect(x: badgeCenter.x - 1.55, y: badgeCenter.y - 1.55, width: 3.1, height: 3.1))
            NSColor.black.setFill()
            badge.fill()
        }
    }

    private static func point(on center: CGPoint, radius: CGFloat, angle: CGFloat) -> CGPoint {
        CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }

    // MARK: - Speed digits

    /// Two right-aligned monospaced-digit lines (upload on top, download below) pinned to a
    /// fixed-width column so widths stay stable while the values tick.
    private static func drawSpeedColumn(topLine: String, bottomLine: String, in column: CGRect) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]
        let topSize = (topLine as NSString).size(withAttributes: attributes)
        let bottomSize = (bottomLine as NSString).size(withAttributes: attributes)
        let lineHeight = max(topSize.height, bottomSize.height)
        // Slight overlap absorbs extra vertical leading so two 8.5pt lines sit comfortably inside 22pt.
        let step = max(8.5, lineHeight - 1.2)
        let blockHeight = lineHeight + step
        let bottomY = floor((column.height - blockHeight) / 2)
        let topY = bottomY + step

        let topX = max(column.minX, column.maxX - ceil(topSize.width))
        let bottomX = max(column.minX, column.maxX - ceil(bottomSize.width))
        (topLine as NSString).draw(at: CGPoint(x: topX, y: topY), withAttributes: attributes)
        (bottomLine as NSString).draw(at: CGPoint(x: bottomX, y: bottomY), withAttributes: attributes)
    }
}
