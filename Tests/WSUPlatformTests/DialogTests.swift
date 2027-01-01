import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class DialogTests: XCTestCase {
    private let alert = PlatformAlert(title: "Save changes?", buttons: [
        .init(title: "Save"), .init(title: "Cancel", role: .cancel), .init(title: "Discard", role: .destructive),
    ], suppressionTitle: "Don't ask again")

    func testAnAlertIsRecordedAndAnsweredByTheTest() {
        let f = Fixture()
        var results: [AlertResult] = []
        f.platform.showAlert(alert, in: f.window) { results.append($0) }
        XCTAssertEqual(f.platform.pendingAlerts.count, 1)
        let presented = f.platform.pendingAlerts[0]
        XCTAssertEqual(presented.alert.title, "Save changes?")
        XCTAssertTrue(presented.window === f.window)
        XCTAssertEqual(results, [])
        presented.respond(buttonTitled: "Discard", suppressed: true)
        XCTAssertEqual(results, [AlertResult(button: 2, isSuppressed: true)])
        XCTAssertTrue(f.platform.pendingAlerts.isEmpty)
        XCTAssertEqual(f.platform.alerts.count, 1)
    }

    func testAModalAlertReturnsTheQueuedResponse() {
        let platform = HeadlessPlatform()
        platform.queueAlertResponse(button: 1)
        platform.queueAlertResponse(AlertResult(button: 0, isSuppressed: true))
        XCTAssertEqual(platform.runModalAlert(alert, in: nil), AlertResult(button: 1))
        XCTAssertEqual(platform.runModalAlert(alert, in: nil), AlertResult(button: 0, isSuppressed: true))
        XCTAssertEqual(platform.alerts.count, 2)
        XCTAssertTrue(platform.alerts.allSatisfy(\.isModal))
        XCTAssertEqual(platform.alerts[0].result, AlertResult(button: 1))
        XCTAssertTrue(platform.pendingAlerts.isEmpty)
    }

    func testAFileDialogReturnsTheQueuedResponse() {
        let platform = HeadlessPlatform()
        var options = FileDialogOptions(isSave: true)
        options.title = "Export"
        options.fileName = "design.lad"
        options.options = [(title: "Include hidden layers", isOn: false)]
        platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\out\\design.lad"], optionStates: [true]))
        platform.queueFileDialogResponse(nil)
        let first = platform.runFileDialog(options, parent: nil)
        XCTAssertEqual(first?.paths, ["C:\\out\\design.lad"])
        XCTAssertEqual(first?.optionStates, [true])
        XCTAssertNil(platform.runFileDialog(FileDialogOptions(isSave: false), parent: nil))
        XCTAssertEqual(platform.fileDialogs.count, 2)
        XCTAssertEqual(platform.fileDialogs[0].options.fileName, "design.lad")
        XCTAssertTrue(platform.fileDialogs[0].options.isSave)
        XCTAssertNil(platform.fileDialogs[1].result)
    }

    /// Version 4 (W1): a dialog's package types are recorded with it, and
    /// the queued response, a package's path, is returned as any other.
    func testAFileDialogCarriesItsPackageTypes() {
        let platform = HeadlessPlatform()
        var options = FileDialogOptions(isSave: false)
        options.types = [FileDialogOptions.FileType(name: "Text", extensions: ["txt"]),
                         FileDialogOptions.FileType(name: "LAD Design", extensions: ["lad"], isPackage: true)]
        platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\designs\\Bracket.lad"], optionStates: []))
        XCTAssertEqual(platform.runFileDialog(options, parent: nil)?.paths, ["C:\\designs\\Bracket.lad"])
        XCTAssertEqual(platform.fileDialogs[0].options.types.map(\.isPackage), [false, true])
        XCTAssertFalse(FileDialogOptions.FileType(name: "Text", extensions: ["txt"]).isPackage, "not a package by default")
    }

    func testAPopoverIsRecordedBesideItsAnchor() {
        let f = Fixture()
        let anchor = f.container(rect(100, 100, 50, 20))
        let content = f.platform.makeContainer() as! HeadlessElement
        content.frame = rect(0, 0, 80, 40)
        var dismissals = 0
        XCTAssertTrue(f.platform.showPopover(content, size: CGSize(width: 80, height: 40), anchor: anchor,
                                             anchorRect: rect(0, 0, 50, 20), preferredEdge: .bottom) { dismissals += 1 })
        let popover = f.platform.popovers[0]
        // Centred under the anchor: x = 125 - 40, y = 120.
        XCTAssertEqual(popover.frameInWindow, rect(85, 120, 80, 40))
        XCTAssertTrue(content.window === f.window)
        XCTAssertEqual(content.convertToWindow(point(1, 2)), point(86, 122))
        f.platform.setPopoverSize(CGSize(width: 100, height: 50), for: content)
        XCTAssertEqual(popover.frameInWindow, rect(75, 120, 100, 50))
        XCTAssertEqual(popover.sizes, [CGSize(width: 80, height: 40), CGSize(width: 100, height: 50)])
        f.platform.dismissPopover(content)
        f.platform.dismissPopover(content)
        XCTAssertEqual(dismissals, 1)
        XCTAssertFalse(popover.isShown)
        XCTAssertNil(content.window)

        for (edge, expected) in [(PopoverEdge.top, rect(85, 60, 80, 40)), (.leading, rect(20, 90, 80, 40)),
                                 (.trailing, rect(150, 90, 80, 40))] {
            let other = f.platform.makeContainer()
            XCTAssertTrue(f.platform.showPopover(other, size: CGSize(width: 80, height: 40), anchor: anchor,
                                                 anchorRect: rect(0, 0, 50, 20), preferredEdge: edge) {})
            XCTAssertEqual(f.platform.popovers.last?.frameInWindow, expected, "\(edge)")
        }
    }

    func testAPressOutsideAPopoverDismissesItAndIsConsumed() {
        let f = Fixture()
        let behind = f.target("behind", rect(0, 0, 400, 300))
        let anchor = f.container(rect(100, 100, 50, 20))
        let content = f.platform.makeContainer() as! HeadlessElement
        content.frame = rect(0, 0, 80, 40)
        f.logPointer(content, "content")
        var dismissals = 0
        _ = f.platform.showPopover(content, size: CGSize(width: 80, height: 40), anchor: anchor,
                                   anchorRect: anchor.bounds, preferredEdge: .bottom) { dismissals += 1 }
        f.window.userClick(at: point(90, 130))
        XCTAssertEqual(f.log.entries, ["content.down(5, 10)", "content.up(5, 10)"])
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(dismissals, 1)
        XCTAssertEqual(f.log.entries, ["content.down(5, 10)", "content.up(5, 10)"], "the dismissing click goes nowhere")
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(f.log.entries.last, "behind.up(10, 10)")
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === behind)
    }

    func testAnUnhandledEscapeDismissesThePopover() {
        let f = Fixture()
        let anchor = f.container(rect(100, 100, 50, 20))
        var dismissals = 0
        _ = f.platform.showPopover(f.platform.makeContainer(), size: CGSize(width: 10, height: 10), anchor: anchor,
                                   anchorRect: anchor.bounds, preferredEdge: .bottom) { dismissals += 1 }
        f.platform.popovers[0].userDismisses()
        XCTAssertEqual(dismissals, 1)
        _ = f.platform.showPopover(f.platform.makeContainer(), size: CGSize(width: 10, height: 10), anchor: anchor,
                                   anchorRect: anchor.bounds, preferredEdge: .bottom) { dismissals += 1 }
        XCTAssertTrue(f.window.userPressesKey(VirtualKey.escape, characters: "\u{1B}"))
        XCTAssertEqual(dismissals, 2)
    }

    func testAPopoverNeedsAnAnchorInAVisibleWindow() {
        let f = Fixture()
        let detached = f.platform.makeContainer()
        XCTAssertFalse(f.platform.showPopover(f.platform.makeContainer(), size: .zero, anchor: detached,
                                              anchorRect: .zero, preferredEdge: .top) {})
        let inTree = f.container(rect(0, 0, 1, 1))
        XCTAssertFalse(f.platform.showPopover(inTree, size: .zero, anchor: f.root, anchorRect: .zero,
                                              preferredEdge: .top) {}, "the content is already in a tree")
    }

    func testASheetTakesTheWindowsInput() {
        let f = Fixture()
        f.target("behind", rect(0, 0, 400, 300))
        let sheet = f.platform.makeContainer() as! HeadlessElement
        sheet.frame = rect(0, 0, 200, 100)
        f.logPointer(sheet, "sheet")
        XCTAssertTrue(f.window.showSheet(sheet, size: CGSize(width: 200, height: 100)))
        XCTAssertFalse(f.window.showSheet(f.platform.makeContainer(), size: .zero), "one sheet at a time")
        XCTAssertEqual(f.window.currentSheet?.frameInWindow, rect(100, 0, 200, 100))
        XCTAssertTrue(sheet.window === f.window)
        f.window.userClick(at: point(50, 50))
        XCTAssertEqual(f.log.entries, [], "input outside the sheet is blocked")
        f.window.userClick(at: point(150, 50))
        XCTAssertEqual(f.log.entries, ["sheet.down(50, 50)", "sheet.up(50, 50)"])
        f.log.clear()
        f.window.dismissSheet(sheet)
        XCTAssertNil(f.window.currentSheet)
        XCTAssertNil(sheet.window)
        f.window.userClick(at: point(50, 50))
        XCTAssertEqual(f.log.entries, ["behind.down(50, 50)", "behind.up(50, 50)"])
    }

    func testKeysGoToTheSheetWhileItIsShown() {
        let f = Fixture()
        let outside = f.container(rect(0, 0, 10, 10))
        outside.isFocusable = true
        outside.input.keyDown = { [log = f.log] _ in log.add("outside"); return true }
        outside.focus()
        let sheet = f.platform.makeContainer() as! HeadlessElement
        sheet.input.keyDown = { [log = f.log] _ in log.add("sheet"); return true }
        _ = f.window.showSheet(sheet, size: CGSize(width: 100, height: 100))
        f.window.userPressesKey(VirtualKey.letter("k"), characters: "k")
        f.window.dismissSheet(sheet)
        f.window.userPressesKey(VirtualKey.letter("k"), characters: "k")
        XCTAssertEqual(f.log.entries, ["sheet", "outside"])
    }

    func testTheColourPanelIsRecordedAndAnsweredByTheTest() {
        let platform = HeadlessPlatform()
        var colors: [PlatformColor] = []
        platform.showColorPanel(initial: .black, supportsAlpha: true) { colors.append($0) }
        XCTAssertTrue(platform.colorPanel.isVisible)
        XCTAssertEqual(platform.colorPanel.color, .black)
        XCTAssertTrue(platform.colorPanel.supportsAlpha)
        platform.colorPanel.userChooses(.white)
        XCTAssertEqual(colors, [.white])
        platform.hideColorPanel()
        XCTAssertFalse(platform.colorPanel.isVisible)
        XCTAssertEqual(platform.colorPanel.showCount, 1)
    }
}

@MainActor
final class ServicesTests: XCTestCase {
    func testTheClipboardIsInMemory() {
        let platform = HeadlessPlatform()
        let clipboard = platform.clipboard
        XCTAssertEqual(clipboard.changeCount, 0)
        clipboard.set([DataItem(type: "public.utf8-plain-text", data: Data("a".utf8)),
                       DataItem(type: "public.png", data: Data([1]))])
        XCTAssertEqual(clipboard.changeCount, 1)
        XCTAssertTrue(clipboard.hasType("public.png"))
        XCTAssertFalse(clipboard.hasType("public.tiff"))
        XCTAssertEqual(clipboard.data(forType: "public.utf8-plain-text"), Data("a".utf8))
        XCTAssertEqual(clipboard.types, ["public.utf8-plain-text", "public.png"])
        clipboard.set([])
        XCTAssertEqual(clipboard.changeCount, 2)
        XCTAssertNil(clipboard.data(forType: "public.png"))
    }

    func testAnImageMadeFromPixelsKeepsThem() {
        let platform = HeadlessPlatform()
        // Two RGBA pixels: red, then half-transparent green.
        let rgba = Data([255, 0, 0, 255, 0, 128, 0, 128])
        let image = platform.makeImage(pixels: rgba, width: 2, height: 1, bytesPerRow: 8, format: .rgba8Premultiplied,
                                       scale: 2)!
        XCTAssertEqual(image.size, CGSize(width: 1, height: 0.5))
        let pixels = image.pixels!
        XCTAssertEqual(pixels.width, 2)
        XCTAssertEqual(pixels.data, Data([0, 0, 255, 255, 0, 128, 0, 128]), "read back as BGRA")
        XCTAssertNil(platform.makeImage(pixels: Data(count: 4), width: 2, height: 1, bytesPerRow: 8,
                                        format: .bgra8Premultiplied, scale: 1), "too little data")
    }

    /// An app reads an image on a worker while its main thread waits for
    /// that worker: the reading is nonisolated, and waits for nobody.
    func testAnImagesContentsAreReadOnAWorkerWhileTheMainThreadWaitsForIt() {
        final class Read: @unchecked Sendable {
            var size = CGSize.zero
            var pixels: PlatformBitmap?
            var png: Data?
        }
        let platform = HeadlessPlatform()
        let image = platform.makeImage(pixels: Data(repeating: 255, count: 3 * 2 * 4), width: 3, height: 2,
                                       bytesPerRow: 12, format: .bgra8Premultiplied, scale: 1)!
        let read = Read()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            read.size = image.size
            read.pixels = image.pixels
            read.png = image.encoded(as: "public.png", quality: 1)
            done.signal()
        }
        XCTAssertEqual(done.wait(timeout: .now() + 20), .success, "The worker must not wait for the main thread.")
        XCTAssertEqual(read.size, CGSize(width: 3, height: 2))
        XCTAssertEqual(read.pixels, image.pixels)
        XCTAssertEqual(read.png, image.encoded(as: "public.png", quality: 1))
        XCTAssertNotNil(read.png)
    }

    func testATextRunsBackgroundIsKeptWithTheRun() {
        let platform = HeadlessPlatform()
        let font = FontDescription(size: 13)
        let plain = TextRun("found", font: font, color: .black)
        XCTAssertNil(plain.backgroundColor, "A run has no background unless it is given one.")
        let marked = TextRun("found", font: font, color: .black, backgroundColor: PlatformColor(red: 1, green: 1, blue: 0))
        XCTAssertNotEqual(plain, marked)
        let text = platform.makeText() as! HeadlessTextElement
        text.setText([plain, marked], options: TextLayoutOptions())
        XCTAssertEqual(text.runs.map(\.backgroundColor), [nil, PlatformColor(red: 1, green: 1, blue: 0)])
        let unlimited = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        XCTAssertEqual(platform.measureText([marked], options: TextLayoutOptions(), proposed: unlimited),
                       platform.measureText([plain], options: TextLayoutOptions(), proposed: unlimited),
                       "A background changes no measurement.")
    }

    func testAnEncodedImageReportsItsPNGSizeAndEncodesBackToItsData() {
        let platform = HeadlessPlatform()
        let pixels = platform.makeImage(pixels: Data(repeating: 255, count: 3 * 2 * 4), width: 3, height: 2,
                                        bytesPerRow: 12, format: .bgra8Premultiplied, scale: 1)!
        let png = pixels.encoded(as: "public.png", quality: 1)!
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(Array(png.suffix(8)), [0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82], "IEND and its CRC")
        let decoded = platform.makeImage(encoded: png)!
        XCTAssertEqual(decoded.size, CGSize(width: 3, height: 2))
        XCTAssertNil(decoded.pixels, "nothing is decoded")
        XCTAssertEqual(decoded.encoded(as: "public.png", quality: 1), png)
        XCTAssertNil(decoded.encoded(as: "public.jpeg", quality: 1))
        XCTAssertNil(pixels.encoded(as: "public.tiff", quality: 1))
    }

    func testOtherFormatsAreRecognisedByTheirHeaders() {
        let platform = HeadlessPlatform()
        let gif = Data("GIF89a".utf8) + Data([10, 0, 20, 0])
        XCTAssertEqual(platform.makeImage(encoded: gif)?.size, CGSize(width: 10, height: 20))
        var jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00]
        jpeg += [0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x30, 0x00, 0x40, 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let jpegImage = platform.makeImage(encoded: Data(jpeg)) as? HeadlessImage
        XCTAssertEqual(jpegImage?.size, CGSize(width: 64, height: 48))
        XCTAssertEqual(jpegImage?.source, .encoded(type: "public.jpeg"))
        XCTAssertNil(platform.makeImage(encoded: Data("not an image".utf8)))
        XCTAssertNil(platform.makeImage(encoded: Data()))
    }

    func testChecksumsOfThePNGWriter() {
        XCTAssertEqual(HeadlessImageCoding.adler32(Array("Wikipedia".utf8)), 0x11E6_0398)
        XCTAssertEqual(HeadlessImageCoding.crc32(Array("123456789".utf8)), 0xCBF4_3926)
    }

    func testEncodedImagesTakeAScale() {
        let platform = HeadlessPlatform()
        let pixels = platform.makeImage(pixels: Data(repeating: 255, count: 4 * 2 * 4), width: 4, height: 2,
                                        bytesPerRow: 16, format: .bgra8Premultiplied, scale: 2)!
        XCTAssertEqual(pixels.size, CGSize(width: 2, height: 1))
        XCTAssertEqual(pixels.pixels?.scale, 2)
        let png = pixels.encoded(as: "public.png", quality: 1)!
        let atTwo = platform.makeImage(encoded: png, scale: 2) as! HeadlessImage
        XCTAssertEqual(atTwo.size, CGSize(width: 2, height: 1), "4 x 2 pixels at 2 pixels per point")
        XCTAssertEqual(atTwo.scale, 2)
        XCTAssertEqual(platform.makeImage(encoded: png, scale: 0.5)?.size, CGSize(width: 8, height: 4))
        XCTAssertNil(platform.makeImage(encoded: png, scale: 0))
        let services: any PlatformServices = platform
        XCTAssertEqual(services.makeImage(encoded: png)?.size, CGSize(width: 4, height: 2),
                       "without a scale, one pixel per point")
    }

    func testSymbolsAreTemplatesFromTheStart() {
        let platform = HeadlessPlatform()
        let symbol = platform.makeSymbolImage(named: "Add", pointSize: 16, weight: 400)!
        let icon = platform.makeFileIcon(forPath: "C:\\a.txt", pointSize: 16)!
        let pixels = platform.makeImage(pixels: Data(count: 4), width: 1, height: 1, bytesPerRow: 4,
                                        format: .bgra8Premultiplied, scale: 1)!
        // Seam version 2 (note 103): only a canvas drawn with an area has a snapshot.
        let canvas = platform.makeCanvas() as! HeadlessCanvasElement
        canvas.draw([], size: CGSize(width: 4, height: 4))
        let snapshot = canvas.snapshot(scale: 1)!
        XCTAssertTrue(symbol.isTemplate)
        XCTAssertEqual([icon, pixels, snapshot].map { $0.isTemplate }, [false, false, false])
        pixels.isTemplate = true
        symbol.isTemplate = false
        XCTAssertTrue(pixels.isTemplate)
        XCTAssertFalse(symbol.isTemplate)
        XCTAssertEqual((pixels as! HeadlessImage).summary, "pixels(1, 1) template")
    }

    func testSymbolsAndFileIconsArePlaceholdersOfTheRequestedSize() {
        let platform = HeadlessPlatform()
        let symbol = platform.makeSymbolImage(named: "U+E8A5", pointSize: 20, weight: 600) as! HeadlessImage
        XCTAssertEqual(symbol.size, CGSize(width: 20, height: 20))
        XCTAssertEqual(symbol.source, .symbol(name: "U+E8A5", weight: 600))
        XCTAssertNil(symbol.pixels)
        let icon = platform.makeFileIcon(forPath: "C:\\a.txt", pointSize: 32) as! HeadlessImage
        XCTAssertEqual(icon.size, CGSize(width: 32, height: 32))
        XCTAssertEqual(icon.source, .fileIcon(path: "C:\\a.txt"))
    }

    func testACanvasKeepsItsCommandsAndSnapshotsAPlaceholder() {
        let platform = HeadlessPlatform()
        let canvas = platform.makeCanvas() as! HeadlessCanvasElement
        canvas.draw([.saveState, .fill(.rect(rect(0, 0, 5, 5)), .color(.black), usesEvenOddRule: false), .restoreState],
                    size: CGSize(width: 30, height: 20))
        XCTAssertEqual(canvas.commands.count, 3)
        XCTAssertEqual(canvas.canvasSize, CGSize(width: 30, height: 20))
        XCTAssertEqual(canvas.drawCount, 1)
        guard case .fill(let path, let paint, _) = canvas.commands[1] else { return XCTFail("expected a fill") }
        XCTAssertEqual(path, .rect(rect(0, 0, 5, 5)))
        XCTAssertEqual(paint, .color(.black))
        let snapshot = canvas.snapshot(scale: 2) as! HeadlessImage
        XCTAssertEqual(snapshot.size, CGSize(width: 30, height: 20))
        XCTAssertEqual(snapshot.scale, 2)
        XCTAssertNil(snapshot.pixels)
    }

    func testRenderCompletesWithNil() {
        let platform = HeadlessPlatform()
        var calls = 0
        platform.makeContainer().render { bitmap in
            XCTAssertNil(bitmap)
            calls += 1
        }
        XCTAssertEqual(calls, 1)
    }

    func testASwapChainAcceptsItsConfigurationAndHasNoNativeObject() {
        let platform = HeadlessPlatform()
        let swapChain = platform.makeSwapChain() as! HeadlessSwapChainElement
        XCTAssertNil(swapChain.configuration)
        XCTAssertTrue(swapChain.configure(pixelWidth: 640, pixelHeight: 480, dxgiFormat: 87))
        XCTAssertFalse(swapChain.configure(pixelWidth: 0, pixelHeight: 480, dxgiFormat: 87))
        XCTAssertEqual(swapChain.configuration,
                       HeadlessSwapChainElement.Configuration(pixelWidth: 640, pixelHeight: 480, dxgiFormat: 87))
        XCTAssertNil(swapChain.nativeSwapChain)
        XCTAssertNil(platform.graphicsDevice)
    }

    func testASwapChainElementRemembersTheSwapChainItIsGiven() {
        let platform = HeadlessPlatform()
        let element = platform.makeSwapChain() as! HeadlessSwapChainElement
        XCTAssertNil(element.swapChain)
        let pointer = UnsafeMutableRawPointer(bitPattern: 0x1000)
        element.setSwapChain(pointer)
        XCTAssertEqual(element.swapChain, pointer)
        element.setSwapChain(nil)
        XCTAssertNil(element.swapChain)
    }

    func testPostedWorkRunsInOrder() {
        let platform = HeadlessPlatform()
        var order: [Int] = []
        platform.post { order.append(1) }
        platform.post {
            order.append(2)
            platform.post { order.append(3) }
        }
        XCTAssertEqual(order, [])
        XCTAssertEqual(platform.runPostedWork(), 3)
        XCTAssertEqual(order, [1, 2, 3])
    }

    func testPostedWorkRunsOnTheMainQueue() {
        let platform = HeadlessPlatform()
        let done = expectation(description: "posted work ran")
        DispatchQueue.global().async {
            platform.post { done.fulfill() }
        }
        wait(for: [done], timeout: 10)
    }

    func testLaunchAndTerminate() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let app = AppDelegateRecorder(log: log)
        platform.launch(ApplicationOptions(theme: .dark, displayName: "LAD"), delegate: app)
        XCTAssertTrue(platform.isLaunched)
        XCTAssertEqual(platform.theme, .dark)
        XCTAssertEqual(platform.options?.displayName, "LAD")
        platform.simulateLoopTurn()
        platform.userOpens([URL(fileURLWithPath: "C:\\a.lad")])
        platform.simulateAppearanceChange(to: SystemAppearance(isDark: true, accent: .white))
        XCTAssertTrue(platform.appearance.isDark)
        app.allowsTermination = false
        platform.terminate(force: false)
        XCTAssertFalse(platform.isTerminated)
        app.allowsTermination = true
        platform.terminate(force: false)
        platform.terminate(force: false)
        XCTAssertTrue(platform.isTerminated)
        XCTAssertEqual(log.entries, ["launched", "willWait", "open(a.lad)", "appearance", "shouldTerminate",
                                     "shouldTerminate", "willTerminate"])
    }

    func testTheSingleInstanceKeyIsRecorded() {
        XCTAssertNil(ApplicationOptions(displayName: "LAD").singleInstanceKey)
        let platform = HeadlessPlatform()
        platform.launch(ApplicationOptions(displayName: "LAD", singleInstanceKey: "com.example.lad"),
                        delegate: AppDelegateRecorder(log: EventLog()))
        XCTAssertEqual(platform.options?.singleInstanceKey, "com.example.lad")
    }

    func testAForcedTerminationDoesNotAsk() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        platform.launch(delegate: AppDelegateRecorder(log: log))
        platform.terminate(force: true)
        XCTAssertEqual(log.entries, ["launched", "willTerminate"])
    }

    func testSystemServicesAreRecorded() {
        let platform = HeadlessPlatform()
        platform.beep()
        platform.beep()
        XCTAssertEqual(platform.beepCount, 2)
        XCTAssertTrue(platform.open(URL(string: "https://example.com")!))
        platform.opensSucceed = false
        XCTAssertFalse(platform.revealInFileManager("C:\\x"))
        XCTAssertEqual(platform.openedURLs.map(\.absoluteString), ["https://example.com"])
        XCTAssertEqual(platform.revealedPaths, ["C:\\x"])
        platform.setTheme(.light)
        XCTAssertEqual(platform.theme, .light)
        XCTAssertEqual(platform.screens.first?.workArea, rect(0, 0, 1920, 1040))
    }

    func testTheHeadlessPlatformCanBeInstalled() {
        let platform = HeadlessPlatform()
        Platform.install(platform)
        XCTAssertTrue(Platform.current === platform)
        Platform.install(nil)
    }
}
