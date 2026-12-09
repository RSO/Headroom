import AppKit

/// The menu bar glyph: a minimal happy robot head inspired by Omarchy's Agents icon.
/// The released app draws it as a template image, so macOS colors it for every
/// menu bar state. A development build draws it in `developmentTint`, so it is
/// easy to tell from the real app next to it in the menu bar.
enum MenuBarIcon {
    /// System orange reads on both the light and the dark menu bar.
    static let developmentTint = NSColor.systemOrange

    private static let canvasSize = NSSize(width: 18, height: 18)
    private static let inset: CGFloat = 0.5
    // Design grid matching Omarchy's robot silhouette (u: 1...23, v: 2...22).
    private static let designWidth: CGFloat = 22
    private static let designHeight: CGFloat = 20

    @MainActor
    static let image: NSImage = makeImage(tint: DevInstance.current == nil ? nil : developmentTint)

    /// A template image when `tint` is `nil`, otherwise the glyph in that color.
    static func makeImage(tint: NSColor?) -> NSImage {
        let image = NSImage(size: canvasSize, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // Resolved here, so a dynamic color follows the menu bar's appearance.
            draw(in: ctx, rect: rect.insetBy(dx: inset, dy: inset), color: (tint ?? .black).cgColor)
            return true
        }
        image.isTemplate = tint == nil
        return image
    }

    private static func draw(in ctx: CGContext, rect: CGRect, color: CGColor) {
        let scale = min(rect.width / designWidth, rect.height / designHeight)
        let offsetX = rect.minX + (rect.width - designWidth * scale) / 2
        let offsetY = rect.minY + (rect.height - designHeight * scale) / 2

        ctx.saveGState()
        // Map top-down design coordinates (u: 1...23, v: 2...22) into AppKit's bottom-up rect.
        ctx.translateBy(x: offsetX - 1 * scale, y: offsetY + (designHeight + 2) * scale)
        ctx.scaleBy(x: scale, y: -scale)

        // Isolate the eye cutouts so `.clear` only punches through the robot silhouette.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer {
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        let silhouette = CGMutablePath()

        // Antenna knob and stem.
        let ballRadius: CGFloat = 1.95
        let ballY: CGFloat = 3.85
        let stemWidth: CGFloat = 1.9
        silhouette.addEllipse(in: CGRect(
            x: 12 - ballRadius,
            y: ballY - ballRadius,
            width: ballRadius * 2,
            height: ballRadius * 2
        ))
        silhouette.addRect(CGRect(
            x: 12 - stemWidth / 2,
            y: ballY,
            width: stemWidth,
            height: 7.5 - ballY
        ))

        // Domed head with softly rounded chin corners.
        let left: CGFloat = 3
        let right: CGFloat = 21
        let top: CGFloat = 6.9
        let bottom: CGFloat = 21.85
        let topRadius: CGFloat = 7.0
        let bottomRadius: CGFloat = 2.3
        silhouette.move(to: CGPoint(x: left + topRadius, y: top))
        silhouette.addLine(to: CGPoint(x: right - topRadius, y: top))
        silhouette.addArc(
            tangent1End: CGPoint(x: right, y: top),
            tangent2End: CGPoint(x: right, y: top + topRadius),
            radius: topRadius
        )
        silhouette.addLine(to: CGPoint(x: right, y: bottom - bottomRadius))
        silhouette.addArc(
            tangent1End: CGPoint(x: right, y: bottom),
            tangent2End: CGPoint(x: right - bottomRadius, y: bottom),
            radius: bottomRadius
        )
        silhouette.addLine(to: CGPoint(x: left + bottomRadius, y: bottom))
        silhouette.addArc(
            tangent1End: CGPoint(x: left, y: bottom),
            tangent2End: CGPoint(x: left, y: bottom - bottomRadius),
            radius: bottomRadius
        )
        silhouette.addLine(to: CGPoint(x: left, y: top + topRadius))
        silhouette.addArc(
            tangent1End: CGPoint(x: left, y: top),
            tangent2End: CGPoint(x: left + topRadius, y: top),
            radius: topRadius
        )
        silhouette.closeSubpath()

        // Side ear caps.
        silhouette.addRoundedRect(
            in: CGRect(x: 1, y: 13.9, width: 22, height: 5.0),
            cornerWidth: 1.9,
            cornerHeight: 1.9
        )

        ctx.setFillColor(color)
        ctx.addPath(silhouette)
        ctx.fillPath(using: .winding)

        // Happy chevron eyes (^ ^) punched out to transparent.
        ctx.setBlendMode(.clear)
        ctx.setStrokeColor(NSColor.black.cgColor)
        ctx.setLineWidth(1.75)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for centerX: CGFloat in [7.5, 16.5] {
            ctx.move(to: CGPoint(x: centerX - 1.75, y: 16.05))
            ctx.addLine(to: CGPoint(x: centerX, y: 14.35))
            ctx.addLine(to: CGPoint(x: centerX + 1.75, y: 16.05))
            ctx.strokePath()
        }
    }
}
