import Foundation
import XCTest

@testable import WSUPlatform

/// The headless platform's drawing of an element into pixels
/// (Sources/WSUPlatform/Headless/HeadlessRendering.swift): what an element
/// holds, at its place, cut by its clip.
@MainActor
final class HeadlessRenderingTests: XCTestCase {
    private let red = PlatformColor(red: 1, green: 0, blue: 0)
    private let green = PlatformColor(red: 0, green: 1, blue: 0)
    private let blue = PlatformColor(red: 0, green: 0, blue: 1)

    /// One pixel's colour, unpremultiplied to whole numbers: (r, g, b, a).
    private func pixel(_ image: (any PlatformImage)?, _ x: Int, _ y: Int, file: StaticString = #filePath,
                       line: UInt = #line) -> [Int] {
        guard let bitmap = image?.pixels else {
            XCTFail("the rendering has no pixels", file: file, line: line)
            return []
        }
        let p = bitmap.pixel(x: x, y: y)
        return [Int(p.red), Int(p.green), Int(p.blue), Int(p.alpha)]
    }

    /// A solid image of `width` by `height` pixels, made as the platform makes one from pixels.
    private func solidImage(_ f: Fixture, _ color: PlatformColor, width: Int, height: Int) -> any PlatformImage {
        var bytes = [UInt8]()
        for _ in 0..<(width * height) {
            bytes += [UInt8(color.blue * 255), UInt8(color.green * 255), UInt8(color.red * 255), 255]
        }
        return f.platform.makeImage(pixels: Data(bytes), width: width, height: height, bytesPerRow: width * 4,
                                    format: .bgra8Premultiplied, scale: 1)!
    }

    func testBackgroundsShapesAndChildrenAtTheirPlaces() {
        let f = Fixture()
        let top = f.container(rect(10, 10, 40, 20))
        top.background = red
        let child = f.container(rect(20, 0, 10, 10), in: top)
        child.background = blue
        let shape = f.platform.makeShape() as! HeadlessShapeElement
        shape.frame = rect(0, 10, 10, 10)
        shape.setShape(.rect(rect(0, 0, 10, 10)), fill: .color(green), usesEvenOddFill: false, stroke: nil, strokeStyle: StrokeStyle())
        top.insertChild(shape, at: nil)

        let image = top.renderImage(scale: 1)
        XCTAssertEqual(image?.size, CGSize(width: 40, height: 20))
        XCTAssertEqual(image?.pixels?.width, 40)
        XCTAssertEqual(image?.pixels?.height, 20)
        XCTAssertEqual(pixel(image, 1, 1), [255, 0, 0, 255], "the element's own background, in its own coordinates")
        XCTAssertEqual(pixel(image, 25, 5), [0, 0, 255, 255], "a child at its frame")
        XCTAssertEqual(pixel(image, 5, 15), [0, 255, 0, 255], "a shape's fill")

        // Twice the pixels at scale 2.
        let doubled = top.renderImage(scale: 2)
        XCTAssertEqual(doubled?.pixels?.width, 80)
        XCTAssertEqual(pixel(doubled, 51, 11), [0, 0, 255, 255])
    }

    func testHiddenTransparentClippedAndScrolledContent() {
        let f = Fixture()
        let top = f.container(rect(0, 0, 40, 40))
        let hidden = f.container(rect(0, 0, 10, 10), in: top)
        hidden.background = red
        hidden.isHidden = true
        let faint = f.container(rect(10, 0, 10, 10), in: top)
        faint.background = blue
        faint.opacity = 0.5
        let clipped = f.container(rect(20, 0, 20, 20), in: top)
        clipped.background = green
        clipped.clip = PlatformPath.rect(rect(0, 0, 10, 10))
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(0, 20, 20, 20)
        top.insertChild(scroll, at: nil)
        let content = f.container(rect(0, 0, 20, 60), in: scroll)
        let band = f.container(rect(0, 30, 20, 10), in: content)
        band.background = red
        scroll.setOffset(CGPoint(x: 0, y: 25), animated: false)

        let image = top.renderImage(scale: 1)
        XCTAssertEqual(pixel(image, 5, 5)[3], 0, "a hidden element is not drawn")
        let faintPixel = pixel(image, 15, 5)
        XCTAssertEqual(faintPixel[3], 128, accuracy: 2, "half opacity")
        XCTAssertEqual(pixel(image, 25, 5), [0, 255, 0, 255])
        XCTAssertEqual(pixel(image, 35, 15)[3], 0, "outside the clip")
        // The band is 30 to 40 in the content, shown 25 higher: 5 to 15 in the viewport.
        XCTAssertEqual(pixel(image, 5, 20 + 3)[3], 0)
        XCTAssertEqual(pixel(image, 5, 20 + 10), [255, 0, 0, 255])
    }

    func testImagesAndCanvasCommands() {
        let f = Fixture()
        let top = f.container(rect(0, 0, 40, 20))
        let picture = f.platform.makeImageElement() as! HeadlessImageElement
        picture.frame = rect(0, 0, 20, 20)
        picture.setImage(solidImage(f, red, width: 2, height: 2), interpolation: .default, tint: nil)
        top.insertChild(picture, at: nil)
        let canvas = f.platform.makeCanvas() as! HeadlessCanvasElement
        canvas.frame = rect(20, 0, 20, 20)
        canvas.draw([
            .saveState,
            .clip(.rect(rect(0, 0, 20, 10)), usesEvenOddRule: false),
            .image(solidImage(f, blue, width: 1, height: 1), in: rect(0, 0, 20, 20), interpolation: .none, tint: nil),
            .restoreState,
            .fill(.rect(rect(0, 15, 20, 5)), .color(green), usesEvenOddRule: false),
        ], size: CGSize(width: 20, height: 20))
        top.insertChild(canvas, at: nil)

        let image = top.renderImage(scale: 1)
        XCTAssertEqual(pixel(image, 10, 10), [255, 0, 0, 255], "an image stretched to its element")
        XCTAssertEqual(pixel(image, 30, 5), [0, 0, 255, 255], "a canvas's image, inside its clip")
        XCTAssertEqual(pixel(image, 30, 12)[3], 0, "and not outside it")
        XCTAssertEqual(pixel(image, 30, 17), [0, 255, 0, 255])

        // An image's first row is at the top.
        var bytes = [UInt8]()
        bytes += [0, 0, 255, 255]  // top: red
        bytes += [255, 0, 0, 255]  // bottom: blue
        let striped = f.platform.makeImage(pixels: Data(bytes), width: 1, height: 2, bytesPerRow: 4,
                                           format: .bgra8Premultiplied, scale: 1)!
        picture.setImage(striped, interpolation: .none, tint: nil)
        let again = top.renderImage(scale: 1)
        XCTAssertEqual(pixel(again, 10, 2), [255, 0, 0, 255])
        XCTAssertEqual(pixel(again, 10, 17), [0, 0, 255, 255])
    }

    /// A symbol is the icon font's glyph in its tint, stretched to its
    /// element. One the font lacks, or not named by its code point, is
    /// nothing, and not a box.
    func testSymbols() throws {
        let f = Fixture()
        let top = f.container(rect(0, 0, 60, 60))
        let symbol = f.platform.makeImageElement() as! HeadlessImageElement
        symbol.frame = rect(10, 20, 40, 40)
        top.insertChild(symbol, at: nil)
        func inked(_ name: String) throws -> [(x: Int, y: Int)] {
            let image = try XCTUnwrap(f.platform.makeSymbolImage(named: name, pointSize: 20, weight: 700))
            symbol.setImage(image, interpolation: .default, tint: red)
            let bitmap = try XCTUnwrap(top.renderImage(scale: 1)?.pixels)
            return (0..<60).flatMap { y in (0..<60).filter { bitmap.pixel(x: $0, y: y).alpha > 128 }.map { ($0, y) } }
        }
        // A plus: in the middle of its box, as wide as high, one stroke across and one down.
        let plus = try inked("U+E710")
        let columns = plus.map(\.x), rows = plus.map(\.y)
        let (left, right) = (try XCTUnwrap(columns.min()), try XCTUnwrap(columns.max()))
        let (top1, bottom) = (try XCTUnwrap(rows.min()), try XCTUnwrap(rows.max()))
        XCTAssertEqual(Double(left + right + 1) / 2, 30, accuracy: 1.5)
        XCTAssertEqual(Double(top1 + bottom + 1) / 2, 40, accuracy: 1.5)
        XCTAssertEqual(right - left, bottom - top1, accuracy: 2)
        XCTAssertGreaterThan(right - left, 24, "the glyph at twice its 20 points")
        XCTAssertLessThan(plus.count, 8 * (right - left), "two strokes, and no box")
        let middle = plus[plus.count / 2]
        XCTAssertEqual(pixel(top.renderImage(scale: 1), middle.x, middle.y), [255, 0, 0, 255])
        XCTAssertTrue(try inked("U+F8FF").isEmpty)
        XCTAssertTrue(try inked("Search").isEmpty)
    }

    /// A control's own text is drawn and nothing else of it: a field's text
    /// in its colour or its placeholder, an editor's lines, a picker's choice,
    /// and a segmented control's titles, paler when the control or the
    /// segment is disabled.
    func testTheTextOfControls() throws {
        let f = Fixture()
        let top = f.container(rect(0, 0, 200, 100))
        /// The columns with ink in a part of the picture, and the most opaque of it.
        func ink(_ area: CGRect) throws -> (columns: ClosedRange<Int>?, strength: Int) {
            let bitmap = try XCTUnwrap(top.renderImage(scale: 1)?.pixels)
            var columns: [Int] = [], strength = 0
            for y in Int(area.minY)..<Int(area.maxY) {
                for x in Int(area.minX)..<Int(area.maxX) {
                    let alpha = Int(bitmap.pixel(x: x, y: y).alpha)
                    if alpha > 40 { columns.append(x) }
                    strength = max(strength, alpha)
                }
            }
            return (columns.min().map { $0...(columns.max() ?? $0) }, strength)
        }

        let field = f.platform.makeField(.textField) as! HeadlessField
        field.frame = rect(0, 0, 200, 32)
        field.textInsets = PlatformInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
        top.insertChild(field, at: nil)
        XCTAssertNil(try ink(field.frame).columns, "an empty field")
        field.placeholder = "Search"
        let placeholder = try ink(field.frame)
        XCTAssertEqual(try XCTUnwrap(placeholder.columns).lowerBound, 11, accuracy: 2)
        field.text = "Search"
        field.setFont(FontDescription(size: 14), color: red)
        let text = try ink(field.frame)
        XCTAssertGreaterThan(text.strength, placeholder.strength)
        field.alignment = .trailing
        XCTAssertEqual(try XCTUnwrap(try ink(field.frame).columns).upperBound, 189, accuracy: 2)
        field.isEnabled = false
        XCTAssertLessThan(try ink(field.frame).strength, 110)
        field.removeFromParent()

        let editor = f.platform.makeField(.textEditor) as! HeadlessField
        editor.frame = rect(0, 0, 100, 100)
        editor.textInsets = PlatformInsets(top: 0, leading: 0, bottom: 60, trailing: 0)
        editor.setFont(FontDescription(size: 14), color: red)
        editor.text = "One line that wraps, and another\nand more\nand more"
        top.insertChild(editor, at: nil)
        XCTAssertNotNil(try ink(rect(0, 0, 100, 18)).columns)
        XCTAssertNotNil(try ink(rect(0, 20, 100, 18)).columns)
        XCTAssertNil(try ink(rect(0, 41, 100, 59)).columns, "what does not fit is cut")
        editor.removeFromParent()

        let segments = f.platform.makeControl(.segmented) as! HeadlessControl
        segments.frame = rect(0, 0, 200, 32)
        segments.items = ["Front", "Back"]
        segments.disabledItems = [1]
        top.insertChild(segments, at: nil)
        let front = try ink(rect(0, 0, 100, 32)), back = try ink(rect(100, 0, 100, 32))
        for (columns, middle) in [(try XCTUnwrap(front.columns), 50.0), (try XCTUnwrap(back.columns), 150.0)] {
            XCTAssertEqual(Double(columns.lowerBound + columns.upperBound + 1) / 2, middle, accuracy: 2)
        }
        XCTAssertGreaterThan(front.strength, 2 * back.strength)
        segments.removeFromParent()

        let picker = f.platform.makeControl(.picker) as! HeadlessControl
        picker.frame = rect(0, 0, 200, 32)
        picker.items = ["A", "The longer of the two"]
        top.insertChild(picker, at: nil)
        let short = try XCTUnwrap(try ink(picker.frame).columns)
        picker.value = 1
        XCTAssertGreaterThan(try XCTUnwrap(try ink(picker.frame).columns).count, 5 * short.count, "the chosen item alone")
        picker.value = -1
        XCTAssertNil(try ink(picker.frame).columns)
    }

    /// Text in a text element and on a canvas is drawn at its place, in its
    /// runs' colours, as wide as the platform measures it with DirectWrite.
    func testText() throws {
        let f = Fixture()
        f.platform.measuresTextWithDirectWrite = true
        let top = f.container(rect(0, 0, 200, 60))
        let font = FontDescription(size: 20, weight: 700)
        let runs = [TextRun("HHH", font: font, color: red), TextRun("HHH", font: font, color: blue)]
        let text = f.platform.makeText() as! HeadlessTextElement
        text.frame = rect(10, 0, 150, 30)
        text.setText(runs, options: TextLayoutOptions())
        top.insertChild(text, at: nil)
        let canvas = f.platform.makeCanvas() as! HeadlessCanvasElement
        canvas.frame = rect(0, 30, 200, 30)
        canvas.draw([.text(runs, options: TextLayoutOptions(alignment: .trailing), in: rect(0, 0, 200, 30))],
                    size: CGSize(width: 200, height: 30))
        top.insertChild(canvas, at: nil)

        let bitmap = try XCTUnwrap(top.renderImage(scale: 2)?.pixels)
        /// The columns with a colour's ink in the upper or lower half, in points.
        func columns(_ isInk: (PixelColor) -> Bool, rows: Range<Int>) -> ClosedRange<Double>? {
            let inked = (0..<bitmap.width).filter { x in rows.contains { isInk(PixelColor(bitmap.pixel(x: x, y: $0))) } }
            guard let first = inked.first, let last = inked.last else { return nil }
            return Double(first) / 2...Double(last + 1) / 2
        }
        func isRed(_ p: PixelColor) -> Bool { p.alpha > 200 && p.red > 200 && p.blue < 60 }
        func isBlue(_ p: PixelColor) -> Bool { p.alpha > 200 && p.blue > 200 && p.red < 60 }
        let width = Double(f.platform.measureText(runs, options: TextLayoutOptions(),
                                                  proposed: CGSize(width: CGFloat.infinity, height: .infinity)).width)
        for (rows, left) in [(0..<60, 10.0), (60..<120, 200 - width)] {
            let first = try XCTUnwrap(columns(isRed, rows: rows)), second = try XCTUnwrap(columns(isBlue, rows: rows))
            XCTAssertGreaterThan(first.lowerBound, left)
            XCTAssertLessThan(first.lowerBound, left + 4)
            XCTAssertLessThan(first.upperBound, left + width / 2)
            XCTAssertGreaterThan(second.lowerBound, left + width / 2)
            XCTAssertLessThan(second.upperBound, left + width)
            XCTAssertGreaterThan(second.upperBound, left + width - 4)
        }
    }

    private struct PixelColor {
        var red, green, blue, alpha: Int
        init(_ p: (blue: UInt8, green: UInt8, red: UInt8, alpha: UInt8)) {
            (red, green, blue, alpha) = (Int(p.red), Int(p.green), Int(p.blue), Int(p.alpha))
        }
    }

    func testAFontsOwnMetricsWhenTextIsMeasuredWithDirectWrite() {
        let f = Fixture()
        f.platform.measuresTextWithDirectWrite = true
        // Consolas: 2048 units to the em, 1884 above and 514 below.
        let metrics = f.platform.metrics(for: FontDescription(family: "Consolas", size: 20))
        XCTAssertEqual(metrics.ascent, 20 * 1884 / 2048, accuracy: 0.01)
        XCTAssertEqual(metrics.descent, 20 * 514 / 2048, accuracy: 0.01)
        XCTAssertGreaterThan(metrics.capHeight, metrics.xHeight)
        XCTAssertGreaterThan(metrics.xHeight, 8)
        XCTAssertEqual(metrics.lineHeight, metrics.ascent + metrics.descent + metrics.leading)
    }

    func testAnElementWithNoAreaHasNoPixels() {
        let f = Fixture()
        let image = f.platform.makeContainer().renderImage(scale: 1)
        XCTAssertNotNil(image)
        XCTAssertNil(image?.pixels)
    }
}
