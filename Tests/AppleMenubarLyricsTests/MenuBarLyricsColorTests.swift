import AppKit
import XCTest
@testable import AppleMenubarLyrics

final class MenuBarLyricsColorTests: XCTestCase {
    func testDefaultColorsFollowAppearance() throws {
        let cases: [(NSColor, CGFloat)] = [
            (AppPreferences.defaultMenuBarLyricsActiveColor, 0.96),
            (AppPreferences.defaultMenuBarLyricsInactiveColor, 0.42)
        ]
        for (color, alpha) in cases {
            for name in [NSAppearance.Name.aqua, .vibrantLight] {
                let resolved = try resolve(color, in: name)
                XCTAssertEqual(resolved.white, 0, accuracy: 0.001, "\(name.rawValue)")
                XCTAssertEqual(resolved.alpha, alpha, accuracy: 0.001, "\(name.rawValue)")
            }
            for name in [NSAppearance.Name.darkAqua, .vibrantDark] {
                let resolved = try resolve(color, in: name)
                XCTAssertEqual(resolved.white, 1, accuracy: 0.001, "\(name.rawValue)")
                XCTAssertEqual(resolved.alpha, alpha, accuracy: 0.001, "\(name.rawValue)")
            }
        }
    }

    private func resolve(
        _ color: NSColor,
        in name: NSAppearance.Name
    ) throws -> (white: CGFloat, alpha: CGFloat) {
        let appearance = try XCTUnwrap(NSAppearance(named: name))
        var result: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            result = NSColor(cgColor: color.cgColor)?.usingColorSpace(.genericGray)
        }
        let gray = try XCTUnwrap(result)
        return (gray.whiteComponent, gray.alphaComponent)
    }
}
