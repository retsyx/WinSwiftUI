@testable import WSUAppKit
@testable import WSUWebKit
import WSUPlatform
import XCTest

/// `takeSnapshot`: the view's bounds, in the screen's pixels, as the page
/// shows them at that moment.
@MainActor
final class WebViewSnapshotTests: XCTestCase {
    private var site: TestSite!
    private var platform: HeadlessPlatform!

    override func setUp() async throws {
        platform = try WebKitTesting.prepare()
        site = TestSite()
        site.page("page", "<!DOCTYPE html><style>html { overflow: hidden } body { margin: 0 }</style><body></body>")
        site.page("halves", """
            <!DOCTYPE html><style>html { overflow: hidden } body { margin: 0 } div { width: 50%; height: 100%; position: absolute; top: 0 }</style>
            <body><div style="left: 0; background: rgb(255, 0, 0)"></div><div style="left: 50%; background: rgb(0, 0, 255)"></div></body>
            """)
    }

    func testASnapshotIsTheViewsBoundsOnWhite() async throws {
        let webView = site.makeWebView(width: 200, height: 100)
        try await site.load(webView, "halves")
        let picture = try await webView.picture()
        XCTAssertEqual(picture.image.size, NSSize(width: 200, height: 100))
        XCTAssertEqual([picture.width, picture.height], [200, 100], "The headless screen has one pixel to a point.")
        XCTAssertEqual(picture.color(0, 0), [255, 0, 0, 255])
        XCTAssertEqual(picture.color(99, 99), [255, 0, 0, 255])
        XCTAssertEqual(picture.color(100, 0), [0, 0, 255, 255])
        XCTAssertEqual(picture.color(199, 99), [0, 0, 255, 255])

        try await site.load(webView, "page")
        let empty = try await webView.picture()
        for (x, y) in [(0, 0), (100, 50), (199, 99)] {
            XCTAssertEqual(empty.color(x, y), [255, 255, 255, 255], "A page that draws nothing is white, and opaque.")
        }
    }

    func testASnapshotHasTheScreensPixelsToAPoint() async throws {
        platform.screens[0].scale = 2
        let webView = site.makeWebView(width: 100, height: 50)
        try await site.load(webView, "halves")
        let page = try await webView.run("return [innerWidth, innerHeight, devicePixelRatio]")
        XCTAssertEqual(page as? [Double], [100, 50, 2], "The page is laid out in points.")
        let picture = try await webView.picture()
        XCTAssertEqual(picture.image.size, NSSize(width: 100, height: 50))
        XCTAssertEqual([picture.width, picture.height], [200, 100])
        XCTAssertEqual(picture.color(99, 50), [255, 0, 0, 255])
        XCTAssertEqual(picture.color(100, 50), [0, 0, 255, 255])

        // A scale that is no whole number, as Windows' displays often have.
        platform.screens[0].scale = 1.5
        webView.setFrameSize(NSSize(width: 101, height: 51))
        let odd = try await webView.picture()
        XCTAssertEqual([odd.width, odd.height], [152, 77], "101.0 x 1.5 = 151.5 and 51 x 1.5 = 76.5 pixels, to the nearest.")
        let ratio = try await webView.run("return devicePixelRatio")
        XCTAssertEqual(ratio as? Double, 1.5)
    }

    /// As large as an app draws a whole sheet: eight million pixels, each
    /// the one the page drew.
    func testALargeSnapshotIsWholeAndExact() async throws {
        let webView = site.makeWebView(allowsPageScripts: false)
        try await site.load(webView, "page")
        for (width, height, cell) in [(2828, 2828, 101), (8000, 1000, 125), (1000, 8000, 125)] {
            webView.setFrameSize(NSSize(width: width, height: height))
            _ = try await webView.run("""
                const canvas = document.createElement("canvas");
                canvas.width = width;
                canvas.height = height;
                canvas.style = `display: block; width: ${width}px; height: ${height}px`;
                const context = canvas.getContext("2d");
                for (let row = 0; row * cell < height; row++) {
                    for (let column = 0; column * cell < width; column++) {
                        context.fillStyle = `rgb(${(column * 37 + 11) % 256}, ${(row * 53 + 7) % 256}, ${(column * 7 + row * 13) % 256})`;
                        context.fillRect(column * cell, row * cell, cell, cell);
                    }
                }
                document.body.replaceChildren(canvas);
                """, ["width": width, "height": height, "cell": cell])
            let start = ContinuousClock.now
            let picture = try await webView.picture()
            let taken = ContinuousClock.now - start
            XCTAssertEqual([picture.width, picture.height], [width, height])
            // Five to seven seconds were seen with every processor busy with other work.
            XCTAssertLessThan(taken, .seconds(15), "\(width) x \(height) took \(taken)")
            var wrong = 0
            for row in 0..<(height / cell) {
                for column in 0..<(width / cell) {
                    let expected = [(column * 37 + 11) % 256, (row * 53 + 7) % 256, (column * 7 + row * 13) % 256, 255]
                    // The middle of the cell and its four corners, which touch the next cells.
                    for (x, y) in [(cell / 2, cell / 2), (0, 0), (cell - 1, 0), (0, cell - 1), (cell - 1, cell - 1)] {
                        if picture.color(column * cell + x, row * cell + y) != expected {
                            wrong += 1
                            if wrong < 5 {
                                XCTFail("\(width) x \(height): cell \(column), \(row) at \(x), \(y) is "
                                    + "\(picture.color(column * cell + x, row * cell + y)), not \(expected)")
                            }
                        }
                    }
                }
            }
            XCTAssertEqual(wrong, 0, "\(width) x \(height)")
        }
    }

    /// A snapshot taken right after a call shows what the call did, at the
    /// size the view has by then.
    func testASnapshotShowsWhatWasJustChanged() async throws {
        let webView = site.makeWebView(width: 60, height: 40)
        try await site.load(webView, "page")
        let colors = [[10, 200, 30], [200, 10, 30], [10, 20, 230], [250, 250, 0], [0, 0, 0], [255, 255, 255]]
        for round in 0..<12 {
            let color = colors[round % colors.count]
            let side = 60 + 97 * round
            webView.setFrameSize(NSSize(width: side, height: side + 10))
            _ = try await webView.run("document.body.style.background = background", ["background": "rgb(\(color[0]), \(color[1]), \(color[2]))"])
            let picture = try await webView.picture()
            XCTAssertEqual([picture.width, picture.height], [side, side + 10], "round \(round)")
            XCTAssertEqual(picture.color(0, 0), color + [255], "round \(round)")
            XCTAssertEqual(picture.color(side - 1, side + 9), color + [255], "round \(round)")
        }
    }

    func testTheViewsAppearanceIsThePagesColourScheme() async throws {
        let scheme = "return matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'"
        let light = site.makeWebView(appearance: .aqua)
        try await site.load(light, "page")
        let first = try await light.run(scheme)
        XCTAssertEqual(first as? String, "light")
        light.appearance = NSAppearance(named: .darkAqua)
        let changed = try await light.run(scheme)
        XCTAssertEqual(changed as? String, "dark", "A change of the appearance reaches the page.")

        let dark = site.makeWebView(appearance: .darkAqua)
        try await site.load(dark, "page")
        let second = try await dark.run(scheme)
        XCTAssertEqual(second as? String, "dark")

        // Without an appearance of its own the view has the app's, which is the system's.
        platform.appearance.isDark = true
        let inherited = site.makeWebView(appearance: nil)
        try await site.load(inherited, "page")
        let third = try await inherited.run(scheme)
        XCTAssertEqual(third as? String, "dark")
    }

    func testOnlyTheWholeViewAtItsOwnSizeIsOffered() async throws {
        let webView = site.makeWebView(width: 20, height: 10)
        try await site.load(webView, "page")
        var answer: (NSImage?, (any Error)?)?
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { image, error in answer = (image, error) }
        let answered = await WebKitTesting.wait { answer != nil }
        XCTAssertTrue(answered)
        XCTAssertEqual(answer?.0?.size, NSSize(width: 20, height: 10), "A configuration that asks for nothing special is the whole view.")
        XCTAssertNil(answer?.1)
    }
}
