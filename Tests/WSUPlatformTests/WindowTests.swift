import Foundation
import XCTest

@testable import WSUPlatform

@MainActor
final class WindowTests: XCTestCase {
    /// Windows hold their delegates weakly, so the test keeps them.
    private var delegates: [WindowDelegateRecorder] = []

    private func window(_ platform: HeadlessPlatform, _ name: String, _ log: EventLog,
                        style: WindowStyle = [.titled, .closable, .resizable]) -> (HeadlessWindow, WindowDelegateRecorder) {
        let window = platform.makeHeadlessWindow(style: style)
        window.title = name
        let delegate = WindowDelegateRecorder(name, log: log)
        delegates.append(delegate)
        window.delegate = delegate
        return (window, delegate)
    }

    func testAWindowAsksForAttentionUntilItIsTakenBackOrTheWindowIsInFront() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (asking, _) = window(platform, "asking", log), (other, _) = window(platform, "other", log)
        asking.show(activating: false)
        other.show(activating: true)
        log.clear()

        asking.requestAttention(.informational)
        XCTAssertEqual(asking.attention, .informational)
        XCTAssertTrue(asking.describe().contains("asks-attention"), asking.describe())
        asking.requestAttention(.critical)
        XCTAssertEqual(asking.attention, .critical)
        XCTAssertTrue(asking.describe().contains("asks-attention-critical"), asking.describe())
        asking.requestAttention(nil)
        XCTAssertNil(asking.attention)
        XCTAssertEqual(asking.attentionRequests, [.informational, .critical, nil], "every request is recorded")
        XCTAssertTrue(log.entries.isEmpty, "asking activates nothing and tells no delegate: \(log.entries)")
        XCTAssertTrue(other.isActive)

        // Its coming to the front ends what it asked, and in front it shows nothing.
        asking.requestAttention(.critical)
        asking.userActivates()
        XCTAssertNil(asking.attention)
        asking.requestAttention(.informational)
        XCTAssertNil(asking.attention, "the active window has the user's attention")
        XCTAssertEqual(asking.attentionRequests, [.informational, .critical, nil, .critical, .informational])
        XCTAssertNil(other.attention)
        XCTAssertTrue(other.attentionRequests.isEmpty)
    }

    func testTheDelegateIsHeldWeakly() {
        let platform = HeadlessPlatform()
        let window = platform.makeHeadlessWindow()
        weak var weakDelegate: WindowDelegateRecorder?
        do {
            let delegate = WindowDelegateRecorder("w", log: EventLog())
            weakDelegate = delegate
            window.delegate = delegate
        }
        XCTAssertNil(weakDelegate)
        XCTAssertNil(window.delegate)
    }

    func testANewWindowIsHiddenWithTheDefaultSize() {
        let platform = HeadlessPlatform()
        let window = platform.makeWindow(style: [.titled]) as! HeadlessWindow
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isActive)
        XCTAssertEqual(window.contentSize, CGSize(width: 800, height: 600))
        XCTAssertEqual(window.frame, rect(0, 0, 800, 632))
        XCTAssertEqual(window.rootElement.frame, rect(0, 0, 800, 600))
        XCTAssertTrue(platform.windows.contains { $0 === window })
    }

    func testUserClosesConsultsTheDelegate() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, delegate) = window(platform, "w", log)
        w.show(activating: true)
        log.clear()
        delegate.allowsClose = false
        XCTAssertFalse(w.userCloses())
        XCTAssertTrue(w.isVisible)
        delegate.allowsClose = true
        XCTAssertTrue(w.userCloses())
        XCTAssertTrue(w.isClosed)
        XCTAssertFalse(w.isVisible)
        XCTAssertEqual(log.entries, ["w.shouldClose", "w.shouldClose", "w.active(false)", "w.didClose"])
        XCTAssertFalse(platform.windows.contains { $0 === w })
    }

    func testCloseDoesNotConsultTheDelegate() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, delegate) = window(platform, "w", log)
        delegate.allowsClose = false
        w.close()
        w.close()
        XCTAssertEqual(log.entries, ["w.didClose"])
    }

    func testOnlyOneWindowIsActive() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (a, _) = window(platform, "a", log)
        let (b, _) = window(platform, "b", log)
        a.show(activating: true)
        b.show(activating: false)
        XCTAssertTrue(b.isVisible)
        b.show(activating: true)
        a.userActivates()
        XCTAssertEqual(log.entries, ["a.active(true)", "a.occlusion(true)", "b.occlusion(true)", "a.active(false)",
                                     "b.active(true)", "b.active(false)", "a.active(true)"])
        XCTAssertTrue(platform.activeWindow === a)
        XCTAssertTrue(a.isActive)
        XCTAssertFalse(b.isActive)
    }

    func testHidingTheActiveWindowLeavesNoWindowActive() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (a, _) = window(platform, "a", log)
        let (b, _) = window(platform, "b", log)
        b.show(activating: true)
        a.show(activating: true)
        a.hide()
        XCTAssertFalse(a.isVisible)
        XCTAssertNil(platform.activeWindow)
        XCTAssertEqual(log.entries, ["b.active(true)", "b.occlusion(true)", "b.active(false)", "a.active(true)",
                                     "a.occlusion(true)", "a.active(false)", "a.occlusion(false)"])
    }

    func testMinimizeAndRestore() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.show(activating: true)
        log.clear()
        w.userMinimizes()
        XCTAssertTrue(w.isMinimized)
        XCTAssertFalse(w.isActive)
        w.minimize()
        w.userRestores()
        XCTAssertFalse(w.isMinimized)
        XCTAssertEqual(log.entries, ["w.active(false)", "w.minimized(true)", "w.occlusion(false)",
                                     "w.minimized(false)", "w.active(true)", "w.occlusion(true)"],
                       "the user restoring from the taskbar also activates the window")
    }

    func testShowingAMinimizedWindowWithActivationRestoresIt() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.show(activating: false)
        w.minimize()
        w.show(activating: false)
        XCTAssertTrue(w.isMinimized)
        w.show(activating: true)
        XCTAssertFalse(w.isMinimized)
        XCTAssertEqual(log.entries, ["w.occlusion(true)", "w.minimized(true)", "w.occlusion(false)",
                                     "w.minimized(false)", "w.active(true)", "w.occlusion(true)"])
    }

    func testHidingOrMinimizingDismissesTheWindowsPopovers() {
        let f = Fixture()
        var dismissals = 0
        _ = f.platform.showPopover(f.platform.makeContainer(), size: CGSize(width: 10, height: 10), anchor: f.root,
                                   anchorRect: .zero, preferredEdge: .bottom) { dismissals += 1 }
        f.window.hide()
        XCTAssertEqual(dismissals, 1)
        f.window.show(activating: true)
        _ = f.platform.showPopover(f.platform.makeContainer(), size: CGSize(width: 10, height: 10), anchor: f.root,
                                   anchorRect: .zero, preferredEdge: .bottom) { dismissals += 1 }
        f.window.minimize()
        XCTAssertEqual(dismissals, 2)
        XCTAssertTrue(f.window.popovers.isEmpty)
    }

    func testResizingAndMovingAreReported() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.contentSize = CGSize(width: 500, height: 400)
        XCTAssertEqual(w.rootElement.frame, rect(0, 0, 500, 400))
        XCTAssertEqual(w.frame, rect(0, 0, 500, 432))
        w.frame = rect(10, 20, 600, 432)
        w.frame = rect(10, 20, 600, 432)
        w.frame = rect(30, 20, 600, 432)
        XCTAssertEqual(log.entries, ["w.resize((500, 400))", "w.move((10, 20))", "w.resize((600, 400))",
                                     "w.move((30, 20))"])
    }

    func testTheUserResizesWithinTheMinimumOnlyWhenResizable() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.show(activating: false)
        w.minimumContentSize = CGSize(width: 300, height: 200)
        XCTAssertTrue(w.userResizes(to: CGSize(width: 100, height: 500)))
        XCTAssertEqual(w.contentSize, CGSize(width: 300, height: 500))
        w.userMoves(to: point(5, 6))
        XCTAssertEqual(w.frame.origin, point(5, 6))
        w.style = [.titled]
        XCTAssertFalse(w.userResizes(to: CGSize(width: 900, height: 900)))
        // Seam version 2 (B4): the user's resize is a live resize.
        XCTAssertEqual(log.entries, ["w.occlusion(true)", "w.liveResize(true)", "w.resize((300, 500))",
                                     "w.liveResize(false)", "w.move((5, 6))"])
    }

    func testTheTitleBarHeightDependsOnTheStyle() {
        let platform = HeadlessPlatform()
        let w = platform.makeHeadlessWindow(style: [.titled])
        w.contentSize = CGSize(width: 100, height: 100)
        XCTAssertEqual(w.titleBarHeight, 32)
        XCTAssertEqual(w.frame.height, 132)
        w.style = [.titled, .fullSizeContent]
        XCTAssertEqual(w.titleBarHeight, 0)
        XCTAssertEqual(w.frame.height, 100)
        w.style = [.borderless]
        XCTAssertEqual(w.titleBarHeight, 0)
        w.style = [.closable]
        XCTAssertEqual(w.titleBarHeight, 0)
        platform.titleBarHeight = 40
        w.style = [.titled]
        XCTAssertEqual(w.frame.height, 140)
    }

    func testMaximizingFillsTheWorkAreaAndTogglesBack() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.frame = rect(10, 10, 400, 332)
        log.clear()
        w.toggleMaximize()
        XCTAssertTrue((w as any PlatformWindow).isMaximized)
        XCTAssertEqual(w.frame, rect(0, 0, 1920, 1040))
        XCTAssertEqual(w.contentSize, CGSize(width: 1920, height: 1008))
        w.toggleMaximize()
        XCTAssertFalse(w.isMaximized)
        XCTAssertEqual(w.frame, rect(10, 10, 400, 332))
        XCTAssertEqual(log.entries, ["w.move((0, 0))", "w.resize((1920, 1008))", "w.move((10, 10))", "w.resize((400, 300))"])
    }

    func testOwnedWindowsCloseWithTheirOwner() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (parent, _) = window(platform, "parent", log)
        let (child, _) = window(platform, "child", log)
        child.owner = parent
        parent.show(activating: true)
        child.show(activating: false)
        log.clear()
        parent.close()
        XCTAssertTrue(child.isClosed)
        XCTAssertEqual(log.entries, ["child.didClose", "parent.active(false)", "parent.didClose"])
    }

    func testScaleChangesAreReported() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.simulateScaleChange(to: 1.5)
        w.simulateScaleChange(to: 1.5)
        XCTAssertEqual(w.scale, 1.5)
        XCTAssertEqual(log.entries, ["w.scale(1.5)"])
    }

    /// Version 4 (W4): visible means shown and not minimized; a new window is
    /// not; a call that changes it reports it last.
    func testOcclusionIsShownAndNotMinimizedReportedLast() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        XCTAssertFalse(w.isOcclusionVisible, "a new window is not visible")
        w.show(activating: false)
        w.show(activating: false)
        XCTAssertEqual(log.entries, ["w.occlusion(true)"], "shown once, reported once")
        log.clear()
        w.show(activating: true)
        XCTAssertEqual(log.entries, ["w.active(true)"], "activating a shown window changes no visibility")
        log.clear()
        w.minimize()
        XCTAssertEqual(log.entries, ["w.active(false)", "w.minimized(true)", "w.occlusion(false)"])
        log.clear()
        w.hide()
        w.show(activating: false)
        XCTAssertEqual(log.entries, [], "hidden and shown while minimized, it was never visible")
        w.restore()
        XCTAssertEqual(log.entries, ["w.minimized(false)", "w.occlusion(true)"])
        log.clear()
        w.minimize()
        log.clear()
        w.toggleMaximize()
        XCTAssertEqual(log.entries.first, "w.minimized(false)")
        XCTAssertEqual(log.entries.last, "w.occlusion(true)", "maximizing a minimized window reports it visible, last")
        log.clear()
        w.show(activating: true)
        w.hide()
        XCTAssertEqual(log.entries, ["w.active(true)", "w.active(false)", "w.occlusion(false)"])
        log.clear()
        w.show(activating: true)
        w.close()
        XCTAssertEqual(log.entries, ["w.active(true)", "w.occlusion(true)", "w.active(false)", "w.didClose"],
                       "nothing is reported after the window closed")
    }

    func testTheSystemsMinimizingReportsOcclusionAfterMinimized() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.show(activating: false)
        log.clear()
        w.simulateSystemMinimize()
        XCTAssertEqual(log.entries, ["w.minimized(true)", "w.occlusion(false)"])
    }

    /// Version 4 (W3): only `show(activating: true)` and the user activate a
    /// window; restoring does not.
    func testRestoringDoesNotActivate() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let (w, _) = window(platform, "w", log)
        w.show(activating: true)
        w.minimize()
        log.clear()
        w.restore()
        XCTAssertFalse(w.isMinimized)
        XCTAssertFalse(w.isActive)
        XCTAssertNil(platform.activeWindow)
        XCTAssertEqual(log.entries, ["w.minimized(false)", "w.occlusion(true)"])
    }

    func testClosingTheLastWindowTerminatesAnAppThatDoesNotKeepRunning() {
        let platform = HeadlessPlatform()
        let log = EventLog()
        let app = AppDelegateRecorder(log: log)
        platform.launch(ApplicationOptions(displayName: "Test", keepsRunningWithoutWindows: false), delegate: app)
        let a = platform.makeHeadlessWindow()
        let b = platform.makeHeadlessWindow()
        a.close()
        XCTAssertFalse(platform.isTerminated)
        b.close()
        XCTAssertTrue(platform.isTerminated)
        XCTAssertEqual(log.entries, ["launched", "willTerminate"])
    }

    func testClosingDropsFocus() {
        let f = Fixture()
        let a = f.container(rect(0, 0, 10, 10))
        a.isFocusable = true
        var focus: [Bool] = []
        a.input.focusChanged = { focus.append($0) }
        a.focus()
        f.window.close()
        XCTAssertEqual(focus, [true, false])
        XCTAssertNil(f.window.focusedElement)
    }
}

@MainActor
final class MenuTests: XCTestCase {
    func testChoosingAnItemCallsWillOpenThenChosenThenClosed() {
        let f = Fixture()
        let menu = f.menu("File", [MenuItem(title: "New", tag: 1), MenuItem(title: "Open", tag: 2)])
        f.logMenu(menu)
        XCTAssertTrue(menu.userChooses(tag: 2))
        XCTAssertEqual(f.log.entries, ["File.open", "File.chosen(2)", "File.closed"])
        XCTAssertFalse(menu.isOpen)
    }

    func testChoosingADisabledItemDoesNothing() {
        let f = Fixture()
        let menu = f.menu("File", [MenuItem(title: "Save", tag: 1, isEnabled: false), .separator])
        f.logMenu(menu)
        XCTAssertFalse(menu.userChooses(tag: 1))
        XCTAssertEqual(f.log.entries, [])
        XCTAssertFalse(menu.isOpen)
        menu.userOpens()
        XCTAssertFalse(menu.userChooses(tag: 1))
        XCTAssertEqual(f.log.entries, ["File.open"])
        XCTAssertTrue(menu.isOpen, "the user sees the item disabled and the menu stays open")
        menu.userDismisses()
        XCTAssertEqual(f.log.entries, ["File.open", "File.closed"])
    }

    func testWillOpenRefreshesTheItemsTheUserThenSees() {
        let f = Fixture()
        let menu = f.menu("File", [MenuItem(title: "Save", tag: 1, isEnabled: false)])
        f.logMenu(menu)
        var enables = true
        menu.willOpen = { [log = f.log] in
            log.add("File.open")
            menu.updateItem(tag: 1, to: MenuItem(title: "Save", tag: 1, isEnabled: enables))
        }
        menu.userOpens()
        XCTAssertTrue(menu.userChooses(tag: 1))
        XCTAssertEqual(f.log.entries, ["File.open", "File.chosen(1)", "File.closed"])

        f.log.clear()
        enables = false
        XCTAssertFalse(menu.userChooses(tag: 1), "willOpen disabled the item on the way")
        XCTAssertEqual(f.log.entries, ["File.open"])
        XCTAssertTrue(menu.isOpen)
    }

    func testChoosingFromASubmenuOpensTheWayToIt() {
        let f = Fixture()
        let recent = f.menu("Recent", [MenuItem(title: "a.txt", tag: 7)])
        let file = f.menu("File", [MenuItem(title: "Open Recent", tag: 3, submenu: recent)])
        let bar = f.menu("Bar", [MenuItem(title: "File", tag: 100, submenu: file)])
        for menu in [recent, file, bar] { f.logMenu(menu) }
        XCTAssertTrue(bar.userChooses(tag: 7))
        XCTAssertEqual(f.log.entries, ["Bar.open", "File.open", "Recent.open", "Recent.chosen(7)",
                                       "Recent.closed", "File.closed", "Bar.closed"])
        f.log.clear()
        f.window.menuBar = bar
        XCTAssertTrue(bar.userChooses(tag: 7))
        XCTAssertEqual(f.log.entries, ["File.open", "Recent.open", "Recent.chosen(7)", "Recent.closed", "File.closed"],
                       "a menu bar does not open or close itself")
    }

    func testAToggleItemFlipsWhenChosen() {
        let f = Fixture()
        let menu = f.menu("View", [MenuItem(title: "Ruler", tag: 1, state: .off, isToggle: true),
                                   MenuItem(title: "Grid", tag: 2, state: .mixed, isToggle: true)])
        var states: [MenuItemState] = []
        menu.chosen = { states.append(menu.item(tagged: $0)!.state) }
        menu.userChooses(tag: 1)
        menu.userChooses(tag: 1)
        menu.userChooses(tag: 2)
        XCTAssertEqual(states, [.on, .off, .on])
    }

    func testAShortcutInTheActiveWindowsMenuBarChoosesItsItem() {
        let f = Fixture()
        let file = f.menu("File", [MenuItem(title: "Save", tag: 5, shortcut: KeyShortcut(virtualKey: 0x53, modifiers: .control)),
                                   MenuItem(title: "Print", tag: 6, isEnabled: false,
                                            shortcut: KeyShortcut(virtualKey: 0x50, modifiers: .control))])
        let bar = f.menu("Bar", [MenuItem(title: "File", tag: 100, submenu: file)])
        f.logMenu(file)
        f.logMenu(bar)
        f.window.menuBar = bar
        let log = f.log
        f.root.input.keyDown = { log.add("root.key(\($0.virtualKey))"); return false }
        XCTAssertTrue(f.window.userPressesKey(0x53, modifiers: .control))
        XCTAssertEqual(f.log.entries, ["File.open", "File.chosen(5)", "File.closed"])
        f.log.clear()
        XCTAssertFalse(f.window.userPressesKey(0x50, modifiers: .control), "a disabled item's shortcut does nothing")
        // Seam version 2: the menus on the way hear willOpen, which could have enabled it.
        XCTAssertEqual(f.log.entries, ["File.open", "File.closed", "root.key(80)"])
        f.log.clear()
        file.willOpen = { [log = f.log] in
            log.add("File.open")
            file.updateItem(tag: 5, to: MenuItem(title: "Save", tag: 5, isEnabled: false,
                                                 shortcut: KeyShortcut(virtualKey: 0x53, modifiers: .control)))
        }
        XCTAssertFalse(f.window.userPressesKey(0x53, modifiers: .control))
        XCTAssertEqual(f.log.entries, ["File.open", "File.closed", "root.key(83)"],
                       "willOpen disabled the item, so the key goes on")
        file.updateItem(tag: 5, to: MenuItem(title: "Save", tag: 5, shortcut: KeyShortcut(virtualKey: 0x53, modifiers: .control)))
        f.logMenu(file)
        f.log.clear()
        f.window.userPressesKey(0x53, modifiers: [.control, .shift])
        XCTAssertEqual(f.log.entries, ["root.key(83)"], "the modifiers must match")
        f.log.clear()
        f.window.keyPreview = { _, _ in true }
        f.window.userPressesKey(0x53, modifiers: .control)
        XCTAssertEqual(f.log.entries, [], "the key preview comes first")
    }

    func testDescribeListsTheItems() {
        let f = Fixture()
        let sub = f.menu("Sub", [MenuItem(title: "Deep", tag: 9)])
        let menu = f.menu("Edit", [
            MenuItem(title: "Copy", tag: 1, shortcut: KeyShortcut(virtualKey: 0x43, modifiers: .control)),
            .separator,
            MenuItem(title: "Wrap", tag: 2, isEnabled: false, state: .on, isToggle: true),
            MenuItem(title: "More", tag: 3, submenu: sub),
        ])
        XCTAssertEqual(menu.describe(), """
            menu "Edit"
              1 "Copy" shortcut=2+0x43
              ---
              2 "Wrap" disabled state=on toggle
              3 "More"
                9 "Deep"
            """)
    }

    func testAModalPopUpIsAnsweredFromTheQueue() {
        let f = Fixture()
        let anchor = f.container(rect(10, 10, 50, 50))
        let sub = f.menu("Sub", [MenuItem(title: "Deep", tag: 9)])
        let menu = f.menu("Context", [MenuItem(title: "Copy", tag: 1), MenuItem(title: "Off", tag: 2, isEnabled: false),
                                      MenuItem(title: "More", tag: 3, submenu: sub)])
        f.logMenu(menu)
        f.logMenu(sub)
        f.platform.queueMenuResponse(.choose(tag: 1))
        f.platform.queueMenuResponse(.dismiss)
        f.platform.queueMenuResponse(.choose(tag: 2))
        f.platform.queueMenuResponse(.choose(tag: 9))

        XCTAssertTrue(menu.popUpModal(at: point(3, 4), in: anchor))
        XCTAssertEqual(f.log.entries, ["Context.open", "Context.chosen(1)", "Context.closed"])
        XCTAssertTrue(menu.lastPopUpWasModal)
        XCTAssertEqual(menu.popUpLocation, point(3, 4))
        XCTAssertTrue(menu.popUpElement === anchor)

        f.log.clear()
        XCTAssertFalse(menu.popUpModal(at: point(3, 4), in: anchor))
        XCTAssertEqual(f.log.entries, ["Context.open", "Context.closed"], "dismissed")

        f.log.clear()
        XCTAssertFalse(menu.popUpModal(at: point(3, 4), in: anchor))
        XCTAssertEqual(f.log.entries, ["Context.open", "Context.closed"], "a disabled item is not chosen")
        XCTAssertFalse(menu.isOpen, "the call returns once the menu has closed")

        f.log.clear()
        XCTAssertTrue(menu.popUpModal(at: point(3, 4), in: anchor))
        XCTAssertEqual(f.log.entries, ["Context.open", "Sub.open", "Sub.chosen(9)", "Sub.closed", "Context.closed"])
    }

    func testAModalPopUpChoosesAfterWillOpenRefreshesTheItems() {
        let f = Fixture()
        let menu = f.menu("Context", [MenuItem(title: "Paste", tag: 1, isEnabled: false)])
        var chosen: [UInt64] = []
        menu.chosen = { chosen.append($0) }
        menu.willOpen = { menu.updateItem(tag: 1, to: MenuItem(title: "Paste", tag: 1)) }
        f.platform.queueMenuResponse(.choose(tag: 1))
        XCTAssertTrue(menu.popUpModal(at: .zero, in: f.root))
        XCTAssertEqual(chosen, [1])
        menu.popUp(at: .zero, in: f.root)
        XCTAssertFalse(menu.lastPopUpWasModal)
    }

    func testPopUpOpensTheMenuAndRecordsWhere() {
        let f = Fixture()
        let anchor = f.container(rect(10, 10, 50, 50))
        let menu = f.menu("Context", [MenuItem(title: "Copy", tag: 1)])
        f.logMenu(menu)
        menu.popUp(at: point(3, 4), in: anchor)
        XCTAssertTrue(menu.isOpen)
        XCTAssertEqual(menu.popUpLocation, point(3, 4))
        XCTAssertTrue(menu.popUpElement === anchor)
        menu.userDismisses()
        XCTAssertEqual(f.log.entries, ["Context.open", "Context.closed"])
        XCTAssertEqual(menu.openCount, 1)
    }
}
