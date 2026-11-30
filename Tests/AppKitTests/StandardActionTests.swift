import WSUAppKit
import WSUObjectiveC
import XCTest

/// A text view that overrides standard actions, as an editor that handles its
/// own paste does.
private final class PastingTextView: NSTextView {
    var log: [String] = []

    override func paste(_ sender: Any?) { log.append("paste") }
    override func cancelOperation(_ sender: Any?) { log.append("cancel") }
}

private final class CancelCatcher: NSView {
    var cancelled = 0
    override func cancelOperation(_ sender: Any?) { cancelled += 1 }
}

/// An ordinary target with an action method, registered as the lowering tool
/// registers an `@objc` method.
private final class Target: NSObject {
    var received: [String] = []

    func clicked(_ sender: Any?) {
        received.append(sender is NSButton ? "button" : "other")
    }

    static let register: Void = {
        _objcRegisterMethod(Target.self, "clicked:") { o, a in o.clicked(a[0]) }
    }()
}

final class StandardActionTests: XCTestCase {
    private func onMain(_ body: @MainActor () -> Void) {
        MainActor.assumeIsolated(body)
    }

    func testSelectorReachesSubclassOverride() {
        onMain {
            let view = PastingTextView(frame: .zero)
            // `#selector(paste(_:))` lowers to the name "paste:".
            XCTAssertTrue(_objcResponds(view, to: "paste:"))
            XCTAssertTrue(_objcSend(view, "paste:", [nil]).wasHandled)
            XCTAssertEqual(view.log, ["paste"])
        }
    }

    func testTextActionsAreNotOnPlainViews() {
        onMain {
            let view = NSView(frame: .zero)
            XCTAssertFalse(_objcResponds(view, to: "paste:"), "paste: belongs to NSText")
            XCTAssertTrue(_objcResponds(view, to: "cancelOperation:"), "cancelOperation: belongs to NSResponder")
            XCTAssertFalse(_objcResponds(view, to: "performClose:"), "performClose: belongs to NSWindow")
        }
    }

    func testUnhandledActionTravelsUpTheResponderChain() {
        onMain {
            let outer = CancelCatcher(frame: .zero)
            let middle = NSView(frame: .zero)
            let inner = NSView(frame: .zero)
            outer.addSubview(middle)
            middle.addSubview(inner)

            XCTAssertTrue(_objcSend(inner, "cancelOperation:", [nil]).wasHandled)
            XCTAssertEqual(outer.cancelled, 1, "views that do not override the action pass it on")

            XCTAssertTrue(inner.tryToPerform("cancelOperation:", with: nil))
            XCTAssertEqual(outer.cancelled, 2)
            XCTAssertFalse(inner.tryToPerform("noSuchAction:", with: nil))
        }
    }

    func testControlSendsActionToItsTarget() {
        onMain {
            _ = Target.register
            let target = Target()
            let button = NSButton(checkboxWithTitle: "Check", target: target, action: "clicked:")
            XCTAssertEqual(button.state, .off)
            button.performClick(nil)
            XCTAssertEqual(button.state, .on, "a click toggles a checkbox")
            XCTAssertEqual(target.received, ["button"])

            button.isEnabled = false
            button.performClick(nil)
            XCTAssertEqual(target.received, ["button"], "a disabled control sends nothing")

            XCTAssertFalse(NSApplication.shared.sendAction("missing:", to: target, from: nil))
            XCTAssertTrue(NSApp === NSApplication.shared)
        }
    }

    func testEventsPassToTheNextResponder() {
        onMain {
            final class Catcher: NSView {
                var events: [NSEvent.EventType] = []
                override func mouseDown(with event: NSEvent) { events.append(event.type) }
                override func scrollWheel(with event: NSEvent) { events.append(event.type) }
            }
            let outer = Catcher(frame: .zero)
            let inner = NSView(frame: .zero)
            outer.addSubview(inner)
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 3, y: 4), modifierFlags: [.shift], timestamp: 1,
                windowNumber: 0, context: nil, eventNumber: 1, clickCount: 2, pressure: 1)!
            inner.mouseDown(with: down)
            XCTAssertEqual(outer.events, [.leftMouseDown])
            XCTAssertEqual(down.clickCount, 2)
            XCTAssertEqual(down.locationInWindow, NSPoint(x: 3, y: 4))
            XCTAssertTrue(down.modifierFlags.contains(.shift))
        }
    }

    func testLocalEventMonitors() {
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!

        final class Seen: @unchecked Sendable { var types: [NSEvent.EventType] = [] }
        let seen = Seen()
        let watcher = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            seen.types.append(event.type)
            return event
        }
        let swallower = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { _ in nil }

        XCTAssertTrue(NSEvent._applyLocalMonitors(to: down) === down)
        XCTAssertNil(NSEvent._applyLocalMonitors(to: key), "a monitor that returns nil swallows the event")
        XCTAssertEqual(seen.types, [.leftMouseDown])

        NSEvent.removeMonitor(watcher!)
        NSEvent.removeMonitor(swallower!)
        XCTAssertTrue(NSEvent._applyLocalMonitors(to: key) === key)
        XCTAssertEqual(seen.types, [.leftMouseDown])
    }
}
