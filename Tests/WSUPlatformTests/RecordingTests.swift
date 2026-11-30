import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class RecordingTests: XCTestCase {
    private func names(_ elements: [HeadlessElement]) -> [String] {
        elements.map { $0.accessibility.identifier ?? "?" }
    }

    // MARK: Tree

    func testInsertChildAppendsByDefaultAndHonoursTheIndex() {
        let f = Fixture()
        f.container(rect(0, 0, 1, 1), name: "a")
        f.container(rect(0, 0, 1, 1), name: "b")
        let c = f.platform.makeContainer() as! HeadlessElement
        c.accessibility.identifier = "c"
        f.root.insertChild(c, at: 1)
        XCTAssertEqual(names(f.root.children), ["a", "c", "b"])
        f.root.insertChild(c, at: 0)
        XCTAssertEqual(names(f.root.children), ["c", "a", "b"])
        // The index counts the children after the child left its old place.
        f.root.insertChild(c, at: 2)
        XCTAssertEqual(names(f.root.children), ["a", "b", "c"])
    }

    func testInsertChildRemovesTheChildFromItsPreviousParent() {
        let f = Fixture()
        let a = f.container(rect(0, 0, 10, 10), name: "a")
        let b = f.container(rect(0, 0, 10, 10), name: "b")
        let child = f.container(rect(0, 0, 1, 1), in: a, name: "child")
        b.insertChild(child, at: nil)
        XCTAssertTrue(a.children.isEmpty)
        XCTAssertEqual(names(b.children), ["child"])
        XCTAssertTrue(child.parent === b)
    }

    func testRemoveFromParent() {
        let f = Fixture()
        let a = f.container(rect(0, 0, 10, 10), name: "a")
        f.container(rect(0, 0, 10, 10), name: "b")
        a.removeFromParent()
        XCTAssertEqual(names(f.root.children), ["b"])
        XCTAssertNil(a.parent)
        XCTAssertNil(a.window)
        a.removeFromParent()
        XCTAssertNil(a.parent)
    }

    func testAnElementKnowsItsParentAndWindow() {
        let f = Fixture()
        let detached = f.platform.makeContainer() as! HeadlessElement
        let child = f.platform.makeContainer() as! HeadlessElement
        detached.insertChild(child, at: nil)
        XCTAssertNil(child.window)
        XCTAssertTrue(child.parent === detached)
        XCTAssertTrue(f.root.window === f.window)
        f.root.insertChild(detached, at: nil)
        XCTAssertTrue(child.window === f.window)
        XCTAssertTrue(child.topAncestor === f.root)
        f.window.close()
        XCTAssertNil(child.window, "a closed window shows nothing")
    }

    func testEachFactoryMakesItsKind() {
        let platform = HeadlessPlatform()
        let kinds: [ElementKind] = [
            platform.makeContainer().kind, platform.makeText().kind, platform.makeShape().kind,
            platform.makeImageElement().kind, platform.makeCanvas().kind, platform.makeSwapChain().kind,
            platform.makeScroll().kind, platform.makeControl(.slider).kind, platform.makeField(.secureField).kind,
            platform.makeHeadlessWindow().root.kind,
        ]
        XCTAssertEqual(kinds, [.container, .text, .shape, .image, .canvas, .swapChain, .scroll, .control(.slider),
                               .control(.secureField), .container])
        XCTAssertEqual(Set(kinds).count, 9)
    }

    func testElementsAreFoundByIdentifierInEveryLayer() {
        let f = Fixture()
        let group = f.container(rect(0, 0, 10, 10))
        let deep = f.container(rect(0, 0, 1, 1), in: group, name: "deep")
        let sheet = f.platform.makeContainer() as! HeadlessElement
        sheet.accessibility.identifier = "sheet"
        _ = f.window.showSheet(sheet, size: CGSize(width: 10, height: 10))
        XCTAssertTrue(f.window.element(withIdentifier: "deep") === deep)
        XCTAssertTrue(f.window.element(withIdentifier: "sheet") === sheet)
        XCTAssertNil(f.window.element(withIdentifier: "missing"))
        XCTAssertEqual(f.window.layers.count, 2)
        XCTAssertEqual(f.root.subtree.count, 3)
    }

    // MARK: Properties

    func testEveryElementPropertyReadsBack() {
        let f = Fixture()
        let e = f.platform.makeContainer()
        let menu = f.platform.makeMenu(title: "Context")
        e.frame = rect(1, 2, 3, 4)
        e.transform = PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: 5, ty: 6)
        e.opacity = 0.5
        e.isHidden = true
        e.clip = .rect(rect(0, 0, 3, 4))
        e.background = .white
        e.shadow = PlatformShadow(color: .black, radius: 3, offset: CGSize(width: 1, height: 2))
        e.isHitTestable = false
        e.isEnabled = false
        e.cursor = .iBeam
        e.tooltip = "tip"
        e.tracksPointer = true
        e.isFocusable = true
        e.contextMenu = menu
        e.accessibility = PlatformAccessibility(role: .slider, label: "Label", identifier: "id", toggleState: .mixed,
                                                range: AccessibilityRange(value: 3, minimum: 0, maximum: 10))
        e.dropHandlers = DropHandlers()
        let cursorImage = f.platform.makeSymbolImage(named: "Hand", pointSize: 16, weight: 400)
        e.setCursorImage(cursorImage, hotSpot: point(4, 2))
        XCTAssertEqual(e.frame, rect(1, 2, 3, 4))
        XCTAssertEqual(e.transform, PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: 5, ty: 6))
        XCTAssertEqual(e.opacity, 0.5)
        XCTAssertTrue(e.isHidden)
        XCTAssertEqual(e.clip, .rect(rect(0, 0, 3, 4)))
        XCTAssertEqual(e.background, .white)
        XCTAssertEqual(e.shadow?.radius, 3)
        XCTAssertFalse(e.isHitTestable)
        XCTAssertFalse(e.isEnabled)
        XCTAssertEqual(e.cursor, .iBeam)
        XCTAssertEqual(e.tooltip, "tip")
        XCTAssertTrue(e.tracksPointer)
        XCTAssertTrue(e.isFocusable)
        XCTAssertTrue(e.contextMenu === menu)
        XCTAssertEqual(e.accessibility.label, "Label")
        XCTAssertEqual(e.accessibility.toggleState, .mixed)
        XCTAssertEqual(e.accessibility.range, AccessibilityRange(value: 3, minimum: 0, maximum: 10))
        XCTAssertNotNil(e.dropHandlers)
        let headless = e as! HeadlessElement
        XCTAssertTrue(headless.cursorImage === cursorImage)
        XCTAssertEqual(headless.cursorHotSpot, point(4, 2))
        XCTAssertEqual(e.cursor, .iBeam, "the image is recorded beside the cursor")
        e.setCursorImage(nil, hotSpot: .zero)
        XCTAssertNil(headless.cursorImage, "nil goes back to the cursor")
    }

    func testNewAccessibilityAndBitmapFieldsHaveDefaults() {
        let accessibility = PlatformAccessibility(role: .toggle)
        XCTAssertEqual(accessibility.toggleState, AccessibilityToggleState.none)
        XCTAssertNil(accessibility.range)
        XCTAssertEqual(PlatformBitmap(width: 1, height: 1, bytesPerRow: 4, data: Data(count: 4)).scale, 1)
    }

    func testElementContentReadsBack() {
        let f = Fixture()
        let run = TextRun("Hi", font: FontDescription(size: 12), color: .black)
        let text = f.platform.makeText() as! HeadlessTextElement
        text.setText([run, run], options: TextLayoutOptions(lineLimit: 2))
        text.isSelectable = true
        XCTAssertEqual(text.runs, [run, run])
        XCTAssertEqual(text.options.lineLimit, 2)
        XCTAssertEqual(text.string, "HiHi")
        XCTAssertTrue(text.isSelectable)

        let shape = f.platform.makeShape() as! HeadlessShapeElement
        let path = PlatformPath([.ellipse(in: rect(0, 0, 4, 4))])
        shape.setShape(path, fill: .color(.white), usesEvenOddFill: true, stroke: nil, strokeStyle: StrokeStyle(lineWidth: 2))
        XCTAssertEqual(shape.path, path)
        XCTAssertEqual(shape.fill, .color(.white))
        XCTAssertTrue(shape.usesEvenOddFill)
        XCTAssertNil(shape.stroke)
        XCTAssertEqual(shape.strokeStyle.lineWidth, 2)

        let imageElement = f.platform.makeImageElement() as! HeadlessImageElement
        let symbol = f.platform.makeSymbolImage(named: "Add", pointSize: 16, weight: 400)
        imageElement.setImage(symbol, interpolation: .high, tint: .white)
        XCTAssertTrue(imageElement.image === symbol)
        XCTAssertEqual(imageElement.interpolation, .high)
        XCTAssertEqual(imageElement.tint, .white)
    }

    func testControlAndFieldPropertiesReadBackAsSet() {
        let f = Fixture()
        let control = f.platform.makeControl(.slider) as! HeadlessControl
        let menu = f.platform.makeMenu(title: "M")
        control.title = "Volume"
        control.controlSize = .small
        control.prominence = .prominent
        control.setRange(minimum: 0, maximum: 10, step: 2)
        control.value = 42  // recorded as set, not clamped
        control.items = ["a"]
        control.setProgressStyle(isIndeterminate: true, isCircular: true)
        control.setColor(.white, supportsAlpha: true)
        control.menu = menu
        XCTAssertEqual(control.title, "Volume")
        XCTAssertEqual(control.controlSize, .small)
        XCTAssertEqual(control.prominence, .prominent)
        XCTAssertEqual([control.minimum, control.maximum, control.step], [0, 10, 2])
        XCTAssertEqual(control.value, 42)
        XCTAssertEqual(control.items, ["a"])
        XCTAssertTrue(control.isIndeterminate && control.isCircular)
        XCTAssertEqual(control.color, .white)
        XCTAssertTrue(control.supportsAlpha)
        XCTAssertTrue(control.menu === menu)

        let field = f.platform.makeField(.textField) as! HeadlessField
        field.text = "hello"
        field.placeholder = "Name"
        field.setFont(FontDescription(size: 20), color: .white)
        field.isEditable = false
        field.isPlain = true
        field.alignment = .center
        field.selection = NSRange(location: 1, length: 3)
        XCTAssertEqual(field.text, "hello")
        XCTAssertEqual(field.placeholder, "Name")
        XCTAssertEqual(field.font?.size, 20)
        XCTAssertEqual(field.textColor, .white)
        XCTAssertFalse(field.isEditable)
        XCTAssertTrue(field.isPlain)
        XCTAssertEqual(field.alignment, .center)
        XCTAssertEqual(field.selection, NSRange(location: 1, length: 3))
        field.selection = NSRange(location: 4, length: 10)
        XCTAssertEqual(field.selection, NSRange(location: 4, length: 1), "the selection is clamped to the text")
        field.text = "hi"
        XCTAssertEqual(field.selection, NSRange(location: 2, length: 0))
    }

    func testWindowPropertiesReadBack() {
        let f = Fixture()
        let owner = f.platform.makeHeadlessWindow()
        let bar = f.platform.makeMenu(title: "Bar")
        let w = f.window
        w.title = "Doc"
        w.style = [.titled, .resizable]
        w.minimumContentSize = CGSize(width: 100, height: 50)
        w.owner = owner
        w.isAlwaysOnTop = true
        w.opacity = 0.9
        w.menuBar = bar
        w.dragRegions = [rect(0, 0, 100, 30)]
        w.isDocumentEdited = true
        w.beginDrag()
        XCTAssertEqual(w.title, "Doc")
        XCTAssertEqual(w.style, [.titled, .resizable])
        XCTAssertEqual(w.minimumContentSize, CGSize(width: 100, height: 50))
        XCTAssertTrue(w.owner === owner)
        XCTAssertTrue(w.isAlwaysOnTop)
        XCTAssertEqual(w.opacity, 0.9)
        XCTAssertTrue(w.menuBar === bar)
        XCTAssertTrue((bar as! HeadlessMenu).isMenuBar)
        XCTAssertEqual(w.dragRegions, [rect(0, 0, 100, 30)])
        XCTAssertTrue(w.isDocumentEdited)
        XCTAssertEqual(w.beginDragCount, 1)
        XCTAssertEqual(w.scale, 1)
        XCTAssertNil(w.focusedElement)
    }

    func testMenuItemsReadBackAndUpdateInPlace() {
        let f = Fixture()
        let menu = f.menu("Edit", [MenuItem(title: "Undo", tag: 1), .separator, MenuItem(title: "Copy", tag: 2)])
        XCTAssertEqual(menu.items.map(\.title), ["Undo", "", "Copy"])
        XCTAssertTrue(menu.items[1].isSeparator)
        menu.updateItem(tag: 2, to: MenuItem(title: "Copy All", tag: 2, isEnabled: false))
        XCTAssertEqual(menu.item(tagged: 2)?.title, "Copy All")
        XCTAssertEqual(menu.item(tagged: 2)?.isEnabled, false)
        menu.title = "Edit 2"
        XCTAssertEqual(menu.title, "Edit 2")
    }

    // MARK: Coordinates

    func testConvertToWindowFollowsFramesTransformsAndScrollOffsets() {
        let f = Fixture()
        let a = f.container(rect(10, 10, 100, 100))
        let b = f.container(rect(20, 30, 50, 50), in: a)
        let c = f.container(rect(5, 5, 10, 10), in: b)
        XCTAssertEqual(c.convertToWindow(point(1, 2)), point(36, 47))
        XCTAssertEqual(c.convertFromWindow(point(36, 47)), point(1, 2))

        // Scaled by 2 about its top-left corner: local (3, 4) is (6, 8) from (100, 100).
        let scaled = f.container(rect(100, 100, 10, 10))
        scaled.transform = PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0)
        XCTAssertEqual(scaled.convertToWindow(point(3, 4)), point(106, 108))
        XCTAssertEqual(scaled.convertFromWindow(point(106, 108)), point(3, 4))

        // Content scrolled down by 40 shows its y = 50 at the viewport's y = 10.
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(0, 200, 100, 100)
        f.root.insertChild(scroll, at: nil)
        let content = f.container(rect(0, 0, 100, 500), in: scroll)
        scroll.setOffset(point(0, 40), animated: false)
        XCTAssertEqual(content.convertToWindow(point(0, 50)), point(0, 210))
        XCTAssertEqual(content.convertFromWindow(point(0, 210)), point(0, 50))
    }

    // MARK: Description

    func testDescribeDumpsTheSubtree() {
        let f = Fixture()
        f.window.title = "Main"
        let a = f.container(rect(10, 20, 30, 40), name: "a")
        a.isHidden = true
        let text = f.platform.makeText() as! HeadlessTextElement
        text.frame = rect(0, 0, 50, 12.5)
        text.setText([TextRun("Hi\nthere", font: FontDescription(size: 10), color: .black)], options: TextLayoutOptions())
        f.root.insertChild(text, at: nil)
        let button = f.control(.button, rect(5, 5, 40, 32))
        button.title = "OK"
        button.isEnabled = false
        XCTAssertEqual(f.window.describe(), """
            window "Main" (0, 0, 400, 332) content=(400, 300) visible active
              container (0, 0, 400, 300)
                container (10, 20, 30, 40) hidden id=a
                text (0, 0, 50, 12.5) "Hi\\nthere"
                control.button (5, 5, 40, 32) "OK" disabled focusable
            """)
    }
}

@MainActor
final class MeasurementTests: XCTestCase {
    private let platform = HeadlessPlatform()

    private func measure(_ text: String, size: Double = 10, width: CGFloat = .infinity,
                         options: TextLayoutOptions = TextLayoutOptions()) -> CGSize {
        platform.measureText([TextRun(text, font: FontDescription(size: size), color: .black)], options: options,
                             proposed: CGSize(width: width, height: .infinity))
    }

    private func assertSize(_ size: CGSize, _ width: Double, _ height: Double, file: StaticString = #filePath,
                            line: UInt = #line) {
        XCTAssertEqual(Double(size.width), width, accuracy: 1e-9, "width", file: file, line: line)
        XCTAssertEqual(Double(size.height), height, accuracy: 1e-9, "height", file: file, line: line)
    }

    func testOneLineIsCharactersTimesWidthByOneLineHeight() {
        // 5 characters of 0.6 x 10 = 6; one line of 1.2 x 10 = 12.
        assertSize(measure("hello"), 30, 12)
        assertSize(measure("hello", size: 20), 60, 24)
    }

    func testTextWrapsAtWholeCharactersWhenNarrower() {
        // 10 characters of 6: 4 fit in 25, so lines of 4, 4 and 2.
        assertSize(measure("abcdefghij", width: 25), 24, 36)
        // A character wider than the proposal still takes a line of its own.
        assertSize(measure("ab", width: 3), 6, 24)
    }

    func testTextDoesNotWrapWhenTheProposalIsWideEnough() {
        assertSize(measure("abcdefghij", width: 60), 60, 12)
        assertSize(measure("abcdefghij", width: 1000), 60, 12)
        assertSize(measure("abcdefghij"), 60, 12)
    }

    func testTheLineLimitStopsTheText() {
        assertSize(measure("abcdefghij", width: 25, options: TextLayoutOptions(lineLimit: 2)), 24, 24)
        assertSize(measure("abcdefghij", width: 25, options: TextLayoutOptions(lineLimit: 1)), 24, 12)
        assertSize(measure("a\nb\nc", options: TextLayoutOptions(lineLimit: 2)), 6, 24)
        assertSize(measure("abcdefghij", width: 25, options: TextLayoutOptions(lineLimit: 0)), 24, 36)
    }

    func testNewlinesBreakLines() {
        assertSize(measure("ab\ncdef"), 24, 24)
        assertSize(measure("ab\n"), 12, 24)
        assertSize(measure("\n"), 0, 24)
    }

    func testMixedSizesTakeTheLargestFontPerLine() {
        let runs = [TextRun("ab", font: FontDescription(size: 10), color: .black),
                    TextRun("cd", font: FontDescription(size: 20), color: .black)]
        // 2 x 6 + 2 x 12 wide; the line is 1.2 x 20 high.
        assertSize(platform.measureText(runs, options: TextLayoutOptions(), proposed: CGSize(width: CGFloat.infinity, height: .infinity)), 36, 24)
        // At 20 wide: "ab" (12, line 12), "c" (12, line 24), "d" (12, line 24).
        assertSize(platform.measureText(runs, options: TextLayoutOptions(), proposed: CGSize(width: 20, height: 100)), 12, 60)
    }

    func testLineSpacingAndTrackingAddSpace() {
        assertSize(measure("a\nb", options: TextLayoutOptions(lineSpacing: 3)), 6, 27)
        let tracked = TextRun("abc", font: FontDescription(size: 10), color: .black, tracking: 1)
        assertSize(platform.measureText([tracked], options: TextLayoutOptions(), proposed: CGSize(width: CGFloat.infinity, height: .infinity)), 21, 12)
    }

    func testEmptyText() {
        assertSize(platform.measureText([], options: TextLayoutOptions(), proposed: .zero), 0, 0)
        assertSize(measure(""), 0, 12)
    }

    func testTheFactorsArePropertiesOfThePlatform() {
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        assertSize(measure("abc"), 30, 20)
        XCTAssertEqual(platform.metrics(for: FontDescription(size: 10)).lineHeight, 20)
    }

    func testMetricsComeFromTheLineHeight() {
        let metrics = platform.metrics(for: FontDescription(size: 10))
        XCTAssertEqual(metrics.lineHeight, 12, accuracy: 1e-9)
        XCTAssertEqual(metrics.ascent, 9, accuracy: 1e-9)
        XCTAssertEqual(metrics.descent, 3, accuracy: 1e-9)
        XCTAssertEqual(metrics.leading, 0)
        XCTAssertEqual(metrics.capHeight, 6, accuracy: 1e-9)
        XCTAssertEqual(metrics.xHeight, 4.5, accuracy: 1e-9)
    }

    func testABaselineIsItsLinesAscentBelowTheLinesTop() {
        func run(_ text: String, _ size: Double = 10) -> TextRun {
            TextRun(text, font: FontDescription(size: size), color: .black)
        }
        func assertBaselines(_ runs: [TextRun], width: CGFloat = .infinity, options: TextLayoutOptions = TextLayoutOptions(),
                             _ first: Double, _ last: Double, file: StaticString = #filePath, line: UInt = #line) {
            let baselines = platform.textBaselines(runs, options: options, proposed: CGSize(width: width, height: .infinity))
            XCTAssertEqual(baselines.first, first, accuracy: 1e-9, "first", file: file, line: line)
            XCTAssertEqual(baselines.last, last, accuracy: 1e-9, "last", file: file, line: line)
        }
        // One line 12 high: the baseline is 3/4 of it down.
        assertBaselines([run("abc")], 9, 9)
        // Two lines 12 high: the second baseline is 12 + 9.
        assertBaselines([run("abc\nde")], 9, 21)
        assertBaselines([run("abc\nde")], options: TextLayoutOptions(lineSpacing: 3), 9, 24)
        // A 20-point line (24 high, baseline 18) over a 10-point one: 24 + 9.
        assertBaselines([run("big\n", 20), run("small")], 18, 33)
        // Wrapped into lines of 4, 4 and 2 characters at 25, then limited to two.
        assertBaselines([run("abcdefghij")], width: 25, 9, 33)
        assertBaselines([run("abcdefghij")], width: 25, options: TextLayoutOptions(lineLimit: 2), 9, 21)
        assertBaselines([run("")], 9, 9)
        assertBaselines([], 0, 0)
        // The last baseline plus its line's descent (1/4 of 12) is the measured height.
        let measured = platform.measureText([run("abc\nde")], options: TextLayoutOptions(), proposed: CGSize(width: CGFloat.infinity, height: .infinity))
        XCTAssertEqual(Double(measured.height), 21 + 3, accuracy: 1e-9)
    }

    func testControlSizesFollowTheTable() {
        let f = Fixture()
        let unconstrained = CGSize(width: CGFloat.infinity, height: .infinity)
        let button = f.control(.button)
        button.title = "OK"
        // 2 x 12 padding + 2 characters of 0.6 x 14.
        assertSize(button.measure(unconstrained), 40.8, 32)
        button.controlSize = .small
        assertSize(button.measure(unconstrained), 30.4, 24)
        button.controlSize = .mini
        assertSize(button.measure(unconstrained), 24, 20)
        button.controlSize = .large
        assertSize(button.measure(unconstrained), 51.2, 40)
        button.controlSize = .regular
        button.image = f.platform.makeSymbolImage(named: "Save", pointSize: 16, weight: 400)
        assertSize(button.measure(unconstrained), 60.8, 32)

        let toggle = f.control(.toggle)
        toggle.title = "On"
        assertSize(toggle.measure(unconstrained), 64.8, 32)
        assertSize(f.control(.checkBox).measure(unconstrained), 20, 32)

        let slider = f.control(.slider)
        assertSize(slider.measure(CGSize(width: 150, height: 10)), 150, 32)
        assertSize(slider.measure(unconstrained), 100, 32)
        assertSize(f.field(.textField).measure(CGSize(width: 180, height: CGFloat.infinity)), 180, 32)
        assertSize(f.field(.textEditor).measure(CGSize(width: 200, height: 80)), 200, 80)

        let picker = f.control(.picker)
        picker.items = ["a", "bbb"]
        assertSize(picker.measure(unconstrained), 69.2, 32)
        let segmented = f.control(.segmented)
        segmented.items = ["a", "bb"]
        assertSize(segmented.measure(unconstrained), 73.2, 32)

        let progress = f.control(.progress)
        assertSize(progress.measure(CGSize(width: 120, height: 50)), 120, 4)
        progress.setProgressStyle(isIndeterminate: true, isCircular: true)
        assertSize(progress.measure(unconstrained), 32, 32)
        assertSize(f.control(.colorWell).measure(unconstrained), 56, 32)
        assertSize(f.control(.stepper).measure(unconstrained), 20, 32)
    }

    func testFieldContentHeightUsesTextMeasurement() {
        let f = Fixture()
        let editor = f.field(.textEditor)
        // Empty: one line of the default 14-point font.
        XCTAssertEqual(editor.contentHeight(forWidth: 50), 16.8, accuracy: 1e-9)
        // 10 characters of 8.4: 5 fit in 50, so two lines.
        editor.text = "abcdefghij"
        XCTAssertEqual(editor.contentHeight(forWidth: 50), 33.6, accuracy: 1e-9)
        editor.setFont(FontDescription(size: 10), color: .black)
        XCTAssertEqual(editor.contentHeight(forWidth: 50), 24, accuracy: 1e-9)
    }
}
