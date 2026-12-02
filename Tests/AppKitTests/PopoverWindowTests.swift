@testable import WSUAppKit
import WSUPlatform
import XCTest

// A popover's window (Panels/Popovers.swift): AppKit views shown in the
// platform's popover, in a window of their own, on the headless platform.
//
// The window that shows the popover has 400 by 300 points of content with
// its bottom-left corner at (100, 200) on the screen, so the content's
// top-left is at (100, 500). Its anchor view is at (50, 200, 100, 40) of the
// content view: (50, 60) from the content's top-left. A 100 by 50 popover
// shown below it is centred under it, at (50, 100) of the content, which is
// (150, 350) to (250, 400) on the screen. The popover's view is at
// (10, 10, 40, 20) of its content view: (10, 20) from the popover's top-left.

/// A view that takes the first responder and records the events that reach it.
private final class RecordingView: NSView {
    var events: [NSEvent] = []
    var appearanceChanges = 0
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { events.append(event) }
    override func mouseUp(with event: NSEvent) { events.append(event) }
    override func viewDidChangeEffectiveAppearance() { appearanceChanges += 1 }
}

/// A view that takes the first responder and leaves keys to the responder chain.
private final class PassingView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// A text view that records the pastes sent to it.
private final class PastingTextView: NSTextView {
    var pastes = 0
    override func paste(_ sender: Any?) { pastes += 1 }
}

/// A dragging destination that records where drags reach it, in its own coordinates.
private final class DropTarget: NSView {
    var log: [String] = []
    weak var destinationWindow: NSWindow?

    private func point(_ sender: any NSDraggingInfo) -> String {
        let local = convert(sender.draggingLocation, from: nil)
        return "(\(Int(local.x)),\(Int(local.y)))"
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        log.append("entered\(point(sender))")
        destinationWindow = sender.draggingDestinationWindow
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        log.append("perform\(point(sender))")
        return true
    }
}

@MainActor
private final class Dismissals {
    var count = 0
}

final class PopoverWindowTests: XCTestCase {
    @MainActor
    private struct Shown {
        let window: NSWindow
        let anchor: NSView
        let popover: _NSPopoverWindow
        let view: RecordingView
        let dismissals: Dismissals

        var platform: HeadlessWindow { window.headless }

        func show() -> Bool {
            popover._show(relativeTo: anchor.headless, anchorRect: CGRect(x: 0, y: 0, width: 100, height: 40),
                          preferredEdge: .bottom, parent: window) { [dismissals] in dismissals.count += 1 }
        }
    }

    @MainActor
    private func showPopover() -> Shown {
        installHeadlessPlatform()
        let window = makeShownWindow()
        let anchor = NSView(frame: rect(50, 200, 100, 40))
        window.contentView?.addSubview(anchor)
        let popover = _NSPopoverWindow(contentSize: NSSize(width: 100, height: 50))
        let view = RecordingView(frame: rect(10, 10, 40, 20))
        popover.contentView?.addSubview(view)
        let shown = Shown(window: window, anchor: anchor, popover: popover, view: view, dismissals: Dismissals())
        XCTAssertTrue(shown.show())
        return shown
    }

    func testAPopoversViewsAreInAWindowOfItsOwnThatThePlatformShowsAsThePopover() throws {
        try onMainActor {
            let shown = showPopover()
            let popover = shown.popover, view = shown.view
            XCTAssertTrue(view.window === popover)
            XCTAssertFalse(popover.canBecomeMain, "a panel")
            XCTAssertTrue(popover.isVisible)
            XCTAssertTrue(popover.parent === shown.window)
            XCTAssertEqual(shown.window.childWindows?.count, 1)
            XCTAssertTrue(NSApplication.shared.windows.contains { $0 === popover })
            XCTAssertTrue(NSApplication.shared.window(withWindowNumber: popover.windowNumber) === popover)
            // The window it is shown in stays the application's key window;
            // the popover's is key with it.
            XCTAssertTrue(NSApplication.shared.keyWindow === shown.window)
            XCTAssertTrue(popover.isKeyWindow)
            XCTAssertFalse(popover.isMainWindow)

            // The platform shows the window's root, with the view's element in it.
            let platformPopover = try XCTUnwrap(shown.platform.popovers.first)
            XCTAssertTrue(platformPopover.content === popover._rootElement as? HeadlessElement)
            XCTAssertEqual(platformPopover.size, CGSize(width: 100, height: 50))
            XCTAssertEqual(platformPopover.frameInWindow, CGRect(x: 50, y: 100, width: 100, height: 50))
            XCTAssertTrue(platformPopover.content.subtree.contains { $0 === view.headless })
            XCTAssertEqual(view.headless.convertToWindow(.zero), CGPoint(x: 60, y: 120))

            // Its frame is where the platform shows it, so AppKit's
            // conversions agree with the platform's.
            XCTAssertEqual(popover.frame, rect(150, 350, 100, 50))
            XCTAssertEqual(popover.contentView?.frame, rect(0, 0, 100, 50))
            XCTAssertEqual(popover.convertPoint(toScreen: view.convert(NSPoint(x: 0, y: 20), to: nil)),
                           NSPoint(x: 160, y: 380), "the view's top-left, at (60, 120) of the window's content")
            XCTAssertTrue(popover._hitView(at: NSPoint(x: 30, y: 20)) === view)
            XCTAssertTrue(popover._hitView(at: NSPoint(x: 80, y: 40)) === popover.contentView)
        }
    }

    func testThePlatformsInputReachesTheViewsThroughThePopoversRoot() throws {
        try onMainActor {
            let shown = showPopover()
            let view = shown.view
            // A click at (70, 130) of the window's content is at (10, 10) of the view.
            shown.platform.userClick(at: CGPoint(x: 70, y: 130))
            XCTAssertEqual(view.events.map(\.type), [.leftMouseDown, .leftMouseUp])
            let down = try XCTUnwrap(view.events.first)
            XCTAssertTrue(down.window === shown.popover)
            XCTAssertEqual(view.convert(down.locationInWindow, from: nil), NSPoint(x: 10, y: 10))
            view.events = []

            // The view as first responder holds the platform's focus, and
            // the keys typed there come to it as the popover window's.
            XCTAssertTrue(shown.popover.makeFirstResponder(view))
            XCTAssertTrue(shown.platform.focusedHeadlessElement === view.headless)
            XCTAssertTrue(shown.window.firstResponder === shown.window, "the other window's is its own")
            final class KeyCatcher: NSResponder {
                var keys: [NSEvent] = []
                override func keyDown(with event: NSEvent) { keys.append(event) }
            }
            let catcher = KeyCatcher()
            shown.popover.nextResponder = catcher
            shown.platform.userPressesKey(VirtualKey.letter("a"), characters: "a")
            let key = try XCTUnwrap(catcher.keys.first, "the key travelled up the popover's responder chain")
            XCTAssertTrue(key.window === shown.popover)
            XCTAssertEqual(key.characters, "a")
            XCTAssertEqual(catcher.keys.count, 1, "previewed once, delivered once")
        }
    }

    func testAnUntargetedActionGoesFirstToThePopoverThatHoldsTheFocus() {
        onMainActor {
            let shown = showPopover()
            let inPopover = PastingTextView(frame: rect(60, 10, 30, 20))
            shown.popover.contentView?.addSubview(inPopover)
            let inWindow = PastingTextView(frame: rect(10, 10, 30, 20))
            shown.window.contentView?.addSubview(inWindow)
            XCTAssertTrue(shown.window.makeFirstResponder(inWindow))
            XCTAssertTrue(NSApplication.shared.sendAction("paste:", to: nil, from: nil))
            XCTAssertEqual([inWindow.pastes, inPopover.pastes], [1, 0])

            // The user is typing in the popover now.
            XCTAssertTrue(shown.popover.makeFirstResponder(inPopover))
            XCTAssertTrue(NSApplication.shared.target(forAction: "paste:") as AnyObject === inPopover)
            XCTAssertTrue(NSApplication.shared.sendAction("paste:", to: nil, from: nil))
            XCTAssertEqual([inWindow.pastes, inPopover.pastes], [1, 1])

            // Closed, the popover is out of the chain.
            shown.popover.close()
            XCTAssertTrue(shown.window.makeFirstResponder(inWindow))
            XCTAssertTrue(NSApplication.shared.sendAction("paste:", to: nil, from: nil))
            XCTAssertEqual([inWindow.pastes, inPopover.pastes], [2, 1])
        }
    }

    func testADragOverAViewInThePopoverIsInThePopoversWindow() {
        onMainActor {
            let shown = showPopover()
            // At (60, 10, 30, 20) of the content view: (110, 120) to (140, 140)
            // of the window's content.
            let target = DropTarget(frame: rect(60, 10, 30, 20))
            target.registerForDraggedTypes([.fileURL])
            shown.popover.contentView?.addSubview(target)
            let files = DataItem(type: "public.file-url", data: Data("file:///C:/designs/bracket.step".utf8))
            let session = shown.platform.userBeginsDrag(items: [files], allowed: [.copy], at: CGPoint(x: 120, y: 130))
            XCTAssertEqual(session.operation, [.copy])
            XCTAssertEqual(session.drop(at: CGPoint(x: 125, y: 125)), [.copy])
            XCTAssertEqual(target.log, ["entered(10,10)", "perform(15,15)"])
            XCTAssertTrue(target.destinationWindow === shown.popover)
        }
    }

    func testClosingThePopoverTakesTheFirstResponderAndTheFocusFromItsViews() {
        onMainActor {
            let shown = showPopover()
            XCTAssertTrue(shown.popover.makeFirstResponder(shown.view))
            XCTAssertNotNil(shown.platform.focusedHeadlessElement)
            shown.popover.close()
            XCTAssertTrue(shown.popover.firstResponder === shown.popover)
            XCTAssertNil(shown.platform.focusedHeadlessElement)
            XCTAssertFalse(shown.popover.isVisible)
            XCTAssertFalse(shown.popover._isShown)
            XCTAssertFalse(shown.popover.isKeyWindow)
            XCTAssertTrue(shown.platform.popovers.isEmpty)
            XCTAssertNil(shown.window.childWindows)
            XCTAssertEqual(shown.dismissals.count, 0, "the owner closed it, and is not told")
            XCTAssertTrue(shown.view.window === shown.popover, "the views stay in the window")

            // It can be shown again. Ordered in, it stays where it is, and
            // the window it is shown in is key; ordered out, it closes.
            XCTAssertTrue(shown.show())
            XCTAssertEqual(shown.platform.popovers.count, 1)
            shown.popover.makeKeyAndOrderFront(nil)
            XCTAssertTrue(shown.popover._isShown)
            XCTAssertTrue(shown.popover.isKeyWindow)
            XCTAssertTrue(NSApplication.shared.keyWindow === shown.window)
            shown.popover.orderOut(nil)
            XCTAssertFalse(shown.popover._isShown)
            XCTAssertTrue(shown.platform.popovers.isEmpty)
        }
    }

    func testTheUsersDismissalClosesTheWindowAndTellsItsOwnerOnce() {
        onMainActor {
            let shown = showPopover()
            XCTAssertTrue(shown.popover.makeFirstResponder(shown.view))
            // A press outside the popover.
            shown.platform.userClick(at: CGPoint(x: 300, y: 250))
            XCTAssertEqual(shown.dismissals.count, 1)
            XCTAssertTrue(shown.popover.firstResponder === shown.popover)
            XCTAssertNil(shown.platform.focusedHeadlessElement)
            XCTAssertFalse(shown.popover.isVisible)
            XCTAssertNil(shown.window.childWindows)
            shown.popover.close()
            XCTAssertEqual(shown.dismissals.count, 1)

            // Escape that nothing in the popover takes goes up its responder
            // chain to the window, which closes the popover, as the platform
            // closes one on an Escape no element handled.
            XCTAssertTrue(shown.show())
            let passing = PassingView(frame: rect(60, 10, 30, 20))
            shown.popover.contentView?.addSubview(passing)
            XCTAssertTrue(shown.popover.makeFirstResponder(passing))
            XCTAssertTrue(shown.platform.userPressesKey(VirtualKey.escape, characters: "\u{1b}"))
            XCTAssertEqual(shown.dismissals.count, 2)
            XCTAssertTrue(shown.platform.popovers.isEmpty)

            // As does a cancel sent up the chain by a field editor.
            XCTAssertTrue(shown.show())
            XCTAssertTrue(shown.popover.makeFirstResponder(passing))
            passing.cancelOperation(nil)
            XCTAssertEqual(shown.dismissals.count, 3)
            XCTAssertFalse(shown.popover.isVisible)
            XCTAssertTrue(shown.popover.firstResponder === shown.popover)
        }
    }

    func testTheWindowsFrameFollowsThePopoverOnScreen() throws {
        try onMainActor {
            let shown = showPopover()
            // A new size is the popover's, which the platform centres under
            // the anchor again: (20, 100) of the content.
            shown.popover.setContentSize(NSSize(width: 160, height: 60))
            let platformPopover = try XCTUnwrap(shown.platform.popovers.first)
            XCTAssertEqual(platformPopover.sizes, [CGSize(width: 100, height: 50), CGSize(width: 160, height: 60)])
            XCTAssertEqual(shown.popover.frame, rect(120, 340, 160, 60))
            XCTAssertEqual(shown.popover.contentView?.frame, rect(0, 0, 160, 60))
            XCTAssertEqual((shown.popover._rootElement as? HeadlessElement)?.frame.size, CGSize(width: 160, height: 60))

            // The window it is in moves, and the popover with it.
            shown.window.setFrameOrigin(NSPoint(x: shown.window.frame.minX + 30, y: shown.window.frame.minY - 20))
            XCTAssertEqual(shown.popover.frame, rect(150, 320, 160, 60))
        }
    }

    func testThePopoverTakesTheAppearanceOfTheWindowItIsShownIn() {
        onMainActor {
            let shown = showPopover()
            shown.view.appearanceChanges = 0
            shown.window.appearance = NSAppearance(named: .darkAqua)
            XCTAssertEqual(shown.view.effectiveAppearance.name, .darkAqua)
            XCTAssertEqual(shown.view.appearanceChanges, 1)
            shown.popover.appearance = NSAppearance(named: .aqua)
            XCTAssertEqual(shown.view.effectiveAppearance.name, .aqua)
        }
    }
}
