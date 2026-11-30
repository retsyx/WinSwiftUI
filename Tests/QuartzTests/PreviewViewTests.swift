@testable import WSUAppKit
@testable import WSUQuartz
import WSUImageIO
import WSUPlatform
import XCTest

/// `QLPreviewView` on the headless platform: what it draws for an item, when,
/// and what it lets go of.
final class PreviewViewTests: XCTestCase {
    override func tearDown() {
        _QLPreviewLoader._willLoad = nil
        super.tearDown()
    }

    /// A preview view in a shown window, with `frame` in the content view.
    @MainActor
    private func makePreviewView(_ frame: NSRect) -> (QLPreviewView, NSWindow) {
        let window = makeShownWindow()
        let view = QLPreviewView(frame: frame, style: .normal)!
        window.contentView?.addSubview(view)
        return (view, window)
    }

    /// Shows the image file `url` in a view of `frame` and returns what it drew.
    @MainActor
    private func drawn(_ url: URL, in frame: NSRect, platform: HeadlessPlatform) -> (QLPreviewView, [DrawnImage]) {
        let (view, _) = makePreviewView(frame)
        platform.runPostedWork()
        view.previewItem = url as NSURL
        waitForResult(for: url, in: view, platform: platform)
        return (view, view.drawnImages)
    }

    // MARK: Fitting

    func testAWideImageInATallViewIsScaledToFitAndCentred() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 400, height: 200)], to: folder.appendingPathComponent("wide.png"),
                                  type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(10, 20, 100, 200), platform: platform)
            let image = try XCTUnwrap(images.first, "the image is drawn")
            XCTAssertEqual(images.count, 1)
            // A quarter of its size, at the full width, halfway up.
            XCTAssertEqual(image.rect, CGRect(x: 0, y: 75, width: 100, height: 50))
            // Decoded with only the pixels the view shows it with.
            XCTAssertEqual(image.pixelWidth, 100)
            XCTAssertEqual(image.pixelHeight, 50)
        }
    }

    func testATallImageInAWideViewIsScaledToFitAndCentred() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 120, height: 400)], to: folder.appendingPathComponent("tall.png"),
                                  type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 200, 100), platform: platform)
            let image = try XCTUnwrap(images.first)
            XCTAssertEqual(image.rect, CGRect(x: 85, y: 0, width: 30, height: 100))
            XCTAssertEqual(image.pixelWidth, 30)
            XCTAssertEqual(image.pixelHeight, 100)
        }
    }

    func testAnImageSmallerThanTheViewIsNotEnlarged() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 60, height: 40)], to: folder.appendingPathComponent("small.jpg"),
                                  type: "public.jpeg")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 300, 200), platform: platform)
            let image = try XCTUnwrap(images.first)
            XCTAssertEqual(image.rect, CGRect(x: 120, y: 80, width: 60, height: 40))
            XCTAssertEqual(image.pixelWidth, 60)
            XCTAssertEqual(image.pixelHeight, 40)
        }
    }

    func testTheNaturalSizeFollowsTheImagesResolution() throws {
        // 200 by 100 pixels at 144 dpi is 100 by 50 points.
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 200, height: 100)], to: folder.appendingPathComponent("dense.png"),
                                  type: "public.png",
                                  properties: [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144])
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 300, 200), platform: platform)
            let image = try XCTUnwrap(images.first)
            XCTAssertEqual(image.rect, CGRect(x: 100, y: 75, width: 100, height: 50))
            // At one pixel a point, 100 pixels across are all the view shows.
            XCTAssertEqual(image.pixelWidth, 100)
        }
    }

    func testARotatedJPEGPreviewsUpright() throws {
        // Stored 40 wide and 20 high, red on the left and blue on the right,
        // with EXIF orientation 6: shown 20 wide and 40 high, the stored left
        // column along the top.
        let folder = try makeTemporaryFolder()
        let stored = makeImage(width: 40, height: 20) { x, _ in x < 20 ? (255, 0, 0) : (0, 0, 255) }
        let url = try writeImages([stored], to: folder.appendingPathComponent("rotated.jpg"), type: "public.jpeg",
                                  properties: [kCGImagePropertyOrientation: 6,
                                               kCGImageDestinationLossyCompressionQuality: 1.0])
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 100, 100), platform: platform)
            let image = try XCTUnwrap(images.first)
            XCTAssertEqual(image.rect, CGRect(x: 40, y: 30, width: 20, height: 40))
            XCTAssertEqual(image.pixelWidth, 20)
            XCTAssertEqual(image.pixelHeight, 40)
            let top = try XCTUnwrap(image.rgba(x: 10, y: 5))
            let bottom = try XCTUnwrap(image.rgba(x: 10, y: 34))
            XCTAssertGreaterThan(top.r, 200, "red at the top: \(top)")
            XCTAssertLessThan(top.b, 60, "red at the top: \(top)")
            XCTAssertGreaterThan(bottom.b, 200, "blue at the bottom: \(bottom)")
            XCTAssertLessThan(bottom.r, 60, "blue at the bottom: \(bottom)")
        }
    }

    func testAMultiImageFileShowsItsFirstImage() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 80, height: 40), makeImage(width: 30, height: 60)],
                                  to: folder.appendingPathComponent("pages.tiff"), type: "public.tiff")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 200, 200), platform: platform)
            let image = try XCTUnwrap(images.first)
            XCTAssertEqual(images.count, 1)
            XCTAssertEqual(image.rect, CGRect(x: 60, y: 80, width: 80, height: 40))
            XCTAssertEqual(image.pixelWidth, 80)
            XCTAssertEqual(image.pixelHeight, 40)
        }
    }

    func testAGrayImageIsDrawn() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeGrayImage(width: 50, height: 30, shade: 128)],
                                  to: folder.appendingPathComponent("gray.png"), type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 100, 100), platform: platform)
            let image = try XCTUnwrap(images.first)
            XCTAssertEqual(image.rect, CGRect(x: 25, y: 35, width: 50, height: 30))
            let pixel = try XCTUnwrap(image.rgba(x: 25, y: 15))
            XCTAssertEqual(pixel.r, 128)
            XCTAssertEqual(pixel.g, 128)
            XCTAssertEqual(pixel.b, 128)
        }
    }

    func testAFileWithNoExtensionIsTriedAsAnImage() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 20, height: 10)], to: folder.appendingPathComponent("picture"),
                                  type: "public.png")
        onMainActor {
            let platform = installHeadlessPlatform()
            let (_, images) = drawn(url, in: rect(0, 0, 100, 100), platform: platform)
            XCTAssertEqual(images.first?.rect, CGRect(x: 40, y: 45, width: 20, height: 10))
        }
    }

    // MARK: Resizing

    func testResizingRedrawsAtTheNewFitAndDecodesAgainWhenMuchLarger() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 400, height: 400)], to: folder.appendingPathComponent("square.png"),
                                  type: "public.png")
        onMainActor {
            let platform = installHeadlessPlatform()
            let (view, images) = drawn(url, in: rect(0, 0, 100, 100), platform: platform)
            XCTAssertEqual(images.first?.rect, CGRect(x: 0, y: 0, width: 100, height: 100))
            XCTAssertEqual(images.first?.pixelWidth, 100)

            // Drawn at once at the new fit, with the pixels it has.
            view.setFrameSize(NSSize(width: 200, height: 150))
            platform.runPostedWork()
            XCTAssertEqual(view.drawnImages.first?.rect, CGRect(x: 25, y: 0, width: 150, height: 150))
            XCTAssertEqual(view.drawnImages.first?.pixelWidth, 100)

            // Then again with as many pixels as it is now shown with.
            waitForResult(for: url, in: view, platform: platform)
            XCTAssertEqual(view.drawnImages.first?.rect, CGRect(x: 25, y: 0, width: 150, height: 150))
            XCTAssertEqual(view.drawnImages.first?.pixelWidth, 150)

            // Shrinking needs no new decode: the sharper image is drawn smaller.
            view.setFrameSize(NSSize(width: 80, height: 80))
            platform.runPostedWork()
            XCTAssertEqual(view.drawnImages.first?.rect, CGRect(x: 0, y: 0, width: 80, height: 80))
            XCTAssertEqual(view.drawnImages.first?.pixelWidth, 150)
        }
    }

    func testAnItemSetBeforeTheViewHasASizeIsShownOnceItHasOne() throws {
        // As an app's representable does: no frame, an item, then a size.
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 400, height: 200)], to: folder.appendingPathComponent("early.png"),
                                  type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = QLPreviewView(frame: .zero, style: .normal)!
            view.shouldCloseWithWindow = false
            view.previewItem = url as NSURL
            window.contentView?.addSubview(view)
            view.frame = rect(50, 50, 300, 200)
            waitForResult(for: url, in: view, platform: platform)
            let image = try XCTUnwrap(view.drawnImages.first)
            XCTAssertEqual(image.rect, CGRect(x: 0, y: 25, width: 300, height: 150))
            // Decoded before the size was known: every pixel, as the image
            // is smaller than the limit for a view with no size.
            XCTAssertEqual(image.pixelWidth, 400)
            view.close()
        }
    }

    // MARK: Changing the item

    func testChangingTheItemReplacesThePreviewAndALateResultIsDropped() throws {
        let folder = try makeTemporaryFolder()
        let first = try writeImages([makeImage(width: 400, height: 200)], to: folder.appendingPathComponent("first.png"),
                                    type: "public.png")
        let second = try writeImages([makeImage(width: 50, height: 80)], to: folder.appendingPathComponent("second.png"),
                                     type: "public.png")
        let notes = folder.appendingPathComponent("notes.txt")
        try Data("Some words.".utf8).write(to: notes)

        // The first file's load waits until the test lets it go. Every load
        // says whether it ran on the main thread.
        let gate = DispatchSemaphore(value: 0)
        let loadsOnMain = LoadCounter()
        _QLPreviewLoader._willLoad = { url in
            if Thread.isMainThread { loadsOnMain.increment() }
            if url == first { gate.wait() }
        }
        defer {
            _QLPreviewLoader._willLoad = nil
            gate.signal()
        }

        try onMainActor {
            let platform = installHeadlessPlatform()
            let (view, _) = makePreviewView(rect(0, 0, 200, 200))
            platform.runPostedWork()

            // Setting returns while the first file is still loading.
            view.previewItem = first as NSURL
            view.previewItem = second as NSURL
            waitForResult(for: second, in: view, platform: platform)
            let shown = try XCTUnwrap(view.drawnImages.first)
            XCTAssertEqual(shown.rect, CGRect(x: 75, y: 60, width: 50, height: 80))
            XCTAssertEqual(shown.pixelWidth, 50)

            // The first file's preview arrives after the item changed: dropped.
            gate.signal()
            waitForResult(for: first, in: view, accepted: false, platform: platform)
            XCTAssertEqual(view.drawnImages.count, 1)
            XCTAssertEqual(view.drawnImages.first?.rect, CGRect(x: 75, y: 60, width: 50, height: 80))
            XCTAssertEqual(view.drawnImages.first?.pixelWidth, 50)
            XCTAssertEqual(view.previewItem as? NSURL, second as NSURL)

            // Another kind of file replaces the image with the placeholder.
            view.previewItem = notes as NSURL
            platform.runPostedWork()
            XCTAssertTrue(view.drawnImages.isEmpty, "nothing of the last item is shown while the next loads")
            waitForResult(for: notes, in: view, platform: platform)
            XCTAssertTrue(view.drawnImages.isEmpty)
            XCTAssertNil(view._shownImage)
            XCTAssertTrue(view.drawnTexts.contains("notes.txt"), "drew \(view.drawnTexts)")

            // No item, nothing drawn.
            view.previewItem = nil
            platform.runPostedWork()
            XCTAssertNil(view.headlessCanvas)
            XCTAssertNil(view.previewItem)
            XCTAssertEqual(loadsOnMain.value, 0, "no file is read on the main thread")
        }
    }

    func testRefreshReloadsTheFileAndKeepsThePreviewMeanwhile() throws {
        let folder = try makeTemporaryFolder()
        let url = folder.appendingPathComponent("changing.png")
        try writeImages([makeImage(width: 40, height: 40)], to: url, type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (view, images) = drawn(url, in: rect(0, 0, 100, 100), platform: platform)
            XCTAssertEqual(images.first?.rect, CGRect(x: 30, y: 30, width: 40, height: 40))

            try writeImages([makeImage(width: 60, height: 20)], to: url, type: "public.png")
            view.refreshPreviewItem()
            platform.runPostedWork()
            XCTAssertEqual(view.drawnImages.first?.rect, CGRect(x: 30, y: 30, width: 40, height: 40),
                           "the old preview stays until the new one is ready")
            waitForResult(for: url, in: view, platform: platform)
            XCTAssertEqual(view.drawnImages.first?.rect, CGRect(x: 20, y: 40, width: 60, height: 20))
        }
    }

    // MARK: The placeholder

    @MainActor
    private func assertPlaceholder(for url: URL, name: String, kind: String?, platform: HeadlessPlatform,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let (view, _) = makePreviewView(rect(0, 0, 300, 200))
        platform.runPostedWork()
        view.previewItem = url as NSURL
        waitForResult(for: url, in: view, platform: platform)
        XCTAssertEqual(view._shownPlaceholder, _QLPlaceholder(name: name, kind: kind), file: file, line: line)
        XCTAssertTrue(view.drawnImages.isEmpty, "no image is drawn", file: file, line: line)
        let texts = view.drawnTexts
        XCTAssertTrue(texts.contains(name), "the name is drawn: \(texts)", file: file, line: line)
        if let kind {
            XCTAssertTrue(texts.contains(kind), "the kind is drawn: \(texts)", file: file, line: line)
        } else {
            XCTAssertEqual(texts.count, 1, "only the name is drawn: \(texts)", file: file, line: line)
        }
        // The page outline is drawn above the text.
        let strokes = (view.headlessCanvas?.commands ?? []).filter { if case .stroke = $0 { true } else { false } }
        XCTAssertEqual(strokes.count, 2, file: file, line: line)
    }

    func testATextFileGetsThePlaceholder() throws {
        let folder = try makeTemporaryFolder()
        let url = folder.appendingPathComponent("notes.txt")
        try Data("Not an image.".utf8).write(to: url)
        onMainActor {
            let platform = installHeadlessPlatform()
            assertPlaceholder(for: url, name: "notes.txt", kind: "plain text", platform: platform)
        }
    }

    func testAMissingFileGetsThePlaceholder() throws {
        let folder = try makeTemporaryFolder()
        let url = folder.appendingPathComponent("missing.png")
        onMainActor {
            let platform = installHeadlessPlatform()
            assertPlaceholder(for: url, name: "missing.png", kind: "PNG image", platform: platform)
        }
    }

    func testAnUndecodableFileGetsThePlaceholder() throws {
        let folder = try makeTemporaryFolder()
        let url = folder.appendingPathComponent("broken.png")
        try Data("This is not a PNG file at all.".utf8).write(to: url)
        let unknown = folder.appendingPathComponent("data.qlunknown")
        try Data([0, 1, 2, 3, 4, 5]).write(to: unknown)
        onMainActor {
            let platform = installHeadlessPlatform()
            assertPlaceholder(for: url, name: "broken.png", kind: "PNG image", platform: platform)
            // An extension nothing declares: tried as an image, and no kind.
            assertPlaceholder(for: unknown, name: "data.qlunknown", kind: nil, platform: platform)
        }
    }

    func testThePlaceholderNamesTheItemsTitle() throws {
        let folder = try makeTemporaryFolder()
        let url = folder.appendingPathComponent("report.txt")
        try Data("Words.".utf8).write(to: url)
        onMainActor {
            let platform = installHeadlessPlatform()
            let (view, _) = makePreviewView(rect(0, 0, 300, 200))
            view.previewItem = TitledItem(url: url, title: "Quarterly report", state: 3)
            waitForResult(for: url, in: view, platform: platform)
            XCTAssertEqual(view._shownPlaceholder, _QLPlaceholder(name: "Quarterly report", kind: "plain text"))
            XCTAssertTrue(view.drawnTexts.contains("Quarterly report"), "drew \(view.drawnTexts)")
        }
    }

    // MARK: Closing

    func testCloseReleasesTheImageAndLaterCallsDoNotCrash() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 80, height: 60)], to: folder.appendingPathComponent("shown.png"),
                                  type: "public.png")
        let other = try writeImages([makeImage(width: 10, height: 10)], to: folder.appendingPathComponent("other.png"),
                                    type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (view, images) = drawn(url, in: rect(0, 0, 200, 200), platform: platform)
            XCTAssertEqual(images.count, 1)
            weak let released = view._shownImage
            XCTAssertNotNil(released)

            view.close()
            XCTAssertNil(released, "the image is let go of")
            XCTAssertNil(view._shownImage)
            XCTAssertNil(view.previewItem)
            XCTAssertNil(view.accessibilityLabel())
            platform.runPostedWork()
            XCTAssertNil(view.headlessCanvas, "nothing is drawn")

            // A closed view takes no items, and nothing it is asked crashes.
            view.previewItem = other as NSURL
            XCTAssertNil(view.previewItem)
            view.refreshPreviewItem()
            view.displayState = 7
            XCTAssertNil(view.displayState)
            view.autostarts = true
            view.shouldCloseWithWindow = true
            view.setFrameSize(NSSize(width: 120, height: 90))
            view.close()
            view.needsDisplay = true
            platform.runPostedWork()
            XCTAssertNil(view.headlessCanvas)
            let closedWindow = try XCTUnwrap(view.window)
            closedWindow.close()
            view.removeFromSuperview()
        }
    }

    func testALoadThatArrivesAfterCloseIsDropped() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 80, height: 60)], to: folder.appendingPathComponent("late.png"),
                                  type: "public.png")
        try onMainActor {
            let platform = installHeadlessPlatform()
            let (view, _) = makePreviewView(rect(0, 0, 200, 200))
            view.previewItem = url as NSURL
            view.close()
            waitForResult(for: url, in: view, accepted: false, platform: platform)
            XCTAssertNil(view._shownImage)
            XCTAssertNil(view.headlessCanvas)
            _ = try XCTUnwrap(view.window)
        }
    }

    func testTheViewClosesWithItsWindowOnlyWhenAskedTo() throws {
        let folder = try makeTemporaryFolder()
        let url = try writeImages([makeImage(width: 20, height: 20)], to: folder.appendingPathComponent("window.png"),
                                  type: "public.png")
        onMainActor {
            let platform = installHeadlessPlatform()
            let (closing, closingWindow) = makePreviewView(rect(0, 0, 100, 100))
            XCTAssertTrue(closing.shouldCloseWithWindow, "the default")
            closing.previewItem = url as NSURL
            waitForResult(for: url, in: closing, platform: platform)
            closingWindow.close()
            XCTAssertNil(closing.previewItem, "closed with its window")
            XCTAssertNil(closing._shownImage)

            let (staying, stayingWindow) = makePreviewView(rect(0, 0, 100, 100))
            staying.shouldCloseWithWindow = false
            staying.previewItem = url as NSURL
            waitForResult(for: url, in: staying, platform: platform)
            stayingWindow.close()
            XCTAssertEqual(staying.previewItem as? NSURL, url as NSURL, "left for its owner to close")
            XCTAssertNotNil(staying._shownImage)
            staying.close()
            XCTAssertNil(staying._shownImage)
        }
    }

    // MARK: The item and its state

    func testTheItemSetIsTheItemGot() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("never-written-\(UUID()).png")
        onMainActor {
            installHeadlessPlatform()
            let view = QLPreviewView(frame: rect(0, 0, 50, 50), style: .compact)!
            let item = url as NSURL
            view.previewItem = item
            XCTAssertTrue((view.previewItem as? NSURL) === item)
            XCTAssertFalse((view.previewItem as? NSURL) != url as NSURL, "an app's comparison finds the same file")
            XCTAssertNil(view.displayState)

            let titled = TitledItem(url: url, title: "Drawing", state: 4)
            view.previewItem = titled
            XCTAssertTrue((view.previewItem as? TitledItem) === titled)
            XCTAssertNil(view.previewItem as? NSURL)
            XCTAssertEqual(view.displayState as? Int, 4, "an item's state becomes the view's")
            view.displayState = 9
            XCTAssertEqual(view.displayState as? Int, 9)

            XCTAssertFalse(view.autostarts)
            view.autostarts = true
            XCTAssertTrue(view.autostarts)
            view.close()
        }
    }

    func testTheViewIsAnImageLabelledWithTheItemsTitleOrFileName() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("label-\(UUID()).png")
        onMainActor {
            installHeadlessPlatform()
            let view = QLPreviewView(frame: rect(0, 0, 50, 50), style: .normal)!
            XCTAssertTrue(view.isAccessibilityElement())
            XCTAssertEqual(view.accessibilityRole(), .image)
            view.previewItem = url as NSURL
            XCTAssertEqual(view.accessibilityLabel(), url.lastPathComponent)
            view.previewItem = TitledItem(url: url, title: "Site plan", state: 0)
            XCTAssertEqual(view.accessibilityLabel(), "Site plan")
            view.previewItem = nil
            XCTAssertNil(view.accessibilityLabel())
            view.close()
        }
    }
}
