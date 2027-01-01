@testable import WSUAppKit
import Synchronization
import WSUPlatform
import XCTest

/// Records the mouse events it receives, and whether each came from the
/// platform.
private final class RecordingView: NSView {
    var log: [String] = []
    /// Posted from inside `mouseDown`, when set.
    var postOnMouseDown: NSEvent?

    private func record(_ what: String, _ event: NSEvent) {
        log.append(what + (event._isFromPlatform ? "" : "*"))
    }

    override func mouseDown(with event: NSEvent) {
        record("down", event)
        if let next = postOnMouseDown {
            postOnMouseDown = nil
            NSApp.postEvent(next, atStart: false)
        }
    }

    override func mouseDragged(with event: NSEvent) { record("drag", event) }
    override func mouseUp(with event: NSEvent) { record("up", event) }
    override func scrollWheel(with event: NSEvent) { record("scroll", event) }
    override func keyDown(with event: NSEvent) { record("key", event) }
    override var acceptsFirstResponder: Bool { true }
}

/// The application's own queue of posted events (`postEvent(_:atStart:)`,
/// `nextEvent(matching:until:inMode:dequeue:)`), and how events from the
/// platform are told from events an app made.
final class EventQueueTests: XCTestCase {
    /// A shown window with a recording view at (10, 20), 100 by 50.
    @MainActor
    private func makeScene() -> (HeadlessPlatform, NSWindow, RecordingView) {
        let platform = installHeadlessPlatform()
        let window = makeShownWindow()
        let view = RecordingView(frame: rect(10, 20, 100, 50))
        window.contentView?.addSubview(view)
        return (platform, window, view)
    }

    /// A mouse event an app makes, at a point of `view`, for its window.
    @MainActor
    private func mouse(_ type: NSEvent.EventType, at point: NSPoint = NSPoint(x: 5, y: 5), in view: NSView) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                           clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
    }

    private func applicationDefined(_ subtype: Int16) -> NSEvent {
        NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, subtype: subtype, data1: 0, data2: 0)!
    }

    // MARK: The queue

    func testAWindowPostsToTheApplicationsQueue() {
        onMainActor {
            let (_, window, view) = makeScene()
            let application = NSApplication.shared
            let last = mouse(.leftMouseUp, in: view), first = applicationDefined(1)
            window.postEvent(last, atStart: false)
            window.postEvent(first, atStart: true)
            XCTAssertTrue(application.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) === first)
            XCTAssertTrue(application.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) === last)
        }
    }

    func testPostedEventsComeBackInOrderAndByType() {
        onMainActor {
            let (_, _, view) = makeScene()
            let application = NSApplication.shared
            let first = applicationDefined(1), second = mouse(.leftMouseUp, in: view), front = applicationDefined(3)
            application.postEvent(first, atStart: false)
            application.postEvent(second, atStart: false)
            application.postEvent(front, atStart: true)

            // Looking leaves the event where it is.
            XCTAssertTrue(application.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: false) === front)
            XCTAssertTrue(application.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) === front)
            // An event of another type is skipped and stays.
            XCTAssertTrue(application.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true) === second)
            XCTAssertNil(application.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true))
            XCTAssertTrue(application.nextEvent(matching: [.keyDown, .applicationDefined], until: Date(), inMode: .eventTracking,
                                                dequeue: true) === first)
            XCTAssertNil(application.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true))
        }
    }

    /// A wheel's event made in Quartz, posted and taken from the queue.
    func testAQuartzScrollEventComesBackAsTheCurrentEvent() throws {
        try onMainActor {
            let (_, window, view) = makeScene()
            let place = window.convertPoint(toScreen: view.convert(NSPoint(x: 5, y: 5), to: nil))
            let made = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                             wheel1: 3, wheel2: 0, wheel3: 0))
            made.location = CGPoint(x: place.x, y: try XCTUnwrap(NSScreen.screens.first).frame.maxY - place.y)
            NSApp.postEvent(try XCTUnwrap(NSEvent(cgEvent: made)), atStart: true)
            let event = try XCTUnwrap(NSApp.nextEvent(matching: [.scrollWheel, .magnify], until: Date(), inMode: .default,
                                                      dequeue: true))
            XCTAssertTrue(NSApp.currentEvent === event)
            XCTAssertEqual(event.type, .scrollWheel)
            XCTAssertEqual(event.scrollingDeltaY, 3)
            XCTAssertFalse(event.hasPreciseScrollingDeltas)
            XCTAssertEqual(event.locationInWindow, place, "an event of no window is on the screen")
            view.scrollWheel(with: event)
            XCTAssertEqual(view.log, ["scroll*"])
        }
    }

    /// A pinch on a trackpad, as its Quartz event describes it.
    func testAQuartzZoomGestureIsAMagnifyEvent() throws {
        try onMainActor {
            let (_, window, view) = makeScene()
            let place = window.convertPoint(toScreen: view.convert(NSPoint(x: 5, y: 5), to: nil))
            let made = try XCTUnwrap(CGEvent(source: nil))
            made.type = try XCTUnwrap(CGEventType(rawValue: 29))
            made.setIntegerValueField(try XCTUnwrap(CGEventField(rawValue: 110)), value: 8)
            made.setDoubleValueField(try XCTUnwrap(CGEventField(rawValue: 113)), value: -0.25)
            made.location = CGPoint(x: place.x, y: try XCTUnwrap(NSScreen.screens.first).frame.maxY - place.y)
            NSApp.postEvent(try XCTUnwrap(NSEvent(cgEvent: made)), atStart: true)
            let event = try XCTUnwrap(NSApp.nextEvent(matching: [.scrollWheel, .magnify], until: Date(), inMode: .default,
                                                      dequeue: true))
            XCTAssertEqual(event.type, .magnify)
            XCTAssertEqual(event.magnification, -0.25)
            XCTAssertEqual(event.locationInWindow, place)
        }
    }

    func testADequeuedEventBecomesTheCurrentEvent() {
        onMainActor {
            let (_, _, view) = makeScene()
            let application = NSApplication.shared
            let up = mouse(.leftMouseUp, in: view)
            application.postEvent(up, atStart: true)
            _ = application.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: false)
            XCTAssertNil(application.currentEvent, "only an event taken from the queue becomes current")
            _ = application.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
            XCTAssertTrue(application.currentEvent === up)
        }
    }

    /// LAD's tests queue the release, send the press, and send the release
    /// they take back from the queue.
    func testAClickWhoseReleaseWasQueued() {
        onMainActor {
            let (platform, _, view) = makeScene()
            let application = NSApplication.shared
            let down = mouse(.leftMouseDown, in: view), up = mouse(.leftMouseUp, in: view)
            application.postEvent(up, atStart: true)
            application.sendEvent(down)
            if let release = application.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                application.sendEvent(release)
            }
            XCTAssertEqual(view.log, ["down*", "up*"])
            platform.runPostedWork()
            XCTAssertEqual(view.log, ["down*", "up*"], "the loop has nothing left to send")
        }
    }

    // MARK: The loop

    func testTheLoopSendsWhatNobodyTakes() {
        onMainActor {
            let (platform, _, view) = makeScene()
            let application = NSApplication.shared
            application.postEvent(mouse(.leftMouseDown, in: view), atStart: false)
            application.postEvent(mouse(.leftMouseUp, in: view), atStart: false)
            XCTAssertEqual(view.log, [], "nothing is sent while the code that posted runs")

            // The next turn of the loop sends them, in order, through the
            // application, and what is posted meanwhile after them.
            view.postOnMouseDown = applicationDefined(9)
            platform.runPostedWork()
            XCTAssertEqual(view.log, ["down*", "up*"])
            XCTAssertNil(application.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: false))
            XCTAssertNil(application.currentEvent, "as for the platform's events, nothing stays current")
        }
    }

    func testEventsPostedBeforeLaunchAreSentOnTheFirstTurn() {
        onMainActor {
            let platform = installHeadlessPlatform()
            var seen: [Int16] = []
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
                seen.append(event.subtype)
                return event
            }
            defer { monitor.map(NSEvent.removeMonitor) }
            let application = NSApplication.shared
            application.postEvent(applicationDefined(1), atStart: false)
            application.postEvent(applicationDefined(2), atStart: false)
            platform.runPostedWork()
            XCTAssertEqual(seen, [], "no loop runs yet")

            platform.launch(delegate: application._platformDelegate)
            platform.simulateLoopTurn()
            XCTAssertEqual(seen, [1, 2])
        }
    }

    func testTheLoopWaitsForAnApplicationWaitingForEvents() {
        onMainActor {
            let (platform, _, view) = makeScene()
            let application = NSApplication.shared
            // A timer posts an event while the application waits for one:
            // the wait returns it, and the loop, which runs inside the wait,
            // does not send it.
            var subtypeSeen: Int16?
            let timer = Timer(timeInterval: 0.02, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, subtype: 4, data1: 0, data2: 0)!
                    NSApplication.shared.postEvent(event, atStart: false)
                    // The loop's turn comes while the wait runs.
                    platform.runPostedWork()
                }
            }
            RunLoop.main.add(timer, forMode: .default)
            defer { timer.invalidate() }
            let start = Date()
            let found = application.nextEvent(matching: .applicationDefined, until: Date(timeIntervalSinceNow: 5),
                                              inMode: .default, dequeue: true)
            subtypeSeen = found?.subtype
            XCTAssertEqual(subtypeSeen, 4)
            XCTAssertLessThan(Date().timeIntervalSince(start), 4, "returned when the event came, not at the expiration")
            XCTAssertEqual(view.log, [])
        }
    }

    func testAWaitRunsOnlyTheGivenMode() {
        onMainActor {
            installHeadlessPlatform()
            let application = NSApplication.shared
            let fired = Mutex(false)
            let timer = Timer(timeInterval: 0.01, repeats: false) { _ in fired.withLock { $0 = true } }
            RunLoop.main.add(timer, forMode: .default)
            defer { timer.invalidate() }

            // The timer is not in the event-tracking mode: it does not fire
            // during the wait, which ends empty at its expiration.
            let start = Date()
            XCTAssertNil(application.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.1), inMode: .eventTracking,
                                               dequeue: true))
            XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.09)
            XCTAssertFalse(fired.withLock { $0 })

            // In the default mode it does.
            XCTAssertNil(application.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.1), inMode: .default,
                                               dequeue: true))
            XCTAssertTrue(fired.withLock { $0 })
        }
    }

    func testANewPlatformStartsWithAnEmptyQueue() {
        onMainActor {
            let (platform, _, view) = makeScene()
            NSApplication.shared.postEvent(mouse(.leftMouseDown, in: view), atStart: false)
            installHeadlessPlatform()
            XCTAssertNil(NSApplication.shared.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: false))
            // The old platform's turn, if it comes, sends nothing.
            platform.runPostedWork()
            XCTAssertEqual(view.log, [])
        }
    }

    // MARK: Events from the platform

    func testEventsFromThePlatformAreMarked() {
        onMainActor {
            let (_, window, view) = makeScene()
            let headless = window.headless
            // The view's top-left corner is at (10, 230) in content coordinates.
            headless.userDrags(from: CGPoint(x: 30, y: 240), through: [CGPoint(x: 40, y: 240)])
            headless.userScroll(at: CGPoint(x: 30, y: 240), delta: CGSize(width: 0, height: -10))
            window.makeFirstResponder(view)
            headless.userPressesKey(VirtualKey.letter("a"), characters: "a")
            XCTAssertEqual(view.log, ["down", "drag", "up", "scroll", "key"])

            // What an app makes is not.
            NSApplication.shared.sendEvent(mouse(.leftMouseDown, in: view))
            NSApplication.shared.sendEvent(mouse(.leftMouseUp, in: view))
            XCTAssertEqual(view.log.suffix(2), ["down*", "up*"])
        }
    }

    func testOnlyThePlatformsPressCapturesThePointer() {
        onMainActor {
            let (_, window, view) = makeScene()
            let headless = window.headless

            // A press the platform sent: AppKit keeps the pointer, so that
            // the release comes back wherever it happens.
            headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            XCTAssertTrue(headless.capturedElement === headless.rootElement)
            headless.userPointerUp(at: CGPoint(x: 300, y: 10))
            XCTAssertNil(headless.capturedElement)
            XCTAssertEqual(view.log, ["down", "up"])

            // A press an app sent: the platform is not asked, and the drags
            // and release still go to the view that took the press.
            view.log = []
            let application = NSApplication.shared
            application.sendEvent(mouse(.leftMouseDown, in: view))
            XCTAssertNil(headless.capturedElement)
            application.sendEvent(mouse(.leftMouseDragged, at: NSPoint(x: 300, y: 200), in: view))
            application.sendEvent(mouse(.leftMouseUp, at: NSPoint(x: 300, y: 200), in: view))
            XCTAssertNil(headless.capturedElement)
            XCTAssertEqual(view.log, ["down*", "drag*", "up*"])

            // And the platform's next press is handled as before.
            headless.userClick(at: CGPoint(x: 30, y: 240))
            XCTAssertEqual(view.log.suffix(2), ["down", "up"])
            XCTAssertNil(headless.capturedElement)
        }
    }

    func testTheReleaseMadeForACanceledPressIsMarked() {
        onMainActor {
            let (_, window, view) = makeScene()
            let headless = window.headless
            headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            headless.rootElement.input.pointerCanceled?()
            XCTAssertEqual(view.log, ["down", "up"], "the platform ended the press: SwiftUI's elements were told by it")
        }
    }
}
