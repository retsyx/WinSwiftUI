@testable import WSUAppKit
import WSUPlatform
import XCTest

// NSPopover (Panels/NSPopover.swift) on the headless platform, and the
// window in front at a screen point (`NSWindow.windowNumber(at:...)`).
//
// The window has 400 by 300 points of content with its bottom-left corner at
// (100, 200) on the screen. The anchor view is at (50, 200, 100, 40) of the
// unflipped content view: (50, 60) from the content's top-left. The content
// view controller's view is 120 by 60.

/// A delegate that records what it is told, and may refuse to close.
@MainActor
private final class RecordingDelegate: NSObject, NSPopoverDelegate {
    var log: [String] = []
    var allowsClose = true
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        log.append("shouldClose")
        return allowsClose
    }
    func popoverWillShow(_ notification: Notification) { log.append("willShow") }
    func popoverDidShow(_ notification: Notification) { log.append("didShow") }
    func popoverWillClose(_ notification: Notification) {
        log.append("willClose(\(notification.userInfo?[NSPopover.closeReasonUserInfoKey] as? String ?? "-"))")
    }
    func popoverDidClose(_ notification: Notification) { log.append("didClose") }
}

/// The names of the notifications an observer saw.
private final class PostedNames: @unchecked Sendable {
    var names: [String] = []
}

/// A view controller whose view is 120 by 60, and which records its view's appearances.
private final class SizedController: NSViewController {
    var log: [String] = []
    override func loadView() { view = NSView(frame: rect(0, 0, 120, 60)) }
    override func viewWillAppear() { log.append("willAppear") }
    override func viewDidAppear() { log.append("didAppear") }
    override func viewWillDisappear() { log.append("willDisappear") }
    override func viewDidDisappear() { log.append("didDisappear") }
}

final class NSPopoverTests: XCTestCase {
    @MainActor
    private struct Shown {
        let window: NSWindow
        let anchor: TestView
        let popover: NSPopover
        let controller: SizedController
        let delegate: RecordingDelegate

        var platformPopover: HeadlessPopoverPresentation? { window.headless.popovers.first }
    }

    @MainActor
    private func makePopover(flipped: Bool = false) -> Shown {
        installHeadlessPlatform()
        let window = makeShownWindow()
        let anchor = TestView(frame: rect(50, 200, 100, 40))
        anchor.flipped = flipped
        window.contentView?.addSubview(anchor)
        let popover = NSPopover()
        let controller = SizedController()
        let delegate = RecordingDelegate()
        popover.contentViewController = controller
        popover.delegate = delegate
        return Shown(window: window, anchor: anchor, popover: popover, controller: controller, delegate: delegate)
    }

    func testShowingPutsTheContentInAPopoverAgainstTheView() throws {
        try onMainActor {
            let shown = makePopover()
            let popover = shown.popover
            XCTAssertEqual(popover.behavior, .applicationDefined)
            XCTAssertEqual(popover.contentSize, NSSize(width: 120, height: 60), "the view's size, when the controller was set")
            XCTAssertFalse(popover.isShown)
            popover.show(relativeTo: shown.anchor.bounds, of: shown.anchor, preferredEdge: .minY)
            XCTAssertTrue(popover.isShown)
            XCTAssertEqual(shown.delegate.log, ["willShow", "didShow"])
            XCTAssertEqual(shown.controller.log, ["willAppear", "didAppear"])
            // The content view is in a popover's window, a child of the anchor's window.
            let window = try XCTUnwrap(shown.controller.view.window as? _NSPopoverWindow)
            XCTAssertTrue(window.parent === shown.window)
            // In an unflipped view the rectangle's minimum y is its bottom:
            // the popover is under the anchor, centred.
            let platform = try XCTUnwrap(shown.platformPopover)
            XCTAssertEqual(platform.preferredEdge, .bottom)
            XCTAssertEqual(platform.anchorRect, CGRect(x: 0, y: 0, width: 100, height: 40))
            XCTAssertEqual(platform.frameInWindow, CGRect(x: 40, y: 100, width: 120, height: 60))
            // Shown again, it stays where it is.
            popover.show(relativeTo: shown.anchor.bounds, of: shown.anchor, preferredEdge: .maxX)
            XCTAssertEqual(shown.window.headless.popovers.count, 1)
        }
    }

    func testTheEdgeIsTheViewsAsItsCoordinatesRun() throws {
        try onMainActor {
            let shown = makePopover(flipped: true)
            // A part of the anchor: in a flipped view, its top 10 points.
            shown.popover.show(relativeTo: rect(0, 0, 100, 10), of: shown.anchor, preferredEdge: .minY)
            let platform = try XCTUnwrap(shown.platformPopover)
            XCTAssertEqual(platform.preferredEdge, .top, "in a flipped view the minimum y is the top")
            XCTAssertEqual(platform.anchorRect, CGRect(x: 0, y: 0, width: 100, height: 10))
            shown.popover.close()
            shown.anchor.flipped = false
            shown.popover.show(relativeTo: rect(0, 0, 100, 10), of: shown.anchor, preferredEdge: .maxX)
            let again = try XCTUnwrap(shown.platformPopover)
            XCTAssertEqual(again.preferredEdge, .trailing)
            XCTAssertEqual(again.anchorRect, CGRect(x: 0, y: 30, width: 100, height: 10),
                           "the bottom 10 points of an unflipped view")
        }
    }

    func testClosingTellsTheDelegateAndPostsTheNotifications() {
        onMainActor {
            let shown = makePopover()
            let posted = PostedNames()
            let names = [NSPopover.willCloseNotification, NSPopover.didCloseNotification]
            let observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: shown.popover, queue: nil) { note in
                    posted.names.append(note.name.rawValue)
                }
            }
            defer { observers.forEach(NotificationCenter.default.removeObserver) }
            shown.popover.show(relativeTo: shown.anchor.bounds, of: shown.anchor, preferredEdge: .minY)
            shown.popover.close()
            XCTAssertFalse(shown.popover.isShown)
            XCTAssertEqual(shown.delegate.log, ["willShow", "didShow", "willClose(NSPopoverCloseReasonStandard)", "didClose"])
            XCTAssertEqual(shown.controller.log, ["willAppear", "didAppear", "willDisappear", "didDisappear"])
            XCTAssertEqual(posted.names, ["NSPopoverWillCloseNotification", "NSPopoverDidCloseNotification"])
            XCTAssertTrue(shown.window.headless.popovers.isEmpty)
            XCTAssertNil(shown.controller.view.window)
            shown.popover.close()
            XCTAssertEqual(shown.delegate.log.count, 4, "closing a closed popover does nothing")
        }
    }

    func testPerformCloseAsksTheDelegate() {
        onMainActor {
            let shown = makePopover()
            shown.popover.show(relativeTo: shown.anchor.bounds, of: shown.anchor, preferredEdge: .minY)
            shown.delegate.allowsClose = false
            shown.popover.performClose(nil)
            XCTAssertTrue(shown.popover.isShown, "the delegate said no")
            shown.delegate.allowsClose = true
            shown.popover.performClose(nil)
            XCTAssertFalse(shown.popover.isShown)
            XCTAssertEqual(shown.delegate.log, ["willShow", "didShow", "shouldClose", "shouldClose",
                                                "willClose(NSPopoverCloseReasonStandard)", "didClose"])
        }
    }

    func testThePlatformsDismissalClosesThePopover() throws {
        try onMainActor {
            let shown = makePopover()
            shown.popover.show(relativeTo: shown.anchor.bounds, of: shown.anchor, preferredEdge: .minY)
            try XCTUnwrap(shown.platformPopover).userDismisses()
            XCTAssertFalse(shown.popover.isShown)
            XCTAssertEqual(shown.delegate.log, ["willShow", "didShow", "willClose(NSPopoverCloseReasonStandard)", "didClose"])
        }
    }

    func testTheContentSizeFollowsTheControllersPreferredSize() throws {
        try onMainActor {
            let shown = makePopover()
            shown.popover.show(relativeTo: shown.anchor.bounds, of: shown.anchor, preferredEdge: .minY)
            shown.controller.preferredContentSize = NSSize(width: 200, height: 80)
            XCTAssertEqual(shown.popover.contentSize, NSSize(width: 200, height: 80))
            XCTAssertEqual(try XCTUnwrap(shown.platformPopover).size, CGSize(width: 200, height: 80))
            shown.popover.contentSize = NSSize(width: 10, height: 10)
            XCTAssertEqual(shown.popover.contentSize, NSSize(width: 200, height: 80), "the controller's preference wins")
        }
    }

    // MARK: The window in front at a point

    func testTheWindowInFrontAtAPointIsTheApplicationsOwn() throws {
        try onMainActor {
            installHeadlessPlatform()
            let back = makeShownWindow()
            let front = NSWindow(contentRect: rect(300, 250, 400, 300), styleMask: [.titled], backing: .buffered, defer: false)
            front.makeKeyAndOrderFront(nil)
            let both = NSPoint(x: 350, y: 300), backOnly = NSPoint(x: 150, y: 250), neither = NSPoint(x: 1500, y: 900)
            XCTAssertEqual(NSWindow.windowNumber(at: both, belowWindowWithWindowNumber: 0), front.windowNumber,
                           "the key window is in front")
            XCTAssertEqual(NSWindow.windowNumber(at: both, belowWindowWithWindowNumber: front.windowNumber), back.windowNumber)
            XCTAssertEqual(NSWindow.windowNumber(at: backOnly, belowWindowWithWindowNumber: 0), back.windowNumber)
            XCTAssertEqual(NSWindow.windowNumber(at: neither, belowWindowWithWindowNumber: 0), 0)

            back.makeKeyAndOrderFront(nil)
            XCTAssertEqual(NSWindow.windowNumber(at: both, belowWindowWithWindowNumber: 0), back.windowNumber)
            back.ignoresMouseEvents = true
            XCTAssertEqual(NSWindow.windowNumber(at: both, belowWindowWithWindowNumber: 0), front.windowNumber,
                           "a window that ignores mouse events is passed over")
            back.ignoresMouseEvents = false
            back.orderOut(nil)
            XCTAssertEqual(NSWindow.windowNumber(at: backOnly, belowWindowWithWindowNumber: 0), 0, "nor is a hidden one hit")

            // A shown popover is in front of the window it is shown in.
            back.makeKeyAndOrderFront(nil)
            let anchor = NSView(frame: rect(50, 200, 100, 40))
            back.contentView?.addSubview(anchor)
            let popover = NSPopover()
            popover.contentViewController = SizedController()
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            let popoverWindow = try XCTUnwrap(popover.contentViewController?.view.window)
            let inPopover = NSPoint(x: popoverWindow.frame.midX, y: popoverWindow.frame.midY)
            XCTAssertEqual(NSWindow.windowNumber(at: inPopover, belowWindowWithWindowNumber: 0), popoverWindow.windowNumber)
            XCTAssertEqual(NSWindow.windowNumber(at: inPopover, belowWindowWithWindowNumber: popoverWindow.windowNumber),
                           back.windowNumber)
            popover.close()
        }
    }
}
