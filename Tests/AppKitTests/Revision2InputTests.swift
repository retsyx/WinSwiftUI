@testable import WSUAppKit
import Synchronization
import WSUPlatform
import XCTest

/// Records what reaches it: presses, gesture phases and live resizes.
private final class GestureView: NSView {
    var log: [String] = []
    var acceptsFirst = false
    var takesFocus = false

    override var acceptsFirstResponder: Bool { takesFocus }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        log.append("acceptsFirstMouse")
        return acceptsFirst
    }

    override func mouseDown(with event: NSEvent) { log.append("down") }
    override func mouseDragged(with event: NSEvent) { log.append("drag") }
    override func mouseUp(with event: NSEvent) { log.append("up") }
    override func rightMouseDown(with event: NSEvent) { log.append("rightDown") }

    override func scrollWheel(with event: NSEvent) {
        log.append("scroll(\(Self.name(event.phase)),\(Self.name(event.momentumPhase)))")
    }

    override func magnify(with event: NSEvent) { log.append("magnify(\(Self.name(event.phase)))") }

    override func viewWillStartLiveResize() {
        log.append("viewWillStart(\(inLiveResize))")
        super.viewWillStartLiveResize()
    }

    override func viewDidEndLiveResize() {
        log.append("viewDidEnd(\(inLiveResize))")
        super.viewDidEndLiveResize()
    }

    static func name(_ phase: NSEvent.Phase) -> String {
        switch phase {
        case []: return "none"
        case .began: return "began"
        case .changed: return "changed"
        case .ended: return "ended"
        case .cancelled: return "cancelled"
        default: return "\(phase.rawValue)"
        }
    }
}

/// Records a window's live-resize calls and resizes, with `inLiveResize`.
private final class LiveResizeLog: NSObject, NSWindowDelegate {
    weak var view: GestureView?
    func windowWillStartLiveResize(_ notification: Notification) {
        view?.log.append("windowWillStart(\((notification.object as? NSWindow)?.inLiveResize ?? false))")
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        view?.log.append("windowDidEnd(\((notification.object as? NSWindow)?.inLiveResize ?? false))")
    }

    func windowDidResize(_ notification: Notification) {
        view?.log.append("resize(\((notification.object as? NSWindow)?.inLiveResize ?? false))")
    }
}

/// Seam revision 2, B3 to B6: gesture phases, live resize and the largest
/// size, the press that activates a window, and clearing the focus.
final class Revision2InputTests: XCTestCase {
    /// A shown, key window with a 100 by 50 view whose top-left corner is at
    /// content (10, 230).
    @MainActor
    private func makeScene() -> (NSWindow, HeadlessWindow, GestureView) {
        let window = makeShownWindow()
        let view = GestureView(frame: rect(10, 20, 100, 50))
        window.contentView?.addSubview(view)
        return (window, window.headless, view)
    }

    // MARK: B3

    func testScrollAndMagnifyEventsCarryTheGesturesPhases() {
        onMainActor {
            installHeadlessPlatform()
            let (_, headless, view) = makeScene()
            headless.userScroll(at: CGPoint(x: 20, y: 240), delta: CGSize(width: 0, height: 48))
            XCTAssertEqual(view.log, ["scroll(none,none)"], "a wheel's notch has no phase")
            view.log = []
            headless.userScrollGesture(at: CGPoint(x: 20, y: 240), deltas: [CGSize(width: 0, height: 5)],
                                       momentumDeltas: [CGSize(width: 0, height: 2)])
            XCTAssertEqual(view.log, ["scroll(began,none)", "scroll(changed,none)", "scroll(ended,none)",
                                      "scroll(none,began)", "scroll(none,ended)"],
                           "the momentum's first delta comes with its beginning")
            view.log = []
            headless.userPinch(at: CGPoint(x: 20, y: 240), steps: [0.1])
            headless.userMagnify(at: CGPoint(x: 20, y: 240), by: 0.2, phase: .cancelled)
            XCTAssertEqual(view.log, ["magnify(began)", "magnify(changed)", "magnify(ended)", "magnify(cancelled)"])
        }
    }

    // MARK: B4

    func testAUsersResizeIsALiveResizeForTheWindowAndItsViews() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            let log = LiveResizeLog()
            log.view = view
            window.delegate = log
            let notifications = Mutex<[String]>([])
            let names = [NSWindow.willStartLiveResizeNotification, NSWindow.didEndLiveResizeNotification]
            let tokens = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { note in
                    notifications.withLock { $0.append(note.name.rawValue) }
                }
            }
            defer { tokens.forEach(NotificationCenter.default.removeObserver) }

            XCTAssertFalse(window.inLiveResize)
            headless.userResizes(through: [CGSize(width: 500, height: 300), CGSize(width: 600, height: 350)])
            XCTAssertEqual(view.log, ["windowWillStart(true)", "viewWillStart(true)", "resize(true)", "resize(true)",
                                      "viewDidEnd(false)", "windowDidEnd(false)"])
            XCTAssertEqual(notifications.withLock { $0 }, ["NSWindowWillStartLiveResizeNotification", "NSWindowDidEndLiveResizeNotification"])
            XCTAssertFalse(window.inLiveResize)
            XCTAssertFalse(view.inLiveResize)
            XCTAssertEqual(window.contentView?.frame.size, NSSize(width: 600, height: 350))

            view.log = []
            window.setContentSize(NSSize(width: 300, height: 200))
            XCTAssertEqual(view.log, ["resize(false)"], "a size the application sets is no live resize")
        }
    }

    func testTheLargestSizeLimitsTheUser() {
        onMainActor {
            let platform = installHeadlessPlatform()
            platform.windowBorderWidth = 1
            let (window, headless, _) = makeScene()
            XCTAssertEqual(headless.maximumContentSize, CGSize(width: CGFloat.infinity, height: CGFloat.infinity),
                           "AppKit's largest float is no limit")
            window.contentMaxSize = NSSize(width: 600, height: 500)
            XCTAssertEqual(headless.maximumContentSize, CGSize(width: 600, height: 500))
            // A frame size: 1 point of border on each side and a 32-point title bar.
            window.maxSize = NSSize(width: 502, height: 10000)
            XCTAssertEqual(headless.maximumContentSize, CGSize(width: 500, height: 500), "the smaller of the two")
            headless.userResizes(to: CGSize(width: 900, height: 900))
            XCTAssertEqual(window.contentView?.frame.size, NSSize(width: 500, height: 500))
            window.setContentSize(NSSize(width: 800, height: 700))
            XCTAssertEqual(headless.contentSize, CGSize(width: 800, height: 700), "the application's size is applied as given")
            window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            XCTAssertEqual(headless.maximumContentSize, CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
        }
    }

    // MARK: B5

    func testThePressThatActivatesTheWindowReachesOnlyAViewThatAcceptsTheFirstMouse() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            let other = makeShownWindow()
            XCTAssertTrue(other.isKeyWindow)

            headless.userClick(at: CGPoint(x: 20, y: 240))
            XCTAssertTrue(window.isKeyWindow, "the press activated the window")
            XCTAssertEqual(view.log, ["acceptsFirstMouse"], "and went no further: no down, no up")
            headless.userClick(at: CGPoint(x: 20, y: 240))
            XCTAssertEqual(view.log, ["acceptsFirstMouse", "down", "up"], "the window was active: not asked")

            view.log = []
            view.acceptsFirst = true
            other.makeKeyAndOrderFront(nil)
            headless.userDrags(from: CGPoint(x: 20, y: 240), through: [CGPoint(x: 30, y: 245)])
            XCTAssertEqual(view.log, ["acceptsFirstMouse", "down", "drag", "up"])

            view.acceptsFirst = false
            view.log = []
            other.makeKeyAndOrderFront(nil)
            headless.userDrags(from: CGPoint(x: 20, y: 240), through: [CGPoint(x: 30, y: 245)])
            XCTAssertEqual(view.log, ["acceptsFirstMouse"], "a refused press's drags and release go nowhere")

            view.log = []
            other.makeKeyAndOrderFront(nil)
            headless.userClick(at: CGPoint(x: 20, y: 240), button: .secondary)
            XCTAssertEqual(view.log, ["rightDown"], "the rule is the primary button's")
            _ = platform
        }
    }

    // MARK: B6

    func testMakingNoViewFirstResponderClearsThePlatformsFocus() {
        onMainActor {
            installHeadlessPlatform()
            let (window, headless, view) = makeScene()
            view.takesFocus = true
            XCTAssertTrue(window.makeFirstResponder(view))
            XCTAssertTrue(headless.focusedElement === view.headless)
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertTrue(window.firstResponder === window)
            XCTAssertNil(headless.focusedElement, "nothing has the focus")

            // A text field's editor gives up the platform field's focus too.
            let field = NSTextField(string: "abc")
            field.frame = rect(10, 100, 200, 24)
            window.contentView?.addSubview(field)
            XCTAssertTrue(window.makeFirstResponder(field))
            XCTAssertNotNil(headless.focusedElement)
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertNil(headless.focusedElement)
            XCTAssertTrue(window.firstResponder === window)
        }
    }
}
