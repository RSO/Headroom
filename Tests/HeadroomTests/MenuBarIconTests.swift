import AppKit
import XCTest
@testable import Headroom

final class MenuBarIconTests: XCTestCase {
    func testReleasedIconIsATemplate() {
        XCTAssertTrue(MenuBarIcon.makeImage(tint: nil).isTemplate)
    }

    /// A template image would be recolored by macOS and lose the tint.
    func testDevelopmentIconKeepsItsColor() throws {
        let image = MenuBarIcon.makeImage(tint: MenuBarIcon.developmentTint)
        XCTAssertFalse(image.isTemplate)

        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: 36, height: 36))
        NSGraphicsContext.restoreGraphicsState()

        // The middle of the forehead, between the antenna and the eyes.
        let forehead = try XCTUnwrap(bitmap.colorAt(x: 18, y: 14))
        XCTAssertEqual(forehead.alphaComponent, 1, accuracy: 0.01)
        XCTAssertGreaterThan(forehead.redComponent, forehead.blueComponent + 0.3)
    }
}
