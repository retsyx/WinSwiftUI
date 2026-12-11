@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records the events it receives, with their locations in its own coordinates.
private class EventView: NSView {
    var name = "view"
    var log: [String] = []
    var acceptsFirst = false
    var refusesToResign = false
    var handlesKeyEquivalent: String?

    convenience init(_ name: String, frame: NSRect) {
        self.init(frame: frame)
        self.name = name
    }

    override var acceptsFirstResponder: Bool { acceptsFirst }
    override func resignFirstResponder() -> Bool { !refusesToResign }

    private func record(_ what: String, _ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        log.append("\(what)(\(Int(point.x)),\(Int(point.y)))")
    }

    override func mouseDown(with event: NSEvent) { record("down", event) }
    override func mouseDragged(with event: NSEvent) { record("drag", event) }
    override func mouseUp(with event: NSEvent) { record("up", event) }
    override func rightMouseDown(with event: NSEvent) { record("rightDown", event) }
    override func rightMouseUp(with event: NSEvent) { record("rightUp", event) }
    override func scrollWheel(with event: NSEvent) { log.append("scroll(\(event.scrollingDeltaY),\(event.hasPreciseScrollingDeltas))") }
    override func magnify(with event: NSEvent) { log.append("magnify(\(event.magnification))") }
    override func mouseEntered(with event: NSEvent) { record("entered", event) }
    override func mouseExited(with event: NSEvent) { record("exited", event) }
    override func mouseMoved(with event: NSEvent) { record("moved", event) }
    override func cursorUpdate(with event: NSEvent) { log.append("cursorUpdate") }
    override func keyDown(with event: NSEvent) { log.append("keyDown(\(event.characters ?? ""),\(event.keyCode))") }
    override func keyUp(with event: NSEvent) { log.append("keyUp(\(event.characters ?? ""))") }
    override func flagsChanged(with event: NSEvent) { log.append("flags(\(event.modifierFlags.rawValue >> 16))") }
    override func cancelOperation(_ sender: Any?) { log.append("cancel") }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let key = handlesKeyEquivalent, event.charactersIgnoringModifiers == key {
            log.append("keyEquivalent(\(key))")
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// An overlay that lets every pointer event through, as LAD's do.
private final class PassThroughView: EventView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class InputTests: XCTestCase {
    /// A shown window, 400 by 300, with a view at (10, 20) sized 100 by 50:
    /// in content coordinates its top-left corner is at (10, 230).
    @MainActor
    private func makeScene() -> (NSWindow, HeadlessWindow, EventView) {
        let window = makeShownWindow()
        let view = EventView("target", frame: rect(10, 20, 100, 50))
        window.contentView?.addSubview(view)
        return (window, window.headless, view)
    }

    func testAClickReachesTheViewUnderThePointer() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let (window, headless, view) = makeScene()

            // Content (30, 240) is window (30, 60), which is (20, 40) in the view.
            XCTAssertTrue(headless.userClick(at: CGPoint(x: 30, y: 240)))
            XCTAssertEqual(view.log, ["down(20,40)", "up(20,40)"])
            XCTAssertEqual(NSEvent.mouseLocation, NSPoint(x: 130, y: 260), "the window is at (100, 200) on screen")
            XCTAssertEqual(window.mouseLocationOutsideOfEventStream, NSPoint(x: 30, y: 60))
            XCTAssertEqual(NSEvent.pressedMouseButtons, 0)

            // A second click soon after is a double click.
            view.log = []
            var clickCounts: [Int] = []
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                clickCounts.append(event.clickCount)
                XCTAssertTrue(event.window === window)
                XCTAssertTrue(NSApp.currentEvent === event)
                return event
            }
            headless.userDoubleClick(at: CGPoint(x: 30, y: 240))
            NSEvent.removeMonitor(monitor!)
            XCTAssertEqual(clickCounts, [2, 3])
            XCTAssertNil(NSApp.currentEvent)
            // The interval that makes them one is the platform's setting.
            XCTAssertEqual(NSEvent.doubleClickInterval, 0.5)
            platform.doubleClickInterval = 0.25
            XCTAssertEqual(NSEvent.doubleClickInterval, 0.25)

            // The secondary button.
            view.log = []
            headless.userClick(at: CGPoint(x: 30, y: 240), button: .secondary)
            XCTAssertEqual(view.log, ["rightDown(20,40)", "rightUp(20,40)"])

            // A click on nothing is not handled.
            view.log = []
            XCTAssertFalse(headless.userClick(at: CGPoint(x: 300, y: 10)))
            XCTAssertEqual(view.log, [])
            _ = platform
        }
    }

    func testHitTestNilLetsTheEventThrough() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            let overlay = PassThroughView("overlay", frame: rect(0, 0, 400, 300))
            window.contentView?.addSubview(overlay)

            headless.userClick(at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(overlay.log, [], "the overlay is passed over")
            XCTAssertEqual(view.log, ["down(20,40)", "up(20,40)"])
        }
    }

    func testAnUnhandledEventReachesTheNextResponder() {
        onMainActor {
            installHeadlessPlatform()
            let (_, headless, view) = makeScene()
            // A plain view inside the recording one does not handle anything.
            let inner = NSView(frame: rect(0, 0, 100, 50))
            view.addSubview(inner)

            headless.userClick(at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(view.log, ["down(20,40)", "up(20,40)"], "passed up from the inner view")

            headless.userScroll(at: CGPoint(x: 30, y: 240), delta: CGSize(width: 0, height: 48))
            headless.userScroll(at: CGPoint(x: 30, y: 240), delta: CGSize(width: 0, height: 5), isPrecise: true)
            headless.userMagnify(at: CGPoint(x: 30, y: 240), by: 0.25)
            // A wheel is reported in lines of 16 points, a trackpad in points.
            XCTAssertEqual(Array(view.log.suffix(3)), ["scroll(3.0,false)", "scroll(5.0,true)", "magnify(0.25)"])
        }
    }

    func testDragsAndTheMouseUpGoToTheMouseDownsTarget() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            let other = EventView("other", frame: rect(200, 200, 100, 50))
            window.contentView?.addSubview(other)

            // Pressed in the first view, dragged over the second (content
            // (250, 60) is window (250, 240)) and released there.
            headless.userDrags(from: CGPoint(x: 30, y: 240), through: [CGPoint(x: 60, y: 200), CGPoint(x: 250, y: 60)])
            XCTAssertEqual(view.log, ["down(20,40)", "drag(50,80)", "drag(240,220)", "up(240,220)"])
            XCTAssertEqual(other.log, [])

            // Afterwards events go by position again.
            headless.userClick(at: CGPoint(x: 250, y: 60))
            XCTAssertEqual(other.log, ["down(50,40)", "up(50,40)"])
        }
    }

    func testACanceledPressSendsTheMouseUp() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()

            // The press ends with no release: the view is sent the mouse-up
            // it is waiting for, where the pointer last was.
            headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            headless.userPointerMove(to: CGPoint(x: 40, y: 240))
            headless.rootElement.input.pointerCanceled?()
            XCTAssertEqual(view.log, ["down(20,40)", "drag(30,40)", "up(30,40)"])
            headless.userPointerUp(at: CGPoint(x: 300, y: 10))
            XCTAssertEqual(view.log.count, 3, "and nothing more")

            // After a dragging session began, nothing is sent: AppKit sends
            // no mouse-up after a drag.
            view.log = []
            headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            window._noteDraggingSessionBegan()
            headless.rootElement.input.pointerCanceled?()
            XCTAssertEqual(view.log, ["down(20,40)"])
            headless.userPointerUp(at: CGPoint(x: 30, y: 240))
        }
    }

    func testTrackingAreas() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let (_, headless, view) = makeScene()
            let area = NSTrackingArea(rect: view.bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow],
                                      owner: view, userInfo: nil)
            view.addTrackingArea(area)
            var areas: [NSTrackingArea?] = []
            let monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseEntered, .mouseExited]) { event in
                areas.append(event.trackingArea)
                return event
            }

            headless.userPointerMove(to: CGPoint(x: 300, y: 10))
            XCTAssertEqual(view.log, [], "outside")
            headless.userPointerMove(to: CGPoint(x: 30, y: 240))
            headless.userPointerMove(to: CGPoint(x: 50, y: 250))
            headless.userPointerMove(to: CGPoint(x: 300, y: 10))
            // Entered, moved, exited, in order, each where the pointer was:
            // content (300, 10) is window (300, 290), (290, 270) in the view.
            XCTAssertEqual(view.log, ["entered(20,40)", "cursorUpdate", "moved(20,40)", "moved(40,30)", "exited(290,270)"])
            XCTAssertTrue(areas.count == 2 && areas.allSatisfy { $0 === area })
            NSEvent.removeMonitor(monitor!)

            // The pointer leaving the window is an exit.
            view.log = []
            headless.userPointerMove(to: CGPoint(x: 30, y: 240))
            headless.userPointerLeaves()
            XCTAssertEqual(view.log, ["entered(20,40)", "cursorUpdate", "moved(20,40)", "exited(20,40)"])

            // While a button is held, areas are quiet; the exit comes with the release.
            view.log = []
            headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(view.log, ["entered(20,40)", "cursorUpdate", "down(20,40)"])
            headless.userPointerMove(to: CGPoint(x: 300, y: 10))
            headless.userPointerUp(at: CGPoint(x: 300, y: 10))
            XCTAssertEqual(Array(view.log.suffix(3)), ["drag(290,270)", "up(290,270)", "exited(290,270)"])

            // An area in the visible rectangle follows the view; one that
            // is active in the key window only goes quiet in another.
            view.log = []
            view.removeTrackingArea(area)
            view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow], owner: view))
            headless.userPointerMove(to: CGPoint(x: 30, y: 240))
            XCTAssertEqual(view.log, ["entered(20,40)"])
            let second = makeShownWindow()
            XCTAssertEqual(view.log, ["entered(20,40)", "exited(20,40)"], "the window is no longer key")
            second.close()
            _ = platform
        }
    }

    func testKeyEventsReachTheFirstResponder() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            view.acceptsFirst = true
            let parent = EventView("parent", frame: rect(0, 100, 100, 100))
            let child = NSView(frame: rect(0, 0, 50, 50))
            parent.addSubview(child)
            window.contentView?.addSubview(parent)

            // With the window as first responder a key goes unhandled.
            XCTAssertFalse(headless.userPressesKey(VirtualKey.letter("a"), characters: "a"))

            XCTAssertTrue(window.makeFirstResponder(view))
            XCTAssertTrue(headless.focusedHeadlessElement === view.headless, "the first responder holds the platform's focus")
            XCTAssertTrue(headless.userPressesKey(VirtualKey.letter("a"), characters: "a"))
            // The Mac's key code for A is 0, for Escape 53.
            XCTAssertEqual(view.log, ["keyDown(a,0)", "keyUp(a)"])
            view.log = []
            headless.userPressesKey(VirtualKey.escape)
            XCTAssertEqual(view.log, ["keyDown(\u{1B},53)", "keyUp(\u{1B})"])

            // A key the first responder does not take goes up its chain.
            window.makeFirstResponder(child)
            XCTAssertTrue(window.firstResponder === child)
            headless.userPressesKey(VirtualKey.letter("b"), characters: "b")
            XCTAssertEqual(parent.log, ["keyDown(b,11)", "keyUp(b)"])

            // Modifier keys alone are flags-changed events. Control is Command.
            parent.log = []
            headless.userChangesModifiers(to: [.control, .shift])
            XCTAssertEqual(parent.log, ["flags(\((NSEvent.ModifierFlags.command.rawValue | NSEvent.ModifierFlags.shift.rawValue) >> 16))"])
            XCTAssertEqual(NSEvent.modifierFlags, [.command, .shift])
            headless.userChangesModifiers(to: [])

            // A click makes a view that accepts it the first responder.
            headless.userClick(at: CGPoint(x: 30, y: 240))
            XCTAssertTrue(window.firstResponder === view)
            // One that does not accept is left alone.
            headless.userClick(at: CGPoint(x: 80, y: 150))
            XCTAssertTrue(window.firstResponder === view)
        }
    }

    func testKeyEquivalentsAreTriedFirst() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            view.acceptsFirst = true
            let shortcuts = EventView("shortcuts", frame: rect(200, 0, 50, 50))
            shortcuts.handlesKeyEquivalent = "k"
            window.contentView?.addSubview(shortcuts)
            window.makeFirstResponder(view)

            XCTAssertTrue(headless.userPressesKey(VirtualKey.letter("k"), characters: "k"))
            XCTAssertEqual(shortcuts.log, ["keyEquivalent(k)"])
            XCTAssertEqual(view.log, ["keyUp(k)"], "the key-down never reached the first responder")

            view.log = []
            headless.userPressesKey(VirtualKey.letter("j"), characters: "j")
            XCTAssertEqual(view.log, ["keyDown(j,38)", "keyUp(j)"])
        }
    }

    func testFirstResponderRefusalIsHonoured() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            view.acceptsFirst = true
            let other = EventView("other", frame: rect(200, 200, 100, 50))
            other.acceptsFirst = true
            window.contentView?.addSubview(other)
            window.makeFirstResponder(view)

            // The first responder will not resign: it stays, and keeps the keys.
            view.refusesToResign = true
            XCTAssertFalse(window.makeFirstResponder(other))
            XCTAssertTrue(window.firstResponder === view)
            headless.userClick(at: CGPoint(x: 250, y: 60))
            XCTAssertTrue(window.firstResponder === view, "a click cannot take it either")
            headless.userPressesKey(VirtualKey.letter("a"), characters: "a")
            XCTAssertTrue(view.log.contains("keyDown(a,0)"))
            XCTAssertFalse(other.log.contains("keyDown(a,0)"))

            view.refusesToResign = false
            XCTAssertTrue(window.makeFirstResponder(other))
            XCTAssertTrue(headless.focusedHeadlessElement === other.headless)

            // A responder that refuses to become first responder leaves the
            // window in that place, and the answer is still true, as Apple
            // documents.
            final class Unwilling: NSView {
                override func becomeFirstResponder() -> Bool { false }
            }
            let unwilling = Unwilling(frame: .zero)
            window.contentView?.addSubview(unwilling)
            XCTAssertTrue(window.makeFirstResponder(unwilling))
            XCTAssertTrue(window.firstResponder === window)
        }
    }

    func testLocalMonitorsSeeEventsAndCanSwallowThem() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            view.acceptsFirst = true
            window.makeFirstResponder(view)
            view.log = []

            var seen: [NSEvent.EventType] = []
            let watcher = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown, .flagsChanged]) { event in
                seen.append(event.type)
                return event
            }
            let swallower = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { _ in nil }

            headless.userClick(at: CGPoint(x: 30, y: 240))
            XCTAssertTrue(headless.userPressesKey(VirtualKey.letter("a"), characters: "a"), "a swallowed key is consumed")
            headless.userChangesModifiers(to: [.alt])
            XCTAssertEqual(seen, [.leftMouseDown, .leftMouseUp, .keyDown, .flagsChanged])
            XCTAssertEqual(view.log, ["up(20,40)", "keyUp(a)", "flags(\(NSEvent.ModifierFlags.option.rawValue >> 16))"],
                           "the mouse-down and the key-down were swallowed")

            NSEvent.removeMonitor(swallower!)
            NSEvent.removeMonitor(watcher!)
            headless.userChangesModifiers(to: [])
            view.log = []
            headless.userClick(at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(view.log, ["down(20,40)", "up(20,40)"])
        }
    }

    func testCursors() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()

            NSCursor.closedHand.set()
            XCTAssertTrue(NSCursor.current === NSCursor.closedHand)
            XCTAssertEqual(headless.rootElement.cursor, .closedHand)
            NSCursor.iBeam.push()
            XCTAssertEqual(headless.rootElement.cursor, .iBeam)
            NSCursor.pop()
            XCTAssertEqual(headless.rootElement.cursor, .closedHand)
            NSCursor.arrow.set()

            // Cursor rectangles: the view asks for a crosshair over its left half.
            final class RectView: NSView {
                override func resetCursorRects() {
                    addCursorRect(NSRect(x: 0, y: 0, width: 50, height: 50), cursor: .crosshair)
                }
            }
            let rects = RectView(frame: view.frame)
            window.contentView?.addSubview(rects)
            headless.userPointerMove(to: CGPoint(x: 30, y: 240))
            XCTAssertEqual(headless.rootElement.cursor, .crosshair)
            headless.userPointerMove(to: CGPoint(x: 90, y: 240))
            XCTAssertEqual(headless.rootElement.cursor, .arrow, "out of the rectangle, back to the arrow")
        }
    }

    func testAStandardActionSentToNoTargetReachesTheFirstResponder() {
        onMainActor {
            installHeadlessPlatform()
            let (window, _, view) = makeScene()
            view.acceptsFirst = true
            let inner = NSView(frame: rect(0, 0, 10, 10))
            view.addSubview(inner)
            window.makeFirstResponder(inner)

            // `#selector(cancelOperation(_:))` lowers to "cancelOperation:".
            XCTAssertTrue(NSApp.sendAction(Selector("cancelOperation:"), to: nil, from: nil))
            XCTAssertEqual(view.log, ["cancel"], "the first responder passes it to the view that overrides it")
            XCTAssertTrue(NSApp.target(forAction: Selector("performClose:")) as AnyObject? === window)
        }
    }
}
