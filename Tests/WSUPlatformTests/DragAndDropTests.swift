import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class DragAndDropTests: XCTestCase {
    private let text = DataItem(type: "public.utf8-plain-text", data: Data("hello".utf8))

    /// A drop target logging "name.entered(x, y)" and so on.
    @discardableResult
    private func dropTarget(_ f: Fixture, _ name: String, _ frame: CGRect, in parent: HeadlessElement? = nil,
                            operation: DragOperations = .copy, accepts: Bool = true) -> HeadlessElement {
        let element = f.container(frame, in: parent, name: name)
        let log = f.log
        var handlers = DropHandlers()
        handlers.entered = { _, location, _ in
            log.add("\(name).entered\(HeadlessGeometry.format(location))")
            return operation
        }
        handlers.updated = { _, location, _ in
            log.add("\(name).updated\(HeadlessGeometry.format(location))")
            return operation
        }
        handlers.exited = { _ in log.add("\(name).exited") }
        handlers.dropped = { session, location, operation in
            log.add("\(name).dropped\(HeadlessGeometry.format(location)) \(operation.rawValue) "
                    + String(decoding: session.data(forType: "public.utf8-plain-text") ?? Data(), as: UTF8.self))
            return accepts
        }
        handlers.ended = { log.add("\(name).ended") }
        element.dropHandlers = handlers
        return element
    }

    func testADragIsEnteredUpdatedAndDroppedInOrder() {
        let f = Fixture()
        dropTarget(f, "t", rect(100, 100, 100, 100))
        let session = f.window.userBeginsDrag(items: [text], allowed: [.copy, .move], at: point(10, 10))
        XCTAssertNil(session.target)
        XCTAssertEqual(session.move(to: point(150, 150)), .copy)
        session.move(to: point(160, 160))
        XCTAssertEqual(session.drop(), .copy)
        XCTAssertEqual(f.log.entries, ["t.entered(50, 50)", "t.updated(60, 60)", "t.dropped(60, 60) 1 hello", "t.ended"])
        XCTAssertTrue(session.isFinished)
        XCTAssertEqual(session.result, .copy)
        XCTAssertNil(f.platform.activeDrag)
    }

    func testMovingBetweenTargetsExitsOneAndEntersTheOther() {
        let f = Fixture()
        dropTarget(f, "a", rect(0, 0, 100, 100))
        dropTarget(f, "b", rect(200, 0, 100, 100))
        let session = f.window.userBeginsDrag(items: [text], at: point(10, 10))
        session.move(to: point(210, 10))
        session.move(to: point(300, 300))
        session.drop(at: point(220, 20))
        XCTAssertEqual(f.log.entries, ["a.entered(10, 10)", "a.exited", "b.entered(10, 10)", "b.exited",
                                       "b.entered(20, 20)", "b.dropped(20, 20) 1 hello", "a.ended", "b.ended"])
    }

    func testATargetThatRefusesIsExitedAndNothingIsPerformed() {
        let f = Fixture()
        dropTarget(f, "none", rect(0, 0, 100, 100), operation: [])
        let session = f.window.userBeginsDrag(items: [text], at: point(10, 10))
        XCTAssertEqual(session.drop(), [])
        XCTAssertEqual(f.log.entries, ["none.entered(10, 10)", "none.exited", "none.ended"])

        f.log.clear()
        dropTarget(f, "declines", rect(200, 0, 100, 100), accepts: false)
        let second = f.window.userBeginsDrag(items: [text], at: point(210, 10))
        XCTAssertEqual(second.drop(), [])
        XCTAssertEqual(f.log.entries, ["declines.entered(10, 10)", "declines.dropped(10, 10) 1 hello", "declines.ended"])
    }

    func testTheOperationIsLimitedToTheAllowedOnes() {
        let f = Fixture()
        dropTarget(f, "t", rect(0, 0, 100, 100), operation: [.copy, .move])
        let session = f.window.userBeginsDrag(items: [text], allowed: .move, at: point(10, 10))
        XCTAssertEqual(session.operation, .move)
        XCTAssertEqual(session.drop(), .move)
    }

    func testCancellingExitsTheTargetAndEndsTheDrag() {
        let f = Fixture()
        dropTarget(f, "t", rect(0, 0, 100, 100))
        let session = f.window.userBeginsDrag(items: [text], at: point(10, 10))
        session.cancel()
        XCTAssertEqual(f.log.entries, ["t.entered(10, 10)", "t.exited", "t.ended"])
        XCTAssertEqual(session.result, [])
    }

    func testDropTargetsAreFoundByHitTesting() {
        let f = Fixture()
        let outer = dropTarget(f, "outer", rect(0, 0, 200, 200))
        dropTarget(f, "inner", rect(50, 50, 50, 50), in: outer)
        let hidden = dropTarget(f, "hidden", rect(0, 0, 200, 200))
        hidden.isHidden = true
        f.target("clicks", rect(0, 0, 400, 300))
        let session = f.window.userBeginsDrag(items: [text], at: point(60, 60))
        session.move(to: point(10, 10))
        session.cancel()
        XCTAssertEqual(f.log.entries, ["inner.entered(10, 10)", "inner.exited", "outer.entered(10, 10)", "outer.exited",
                                       "inner.ended", "outer.ended"])
    }

    func testTheSessionOffersItsTypesAndData() {
        let f = Fixture()
        let png = DataItem(type: "public.png", data: Data([1, 2, 3]))
        let session = f.window.userBeginsDrag(items: [text, png, text], at: point(0, 0))
        XCTAssertEqual(session.types, ["public.utf8-plain-text", "public.png"])
        XCTAssertEqual(session.data(forType: "public.png"), Data([1, 2, 3]))
        XCTAssertNil(session.data(forType: "public.tiff"))
        session.cancel()
    }

    func testADragBegunByAnElementIsMovedAndDroppedByThePointer() {
        let f = Fixture()
        dropTarget(f, "t", rect(200, 0, 100, 100))
        let source = f.container(rect(0, 0, 100, 100))
        let log = f.log
        var started = false
        var completions: [DragOperations] = []
        source.input.pointerDown = { _ in true }
        source.input.pointerMoved = { [text] _ in
            guard !started else { return true }
            started = source.beginDrag(items: [text], preview: nil, allowed: .copy) { completions.append($0) }
            return true
        }
        source.input.pointerUp = { _ in log.add("source.up"); return true }
        f.window.userPointerDown(at: point(10, 10))
        f.window.userPointerMove(to: point(20, 10))
        XCTAssertTrue(started)
        XCTAssertNotNil(f.platform.activeDrag)
        XCTAssertTrue(f.platform.activeDrag?.source === source)
        f.window.userPointerMove(to: point(250, 50))
        f.window.userPointerUp(at: point(260, 50))
        XCTAssertEqual(log.entries, ["t.entered(50, 50)", "t.updated(60, 50)", "t.dropped(60, 50) 1 hello", "t.ended"])
        XCTAssertEqual(completions, [.copy])
        XCTAssertNil(f.platform.activeDrag)
        XCTAssertEqual(f.platform.currentPointerButtons, [])
    }

    func testBeginDragFailsOutsideAWindowOrDuringAnotherDrag() {
        let f = Fixture()
        let detached = f.platform.makeContainer()
        XCTAssertFalse(detached.beginDrag(items: [text], preview: nil, allowed: .copy) { _ in })
        let source = f.container(rect(0, 0, 10, 10))
        // Seam version 2 (note 133): a drag needs a held button.
        XCTAssertFalse(source.beginDrag(items: [text], preview: nil, allowed: .copy) { _ in }, "no button is held")
        f.window.userPointerDown(at: point(5, 5))
        XCTAssertTrue(source.beginDrag(items: [text], preview: nil, allowed: .copy) { _ in })
        XCTAssertFalse(source.beginDrag(items: [text], preview: nil, allowed: .copy) { _ in })
        XCTAssertFalse(f.container(rect(0, 0, 1, 1)).beginDrag(items: [], preview: nil, allowed: .copy) { _ in })
        f.platform.activeDrag?.cancel()
    }
}
