@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Fills its marks in red, and remembers the rectangles it was asked to draw.
private final class MarkedView: NSView {
    var flipped = false
    var marks: [NSRect] = []
    var dirtyRects: [NSRect] = []

    override var isFlipped: Bool { flipped }

    override func draw(_ dirtyRect: NSRect) {
        dirtyRects.append(dirtyRect)
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        for mark in marks { mark.fill() }
    }
}

/// A view larger than a canvas may be draws only the part of itself around
/// what is visible, and draws again when what is visible leaves that part.
/// The headless screen's scale is 1, so the budget is 8192 points.
final class TallViewDrawingTests: XCTestCase {
    /// A 100 by 100 scroll view at the bottom left of a shown window, drawing
    /// no background, with `document` as its document view.
    @MainActor
    private func makeScrollView(document: NSView) -> (NSWindow, NSScrollView) {
        let window = makeShownWindow()
        let scroll = NSScrollView(frame: rect(0, 0, 100, 100))
        scroll.drawsBackground = false
        scroll.documentView = document
        window.contentView?.addSubview(scroll)
        return (window, scroll)
    }

    /// An element's rendering at one pixel a point.
    @MainActor
    private func rendering(of element: HeadlessElement) throws -> PlatformBitmap {
        let image = try XCTUnwrap(element.renderImage(scale: 1) as? HeadlessImage)
        return try XCTUnwrap(image.pixels)
    }

    /// The pixel at a point of a rendering: B, G, R, A.
    private func pixel(_ bitmap: PlatformBitmap, at x: Int, _ y: Int) -> [UInt8] {
        let at = y * bitmap.bytesPerRow + x * 4
        return Array(bitmap.data[at..<at + 4])
    }

    @MainActor
    private func pixel(of element: HeadlessElement, at x: Int, _ y: Int) throws -> [UInt8] {
        pixel(try rendering(of: element), at: x, y)
    }

    private let red: [UInt8] = [0, 0, 255, 255]
    private let clear: [UInt8] = [0, 0, 0, 0]

    func testAViewWithinTheBudgetDrawsWholeOnceAndScrollingDoesNotDrawItAgain() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 100, 8000))
            document.marks = [rect(10, 50, 20, 10)]
            document.flipped = true
            let (window, scroll) = makeScrollView(document: document)
            platform.runPostedWork()

            XCTAssertEqual(document.dirtyRects, [document.bounds])
            let canvas = try XCTUnwrap(document.headlessCanvas)
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 8000))
            XCTAssertEqual(canvas.canvasSize, CGSize(width: 100, height: 8000))
            XCTAssertNil(document._canvasPart)

            scroll.contentView.scroll(to: NSPoint(x: 0, y: 7000))
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.count, 1, "scrolling draws nothing again")
            XCTAssertEqual(canvas.drawCount, 1)
            XCTAssertTrue(window._partlyDrawnViews.isEmpty, "the window keeps no record of it")
        }
    }

    func testATallFlippedDocumentDrawsAroundWhatIsVisible() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 100, 20000))
            document.flipped = true
            document.marks = [rect(10, 50, 20, 10), rect(10, 10100, 20, 10), rect(50, 10190, 20, 20)]
            let (_, scroll) = makeScrollView(document: document)
            platform.runPostedWork()

            // The top 100 points show: the part is those and 100 more below.
            let canvas = try XCTUnwrap(document.headlessCanvas)
            XCTAssertEqual(document.dirtyRects, [rect(0, 0, 100, 200)])
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 200))
            XCTAssertEqual(canvas.canvasSize, CGSize(width: 100, height: 200))
            XCTAssertEqual(try pixel(of: canvas, at: 20, 55), red)
            XCTAssertEqual(try pixel(of: canvas, at: 20, 45), clear)

            // Far down: drawn again around what shows, as large again each way.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 10000))
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.last, rect(0, 9900, 100, 300))
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 9900, width: 100, height: 300))
            XCTAssertEqual(canvas.canvasSize, CGSize(width: 100, height: 300))
            // The mark at 10100 is 200 points down the canvas.
            XCTAssertEqual(try pixel(of: canvas, at: 20, 205), red)
            XCTAssertEqual(try pixel(of: canvas, at: 20, 195), clear)
            // In the document's element the mark is where the view put it,
            // and the drawing stops at the part's edge, 10200.
            let whole = try rendering(of: document.headless)
            XCTAssertEqual(pixel(whole, at: 20, 10105), red)
            XCTAssertEqual(pixel(whole, at: 60, 10195), red)
            XCTAssertEqual(pixel(whole, at: 60, 10205), clear, "clipped to the part")

            // A scroll that stays inside the part draws nothing.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 10080))
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.count, 2)
            XCTAssertEqual(canvas.drawCount, 2)

            // One that leaves it draws again, on the grid of 4 points.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 10150))
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.count, 3)
            XCTAssertEqual(document.dirtyRects.last, rect(0, 10048, 100, 304))
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 10048, width: 100, height: 304))
        }
    }

    func testATallUnflippedDocumentDrawsAroundWhatIsVisible() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 100, 20000))
            document.marks = [rect(10, 50, 20, 10)]
            let (_, scroll) = makeScrollView(document: document)
            platform.runPostedWork()

            // Its bottom shows first: the last 200 points of its element.
            let canvas = try XCTUnwrap(document.headlessCanvas)
            XCTAssertEqual(document.dirtyRects, [rect(0, 0, 100, 200)])
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 19800, width: 100, height: 200))
            // The mark, 50 to 60 points above the bottom, is 140 to 150 down the canvas.
            XCTAssertEqual(try pixel(of: canvas, at: 20, 145), red)
            XCTAssertEqual(try pixel(of: canvas, at: 20, 135), clear)
            XCTAssertEqual(try pixel(of: canvas, at: 20, 155), clear)

            // Its top.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 19900))
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.last, rect(0, 19800, 100, 200))
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 200))
        }
    }

    func testATallViewInsideADocumentView() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = TestView(frame: rect(0, 0, 100, 30000))
            document.flipped = true
            let inner = MarkedView(frame: rect(0, 5000, 100, 20000))
            inner.marks = [rect(10, 9950, 20, 10)]
            document.addSubview(inner)
            let (_, scroll) = makeScrollView(document: document)
            platform.runPostedWork()

            // Nothing of it shows: it draws its top, as much as the budget holds.
            let canvas = try XCTUnwrap(inner.headlessCanvas)
            XCTAssertEqual(inner.dirtyRects, [rect(0, 11808, 100, 8192)])
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 8192))

            // What shows is inside that part: nothing is drawn.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 10000))
            platform.runPostedWork()
            XCTAssertEqual(inner.dirtyRects.count, 1)

            // 10000 points into it: drawn around that.
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 15000))
            platform.runPostedWork()
            XCTAssertEqual(inner.dirtyRects.count, 2)
            XCTAssertEqual(inner.dirtyRects.last, rect(0, 9800, 100, 300))
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 9900, width: 100, height: 300))
            // The mark, 10040 to 10050 below its top, is 140 to 150 down the canvas.
            XCTAssertEqual(try pixel(of: canvas, at: 20, 145), red)
            XCTAssertEqual(try pixel(of: canvas, at: 20, 135), clear)
        }
    }

    func testAWideViewDrawsAroundWhatIsVisibleAcross() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 20000, 100))
            document.marks = [rect(10, 10, 20, 10)]
            document.flipped = true
            let (_, scroll) = makeScrollView(document: document)
            platform.runPostedWork()

            let canvas = try XCTUnwrap(document.headlessCanvas)
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
            scroll.contentView.scroll(to: NSPoint(x: 10000, y: 0))
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.last, rect(9900, 0, 300, 100))
            XCTAssertEqual(canvas.frame, CGRect(x: 9900, y: 0, width: 300, height: 100))
        }
    }

    func testTheBudgetIsInDevicePixels() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 100, 5000))
            document.marks = [rect(10, 50, 20, 10)]
            document.flipped = true
            let (window, _) = makeScrollView(document: document)
            window.headless.simulateScaleChange(to: 2)
            platform.runPostedWork()

            // 10000 pixels tall at a scale of 2: drawn in part.
            let canvas = try XCTUnwrap(document.headlessCanvas)
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 200))
            // A part as large as the visible area allows is cut to the budget, centred on it.
            let part = try XCTUnwrap(document._canvasPartToShow(around: CGRect(x: 0, y: 1000, width: 100, height: 3000)))
            XCTAssertEqual(part, CGRect(x: 0, y: 452, width: 100, height: 4096))

            // 5000 pixels at a scale of 1: drawn whole again.
            window.headless.simulateScaleChange(to: 1)
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.last, document.bounds)
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 5000))
            XCTAssertNil(document._canvasPart)
        }
    }

    func testALayerBackedTallViewsDecorationIsDrawnInPart() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 100, 20000))
            document.flipped = true
            document.wantsLayer = true
            document.layer?.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            document.layer?.cornerRadius = 4
            let (_, scroll) = makeScrollView(document: document)
            platform.runPostedWork()

            let canvas = try XCTUnwrap(document.headlessCanvas)
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 0, width: 100, height: 200))
            XCTAssertEqual(try pixel(of: canvas, at: 50, 100), red)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 10000))
            platform.runPostedWork()
            XCTAssertEqual(canvas.frame, CGRect(x: 0, y: 9900, width: 100, height: 300))
            XCTAssertEqual(try pixel(of: canvas, at: 50, 150), red, "the background, moved with the part")
        }
    }

    func testCachingTheDisplayOfAPartNotDrawnDrawsIt() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let document = MarkedView(frame: rect(0, 0, 100, 20000))
            document.flipped = true
            document.marks = [rect(10, 15000, 20, 10)]
            _ = makeScrollView(document: document)
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects, [rect(0, 0, 100, 200)])

            let area = rect(0, 14990, 100, 40)
            let bitmap = try XCTUnwrap(document.bitmapImageRepForCachingDisplay(in: area))
            document.cacheDisplay(in: area, to: bitmap)
            XCTAssertEqual(document.dirtyRects.last, rect(0, 14948, 100, 124))
            XCTAssertEqual(bitmap.colorAt(x: 20, y: 15)?.redComponent, 1, "the mark, 10 points into the area")
            XCTAssertEqual(bitmap.colorAt(x: 20, y: 5)?.alphaComponent, 0)

            // The next pass draws around what is visible again.
            platform.runPostedWork()
            XCTAssertEqual(document.dirtyRects.last, rect(0, 0, 100, 200))
        }
    }
}
