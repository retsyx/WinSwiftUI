@testable import WSUAppKit
import XCTest

/// The fonts of text under the user's control.
final class UserFontTests: XCTestCase {
    func testUserFontsAreTheSystemFontsAtTheMacsDefaultSizes() throws {
        XCTAssertEqual(try XCTUnwrap(NSFont.userFont(ofSize: 0)), NSFont.systemFont(ofSize: 12))
        XCTAssertEqual(try XCTUnwrap(NSFont.userFont(ofSize: 14)), NSFont.systemFont(ofSize: 14))
        XCTAssertEqual(try XCTUnwrap(NSFont.userFixedPitchFont(ofSize: 0)), NSFont.monospacedSystemFont(ofSize: 11, weight: .regular))
        XCTAssertEqual(try XCTUnwrap(NSFont.userFixedPitchFont(ofSize: 13)), NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
    }
}

/// What a font says of itself, from its own tables.
final class FontFactsTests: XCTestCase {
    private func named(_ name: String, _ size: CGFloat) -> NSFont { NSFont(descriptor: NSFontDescriptor(name: name, size: size), size: 0)! }

    /// The width of a line of text, as TextKit lays it out.
    private func width(_ text: String, _ font: NSFont) -> CGFloat {
        let storage = NSTextStorage(string: text, attributes: [.font: font]), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 10000, height: 10000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        return layout.boundingRect(forGlyphRange: NSRange(location: 0, length: (text as NSString).length), in: container).width
    }

    func testTextStylesHaveTheMacsSizes() {
        let sizes: [(NSFont.TextStyle, CGFloat)] = [
            (.largeTitle, 26), (.title1, 22), (.title2, 17), (.title3, 15), (.headline, 13), (.body, 13),
            (.callout, 12), (.subheadline, 11), (.footnote, 10), (.caption1, 10), (.caption2, 10),
        ]
        for (style, size) in sizes {
            XCTAssertEqual(NSFont.preferredFont(forTextStyle: style).pointSize, size, style.rawValue)
        }
        XCTAssertEqual(NSFont.preferredFont(forTextStyle: .body).fontName, NSFont.systemFont(ofSize: 13).fontName)
        XCTAssertEqual(NSFont.preferredFont(forTextStyle: .headline, options: [:]).fontName, NSFont.boldSystemFont(ofSize: 13).fontName)
    }

    func testAFixedPitchFontsMaximumAdvancementIsAColumn() {
        onMainActor { installHeadlessPlatform() }
        for font in [NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .monospacedSystemFont(ofSize: 24, weight: .bold),
                     named("Courier New", 13), named("Consolas", 12)] {
            XCTAssertTrue(font.isFixedPitch, font.fontName)
            XCTAssertEqual(font.maximumAdvancement.height, 0)
            XCTAssertEqual(font.maximumAdvancement.width * 40, width(String(repeating: "M", count: 40), font), accuracy: 0.01, font.fontName)
            XCTAssertEqual(width(String(repeating: "i", count: 40), font), width(String(repeating: "M", count: 40), font), accuracy: 0.01)
        }
    }

    func testAProportionalFontsMaximumsHoldEveryGlyph() {
        onMainActor { installHeadlessPlatform() }
        let font = NSFont.systemFont(ofSize: 20)
        XCTAssertFalse(font.isFixedPitch)
        XCTAssertGreaterThanOrEqual(font.maximumAdvancement.width, width("W", font))
        let box = font.boundingRectForFont
        XCTAssertLessThan(box.minY, 0, "below the baseline, which is at 0")
        XCTAssertGreaterThan(box.maxY, font.capHeight)
        XCTAssertGreaterThan(box.width, width("W", font))
        XCTAssertLessThan(font.underlinePosition, 0)
        XCTAssertGreaterThan(font.underlineThickness, 0)
        let double = NSFont.systemFont(ofSize: 40)
        XCTAssertEqual(double.underlinePosition, 2 * font.underlinePosition, accuracy: 1e-9)
        XCTAssertEqual(double.boundingRectForFont.width, 2 * box.width, accuracy: 1e-9)
    }

    func testEqualFontsAreDescribedAlike() {
        let font = NSFont.boldSystemFont(ofSize: 12.5)
        XCTAssertEqual(font.description, "\"\(font.fontName) 12.50 pt.\"")
        XCTAssertEqual("\(NSFont.boldSystemFont(ofSize: 12.5))", "\(font)")
        XCTAssertNotEqual(NSFont.systemFont(ofSize: 12.5).description, font.description)
    }

    func testFontNames() {
        XCTAssertEqual(NSFont.systemFont(ofSize: 13).fontName, ".AppleSystemUIFont")
        XCTAssertEqual(NSFont.boldSystemFont(ofSize: 13).fontName, ".AppleSystemUIFontBold")
        XCTAssertEqual(NSFont.systemFont(ofSize: 13, weight: .semibold).fontName, ".AppleSystemUIFontDemi")
        XCTAssertEqual(NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName, ".AppleSystemUIFontMonospaced-Regular")
        XCTAssertEqual(named("Courier New", 13).fontName, "CourierNewPSMT")
        XCTAssertEqual(named("No Such Font", 13).fontName, "No Such Font")
    }
}
