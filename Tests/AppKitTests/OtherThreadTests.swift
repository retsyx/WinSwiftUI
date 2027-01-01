@testable import WSUAppKit
import WSUPlatform
import XCTest

/// What a Mac app may use on any thread: text, fonts, colours, images and
/// drawing into a bitmap. None of it may wait for the main thread, which in
/// these tests waits for the threads that use it.
final class OtherThreadTests: XCTestCase {
    /// What `body` gives on another thread while the main one waits for it,
    /// or a failure when it does not come: the wait ends, so that a thread
    /// that waits for the main one goes on and the test is over.
    private func elsewhere<T>(_ body: @escaping () -> T, file: StaticString = #filePath, line: UInt = #line) throws -> T {
        nonisolated(unsafe) let body = body
        nonisolated(unsafe) var result: T?
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let value = body()
            result = value
            done.signal()
        }
        guard done.wait(timeout: .now() + 20) == .success else {
            XCTFail("waits for the main thread", file: file, line: line)
            throw NoAnswer()
        }
        return result!
    }

    private struct NoAnswer: Error {}

    private func bitmap(_ width: Int, _ height: Int) -> NSBitmapImageRep {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    }

    /// Gives what `body` does with a bitmap's context as the current one,
    /// where the main thread measures with the same text engine.
    private func inBitmap<T>(_ body: () -> T) -> T {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap(4, 4))
        return body()
    }

    func testTextIsMeasuredAsABitmapDrawsIt() throws {
        onMainActor { installHeadlessPlatform() }
        let text = NSAttributedString(string: "Some words that wrap onto lines", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        func measures() -> [NSRect] {
            [NSRect(origin: .zero, size: text.size()), text.boundingRect(with: NSSize(width: 80, height: 0), options: .usesLineFragmentOrigin),
             text.boundingRect(with: .zero), NSRect(origin: .zero, size: ("Word" as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 20)]))]
        }
        let there = try elsewhere(measures)
        XCTAssertEqual(there, inBitmap(measures))
        XCTAssertGreaterThan(there[0].width, 80)
        XCTAssertGreaterThan(there[1].height, 2 * there[0].height)
        XCTAssertLessThan(there[2].minY, 0, "the descent")
    }

    func testAFontsMeasuresAreTheSameEverywhere() throws {
        onMainActor { installHeadlessPlatform() }
        for font in [NSFont.systemFont(ofSize: 20), .monospacedSystemFont(ofSize: 11, weight: .bold)] {
            func measures() -> [CGFloat] { [font.capHeight, font.xHeight, font.ascender, font.descender, font.underlinePosition] }
            let there = try elsewhere(measures)
            XCTAssertEqual(there, measures())
            XCTAssertGreaterThan(font.xHeight, 0.3 * font.pointSize)
            XCTAssertGreaterThan(font.capHeight, font.xHeight)
            XCTAssertLessThan(font.capHeight, font.ascender)
        }
    }

    func testSystemColoursFollowTheSystemOnEveryThread() throws {
        let platform = onMainActorPlatform()
        func components(_ colour: NSColor) -> String {
            let shown = colour.usingColorSpace(.sRGB)!
            return "\([shown.redComponent, shown.greenComponent, shown.blueComponent, shown.alphaComponent])"
        }
        func look() -> [String] {
            [NSAppearance.currentDrawing().name.rawValue, components(.textColor),
             components(.controlAccentColor), "\(NSColor.controlAccentColor.cgColor.components ?? [])",
             "\(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)"]
        }
        let light = look()
        XCTAssertEqual(try elsewhere(look), light)
        onMainActor {
            NSApplication.shared._platformBridge.applicationAppearanceDidChange()
            platform.appearance = SystemAppearance(isDark: true, accent: PlatformColor(red: 1, green: 0, blue: 0, alpha: 1))
            NSApplication.shared._platformBridge.applicationAppearanceDidChange()
        }
        let dark = try elsewhere(look)
        XCTAssertEqual(dark, look())
        XCTAssertEqual(dark[0], NSAppearance.Name.darkAqua.rawValue)
        XCTAssertTrue(zip(light, dark).prefix(4).allSatisfy { $0 != $1 }, "\(light) \(dark)")
    }

    /// A thread may ask for a colour first, while the main one waits: the
    /// application's object is all that has to be there.
    func testAColourIsThereForAThreadThatAsksFirst() throws {
        onMainActor {
            Platform.install(HeadlessPlatform())
            _ = NSApplication.shared
        }
        XCTAssertNotNil(try elsewhere { NSColor.controlAccentColor.cgColor.components })
    }

    private func onMainActorPlatform() -> HeadlessPlatform {
        var platform: HeadlessPlatform?
        onMainActor { platform = installHeadlessPlatform() }
        return platform!
    }

    func testAPictureIsDrawnAndEncoded() throws {
        onMainActor { installHeadlessPlatform() }
        _ = NSAppearance.currentDrawing()
        let isDrawn = try elsewhere { () -> Bool in
            let target = self.bitmap(60, 20)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: target)
            NSColor.controlAccentColor.setFill()
            NSBezierPath.fill(NSRect(x: 0, y: 0, width: 10, height: 20))
            NSAttributedString(string: "Word", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.textColor])
                .draw(at: NSPoint(x: 15, y: 2))
            NSGraphicsContext.restoreGraphicsState()
            guard let png = target.representation(using: .png, properties: [:]), let read = NSImage(data: png),
                  let tiff = read.tiffRepresentation, let again = NSBitmapImageRep(data: tiff) else { return false }
            func alpha(_ columns: Range<Int>) -> Bool {
                columns.contains { x in (0..<20).contains { (again.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.5 } }
            }
            return read.size == NSSize(width: 60, height: 20) && alpha(0..<10) && !alpha(11..<14) && alpha(15..<50)
        }
        XCTAssertTrue(isDrawn)
    }

    /// An image the platform made, such as a file's icon, is read on any
    /// thread: its pixels, and when it has none what it encodes to.
    func testAnImageThePlatformMadeIsReadAnywhere() throws {
        let platform = onMainActorPlatform()
        let size = NSSize(width: 3, height: 2)
        let pixels = Data((0..<6).flatMap { _ in [0, 0, 255, 255] as [UInt8] })
        nonisolated(unsafe) var images: [NSImage] = []
        try onMainActor {
            let drawn = try XCTUnwrap(platform.makeImage(pixels: pixels, width: 3, height: 2, bytesPerRow: 12,
                                                         format: .bgra8Premultiplied, scale: 1))
            let encoded = try XCTUnwrap(platform.makeImage(encoded: XCTUnwrap(drawn.encoded(as: "public.png", quality: 1))))
            images = [NSImage(_platformImage: drawn), NSImage(_platformImage: encoded)]
        }
        for image in images {
            let red = try elsewhere { () -> [CGFloat] in
                guard let tiff = image.tiffRepresentation, let read = NSBitmapImageRep(data: tiff), read.size == size,
                      let whole = image.cgImage(forProposedRect: nil, context: nil, hints: nil), whole.width == 3,
                      let pixel = read.colorAt(x: 1, y: 1) else { return [] }
                return [pixel.redComponent, pixel.greenComponent, pixel.blueComponent, pixel.alphaComponent]
            }
            XCTAssertEqual(red, [1, 0, 0, 1])
        }
    }

    func testDataThatIsNoPictureIsNone() throws {
        onMainActor { installHeadlessPlatform() }
        XCTAssertTrue(try elsewhere { NSImage(data: Data("no picture".utf8)) == nil && NSBitmapImageRep(data: Data("no".utf8)) == nil })
        XCTAssertNil(NSImage(data: Data("no picture".utf8)))
    }
}
