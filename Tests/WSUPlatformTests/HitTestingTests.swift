import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class HitTestingTests: XCTestCase {
    func testTheDeepestElementContainingThePointIsTheTarget() {
        let f = Fixture()
        let outer = f.target("outer", rect(10, 10, 200, 200))
        let inner = f.target("inner", rect(20, 20, 50, 50), in: outer)
        XCTAssertTrue(f.window.hitTest(point(40, 40)) === inner)
        XCTAssertTrue(f.window.hitTest(point(15, 15)) === outer)
        XCTAssertNil(f.window.hitTest(point(5, 5)), "the root has no handlers")
        f.window.userClick(at: point(40, 40))
        XCTAssertEqual(f.log.entries, ["inner.down(10, 10)", "inner.up(10, 10)"])
    }

    func testTheTopmostOfOverlappingSiblingsWins() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let b = f.target("b", rect(50, 50, 100, 100))
        XCTAssertTrue(f.window.hitTest(point(75, 75)) === b)
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === a)
        XCTAssertTrue(f.window.hitTest(point(125, 125)) === b)
        f.root.insertChild(a, at: nil)
        XCTAssertTrue(f.window.hitTest(point(75, 75)) === a, "a now draws above b")
    }

    func testHiddenElementsAndTheirSubtreesAreSkipped() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let b = f.target("b", rect(0, 0, 100, 100))
        let child = f.target("child", rect(0, 0, 50, 50), in: b)
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === child)
        b.isHidden = true
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === a)
        XCTAssertTrue(f.window.hitTest(point(75, 75)) === a)
    }

    func testDisabledElementsAndTheirSubtreesAreSkipped() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let b = f.target("b", rect(0, 0, 100, 100))
        f.target("child", rect(0, 0, 50, 50), in: b)
        b.isEnabled = false
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === a)
        f.window.userClick(at: point(25, 25))
        XCTAssertEqual(f.log.entries, ["a.down(25, 25)", "a.up(25, 25)"])
    }

    func testDisabledControlsLetThePointerThrough() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let button = f.control(.button, rect(0, 0, 100, 100))
        var pressed = 0
        button.handlers.activated = { pressed += 1 }
        button.isEnabled = false
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === a)
        f.window.userClick(at: point(10, 10))
        XCTAssertEqual(pressed, 0)
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.up(10, 10)"])
    }

    func testElementsThatAreNotHitTestableAreSkippedWithTheirSubtrees() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let b = f.target("b", rect(0, 0, 100, 100))
        f.target("child", rect(0, 0, 50, 50), in: b)
        b.isHitTestable = false
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === a)
    }

    func testContainersWithNoHandlersAreTransparent() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        let cover = f.container(rect(0, 0, 200, 200))
        let child = f.target("child", rect(60, 60, 10, 10), in: cover)
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === a, "the plain container covering a lets the pointer through")
        XCTAssertTrue(f.window.hitTest(point(65, 65)) === child, "but its children still take input")
        // Seam version 2 (A1): only press handlers make an element take presses.
        cover.input.keyDown = { _ in false }
        cover.input.focusChanged = { _ in }
        cover.input.accessibilityActivated = {}
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === a, "key, focus and accessibility handlers do not")
        cover.input.pointerDown = { _ in false }
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === cover, "a press handler makes it opaque")
    }

    func testControlsScrollElementsAndContextMenusAreOpaqueWithoutHandlers() {
        let f = Fixture()
        f.target("a", rect(0, 0, 300, 100))
        let button = f.control(.button, rect(0, 0, 50, 50))
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(100, 0, 50, 50)
        f.root.insertChild(scroll, at: nil)
        let menuOwner = f.container(rect(200, 0, 50, 50))
        menuOwner.contextMenu = f.platform.makeMenu(title: "Context")
        XCTAssertTrue(f.window.hitTest(point(10, 10)) === button)
        XCTAssertTrue(f.window.hitTest(point(110, 10)) === scroll)
        XCTAssertTrue(f.window.hitTest(point(210, 10)) === menuOwner)
    }

    func testARectangularClipCutsOffTheElementAndItsChildren() {
        let f = Fixture()
        let parent = f.container(rect(0, 0, 200, 200))
        parent.clip = .rect(rect(0, 0, 50, 50))
        let child = f.target("child", rect(0, 0, 200, 200), in: parent)
        XCTAssertTrue(f.window.hitTest(point(25, 25)) === child)
        XCTAssertNil(f.window.hitTest(point(100, 100)))

        let clipped = f.target("clipped", rect(300, 0, 100, 100))
        clipped.clip = .rect(rect(0, 0, 10, 10))
        XCTAssertTrue(f.window.hitTest(point(305, 5)) === clipped)
        XCTAssertNil(f.window.hitTest(point(350, 50)), "the clip limits the element itself")
    }

    func testARoundedRectangleClipExcludesItsCorners() {
        let f = Fixture()
        let parent = f.container(rect(0, 0, 100, 100))
        parent.clip = PlatformPath([.roundedRect(rect(0, 0, 100, 100), cornerSize: CGSize(width: 20, height: 20),
                                                 continuous: true)])
        let child = f.target("child", rect(0, 0, 100, 100), in: parent)
        // The corner's circle is centred on (20, 20) with radius 20.
        XCTAssertNil(f.window.hitTest(point(5, 5)), "(5, 5) is 21.2 from the corner's centre")
        XCTAssertTrue(f.window.hitTest(point(8, 8)) === child, "(8, 8) is 17 from it")
        XCTAssertTrue(f.window.hitTest(point(2, 50)) === child, "the straight edge is not rounded")
        XCTAssertNil(f.window.hitTest(point(97, 97)))
        XCTAssertTrue(f.window.hitTest(point(90, 90)) === child)
    }

    func testEllipseAndPolygonClips() {
        let f = Fixture()
        let round = f.target("round", rect(0, 0, 100, 100))
        round.clip = PlatformPath([.ellipse(in: rect(0, 0, 100, 100))])
        XCTAssertTrue(f.window.hitTest(point(50, 5)) === round)
        XCTAssertNil(f.window.hitTest(point(10, 10)))

        let triangle = f.target("triangle", rect(200, 0, 100, 100))
        triangle.clip = PlatformPath([.move(to: point(0, 0)), .line(to: point(100, 0)), .line(to: point(0, 100)),
                                      .closeSubpath])
        XCTAssertTrue(f.window.hitTest(point(210, 10)) === triangle)
        XCTAssertNil(f.window.hitTest(point(290, 90)))
    }

    func testNestedOffsetsAreConvertedToTheTargetsCoordinates() {
        let f = Fixture()
        let a = f.target("a", rect(10, 10, 100, 100))
        let b = f.target("b", rect(20, 30, 50, 50), in: a, handles: false)
        let c = f.target("c", rect(5, 5, 10, 10), in: b, handles: false)
        XCTAssertTrue(f.window.hitTest(point(36, 47)) === c)
        f.window.userPointerDown(at: point(36, 47))
        // c and b decline, so the press bubbles up, converted at each level.
        XCTAssertEqual(f.log.entries, ["c.down(1, 2)", "b.down(6, 7)", "a.down(26, 37)"])
    }

    func testTransformsAreHonoured() {
        let f = Fixture()
        let scaled = f.target("scaled", rect(100, 100, 50, 50))
        scaled.transform = PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0)
        XCTAssertTrue(f.window.hitTest(point(180, 180)) === scaled, "the 50-point square covers 100 to 200")
        XCTAssertNil(f.window.hitTest(point(210, 210)))
        f.window.userPointerDown(at: point(180, 120))
        XCTAssertEqual(f.log.entries, ["scaled.down(40, 10)"])

        let moved = f.target("moved", rect(0, 200, 20, 20))
        moved.transform = PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: 30, ty: 0)
        XCTAssertNil(f.window.hitTest(point(10, 210)))
        XCTAssertTrue(f.window.hitTest(point(40, 210)) === moved)
    }

    func testChildrenOutsideTheirParentAreStillHit() {
        let f = Fixture()
        let parent = f.container(rect(0, 0, 50, 50))
        let child = f.target("child", rect(100, 100, 20, 20), in: parent)
        XCTAssertTrue(f.window.hitTest(point(110, 110)) === child)
    }

    func testScrolledContentIsHitWhereItIsShown() {
        let f = Fixture()
        let scroll = f.platform.makeScroll() as! HeadlessScrollElement
        scroll.frame = rect(0, 0, 100, 100)
        f.root.insertChild(scroll, at: nil)
        let content = f.container(rect(0, 0, 100, 400), in: scroll)
        let row = f.target("row", rect(0, 150, 100, 50), in: content)
        scroll.setOffset(point(0, 120), animated: false)
        // The row's top is at 150 - 120 = 30 in the window.
        XCTAssertTrue(f.window.hitTest(point(50, 40)) === row)
        f.window.userPointerDown(at: point(50, 40))
        XCTAssertEqual(f.log.entries, ["row.down(50, 10)"])
        // Content below the viewport is clipped away.
        scroll.setOffset(.zero, animated: false)
        XCTAssertTrue(f.window.hitTest(point(50, 40)) === scroll)
        XCTAssertNil(f.window.hitTest(point(50, 160)))
    }

    func testCaptureRoutesMovesAndTheReleaseToTheCapturingElement() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        f.target("b", rect(200, 0, 100, 100))
        let log = f.log
        a.input.pointerDown = { event in
            log.add("a.down")
            a.capturePointer()
            return true
        }
        f.window.userPointerDown(at: point(10, 10))
        XCTAssertTrue(f.window.capturedElement === a)
        f.window.userPointerMove(to: point(250, 50))
        f.window.userPointerUp(at: point(250, 50))
        XCTAssertNil(f.window.capturedElement, "capture ends when the button comes up")
        f.window.userPointerDown(at: point(250, 50))
        XCTAssertEqual(log.entries, ["a.down", "a.moved(250, 50)", "a.up(250, 50)", "b.down(50, 50)"])
    }

    func testReleasingCaptureReturnsEventsToHitTesting() {
        let f = Fixture()
        let a = f.target("a", rect(0, 0, 100, 100))
        f.target("b", rect(200, 0, 100, 100))
        f.window.userPointerDown(at: point(10, 10))
        a.capturePointer()
        f.window.userPointerMove(to: point(210, 10))
        a.releasePointer()
        f.window.userPointerMove(to: point(220, 10))
        XCTAssertEqual(f.log.entries, ["a.down(10, 10)", "a.moved(210, 10)", "b.moved(20, 10)"])
    }

    func testAnUnhandledEventGoesToTheParentInItsCoordinates() {
        let f = Fixture()
        let outer = f.target("outer", rect(0, 0, 200, 200))
        f.target("inner", rect(20, 20, 50, 50), in: outer, handles: false)
        let handled = f.window.userPointerDown(at: point(30, 30))
        XCTAssertTrue(handled)
        XCTAssertEqual(f.log.entries, ["inner.down(10, 10)", "outer.down(30, 30)"])
        f.log.clear()
        let nobody = f.target("nobody", rect(300, 0, 50, 50), handles: false)
        XCTAssertTrue(f.window.hitTest(point(310, 10)) === nobody)
        XCTAssertFalse(f.window.userPointerDown(at: point(310, 10)))
    }

    func testDropTargetsUseTheSameRules() {
        let f = Fixture()
        let a = f.container(rect(0, 0, 100, 100))
        a.dropHandlers = DropHandlers()
        let b = f.container(rect(50, 50, 100, 100))
        b.dropHandlers = DropHandlers()
        f.target("clicks", rect(0, 0, 200, 200))
        XCTAssertTrue(f.window.dropTarget(at: point(75, 75)) === b, "elements without drop handlers are transparent")
        XCTAssertTrue(f.window.dropTarget(at: point(25, 25)) === a)
        b.isHidden = true
        XCTAssertTrue(f.window.dropTarget(at: point(75, 75)) === a)
        XCTAssertNil(f.window.dropTarget(at: point(175, 175)))
    }
}
