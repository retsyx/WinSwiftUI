import Foundation
import XCTest

@testable import WSUPlatform

/// Version 5 of the seam on the headless platform: a window that is not
/// opaque, where the pointer passes through it, and whether a click
/// activates it.
@MainActor
final class TransparencyTests: XCTestCase {
    /// A window that is not opaque and lets the pointer through where it
    /// draws nothing, with a little of everything in it: a blue square at
    /// (20, 20), a half-transparent one at (80, 20), a circle at (140, 20),
    /// an image whose left half is clear at (200, 20), a canvas over the
    /// whole window with a clear fill, a red square at (250, 20) half cut by
    /// a clip, a dashed stroke along y = 115 and text at (250, 80); a hidden
    /// square at (20, 70) and one of opacity 0 at (80, 70).
    private func drawingFixture() -> Fixture {
        let f = Fixture(contentSize: CGSize(width: 300, height: 120))
        f.container(rect(20, 20, 40, 40)).background = PlatformColor(red: 0, green: 0, blue: 1)
        f.container(rect(80, 20, 40, 40)).background = PlatformColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        let circle = f.platform.makeShape() as! HeadlessShapeElement
        circle.frame = rect(140, 20, 40, 40)
        circle.setShape(PlatformPath([.ellipse(in: rect(0, 0, 40, 40))]), fill: .color(PlatformColor(red: 0, green: 1, blue: 0)),
                        usesEvenOddFill: false, stroke: nil, strokeStyle: StrokeStyle(lineWidth: 1))
        f.root.insertChild(circle, at: nil)
        var pixels = Data(count: 4 * 4 * 4)
        for y in 0..<4 {
            for x in 2..<4 {
                pixels[(y * 4 + x) * 4 + 2] = 255
                pixels[(y * 4 + x) * 4 + 3] = 255
            }
        }
        let image = f.platform.makeImage(pixels: pixels, width: 4, height: 4, bytesPerRow: 16, format: .bgra8Premultiplied,
                                         scale: 1)
        let picture = f.platform.makeImageElement() as! HeadlessImageElement
        picture.frame = rect(200, 20, 40, 40)
        picture.setImage(image, interpolation: .none, tint: nil)
        f.root.insertChild(picture, at: nil)
        let canvas = f.platform.makeCanvas() as! HeadlessCanvasElement
        canvas.frame = rect(0, 0, 300, 120)
        canvas.draw([
            .fill(PlatformPath([.rect(rect(0, 0, 300, 120))]), .color(PlatformColor(red: 1, green: 1, blue: 1, alpha: 0)),
                  usesEvenOddRule: false),
            .saveState,
            .clip(PlatformPath([.rect(rect(0, 0, 270, 120))]), usesEvenOddRule: false),
            .fill(PlatformPath([.rect(rect(250, 20, 40, 40))]), .color(PlatformColor(red: 1, green: 0, blue: 0)),
                  usesEvenOddRule: false),
            .restoreState,
            .stroke(PlatformPath([.move(to: point(140, 115)), .line(to: point(240, 115))]),
                    .color(PlatformColor(red: 1, green: 0, blue: 0)), StrokeStyle(lineWidth: 4)),
            .text([TextRun("Hi", font: FontDescription(size: 12), color: .black)], options: TextLayoutOptions(), in: rect(250, 80, 40, 20)),
        ], size: CGSize(width: 300, height: 120))
        f.root.insertChild(canvas, at: nil)
        f.container(rect(20, 70, 40, 40)).isHidden = true
        let faded = f.container(rect(80, 70, 40, 40))
        faded.background = PlatformColor(red: 0, green: 0, blue: 1)
        faded.opacity = 0
        return f
    }

    private let spots: [(CGPoint, Bool, String)] = [
        (point(40, 40), true, "a background"),
        (point(100, 40), true, "a translucent background"),
        (point(60, 90), false, "nothing"),
        (point(160, 40), true, "a shape's fill"),
        (point(142, 22), false, "a shape's frame outside its path"),
        (point(230, 40), true, "an image's opaque pixels"),
        (point(210, 40), false, "an image's clear pixels"),
        (point(260, 40), true, "a canvas's fill"),
        (point(280, 40), false, "a canvas's fill outside its clip"),
        (point(150, 100), false, "a canvas's clear fill"),
        (point(190, 116), true, "a canvas's stroke"),
        (point(260, 90), true, "a canvas's text"),
        (point(40, 90), false, "a hidden element"),
        (point(100, 90), false, "an element of opacity 0"),
    ]

    func testANewWindowIsOpaqueTakesThePointerAndIsActivatedByAClick() {
        let f = Fixture()
        XCTAssertTrue(f.window.isOpaque)
        XCTAssertEqual(f.window.pointerPassThrough, .none)
        XCTAssertTrue(f.window.activatesOnClick)
        XCTAssertTrue(f.window.takesPointer(at: point(10, 10)))
    }

    func testWhereAWindowThatIsNotOpaqueDraws() {
        let f = drawingFixture()
        f.window.pointerPassThrough = .transparent
        for (spot, _, what) in spots {
            XCTAssertTrue(f.window.takesPointer(at: spot), "an opaque window draws everywhere: \(what)")
        }
        f.window.isOpaque = false
        for (spot, draws, what) in spots {
            XCTAssertEqual(f.window.takesPointer(at: spot), draws, what)
        }
        XCTAssertTrue(f.window.takesPointer(at: point(150, -10)), "the title bar is drawn")
        XCTAssertFalse(f.window.takesPointer(at: point(150, -100)), "above the frame is outside the window")
        XCTAssertFalse(f.window.takesPointer(at: point(400, 40)), "and so is beside it")
        f.window.pointerPassThrough = .all
        XCTAssertFalse(spots.contains { f.window.takesPointer(at: $0.0) }, "with all, nowhere")
        f.window.pointerPassThrough = .none
        XCTAssertTrue(spots.allSatisfy { f.window.takesPointer(at: $0.0) }, "with none, everywhere")
    }

    func testPopoversSheetsAndAlertsAreDrawn() throws {
        let f = Fixture()
        f.window.isOpaque = false
        f.window.pointerPassThrough = .transparent
        XCTAssertFalse(f.window.takesPointer(at: point(200, 150)))
        let content = f.platform.makeContainer()
        XCTAssertTrue(f.window.showSheet(content, size: CGSize(width: 100, height: 60)))
        XCTAssertTrue(f.window.takesPointer(at: point(390, 290)), "a sheet takes the whole window")
        f.window.dismissSheet(content)
        XCTAssertFalse(f.window.takesPointer(at: point(390, 290)))
    }

    func testThePointerPassesThroughWhereTheWindowDrawsNothing() {
        let f = Fixture()
        f.window.isOpaque = false
        f.window.pointerPassThrough = .transparent
        let square = f.target("square", rect(20, 20, 40, 40))
        square.background = PlatformColor(red: 0, green: 0, blue: 1)
        let empty = f.target("empty", rect(100, 20, 40, 40))
        empty.tracksPointer = true
        let log = f.log
        empty.input.pointerEntered = { _ in log.add("empty.entered") }
        empty.input.pointerExited = { _ in log.add("empty.exited") }

        XCTAssertFalse(f.window.userClick(at: point(120, 40)), "a click where nothing is drawn passes through")
        XCTAssertEqual(f.log.entries, [], "and reaches nothing of the window's")
        XCTAssertTrue(f.window.userClick(at: point(40, 40)))
        XCTAssertEqual(f.log.entries, ["square.down(20, 20)", "square.up(20, 20)"])

        // A press the window took stays the window's over what it does not
        // draw: its moves and release go where they would in any window.
        f.log.clear()
        f.window.userPointerDown(at: point(40, 40))
        f.window.userPointerMove(to: point(120, 40))
        f.window.userPointerUp(at: point(120, 40))
        XCTAssertEqual(f.log.entries, ["square.down(20, 20)", "empty.entered", "empty.moved(20, 20)", "empty.up(20, 20)"])

        // Hover leaves the window where the pointer passes through it.
        f.window.userPointerMove(to: point(40, 40))
        f.log.clear()
        empty.background = PlatformColor(red: 0, green: 1, blue: 0)
        f.window.userPointerMove(to: point(120, 40))
        XCTAssertEqual(f.log.entries, ["empty.entered", "empty.moved(20, 20)"])
        empty.background = .clear
        f.log.clear()
        XCTAssertFalse(f.window.userPointerMove(to: point(121, 40)))
        XCTAssertEqual(f.log.entries, ["empty.exited"])
        XCTAssertNil(f.window.pointerLocation)
        XCTAssertFalse(f.window.userScroll(at: point(120, 40), delta: CGSize(width: 0, height: 10)))

        f.window.pointerPassThrough = .all
        f.log.clear()
        XCTAssertFalse(f.window.userClick(at: point(40, 40)), "with all, a click on what is drawn passes through too")
        XCTAssertEqual(f.log.entries, [])
    }

    func testAClickDoesNotActivateAWindowThatSaysSo() {
        let f = Fixture()
        let other = f.platform.makeHeadlessWindow()
        other.show(activating: true)
        XCTAssertFalse(f.window.isActive)
        f.window.activatesOnClick = false
        let a = f.target("a", rect(0, 0, 100, 100))
        var activated: Bool?
        a.input.pointerDown = { event in
            activated = event.activatedWindow
            return true
        }
        f.window.userClick(at: point(10, 10))
        XCTAssertFalse(f.window.isActive, "the click did not activate it")
        XCTAssertTrue(other.isActive, "and the active window stayed active")
        XCTAssertEqual(activated, false, "the press reached it, and says it activated nothing")
        f.window.activatesOnClick = true
        f.window.userClick(at: point(10, 10))
        XCTAssertTrue(f.window.isActive)
    }

    func testStrokeContainment() {
        let path = PlatformPath([.roundedRect(rect(0, 0, 100, 50), cornerSize: CGSize(width: 10, height: 10), continuous: false)])
        XCTAssertTrue(HeadlessGeometry.path(path, strokeContains: point(50, 1), lineWidth: 4))
        XCTAssertFalse(HeadlessGeometry.path(path, strokeContains: point(50, 25), lineWidth: 4), "the middle is not the stroke")
        XCTAssertTrue(HeadlessGeometry.path(path, strokeContains: point(99, 25), lineWidth: 4))
        XCTAssertFalse(HeadlessGeometry.path(path, strokeContains: point(1, 1), lineWidth: 2), "the corner is rounded away")
        let concatenated = HeadlessGeometry.concatenate(PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0),
                                                        then: PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: 10, ty: 5))
        XCTAssertEqual(HeadlessGeometry.apply(concatenated, to: point(1, 1)), point(12, 7), "scaled first, then moved")
    }
}
