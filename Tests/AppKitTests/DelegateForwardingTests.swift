@testable import WSUAppKit
import WSUPlatform
import XCTest

// A window delegate that wraps the window's previous delegate by message
// forwarding, as LAD's close confirmation does. The classes are written as
// `objc-lower` leaves them: overrides of `responds(to:)` and
// `forwardingTarget(for:)` are ordinary methods, `super` is
// `_ObjCRootObject(self)`, a call of an optional requirement goes through
// `_objcOptional`, and the registrations in `setUp` are the ones it generates.

@MainActor
private final class RecordingWindowDelegate: NSObject, NSWindowDelegate {
    var shouldCloseRequests = 0
    var resizes = 0
    var actions = 0

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        shouldCloseRequests += 1
        return true
    }

    func windowDidResize(_ notification: Notification) { resizes += 1 }

    func recordAction(_ sender: Any?) { actions += 1 }
}

/// Asks before the window closes, and passes every other message on to the
/// delegate it wraps.
@MainActor
private final class CloseConfirmation: NSObject, NSWindowDelegate {
    private(set) weak var original: NSWindowDelegate?
    var allowsClose = false
    var asked = 0

    init(original: NSWindowDelegate?) {
        self.original = original
    }

    func responds(to aSelector: Selector!) -> Bool {
        _ObjCRootObject(self).responds(to: aSelector) || original?.responds(to: aSelector) == true
    }

    func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : nil
    }

    func windowShouldClose(_ window: NSWindow) -> Bool {
        asked += 1
        guard allowsClose else { return false }
        return _objcOptional(original, "windowShouldClose:")?.windowShouldClose(window) ?? true
    }
}

final class DelegateForwardingTests: XCTestCase {
    override class func setUp() {
        _objcRegisterMethod(RecordingWindowDelegate.self, "windowShouldClose:") { o, a in o.windowShouldClose(a[0] as NSWindow) }
        _objcRegisterMethod(RecordingWindowDelegate.self, "windowDidResize:") { o, a in o.windowDidResize(a[0] as Notification) }
        _objcRegisterMethod(RecordingWindowDelegate.self, "recordAction:") { o, a in o.recordAction(a[0]) }
        _objcRegisterKnownClass(RecordingWindowDelegate.self)
        _objcRegisterMethod(CloseConfirmation.self, "respondsToSelector:") { o, a in o.responds(to: a[0] as Selector?) }
        _objcRegisterMethod(CloseConfirmation.self, "forwardingTargetForSelector:") { o, a in o.forwardingTarget(for: a[0] as Selector?) }
        _objcRegisterMethod(CloseConfirmation.self, "windowShouldClose:") { o, a in o.windowShouldClose(a[0] as NSWindow) }
        _objcRegisterKnownClass(CloseConfirmation.self)
    }

    func testAWrappingDelegateAsksBeforeClosingAndForwardsTheRest() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let original = RecordingWindowDelegate()
            let confirmation = CloseConfirmation(original: original)
            window.delegate = confirmation

            XCTAssertTrue(confirmation.responds(to: "windowDidResize:"), "its original has the method")
            XCTAssertFalse((confirmation as NSObject).responds(to: "windowDidMove:"), "neither has the method")
            XCTAssertTrue((confirmation as NSObject).responds(to: "windowShouldClose:"))

            window.setContentSize(NSSize(width: 240, height: 120))
            XCTAssertEqual(original.resizes, 1, "the window's message reaches the wrapped delegate")

            window.performClose(nil)
            window.performClose(nil)
            XCTAssertEqual(confirmation.asked, 2)
            XCTAssertEqual(original.shouldCloseRequests, 0)
            XCTAssertTrue(window.isVisible)

            confirmation.allowsClose = true
            window.performClose(nil)
            XCTAssertEqual(confirmation.asked, 3)
            XCTAssertEqual(original.shouldCloseRequests, 1, "the wrapper's own call of the optional requirement")
            XCTAssertFalse(window.isVisible)
        }
    }

    func testAWrapperOfNoDelegateClosesOnItsOwnAnswer() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let confirmation = CloseConfirmation(original: nil)
            confirmation.allowsClose = true
            window.delegate = confirmation
            window.setContentSize(NSSize(width: 240, height: 120))
            window.performClose(nil)
            XCTAssertEqual(confirmation.asked, 1)
            XCTAssertFalse(window.isVisible, "no original: the optional requirement is nil, and the close goes ahead")
        }
    }

    func testAnOptionalRequirementTheWrappedDelegateLacksIsNil() {
        onMainActor {
            let original = RecordingWindowDelegate()
            let delegate: NSWindowDelegate = original
            XCTAssertNil(_objcOptional(delegate, "windowWillReturnUndoManager:"), "known to lack it")
            XCTAssertTrue(_objcOptional(delegate, "windowDidResize:") === original)
            let wrapper: NSWindowDelegate = CloseConfirmation(original: original)
            XCTAssertTrue(_objcOptional(wrapper, "windowDidResize:") === original, "forwarded")
            XCTAssertTrue(_objcOptional(wrapper, "windowShouldClose:") === wrapper, "its own")
            XCTAssertNil(_objcOptional(wrapper, "windowDidMove:"), "its responds(to:) says no")
        }
    }

    func testActionsReachTheWrappedDelegateThroughForwarding() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let original = RecordingWindowDelegate()
            let confirmation = CloseConfirmation(original: original)
            window.delegate = confirmation

            XCTAssertTrue(NSApp.sendAction("recordAction:", to: confirmation, from: nil))
            XCTAssertEqual(original.actions, 1)
            // Sent to no target, the action travels the responder chain,
            // which ends in the key window's delegate.
            XCTAssertTrue(NSApp.target(forAction: "recordAction:").map { $0 as AnyObject } === confirmation)
            XCTAssertTrue(NSApp.sendAction("recordAction:", to: nil, from: nil))
            XCTAssertEqual(original.actions, 2)
            XCTAssertFalse(NSApp.sendAction("missingAction:", to: nil, from: nil))
            window.close()
        }
    }
}
