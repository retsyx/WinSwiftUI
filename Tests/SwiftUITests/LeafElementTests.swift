import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Images and canvases on the headless platform. Hosts are 400 by 300 and
// centre their content; the font is 10 points (see ElementTestSupport).

@MainActor
final class ImageElementTests: XCTestCase {
    private func image(in shown: ElementsShown) throws -> (element: HeadlessImageElement, image: HeadlessImage) {
        let element = try XCTUnwrap(shown.first(HeadlessImageElement.self), shown.root.describe())
        let image = try XCTUnwrap(element.image as? HeadlessImage, "the element shows no image")
        return (element, image)
    }

    // MARK: Symbols

    func testASymbolIsAGlyphAtTheFontsSizeTintedWithTheForeground() throws {
        let shown = elementsShow(Image(systemName: "xmark"))
        let (element, image) = try self.image(in: shown)
        // The glyph is drawn at the font's 10 points: a 10-point square, centred.
        XCTAssertEqual(element.frame, elementRect(195, 145, 10, 10))
        XCTAssertEqual(image.source, .symbol(name: "U+E711", weight: 400))
        XCTAssertTrue(image.isTemplate)
        // The label colour of the light appearance.
        XCTAssertEqual(element.tint, PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.85))
        XCTAssertEqual(element.interpolation, .default)
    }

    func testASymbolFollowsTheFontTheImageScaleAndTheForegroundStyle() throws {
        let bold = elementsShow(Image(systemName: "checkmark").font(.system(size: 20, weight: .bold)))
        let (boldElement, boldImage) = try image(in: bold)
        XCTAssertEqual(boldImage.source, .symbol(name: "U+E73E", weight: 700))
        XCTAssertEqual(boldElement.frame, elementRect(190, 140, 20, 20))

        // Large is five quarters of medium: 12.5 points, from 193.75 to
        // 206.25, and drawn on the whole pixels nearest to them.
        let large = elementsShow(Image(systemName: "checkmark").imageScale(.large))
        XCTAssertEqual(try image(in: large).element.frame, elementRect(194, 144, 12, 12))

        let red = elementsShow(Image(systemName: "checkmark").foregroundStyle(Color.red))
        XCTAssertEqual(try image(in: red).element.tint, PlatformColor(red: 1, green: 59 / 255, blue: 48 / 255))

        // Palette and hierarchical rendering come to one tint: the first style.
        let palette = elementsShow(Image(systemName: "checkmark").symbolRenderingMode(.palette)
            .foregroundStyle(Color.red, Color.blue))
        XCTAssertEqual(try image(in: palette).element.tint, PlatformColor(red: 1, green: 59 / 255, blue: 48 / 255))
    }

    func testAFilledVariantWithoutAGlyphUsesItsOutlineAndAnUnknownNameAPlaceholder() throws {
        let filled = elementsShow(Image(systemName: "minus.circle.fill"))
        XCTAssertEqual(try image(in: filled).image.source, .symbol(name: "U+ECC9", weight: 400))
        // A missing icon does not stop the app: it shows the Unknown glyph.
        let unknown = elementsShow(Image(systemName: "no.such.symbol"))
        XCTAssertEqual(try image(in: unknown).image.source, .symbol(name: "U+E9CE", weight: 400))
        XCTAssertEqual(try image(in: unknown).element.frame, elementRect(195, 145, 10, 10))
    }

    func testEverySymbolLADNamesHasAGlyph() {
        let names = [
            "arrow.turn.up.right", "arrow.up", "arrow.up.forward.app", "arrow.up.right.square", "checkmark",
            "checkmark.circle", "chevron.down", "chevron.up", "chevron.up.chevron.down", "circle", "clock", "cube", "cube.transparent", "doc.on.doc", "doc.text",
            "exclamationmark.circle", "exclamationmark.triangle", "eye", "eye.slash", "grid", "line.3.horizontal",
            "list.bullet.rectangle", "magnifyingglass", "minus.circle", "minus.circle.fill", "paperclip", "pencil",
            "person.crop.circle", "photo", "play.fill", "scope", "sparkle", "square.and.arrow.down",
            "square.split.diagonal", "stop.circle", "stop.fill", "terminal", "xmark", "xmark.circle.fill",
            "backward.end.fill", "checkmark.shield", "forward.end.fill", "hand.raised", "play.square.stack", "text.bubble",
            "xmark.shield",
            // The shim's own disclosure indicator.
            "chevron.right",
        ]
        XCTAssertEqual(names.filter { _SymbolNames.codePoint(for: $0) == nil }, [])
    }

    func testAHostWithAPlatformMeasuresImagesThroughIt() {
        let shown = elementsShow(EmptyView())
        let platform: any _Platform = shown.host.platform
        // The glyph's own size, not the estimate from a line of text (20).
        XCTAssertEqual(platform.symbolSize("xmark", font: .system(size: 10), scale: .medium), CGSize(width: 10, height: 10))
        XCTAssertEqual(platform.symbolSize("xmark", font: .system(size: 16), scale: .small), CGSize(width: 12, height: 12))
        XCTAssertNil(platform.imageSize(named: "nowhere-at-all", bundle: nil))
    }

    func testAnOriginalSymbolIsNotTinted() throws {
        let shown = elementsShow(Image(systemName: "xmark").renderingMode(.original))
        let (element, image) = try self.image(in: shown)
        XCTAssertFalse(image.isTemplate)
        XCTAssertNil(element.tint)
    }

    // MARK: Bitmaps

    /// Two pixels side by side: opaque red, then blue at half alpha, not premultiplied.
    private func redThenBlue() throws -> CGImage {
        try XCTUnwrap(makeBitmap(width: 2, height: 1, bytes: [255, 0, 0, 255, 0, 0, 255, 128],
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)))
    }

    func testABitmapsPixelsReachThePlatformPremultiplied() throws {
        let shown = elementsShow(Image(decorative: try redThenBlue(), scale: 1))
        let (element, image) = try self.image(in: shown)
        XCTAssertEqual(element.frame, elementRect(199, 150, 2, 1))
        XCTAssertEqual(image.source, .pixels(.rgba8Premultiplied))
        XCTAssertFalse(image.isTemplate)
        XCTAssertNil(element.tint)
        let pixels = try XCTUnwrap(image.pixels)
        // The headless platform keeps BGRA.
        XCTAssertTrue(pixels.pixel(x: 0, y: 0) == (0, 0, 255, 255))
        XCTAssertTrue(pixels.pixel(x: 1, y: 0) == (128, 0, 0, 128), "\(pixels.pixel(x: 1, y: 0))")
    }

    func testABitmapIsTurnedUprightByItsOrientation() throws {
        // Turned a quarter clockwise, the left pixel is on top.
        let right = elementsShow(Image(decorative: try redThenBlue(), scale: 1, orientation: .right))
        let turned = try XCTUnwrap(try image(in: right).image.pixels)
        XCTAssertEqual(turned.width, 1)
        XCTAssertEqual(turned.height, 2)
        XCTAssertEqual(turned.pixel(x: 0, y: 0).red, 255)
        XCTAssertEqual(turned.pixel(x: 0, y: 1).blue, 128)
        // A quarter anticlockwise, the right pixel is.
        let left = elementsShow(Image(decorative: try redThenBlue(), scale: 1, orientation: .left))
        let back = try XCTUnwrap(try image(in: left).image.pixels)
        XCTAssertEqual(back.pixel(x: 0, y: 0).blue, 128)
        XCTAssertEqual(back.pixel(x: 0, y: 1).red, 255)
        // Mirrored, the two swap.
        let mirrored = elementsShow(Image(decorative: try redThenBlue(), scale: 1, orientation: .upMirrored))
        XCTAssertEqual(try XCTUnwrap(try image(in: mirrored).image.pixels).pixel(x: 0, y: 0).blue, 128)
    }

    func testAWindowsOrderedBitmapIsRead() throws {
        // Premultiplied alpha first in a little-endian 32-bit word: B, G, R, A in memory.
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let bitmap = try XCTUnwrap(makeBitmap(width: 1, height: 1, bytes: [10, 20, 30, 255], bitmapInfo: info))
        let shown = elementsShow(Image(decorative: bitmap, scale: 1))
        let pixel = try XCTUnwrap(try image(in: shown).image.pixels).pixel(x: 0, y: 0)
        XCTAssertTrue(pixel == (10, 20, 30, 255), "\(pixel)")
    }

    func testAnAppKitImageShowsItsBitmapAtItsSizeInPoints() throws {
        let nsImage = NSImage(cgImage: try redThenBlue(), size: NSSize(width: 1, height: 0.5))
        let shown = elementsShow(Image(nsImage: nsImage).resizable().frame(width: 40, height: 20))
        let (element, image) = try self.image(in: shown)
        // Two pixels in one point: two pixels per point.
        XCTAssertEqual(image.scale, 2)
        XCTAssertEqual(image.size, CGSize(width: 1, height: 0.5))
        // The element is given the node's frame; the platform stretches the image to it.
        XCTAssertEqual(element.frame, elementRect(180, 140, 40, 20))

        // A template AppKit image is tinted.
        let template = NSImage(cgImage: try redThenBlue(), size: NSSize(width: 2, height: 1))
        template.isTemplate = true
        let tinted = elementsShow(Image(nsImage: template))
        XCTAssertTrue(try self.image(in: tinted).image.isTemplate)
        XCTAssertNotNil(try self.image(in: tinted).element.tint)

        // An empty image shows nothing.
        let empty = elementsShow(Image(nsImage: NSImage(size: NSSize(width: 4, height: 4))))
        XCTAssertNil(try XCTUnwrap(empty.first(HeadlessImageElement.self)).image)
    }

    func testAnAppKitImageThePlatformMadeIsShownAsItIs() throws {
        Platform.install(HeadlessPlatform())
        // A file's icon, as LAD's Open With menu shows applications'; the
        // headless platform's icons have no pixels.
        let icon = NSWorkspace.shared.icon(forFile: "C:\\Notes.md")
        icon.size = NSSize(width: 16, height: 16)
        let picture = try XCTUnwrap(icon._platformPicture)
        let shown = elementsShow(Image(nsImage: icon))
        let (element, image) = try self.image(in: shown)
        XCTAssertTrue(image === picture, "the platform's own image")
        XCTAssertFalse(image.isTemplate)
        XCTAssertEqual(element.frame.size, CGSize(width: 16, height: 16), "at the image's size, which the platform stretches it to")
        XCTAssertNil(NSImage(cgImage: try redThenBlue(), size: .zero)._platformPicture, "an image with bitmaps is not one")
    }

    func testRenderingModeAndInterpolationReachTheElement() throws {
        let bitmap = try redThenBlue()
        let template = elementsShow(Image(decorative: bitmap, scale: 1).renderingMode(.template).foregroundStyle(Color.blue))
        XCTAssertTrue(try image(in: template).image.isTemplate)
        XCTAssertEqual(try image(in: template).element.tint, PlatformColor(red: 0, green: 122 / 255, blue: 1))

        let sharp = elementsShow(Image(decorative: bitmap, scale: 1).interpolation(.none))
        XCTAssertEqual(try image(in: sharp).element.interpolation, ImageInterpolation.none)
        let smooth = elementsShow(Image(decorative: bitmap, scale: 1).interpolation(.high))
        XCTAssertEqual(try image(in: smooth).element.interpolation, .high)
        let medium = elementsShow(Image(decorative: bitmap, scale: 1).interpolation(.medium))
        XCTAssertEqual(try image(in: medium).element.interpolation, .default)
        // Without an interpolation, an image that is not antialiased keeps hard edges.
        let hard = elementsShow(Image(decorative: bitmap, scale: 1).antialiased(false))
        XCTAssertEqual(try image(in: hard).element.interpolation, ImageInterpolation.none)
    }

    private struct Recoloured: View {
        var color: Color
        let bitmap: CGImage
        var body: some View {
            Image(decorative: bitmap, scale: 1).renderingMode(.template).foregroundStyle(color)
        }
    }

    func testAnUpdateKeepsThePlatformImageAndChangesTheTint() throws {
        let bitmap = try redThenBlue()
        let shown = elementsShow(Recoloured(color: .red, bitmap: bitmap))
        let first = try image(in: shown)
        shown.show(Recoloured(color: .blue, bitmap: bitmap))
        let second = try image(in: shown)
        XCTAssertTrue(first.element === second.element)
        XCTAssertTrue(first.image === second.image, "the same bitmap is not converted again")
        XCTAssertEqual(second.element.tint, PlatformColor(red: 0, green: 122 / 255, blue: 1))
    }

    // MARK: Named images

    /// The header of a PNG file of `width` by `height` pixels, which is all
    /// the headless platform reads.
    private func pngHeader(width: UInt8, height: UInt8) -> Data {
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8)
            + [0, 0, 0, width, 0, 0, 0, height, 8, 6, 0, 0, 0])
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-images-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testANamedImageIsFoundAsAFileAtTheHighestScale() throws {
        let folder = try temporaryFolder()
        try pngHeader(width: 8, height: 4).write(to: folder.appendingPathComponent("icon@2x.png"))
        try pngHeader(width: 4, height: 2).write(to: folder.appendingPathComponent("icon.png"))
        try pngHeader(width: 3, height: 3).write(to: folder.appendingPathComponent("plain.jpg"))
        let icon = try XCTUnwrap(_BundleImages.file(named: "icon", inDirectory: folder))
        XCTAssertEqual(icon.url.lastPathComponent, "icon@2x.png")
        XCTAssertEqual(icon.scale, 2)
        XCTAssertEqual(_BundleImages.file(named: "plain", inDirectory: folder)?.scale, 1)
        XCTAssertEqual(_BundleImages.file(named: "plain.jpg", inDirectory: folder)?.url.lastPathComponent, "plain.jpg")
        XCTAssertNil(_BundleImages.file(named: "missing", inDirectory: folder))
    }

    func testANamedImageIsFoundInAnAssetCatalogueFolder() throws {
        let folder = try temporaryFolder()
        let set = folder.appendingPathComponent("Assets.xcassets/Icons/logo.imageset")
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
        try pngHeader(width: 2, height: 2).write(to: set.appendingPathComponent("logo.png"))
        try pngHeader(width: 4, height: 4).write(to: set.appendingPathComponent("logo@2x.png"))
        let contents = """
            {"images": [{"idiom": "universal", "filename": "logo.png", "scale": "1x"},
                        {"idiom": "universal", "filename": "logo@2x.png", "scale": "2x"},
                        {"idiom": "universal", "scale": "3x"}],
             "properties": {"template-rendering-intent": "template"}}
            """
        try Data(contents.utf8).write(to: set.appendingPathComponent("Contents.json"))
        let logo = try XCTUnwrap(_BundleImages.file(named: "logo", inDirectory: folder))
        XCTAssertEqual(logo.url.lastPathComponent, "logo@2x.png")
        XCTAssertEqual(logo.scale, 2)
        XCTAssertTrue(logo.isTemplate)
    }

    func testANamedImageInABundleIsShownAtItsSizeInPoints() throws {
        let folder = try temporaryFolder()
        let bundle = try XCTUnwrap(Bundle(url: folder))
        let resources = bundle.resourceURL ?? folder
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try pngHeader(width: 40, height: 20).write(to: resources.appendingPathComponent("banner@2x.png"))
        let shown = elementsShow(Image("banner", bundle: bundle))
        let (element, image) = try self.image(in: shown)
        XCTAssertEqual(image.source, .encoded(type: "public.png"))
        XCTAssertEqual(element.frame, elementRect(190, 145, 20, 10))
        XCTAssertEqual(element.accessibility.label, "banner")
        // A name that is nowhere shows nothing and takes no space.
        let missing = elementsShow(Image("nowhere", bundle: bundle))
        XCTAssertNil(missing.first(HeadlessImageElement.self)?.image)
    }
}

@MainActor
final class CanvasElementTests: XCTestCase {
    private func canvas(in shown: ElementsShown) throws -> HeadlessCanvasElement {
        try XCTUnwrap(shown.first(HeadlessCanvasElement.self), shown.root.describe())
    }

    func testACanvasDrawsWhatItsRendererRecorded() throws {
        let shown = elementsShow(Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.red))
            context.stroke(Path(CGRect(x: 1, y: 1, width: 2, height: 2)), with: .foreground, lineWidth: 2)
        }
        .frame(width: 40, height: 20))
        let canvas = try canvas(in: shown)
        XCTAssertEqual(canvas.frame, elementRect(180, 140, 40, 20))
        XCTAssertEqual(canvas.canvasSize, CGSize(width: 40, height: 20))
        XCTAssertEqual(canvas.commands.count, 2, "plain operations need no saved state")
        guard case .fill(let path, let paint, let evenOdd) = canvas.commands[0] else { return XCTFail("\(canvas.commands)") }
        XCTAssertEqual(path, Path(CGRect(x: 0, y: 0, width: 40, height: 20))._platformPath)
        XCTAssertEqual(paint, .color(PlatformColor(red: 1, green: 59 / 255, blue: 48 / 255)))
        XCTAssertFalse(evenOdd)
        guard case .stroke(_, let strokePaint, let style) = canvas.commands[1] else { return XCTFail("\(canvas.commands)") }
        // The foreground is the label colour.
        XCTAssertEqual(strokePaint, .color(PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.85)))
        XCTAssertEqual(style.lineWidth, 2)
    }

    func testEachOperationCarriesItsClipOpacityAndTransform() throws {
        let shown = elementsShow(Canvas { context, _ in
            context.translateBy(x: 5, y: 6)
            context.opacity = 0.5
            context.clip(to: Path(CGRect(x: 0, y: 0, width: 10, height: 10)), style: FillStyle(eoFill: true))
            context.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)), with: .style(Color.blue))
            context.clip(to: Path(CGRect(x: 0, y: 0, width: 2, height: 2)), options: .inverse)
            context.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)), with: .color(.green))
        }
        .frame(width: 30, height: 30)
        .foregroundStyle(Color.blue))
        let commands = try canvas(in: shown).commands
        XCTAssertEqual(commands.count, 13)
        guard case .saveState = commands[0],
              case .clip(let clip, let clipEvenOdd) = commands[1],
              case .setOpacity(let opacity) = commands[2],
              case .concatenate(let transform) = commands[3],
              case .fill = commands[4],
              case .restoreState = commands[5] else { return XCTFail("\(commands)") }
        // The clip was moved by the transform in force when it was added.
        XCTAssertEqual(clip, Path(CGRect(x: 5, y: 6, width: 10, height: 10))._platformPath)
        XCTAssertTrue(clipEvenOdd)
        XCTAssertEqual(opacity, 0.5)
        XCTAssertEqual(transform, PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: 5, ty: 6))
        // The inverse clip is the canvas with the shape cut out.
        guard case .clip(let inverse, let inverseEvenOdd) = commands[8] else { return XCTFail("\(commands)") }
        var outside = Path(CGRect(x: 0, y: 0, width: 30, height: 30))
        outside.addPath(Path(CGRect(x: 5, y: 6, width: 2, height: 2)))
        XCTAssertEqual(inverse, outside._platformPath)
        XCTAssertTrue(inverseEvenOdd)
    }

    private struct Counted: View {
        var colour: Color
        var size: CGFloat
        var body: some View {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colour))
            }
            .frame(width: size, height: size)
        }
    }

    func testACanvasRedrawsOnlyWhenUpdatedOrResized() throws {
        let shown = elementsShow(Counted(colour: .red, size: 20))
        let canvas = try canvas(in: shown)
        XCTAssertEqual(canvas.drawCount, 1)
        // A second commit with nothing changed pushes nothing.
        shown.host.update()
        XCTAssertEqual(canvas.drawCount, 1)
        shown.show(Counted(colour: .blue, size: 20))
        XCTAssertEqual(canvas.drawCount, 2)
        guard case .fill(_, let paint, _) = canvas.commands[0] else { return XCTFail("\(canvas.commands)") }
        XCTAssertEqual(paint, .color(PlatformColor(red: 0, green: 122 / 255, blue: 1)))
        shown.show(Counted(colour: .blue, size: 30))
        XCTAssertEqual(canvas.drawCount, 3)
        XCTAssertEqual(canvas.canvasSize, CGSize(width: 30, height: 30))
    }

    func testTheRendererNeverRunsDuringLayout() {
        let host = layoutViewsHost(Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.red))
        })
        let node = host.layoutNodes(of: _CanvasNode<EmptyView>.self).first
        XCTAssertEqual(node?.frame, layoutRect(0, 0, 400, 300), "a canvas takes what it is offered")
        XCTAssertEqual(node?.renderCount, 0)
    }
}
