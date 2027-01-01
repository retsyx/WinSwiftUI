@testable import WSUAppKit
import WSUPlatform
import XCTest

// Work package 3.19: hiding the application, full screen, marked text, undo
// in text views and the window, and a text view's size.

/// Records application delegate calls and notifications, in order.
private final class HidingLog: NSObject, NSApplicationDelegate {
    var events: [String] = []
    private var tokens: [NSObjectProtocol] = []

    override init() {
        super.init()
        for name in [NSApplication.willHideNotification, NSApplication.didHideNotification,
                     NSApplication.willUnhideNotification, NSApplication.didUnhideNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.events.append("note:" + note.name.rawValue.replacingOccurrences(of: "NSApplication", with: "")
                        .replacingOccurrences(of: "Notification", with: ""))
                }
            })
        }
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    func applicationWillHide(_ notification: Notification) { events.append("willHide") }
    func applicationDidHide(_ notification: Notification) { events.append("didHide") }
    func applicationWillUnhide(_ notification: Notification) { events.append("willUnhide") }
    func applicationDidUnhide(_ notification: Notification) { events.append("didUnhide") }
}

final class ApplicationHidingTests: XCTestCase {
    func testHidingHidesEveryWindowAndUnhidingBringsBackThoseThatWereShown() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let application = NSApplication.shared
            let log = HidingLog()
            application.delegate = log
            defer { application.delegate = nil }
            let front = makeShownWindow()
            let back = makeShownWindow()
            back.miniaturize(nil)
            let never = NSWindow(contentRect: rect(0, 0, 100, 100), styleMask: [.titled], backing: .buffered, defer: false)
            // A window shown and then let go of is kept alive by AppKit while
            // it is on screen, and by hiding while hidden.
            weak var released: NSWindow?
            do {
                let window = makeShownWindow()
                released = window
            }
            XCTAssertNotNil(released)

            application.hide(nil)
            XCTAssertEqual(log.events, ["willHide", "note:WillHide", "didHide", "note:DidHide"])
            XCTAssertTrue(application.isHidden)
            XCTAssertFalse(front.isVisible)
            XCTAssertFalse(front.headless.isVisible, "the window, and its taskbar button, go")
            XCTAssertFalse(back.headless.isVisible)
            XCTAssertTrue(back.isMiniaturized)
            XCTAssertNil(application.keyWindow)
            XCTAssertNil(platform.activeWindow, "the next application in line is activated")
            XCTAssertNotNil(released, "a hidden window stays alive")

            // Hiding again does nothing.
            log.events = []
            application.hide(nil)
            XCTAssertEqual(log.events, [])

            application.unhide(nil)
            XCTAssertEqual(log.events, ["willUnhide", "note:WillUnhide", "didUnhide", "note:DidUnhide"])
            XCTAssertFalse(application.isHidden)
            XCTAssertTrue(front.isVisible)
            XCTAssertTrue(front.headless.isVisible)
            XCTAssertTrue(back.headless.isVisible)
            XCTAssertTrue(back.isMiniaturized, "a minimized window comes back minimized")
            XCTAssertFalse(back.isVisible)
            XCTAssertFalse(never.headless.isVisible, "a window that was not shown stays so")
            XCTAssertTrue(released?.isVisible ?? false)
            XCTAssertNotNil(platform.activeWindow, "unhiding makes the application active")
        }
    }

    func testUnhidingWithoutActivationAndWhenNotHidden() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let application = NSApplication.shared
            let log = HidingLog()
            application.delegate = log
            defer { application.delegate = nil }
            let window = makeShownWindow()

            // Not hidden: nothing to announce.
            application.unhideWithoutActivation()
            XCTAssertEqual(log.events, [])

            application.hide(nil)
            log.events = []
            application.unhideWithoutActivation()
            XCTAssertEqual(log.events, ["willUnhide", "note:WillUnhide", "didUnhide", "note:DidUnhide"])
            XCTAssertTrue(window.isVisible)
            XCTAssertNil(platform.activeWindow, "nothing is activated")
        }
    }

    func testShowingAWindowWhileHiddenUnhides() {
        onMainActor {
            installHeadlessPlatform()
            let application = NSApplication.shared
            let first = makeShownWindow()
            application.hide(nil)
            let second = NSWindow(contentRect: rect(0, 0, 100, 100), styleMask: [.titled], backing: .buffered, defer: false)
            second.orderFront(nil)
            XCTAssertFalse(application.isHidden)
            XCTAssertTrue(first.isVisible)
            XCTAssertTrue(second.isVisible)
        }
    }

    func testTheActionsAreSentThroughTheResponderChain() {
        onMainActor {
            installHeadlessPlatform()
            let application = NSApplication.shared
            _ = makeShownWindow()
            XCTAssertTrue(application.sendAction(Selector("hide:"), to: nil, from: nil))
            XCTAssertTrue(application.isHidden)
            XCTAssertTrue(application.sendAction(Selector("unhide:"), to: nil, from: nil))
            XCTAssertFalse(application.isHidden)
        }
    }
}

/// Records a window's full-screen delegate calls and notifications, and the
/// style mask at each.
private final class FullScreenLog: NSObject, NSWindowDelegate {
    var events: [String] = []
    private var tokens: [NSObjectProtocol] = []
    weak var window: NSWindow?

    init(window: NSWindow) {
        self.window = window
        super.init()
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.events.append("note:" + note.name.rawValue.replacingOccurrences(of: "NSWindow", with: "")
                        .replacingOccurrences(of: "Notification", with: ""))
                }
            })
        }
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    private func record(_ name: String) {
        let mask = MainActor.assumeIsolated { window?.styleMask.contains(.fullScreen) ?? false }
        events.append(name + (mask ? "+" : "-"))
    }

    func windowWillEnterFullScreen(_ notification: Notification) { record("willEnter") }
    func windowDidEnterFullScreen(_ notification: Notification) { record("didEnter") }
    func windowWillExitFullScreen(_ notification: Notification) { record("willExit") }
    func windowDidExitFullScreen(_ notification: Notification) { record("didExit") }
    func windowDidResize(_ notification: Notification) { events.append("didResize") }
    func windowDidMove(_ notification: Notification) { events.append("didMove") }
}

final class WindowFullScreenTests: XCTestCase {
    func testToggleFullScreenEntersAndLeavesInAppKitsOrder() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let log = FullScreenLog(window: window)
            window.delegate = log
            let before = window.frame
            XCTAssertTrue(window.collectionBehavior.isEmpty)

            window.toggleFullScreen(nil)
            // "Will" before the mask changes, "did" after; the new frame's
            // resize and move between them.
            XCTAssertEqual(log.events, ["willEnter-", "note:WillEnterFullScreen", "didResize", "didMove",
                                        "didEnter+", "note:DidEnterFullScreen"])
            XCTAssertTrue(window.styleMask.contains(.fullScreen))
            XCTAssertTrue(window.headless.isFullScreen)
            // The whole 1920 by 1080 screen, with no title bar.
            XCTAssertEqual(window.frame, rect(0, 0, 1920, 1080))
            XCTAssertEqual(window.contentLayoutRect, rect(0, 0, 1920, 1080))
            XCTAssertEqual(window.contentView?.frame, rect(0, 0, 1920, 1080))

            log.events = []
            window.toggleFullScreen(nil)
            XCTAssertEqual(log.events, ["willExit+", "note:WillExitFullScreen", "didResize", "didMove",
                                        "didExit-", "note:DidExitFullScreen"])
            XCTAssertFalse(window.styleMask.contains(.fullScreen))
            XCTAssertFalse(window.headless.isFullScreen)
            XCTAssertEqual(window.frame, before)
            XCTAssertEqual(window.contentView?.frame, rect(0, 0, 400, 300))
            window.delegate = nil
        }
    }

    /// LAD's header test waits for the notification and then reads the mask.
    func testTheNotificationAWaiterExpectsIsPostedWithTheMaskSet() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
            window.collectionBehavior.insert(.fullScreenPrimary)
            let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
            window.toggleFullScreen(nil)
            wait(for: [entered], timeout: 1)
            XCTAssertTrue(window.styleMask.contains(.fullScreen))
            let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
            window.toggleFullScreen(nil)
            wait(for: [exited], timeout: 1)
            XCTAssertFalse(window.styleMask.contains(.fullScreen))
        }
    }

    func testTheCollectionBehaviorAndStateDecideWhetherAWindowMayEnter() {
        onMainActor {
            installHeadlessPlatform()
            func enters(_ style: NSWindow.StyleMask, _ behavior: NSWindow.CollectionBehavior,
                        panel: Bool = false, shown: Bool = true) -> Bool {
                let window = panel
                    ? NSPanel(contentRect: rect(100, 200, 400, 300), styleMask: style, backing: .buffered, defer: false)
                    : NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: style, backing: .buffered, defer: false)
                window.collectionBehavior = behavior
                if shown { window.orderFront(nil) }
                let item = NSMenuItem(title: "", action: Selector("toggleFullScreen:"), keyEquivalent: "")
                let validated = window._validateWindowMenuItem(item)
                window.toggleFullScreen(nil)
                let entered = window.styleMask.contains(.fullScreen)
                if shown { XCTAssertEqual(validated, entered, "the item is enabled when the window may enter") }
                if entered { window.toggleFullScreen(nil) }
                window.close()
                return entered
            }
            XCTAssertTrue(enters([.titled, .resizable], []), "a resizable titled window, by default")
            XCTAssertFalse(enters([.titled, .closable], []), "a window that cannot be resized")
            XCTAssertTrue(enters([.titled, .closable], [.fullScreenPrimary]))
            XCTAssertFalse(enters([.titled, .resizable], [.fullScreenNone]))
            XCTAssertFalse(enters([.titled, .resizable], [.fullScreenAuxiliary]))
            XCTAssertFalse(enters([.titled, .resizable], [], panel: true))
            XCTAssertFalse(enters([.titled, .resizable], [], shown: false), "a window not on screen")
        }
    }

    func testTheItemIsTitledAsTheWindowIs() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let item = NSMenuItem(title: "Toggle", action: Selector("toggleFullScreen:"), keyEquivalent: "f")
            XCTAssertTrue(window._validateWindowMenuItem(item))
            XCTAssertEqual(item.title, "Enter Full Screen")
            window.toggleFullScreen(nil)
            XCTAssertTrue(window._validateWindowMenuItem(item))
            XCTAssertEqual(item.title, "Exit Full Screen")
            // Sent along the responder chain, as a View menu item sends it.
            XCTAssertTrue(NSApplication.shared.sendAction(Selector("toggleFullScreen:"), to: nil, from: item))
            XCTAssertFalse(window.styleMask.contains(.fullScreen))
        }
    }

    func testAWindowInFullScreenIsNotMiniaturizedOrZoomedAndClosingEndsIt() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            window.isReleasedWhenClosed = false
            window.toggleFullScreen(nil)
            window.miniaturize(nil)
            XCTAssertFalse(window.isMiniaturized)
            window.zoom(nil)
            XCTAssertFalse(window.isZoomed)
            XCTAssertEqual(window.frame, rect(0, 0, 1920, 1080))
            window.setFrame(rect(10, 10, 200, 200), display: true)
            XCTAssertEqual(window.frame, rect(0, 0, 1920, 1080), "the platform keeps a full-screen window's frame")

            let log = FullScreenLog(window: window)
            window.delegate = log
            window.close()
            XCTAssertFalse(window.styleMask.contains(.fullScreen))
            XCTAssertEqual(log.events, [], "full screen ends with the window, unannounced")
            window.makeKeyAndOrderFront(nil)
            XCTAssertFalse(window.headless.isFullScreen)
            window.delegate = nil
        }
    }

    func testAMaximizedWindowIsMaximizedAgainAfterFullScreen() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            window.zoom(nil)
            XCTAssertTrue(window.isZoomed)
            let maximized = window.frame
            window.toggleFullScreen(nil)
            XCTAssertFalse(window.isZoomed)
            window.toggleFullScreen(nil)
            XCTAssertTrue(window.isZoomed)
            XCTAssertEqual(window.frame, maximized)
        }
    }
}

/// Records what a text view's delegate is told.
private final class TextLog: NSObject, NSTextViewDelegate {
    var changes: [String] = []
    var undoManagerForView: UndoManager?
    func textDidChange(_ notification: Notification) {
        changes.append(MainActor.assumeIsolated { (notification.object as? NSTextView)?.string ?? "?" })
    }
    func undoManager(for view: NSTextView) -> UndoManager? { undoManagerForView }
}

/// A window delegate that gives the window an undo manager, until told not to.
private final class UndoSupplier: NSObject, NSWindowDelegate {
    var manager: UndoManager?
    var asked = 0
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        asked += 1
        return manager
    }
}

final class MarkedTextTests: XCTestCase {
    @MainActor
    private func makeText(_ string: String = "") -> (NSWindow, NSTextView, HeadlessField, TextLog) {
        let window = makeShownWindow()
        let text = NSTextView(frame: rect(10, 10, 300, 200))
        text.string = string
        let log = TextLog()
        text.delegate = log
        window.contentView?.addSubview(text)
        let editor = text.headless.children.first { $0 is HeadlessField } as! HeadlessField
        return (window, text, editor, log)
    }

    func testMarkedTextIsInTheStorageAndTheEditorAndIsReplacedThenCommitted() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, log) = makeText("ab")
            text.setSelectedRange(NSRange(location: 1, length: 0))
            XCTAssertFalse(text.hasMarkedText())
            XCTAssertEqual(text.markedRange().location, NSNotFound)

            text.setMarkedText("k", selectedRange: NSRange(location: 1, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(text.hasMarkedText())
            XCTAssertEqual(text.markedRange(), NSRange(location: 1, length: 1))
            XCTAssertEqual(text.string, "akb")
            XCTAssertEqual(editor.text, "akb", "it reaches the platform's editor as text")
            XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0))
            XCTAssertEqual(log.changes, ["akb"])

            // The next marked text replaces it; an attributed string works too.
            text.setMarkedText(NSAttributedString(string: "かな"), selectedRange: NSRange(location: 0, length: 2),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(text.string, "aかなb")
            XCTAssertEqual(text.markedRange(), NSRange(location: 1, length: 2))
            XCTAssertEqual(text.selectedRange(), NSRange(location: 1, length: 2))

            text.unmarkText()
            XCTAssertFalse(text.hasMarkedText())
            XCTAssertEqual(text.string, "aかなb", "committing keeps the text")
            text.unmarkText()
            XCTAssertEqual(text.string, "aかなb")
        }
    }

    func testInsertTextReplacesTheMarkedText() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, _, _) = makeText("ab")
            text.setSelectedRange(NSRange(location: 2, length: 0))
            text.setMarkedText("せっけい", selectedRange: NSRange(location: 4, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            text.insertText("設計", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertFalse(text.hasMarkedText())
            XCTAssertEqual(text.string, "ab設計")
            XCTAssertEqual(text.selectedRange(), NSRange(location: 4, length: 0))
        }
    }

    func testReturnCommitsAndEscapeRemovesTheComposition() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text, _, _) = makeText("ab")
            text.setSelectedRange(NSRange(location: 1, length: 1))
            text.setMarkedText("設計", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            text.keyDown(with: key("\r", code: 36, in: window))
            XCTAssertFalse(text.hasMarkedText())
            XCTAssertEqual(text.string, "a設計", "Return confirms the composition and inserts no newline")

            text.setMarkedText("x", selectedRange: NSRange(location: 1, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(text.string, "a設計x")
            text.keyDown(with: key("\u{1b}", code: 53, in: window))
            XCTAssertFalse(text.hasMarkedText())
            XCTAssertEqual(text.string, "a設計", "Escape removes what was composed")
        }
    }

    /// LAD's prompt editor test: a composition, then Return, must not submit.
    func testLADsCompositionShape() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, _, _) = makeText()
            text.setMarkedText("設計", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(text.hasMarkedText())
            XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0))
        }
    }

    @MainActor
    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }
}

final class TextUndoTests: XCTestCase {
    @MainActor
    private func makeText(_ string: String = "", allowsUndo: Bool = true) -> (NSWindow, NSTextView, HeadlessField, TextLog) {
        let window = makeShownWindow()
        let text = NSTextView(frame: rect(10, 10, 300, 200))
        text.string = string
        text.allowsUndo = allowsUndo
        let log = TextLog()
        text.delegate = log
        window.contentView?.addSubview(text)
        window.makeFirstResponder(text)
        let editor = text.headless.children.first { $0 is HeadlessField } as! HeadlessField
        return (window, text, editor, log)
    }

    func testTheWindowMakesItsUndoManagerOnceTheDelegateGivesNone() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let supplier = UndoSupplier()
            let given = UndoManager()
            supplier.manager = given
            window.delegate = supplier
            XCTAssertTrue(window.undoManager === given)
            XCTAssertTrue(window.undoManager === given)
            XCTAssertEqual(supplier.asked, 2, "asked each time while it gives one")
            supplier.manager = nil
            let own = window.undoManager
            XCTAssertNotNil(own)
            supplier.manager = given
            XCTAssertTrue(window.undoManager === own, "once the window has its own, the delegate is not asked again")
            XCTAssertEqual(supplier.asked, 3)
            window.delegate = nil

            // Views find it along the responder chain.
            let view = NSView(frame: rect(0, 0, 10, 10))
            window.contentView?.addSubview(view)
            XCTAssertTrue(view.undoManager === own)
        }
    }

    func testATextViewUsesItsDelegatesUndoManagerOrTheWindows() {
        onMainActor {
            installHeadlessPlatform()
            let (window, text, _, log) = makeText()
            XCTAssertTrue(text.undoManager === window.undoManager)
            let own = UndoManager()
            log.undoManagerForView = own
            XCTAssertTrue(text.undoManager === own)
            text.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(own.canUndo)
            XCTAssertFalse(window.undoManager?.canUndo ?? true)
            // Undo from the Edit menu uses the first responder's manager.
            XCTAssertTrue(NSApplication.shared.sendAction(Selector("undo:"), to: nil, from: nil))
            XCTAssertEqual(text.string, "")
        }
    }

    /// LAD's prompt editor test: an Option-Return newline is undone natively.
    func testAnInsertedNewlineIsUndoneAndRedone() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, log) = makeText("Keep 🔩 the draft")
            let caret = (text.string as NSString).range(of: "the").location
            text.setSelectedRange(NSRange(location: caret, length: 0))
            let undo = text.undoManager!
            undo.removeAllActions()
            text.insertNewline(nil)
            XCTAssertEqual(text.string, "Keep 🔩 \nthe draft")
            XCTAssertTrue(undo.canUndo)
            XCTAssertEqual(undo.undoMenuItemTitle, "Undo Typing")
            log.changes = []
            undo.undo()
            XCTAssertEqual(text.string, "Keep 🔩 the draft")
            XCTAssertEqual(editor.text, "Keep 🔩 the draft", "the editor shows the undone text")
            XCTAssertEqual(log.changes, ["Keep 🔩 the draft"], "the delegate is told, so bindings follow")
            XCTAssertTrue(undo.canRedo)
            XCTAssertFalse(undo.canUndo, "undoing registers no new undo")
            undo.redo()
            XCTAssertEqual(text.string, "Keep 🔩 \nthe draft")
            XCTAssertTrue(undo.canUndo)
            XCTAssertFalse(undo.canRedo)
        }
    }

    /// What the user changed is found by comparing, in whole characters:
    /// most emoji share the first half of their two units.
    func testTypingBesideALikeCharacterKeepsBoth() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, log) = makeText("\u{1F600}")
            text.setSelectedRange(NSRange(location: 0, length: 0))
            editor.userTypes("\u{1F601}")
            XCTAssertEqual(text.string, "\u{1F601}\u{1F600}")
            XCTAssertEqual(editor.text, text.string)
            XCTAssertEqual(log.changes.count, 1)
            text.undoManager!.undo()
            XCTAssertEqual(text.string, "\u{1F600}")

            for (old, new) in [
                ("\u{1F600}", "\u{1F601}"), ("e\u{301}x", "ex"), ("ex", "e\u{301}x"), ("\u{05E9}\u{05B8}\u{05DC}", "\u{05E9}\u{05DC}"),
                ("", "\u{1F600}"), ("\u{1F600}", ""), ("\u{1F468}\u{200D}\u{1F469}", "\u{1F468}"), ("a\u{1F600}a\u{1F600}", "a\u{1F600}"), ("abc", "abXc")
            ] {
                let change = _NSTextChange(from: old, to: new), whole = NSMutableString(string: old)
                XCTAssertFalse(change.replacement.unicodeScalars.contains("\u{FFFD}"), "\(old) to \(new)")
                whole.replaceCharacters(in: change.range, with: change.replacement)
                XCTAssertEqual(Array((whole as String).utf16), Array(new.utf16), "\(old) to \(new)")
            }
        }
    }

    func testTypingCoalescesUntilSomethingBreaksIt() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, _) = makeText("x")
            text.setSelectedRange(NSRange(location: 1, length: 0))
            let undo = text.undoManager!
            // Several events of typing, through the platform's editor and
            // through insertText, with a delete among them.
            editor.userTypes("ab")
            undo.endUndoGroupingIfOpen()
            text.insertText("c", replacementRange: NSRange(location: NSNotFound, length: 0))
            undo.endUndoGroupingIfOpen()
            text.deleteBackward(nil)
            text.insertText("d", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertEqual(text.string, "xabd")
            undo.undo()
            XCTAssertEqual(text.string, "x", "one undo for the whole run of typing")
            XCTAssertFalse(undo.canUndo)

            // breakUndoCoalescing splits the run. (Each step is an event of
            // its own: what one event registers is one group whatever it is.)
            text.setSelectedRange(NSRange(location: 1, length: 0))
            text.insertText("1", replacementRange: NSRange(location: NSNotFound, length: 0))
            undo.endUndoGroupingIfOpen()
            text.breakUndoCoalescing()
            text.insertText("2", replacementRange: NSRange(location: NSNotFound, length: 0))
            undo.endUndoGroupingIfOpen()
            undo.undo()
            XCTAssertEqual(text.string, "x1")
            undo.undo()
            XCTAssertEqual(text.string, "x")

            // So does moving the insertion point.
            text.setSelectedRange(NSRange(location: 0, length: 0))
            text.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            undo.endUndoGroupingIfOpen()
            text.setSelectedRange(NSRange(location: 2, length: 0))
            text.insertText("b", replacementRange: NSRange(location: NSNotFound, length: 0))
            undo.endUndoGroupingIfOpen()
            XCTAssertEqual(text.string, "axb")
            undo.undo()
            XCTAssertEqual(text.string, "ax")
            undo.undo()
            XCTAssertEqual(text.string, "x")
        }
    }

    func testPasteCutAndDeleteStandAloneUnderTheirNames() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, _, _) = makeText("hello")
            let undo = text.undoManager!
            text.setSelectedRange(NSRange(location: 0, length: 1))
            text.delete(nil)
            XCTAssertEqual(text.string, "ello")
            XCTAssertEqual(undo.undoMenuItemTitle, "Undo Delete")
            undo.endUndoGroupingIfOpen()
            text.insertText("j", replacementRange: NSRange(location: NSNotFound, length: 0))
            undo.endUndoGroupingIfOpen()
            XCTAssertEqual(undo.undoMenuItemTitle, "Undo Typing")
            undo.undo()
            XCTAssertEqual(text.string, "ello")
            undo.undo()
            XCTAssertEqual(text.string, "hello")
        }
    }

    func testCommittedMarkedTextIsOneUndo() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, _, _) = makeText("ab")
            text.setSelectedRange(NSRange(location: 1, length: 1))
            let undo = text.undoManager!
            text.setMarkedText("せ", selectedRange: NSRange(location: 1, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertFalse(undo.canUndo, "marking registers nothing")
            text.setMarkedText("設計", selectedRange: NSRange(location: 2, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
            text.unmarkText()
            XCTAssertEqual(text.string, "a設計")
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            XCTAssertEqual(text.string, "ab", "back to the text before the composition")
        }
    }

    func testAViewThatDoesNotAllowUndoRegistersNothingAndProgramChangesAreNotRegistered() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, editor, _) = makeText("ab", allowsUndo: false)
            let undo = text.undoManager!
            editor.userTypes("c")
            text.insertText("d", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertFalse(undo.canUndo)
            text.allowsUndo = true
            text.string = "program"
            text.replaceCharacters(in: NSRange(location: 0, length: 1), with: "P")
            XCTAssertFalse(undo.canUndo)
        }
    }

    func testTheEditMenusItemsAreValidatedAndTitledByTheWindow() {
        onMainActor {
            installHeadlessPlatform()
            let (_, text, _, _) = makeText("ab")
            var undoItem = NSMenu._validateFirstResponderItem(title: "Undo", action: Selector("undo:"))
            XCTAssertFalse(undoItem.isEnabled)
            XCTAssertEqual(undoItem.title, "Undo")
            text.setSelectedRange(NSRange(location: 2, length: 0))
            text.insertText("c", replacementRange: NSRange(location: NSNotFound, length: 0))
            undoItem = NSMenu._validateFirstResponderItem(title: "Undo", action: Selector("undo:"))
            XCTAssertTrue(undoItem.isEnabled)
            XCTAssertEqual(undoItem.title, "Undo Typing")
            var redoItem = NSMenu._validateFirstResponderItem(title: "Redo", action: Selector("redo:"))
            XCTAssertFalse(redoItem.isEnabled)

            XCTAssertTrue(NSApplication.shared.sendAction(Selector("undo:"), to: nil, from: nil))
            XCTAssertEqual(text.string, "ab")
            redoItem = NSMenu._validateFirstResponderItem(title: "Redo", action: Selector("redo:"))
            XCTAssertTrue(redoItem.isEnabled)
            XCTAssertEqual(redoItem.title, "Redo Typing")
            XCTAssertTrue(NSApplication.shared.sendAction(Selector("redo:"), to: nil, from: nil))
            XCTAssertEqual(text.string, "abc")

            // An NSMenu with automatic enabling validates the same way.
            let menu = NSMenu(title: "Edit")
            let item = menu.addItem(withTitle: "Undo", action: Selector("undo:"), keyEquivalent: "z")
            menu.update()
            XCTAssertTrue(item.isEnabled)
            XCTAssertEqual(item.title, "Undo Typing")
        }
    }
}

final class TextViewSizeTests: XCTestCase {
    func testATextViewIsNoSmallerThanItWasMade() {
        onMainActor {
            installHeadlessPlatform()
            let text = NSTextView(frame: rect(0, 0, 200, 90))
            XCTAssertEqual(text.minSize, NSSize(width: 200, height: 90))
            XCTAssertEqual(text.maxSize, NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
            XCTAssertTrue(text.isVerticallyResizable)
            XCTAssertFalse(text.isHorizontallyResizable)
            XCTAssertEqual(NSTextView(frame: .zero).minSize, .zero)
        }
    }

    func testAResizableTextViewGrowsAndShrinksWithItsTextWithinItsLimits() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let text = NSTextView(frame: rect(0, 0, 200, 20))
            window.contentView?.addSubview(text)
            text.string = "one"
            XCTAssertEqual(text.frame.size, NSSize(width: 200, height: 20), "short text fits the least size")
            text.string = Array(repeating: "line", count: 12).joined(separator: "\n")
            let grown = text.frame.height
            XCTAssertGreaterThan(grown, 20, "taller text makes the view taller")
            XCTAssertEqual(text.frame.width, 200, "it does not resize horizontally")
            text.string = ""
            XCTAssertEqual(text.frame.height, 20, "and shorter text makes it shorter again, down to minSize")

            text.maxSize = NSSize(width: 200, height: 50)
            text.string = Array(repeating: "line", count: 12).joined(separator: "\n")
            XCTAssertEqual(text.frame.height, 50, "never taller than maxSize")

            // The user's typing resizes it too.
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            text.string = ""
            let editor = text.headless.children.first { $0 is HeadlessField } as! HeadlessField
            editor.userTypes("a\nb\nc\nd\ne\nf")
            XCTAssertGreaterThan(text.frame.height, 20)

            // A view that resizes on no axis keeps its frame.
            let fixed = NSTextView(frame: rect(0, 0, 100, 20))
            fixed.isVerticallyResizable = false
            window.contentView?.addSubview(fixed)
            fixed.string = Array(repeating: "line", count: 12).joined(separator: "\n")
            XCTAssertEqual(fixed.frame.size, NSSize(width: 100, height: 20))
            fixed.sizeToFit()
            XCTAssertEqual(fixed.frame.size, NSSize(width: 100, height: 20))
        }
    }

    /// LAD's prompt editor: a text view made with no frame and put in a
    /// scroll view fills the scroll view, and its least size is the visible
    /// area's.
    func testADocumentTextViewFillsItsScrollView() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let scroll = NSScrollView(frame: rect(0, 0, 300, 78))
            scroll.hasVerticalScroller = true
            let text = NSTextView(frame: .zero)
            text.isVerticallyResizable = true
            text.isHorizontallyResizable = false
            text.autoresizingMask = [.width]
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scroll.documentView = text
            window.contentView?.addSubview(scroll)
            let visible = scroll.contentView.bounds
            XCTAssertEqual(text.frame.size, visible.size)
            XCTAssertEqual(text.minSize.height, visible.height)
            XCTAssertEqual(text.minSize.width, 0, "not on the axis it does not resize on")

            scroll.setFrameSize(NSSize(width: 300, height: 120))
            XCTAssertEqual(text.minSize.height, scroll.contentView.bounds.height)
            XCTAssertEqual(text.frame.height, scroll.contentView.bounds.height)
            text.string = Array(repeating: "line", count: 40).joined(separator: "\n")
            XCTAssertEqual(text.frame.height, scroll.contentView.bounds.height, "the editor scrolls the text itself")
        }
    }
}

final class TitlebarAndEventWindowTests: XCTestCase {
    /// LAD's header test: the frame view's hit test finds a title bar button
    /// where the app moved it, as AppKit's does, while the platform's input,
    /// dispatched from the content view, never reaches it.
    func testTheFrameViewsHitTestFindsTheTitlebarButtons() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
            let frameView = try! XCTUnwrap(window.contentView?.superview)
            let close = try! XCTUnwrap(window.standardWindowButton(.closeButton))
            let container = try! XCTUnwrap(close.superview?.superview)
            XCTAssertTrue(container.superview === frameView)
            container.frame = NSRect(x: 0, y: frameView.bounds.maxY - 52, width: frameView.bounds.width, height: 52)
            close.setFrameOrigin(NSPoint(x: 18, y: 18))
            let center = close.superview!.convert(NSPoint(x: close.frame.midX, y: close.frame.midY), to: frameView)
            let hit = frameView.hitTest(center)
            XCTAssertTrue(hit === close || hit?.isDescendant(of: close) == true)
            XCTAssertFalse(window._hitView(at: center) === close, "the window dispatches from its content view")
        }
    }

    /// LAD's outside-click test: an event made with a window number belongs
    /// to that window.
    func testAnEventMadeWithAWindowNumberHasThatWindow() {
        onMainActor {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(0, 0, 600, 400), styleMask: [.borderless], backing: .buffered, defer: false)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 500, y: 60), modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1)
            XCTAssertTrue(event?.window === window)
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: "a",
                                       charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)
            XCTAssertTrue(key?.window === window)
            let none = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
            XCTAssertNil(none?.window)
        }
    }
}

extension UndoManager {
    /// Closes the group the run loop would close at the end of the event.
    func endUndoGroupingIfOpen() {
        if groupingLevel > 0 { endUndoGrouping() }
    }
}
