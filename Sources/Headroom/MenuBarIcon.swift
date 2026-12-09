import AppKit

/// The menu bar glyph: two stacked bars, one per subscription.
/// Drawn as a template image so macOS colors it for every menu bar state.
enum MenuBarIcon {
    private static let barWidth: CGFloat = 18
    private static let barHeight: CGFloat = 4
    private static let gap: CGFloat = 3

    /// - Parameters: fill level of the top and bottom bar, 0...1.
    static func image(top: Double, bottom: Double) -> NSImage {
        let size = NSSize(width: barWidth, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let stack = barHeight * 2 + gap
            let originY = (size.height - stack) / 2
            drawBar(level: bottom, y: originY)
            drawBar(level: top, y: originY + barHeight + gap)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawBar(level: Double, y: CGFloat) {
        let radius = barHeight / 2
        let track = NSRect(x: 0, y: y, width: barWidth, height: barHeight)
        NSColor.black.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let clamped = min(max(level, 0), 1)
        guard clamped > 0 else { return }
        // Never narrower than a dot, so a small level stays visible.
        let fill = NSRect(x: 0, y: y, width: max(barHeight, barWidth * clamped), height: barHeight)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()
    }
}
