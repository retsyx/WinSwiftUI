@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// A first responder with menu actions, which validates them as a document
/// view does.
private final class Editor: NSView, NSMenuItemValidation {
    var log: [String] = []
    var canSave = true

    override var acceptsFirstResponder: Bool { true }

    func save(_ sender: Any?) { log.append("save(\((sender as? NSMenuItem)?.title ?? "?"))") }
    func revert(_ sender: Any?) { log.append("revert") }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        log.append("validate(\(menuItem.title))")
        return menuItem.action == Selector("save:") ? canSave : true
    }

    static let register: Void = {
        _objcRegisterMethod(Editor.self, "save:") { o, a in o.save(a[0]) }
        _objcRegisterMethod(Editor.self, "revert:") { o, a in o.revert(a[0]) }
    }()
}

/// A target with an action of no arguments, as `#selector(menuFit)` names one.
private final class MenuTarget: NSObject {
    var log: [String] = []
    func fit() { log.append("fit") }
    func view(_ sender: Any?) { log.append("view(\((sender as? NSMenuItem)?.tag ?? -1))") }

    static let register: Void = {
        _objcRegisterMethod(MenuTarget.self, "fit") { o, _ in o.fit() }
        _objcRegisterMethod(MenuTarget.self, "view:") { o, a in o.view(a[0]) }
    }()
}

/// Records what a menu's delegate hears.
private final class MenuWatcher: NSObject, NSMenuDelegate {
    var log: [String] = []
    var addOnOpen: NSMenuItem?

    func menuNeedsUpdate(_ menu: NSMenu) { log.append("needsUpdate(\(menu.title))") }
    func menuWillOpen(_ menu: NSMenu) {
        log.append("willOpen(\(menu.title))")
        if let item = addOnOpen {
            addOnOpen = nil
            menu.addItem(item)
        }
    }
    func menuDidClose(_ menu: NSMenu) { log.append("didClose(\(menu.title))") }
}

/// A view that shows a menu from `menu(for:)` and pops it up from a click,
/// as LAD's viewport does.
private final class ContextView: NSView {
    let target = MenuTarget()
    let contextMenu = NSMenu(title: "Context")
    var asked = 0
    var popUpResult: Bool?

    override var isFlipped: Bool { true }

    var fitTag: UInt64 { contextMenu.items[0]._platformTag }

    override func menu(for event: NSEvent) -> NSMenu? {
        asked += 1
        if contextMenu.items.isEmpty {
            let fit = contextMenu.addItem(withTitle: "Fit", action: Selector("fit"), keyEquivalent: "")
            fit.target = target
            contextMenu.autoenablesItems = false
        }
        return contextMenu
    }

    override func mouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else { return }
        popUpResult = menu.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }
}

final class MenuTests: XCTestCase {
    @MainActor
    private func setUpPlatform() -> HeadlessPlatform {
        let platform = installHeadlessPlatform()
        NSApplication.shared._resetMenusAndPanels()
        _ = Editor.register
        _ = MenuTarget.register
        return platform
    }

    /// A main menu as an app builds one: the application menu, File and Edit.
    @MainActor
    private func makeMainMenu() -> (NSMenu, file: NSMenu, save: NSMenuItem) {
        let main = NSMenu(title: "Main")
        let appItem = main.addItem(withTitle: "", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "App")
        appMenu.addItem(withTitle: "About App", action: Selector("orderFrontStandardAboutPanel:"), keyEquivalent: "")
        appMenu.addItem(.separator())
        let servicesItem = appMenu.addItem(withTitle: "Services", action: nil, keyEquivalent: "")
        let services = NSMenu(title: "Services")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide App", action: Selector("hide:"), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Hide Others", action: Selector("hideOtherApplications:"), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: Selector("unhideAllApplications:"), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit App", action: Selector("terminate:"), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = main.addItem(withTitle: "Ignored", action: nil, keyEquivalent: "")
        let file = NSMenu(title: "File")
        let save = file.addItem(withTitle: "Save", action: Selector("save:"), keyEquivalent: "s")
        file.addItem(withTitle: "Save As…", action: Selector("save:"), keyEquivalent: "S")
        file.addItem(withTitle: "Revert", action: Selector("revert:"), keyEquivalent: "")
        let hidden = file.addItem(withTitle: "Hidden", action: Selector("save:"), keyEquivalent: "")
        hidden.isHidden = true
        fileItem.submenu = file
        return (main, file, save)
    }

    // MARK: The main menu

    func testMainMenuIsEveryOrdinaryWindowsMenuBar() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let panel = NSPanel(contentRect: rect(0, 0, 100, 100), styleMask: [.titled], backing: .buffered, defer: false)
            let borderless = NSWindow(contentRect: rect(0, 0, 100, 100), styleMask: [], backing: .buffered, defer: false)
            let (main, _, _) = makeMainMenu()
            NSApp.mainMenu = main

            guard let bar = window.headless.menuBar as? HeadlessMenu else { return XCTFail("no menu bar") }
            XCTAssertNil(panel.headless.menuBar, "a panel has no menu bar")
            XCTAssertNil(borderless.headless.menuBar, "a borderless window has no menu bar")
            let later = makeShownWindow()
            XCTAssertTrue(later.headless.menuBar === bar, "every window shares the main menu's bar")

            // The application menu is titled by the application, the others by
            // their submenus, and the meaningless items are left out.
            XCTAssertEqual(bar.items.map(\.title), [_NSMainMenu.applicationName, "File"])
            let appMenu = bar.items[0].submenu as! HeadlessMenu
            XCTAssertEqual(appMenu.items.map { $0.isSeparator ? "---" : $0.title }, ["About App", "---", "Quit App"])
            let fileMenu = bar.items[1].submenu as! HeadlessMenu
            XCTAssertEqual(fileMenu.items.map(\.title), ["Save", "Save As…", "Revert"], "hidden items are left out")
            XCTAssertEqual(fileMenu.items[0].shortcut, KeyShortcut(virtualKey: VirtualKey.letter("s"), modifiers: [.control]))
            XCTAssertEqual(fileMenu.items[1].shortcut,
                           KeyShortcut(virtualKey: VirtualKey.letter("s"), modifiers: [.control, .shift]),
                           "an upper-case key equivalent takes Shift")
            XCTAssertFalse(fileMenu.items[0].isToggle, "AppKit never toggles an item's state itself")

            NSApp.mainMenu = nil
            XCTAssertNil(window.headless.menuBar)
        }
    }

    func testMenuChangesReachThePlatformOnTheNextTurn() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let (main, file, save) = makeMainMenu()
            NSApp.mainMenu = main
            let fileMenu = (window.headless.menuBar as! HeadlessMenu).items[1].submenu as! HeadlessMenu

            save.title = "Save Design"
            save.state = .on
            file.addItem(withTitle: "Close", action: Selector("performClose:"), keyEquivalent: "w")
            XCTAssertEqual(fileMenu.items[0].title, "Save", "nothing is pushed inside a setter")
            platform.runPostedWork()
            XCTAssertEqual(fileMenu.items.map(\.title), ["Save Design", "Save As…", "Revert", "Close"])
            XCTAssertEqual(fileMenu.items[0].state, .on)

            file.title = "Document"
            platform.runPostedWork()
            XCTAssertEqual((window.headless.menuBar as! HeadlessMenu).items[1].title, "Document")
        }
    }

    func testChoosingAMainMenuItemValidatesAndSendsAlongTheResponderChain() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let editor = Editor(frame: rect(0, 0, 100, 100))
            window.contentView?.addSubview(editor)
            window.makeFirstResponder(editor)
            let (main, file, save) = makeMainMenu()
            let watcher = MenuWatcher()
            file.delegate = watcher
            NSApp.mainMenu = main
            let bar = window.headless.menuBar as! HeadlessMenu
            let fileMenu = bar.items[1].submenu as! HeadlessMenu

            // Closed, an item that could be enabled is shown enabled.
            editor.canSave = false
            XCTAssertTrue(fileMenu.item(tagged: save._platformTag)!.isEnabled)

            // Opening validates: the editor refuses Save.
            fileMenu.userOpens()
            XCTAssertEqual(editor.log, ["validate(Save)", "validate(Save As…)", "validate(Revert)", "validate(Hidden)"])
            XCTAssertFalse(save.isEnabled)
            XCTAssertFalse(fileMenu.item(tagged: save._platformTag)!.isEnabled)
            XCTAssertFalse(fileMenu.userChooses(tag: save._platformTag), "a disabled item cannot be chosen")
            fileMenu.userDismisses()
            XCTAssertEqual(watcher.log, ["needsUpdate(File)", "willOpen(File)", "didClose(File)"])

            // Enabled, the choice is performed after the menu closes.
            editor.canSave = true
            editor.log = []
            watcher.log = []
            let notifications = NotificationRecorder([NSMenu.willSendActionNotification, NSMenu.didSendActionNotification])
            XCTAssertTrue(bar.userChooses(tag: save._platformTag))
            XCTAssertEqual(editor.log.filter { !$0.hasPrefix("validate") }, ["save(Save)"])
            XCTAssertEqual(watcher.log, ["needsUpdate(File)", "willOpen(File)", "didClose(File)"])
            XCTAssertEqual(notifications.names, ["NSMenuWillSendActionNotification", "NSMenuDidSendActionNotification"])
            XCTAssertTrue(fileMenu.item(tagged: save._platformTag)!.isEnabled)
        }
    }

    func testShortcutsWorkThroughTheMenuBar() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let editor = Editor(frame: rect(0, 0, 100, 100))
            window.contentView?.addSubview(editor)
            window.makeFirstResponder(editor)
            let (main, _, _) = makeMainMenu()
            NSApp.mainMenu = main

            XCTAssertTrue(window.headless.userPressesKey(VirtualKey.letter("s"), characters: "s", modifiers: [.control]))
            XCTAssertEqual(editor.log, ["validate(Save)", "validate(Save As…)", "validate(Revert)", "validate(Hidden)",
                                        "save(Save)"])

            // Shift picks the item whose key equivalent is upper case.
            editor.log = []
            window.headless.userPressesKey(VirtualKey.letter("s"), characters: "S", modifiers: [.control, .shift])
            XCTAssertEqual(editor.log.last, "save(Save As…)")

            // An item that validates disabled leaves the key to others.
            editor.canSave = false
            editor.log = []
            let beeps = platform.beepCount
            XCTAssertFalse(window.headless.userPressesKey(VirtualKey.letter("s"), characters: "s", modifiers: [.control]))
            XCTAssertFalse(editor.log.contains("save(Save)"))
            XCTAssertEqual(platform.beepCount, beeps + 1, "the key went to the responder chain, which beeps")
        }
    }

    func testPerformKeyEquivalent() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let editor = Editor(frame: rect(0, 0, 100, 100))
            window.contentView?.addSubview(editor)
            window.makeFirstResponder(editor)
            let (main, _, _) = makeMainMenu()
            func key(_ characters: String, _ flags: NSEvent.ModifierFlags) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                 windowNumber: window.windowNumber, context: nil, characters: characters,
                                 charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 1)!
            }
            XCTAssertTrue(main.performKeyEquivalent(with: key("s", [.command])))
            XCTAssertEqual(editor.log.last, "save(Save)")
            XCTAssertTrue(main.performKeyEquivalent(with: key("S", [.command, .shift])))
            XCTAssertEqual(editor.log.last, "save(Save As…)")
            XCTAssertFalse(main.performKeyEquivalent(with: key("s", [.option])), "the modifiers must match")
            editor.canSave = false
            XCTAssertFalse(main.performKeyEquivalent(with: key("s", [.command])), "a disabled item does not take the key")
        }
    }

    func testDelegateFillsTheMenuWhenItOpens() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let editor = Editor(frame: rect(0, 0, 100, 100))
            window.contentView?.addSubview(editor)
            window.makeFirstResponder(editor)
            let menu = NSMenu(title: "Dynamic")
            let watcher = MenuWatcher()
            let late = NSMenuItem(title: "Revert", action: Selector("revert:"), keyEquivalent: "")
            late.isEnabled = false
            watcher.addOnOpen = late
            menu.delegate = watcher
            let main = NSMenu(title: "Main")
            main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = NSMenu(title: "App")
            main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = menu
            NSApp.mainMenu = main
            let dynamic = (window.headless.menuBar as! HeadlessMenu).items[1].submenu as! HeadlessMenu
            dynamic.userOpens()
            XCTAssertTrue(late.isEnabled, "an item the delegate adds as the menu opens is validated too")
            XCTAssertEqual(dynamic.items.map(\.title), ["Revert"])
            XCTAssertTrue(dynamic.items[0].isEnabled)
        }
    }

    // MARK: Context menus and pop-ups

    func testContextMenuFromASecondaryClick() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let view = ContextView(frame: rect(10, 20, 100, 50))
            window.contentView?.addSubview(view)

            platform.queueMenuResponse(.dismiss)
            window.headless.userClick(at: CGPoint(x: 30, y: 240), button: .secondary)
            XCTAssertEqual(view.asked, 1)
            guard let shown = view.contextMenu._platformMenu as? HeadlessMenu else { return XCTFail("no menu was shown") }
            XCTAssertTrue(shown.lastPopUpWasModal, "AppKit's context menu waits")
            XCTAssertTrue(shown.popUpElement === view.headless)
            XCTAssertEqual(shown.popUpLocation, CGPoint(x: 20, y: 10), "content (30, 240) is (20, 10) from the view's top left")
            XCTAssertEqual(view.target.log, [])
            XCTAssertEqual(shown.openCount, 1, "the platform did not show the menu a second time on the release")

            platform.queueMenuResponse(.choose(tag: view.fitTag))
            window.headless.userClick(at: CGPoint(x: 30, y: 240), button: .secondary)
            XCTAssertEqual(view.target.log, ["fit"])
        }
    }

    func testPopUpPositioningReturnsWhetherAnItemWasChosen() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let view = ContextView(frame: rect(10, 20, 100, 50))
            window.contentView?.addSubview(view)

            platform.queueMenuResponse(.dismiss)
            window.headless.userClick(at: CGPoint(x: 40, y: 250))
            XCTAssertEqual(view.popUpResult, false)
            XCTAssertEqual((view.contextMenu._platformMenu as? HeadlessMenu)?.popUpLocation, CGPoint(x: 30, y: 20))

            platform.queueMenuResponse(.choose(tag: view.fitTag))
            window.headless.userClick(at: CGPoint(x: 40, y: 250))
            XCTAssertEqual(view.popUpResult, true)
            XCTAssertEqual(view.target.log, ["fit"], "the action is sent before the pop-up returns")
        }
    }

    func testSubmenuItemsWithATargetAndATag() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let target = MenuTarget()
            let menu = NSMenu(title: "Viewport")
            let views = NSMenu(title: "Standard Views")
            for (title, tag) in [("Front", 1), ("Top", 2)] {
                let item = views.addItem(withTitle: title, action: Selector("view:"), keyEquivalent: "")
                item.target = target
                item.tag = tag
            }
            let unanswered = menu.addItem(withTitle: "Nothing answers", action: Selector("noSuchAction:"), keyEquivalent: "")
            menu.addItem(withTitle: "Standard Views", action: nil, keyEquivalent: "").submenu = views
            let top = views.items[1]
            platform.queueMenuResponse(.choose(tag: top._platformTag))
            XCTAssertTrue(menu.popUp(positioning: nil, at: NSPoint(x: 50, y: 100), in: window.contentView))
            XCTAssertEqual(target.log, ["view(2)"])
            XCTAssertFalse(unanswered.isEnabled, "an action nothing implements disables its item")
            XCTAssertTrue(menu.items[1].isEnabled, "an item with a submenu is enabled")
            let shown = menu._platformMenu as! HeadlessMenu
            XCTAssertEqual(shown.popUpLocation, CGPoint(x: 50, y: 200), "window (50, 100) is content (50, 200)")
            XCTAssertFalse(shown.isOpen)
        }
    }

    func testAViewsMenuIsItsElementsContextMenu() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let editor = Editor(frame: rect(10, 20, 100, 50))
            let menu = NSMenu(title: "Edit")
            menu.addItem(withTitle: "Revert", action: Selector("revert:"), keyEquivalent: "")
            editor.menu = menu
            XCTAssertNil(menu._platformMenu, "nothing is made for a view outside a window")
            window.contentView?.addSubview(editor)
            guard let contextMenu = editor.headless.contextMenu as? HeadlessMenu else { return XCTFail("no context menu") }

            // The platform shows it on its own; its target is found from the view.
            contextMenu.popUp(at: .zero, in: editor.headless)
            XCTAssertTrue(contextMenu.items[0].isEnabled, "the view implements the action")
            contextMenu.userChooses(tag: menu.items[0]._platformTag)
            XCTAssertEqual(editor.log.filter { !$0.hasPrefix("validate") }, ["revert"])

            editor.menu = nil
            XCTAssertNil(editor.headless.contextMenu)
        }
    }

    // MARK: A window's own menu bar

    func testAWindowsOwnMenuBarShowsWhileThereIsNoMainMenu() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let own = platform.makeMenu(title: "Commands")
            window._menuBar = own
            XCTAssertTrue(window.headless.menuBar === own)
            window.makeKeyAndOrderFront(nil)
            window.orderOut(nil)
            window.makeKeyAndOrderFront(nil)
            _ = NSApp.mainMenu
            XCTAssertTrue(window.headless.menuBar === own, "showing the window or making it key keeps the bar")
            window._menuBar = nil
            XCTAssertNil(window.headless.menuBar, "nil is no bar")
        }
    }

    func testTheMainMenuWinsAndTheOwnBarComesBack() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let own = platform.makeMenu(title: "Commands")
            window._menuBar = own
            let (main, _, _) = makeMainMenu()
            NSApp.mainMenu = main
            XCTAssertTrue(window.headless.menuBar === main._platformMenu)
            XCTAssertTrue(window._menuBar === own, "the window keeps its own bar")
            NSApp.mainMenu = nil
            XCTAssertTrue(window.headless.menuBar === own)
        }
    }

    func testAnOwnMenuBarSetBeforeThePlatformWindowExists() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            window.close()
            XCTAssertNil(window._platformWindow)
            let own = platform.makeMenu(title: "Commands")
            window._menuBar = own
            window.makeKeyAndOrderFront(nil)
            XCTAssertTrue(window.headless.menuBar === own, "applied when the platform window is made")
        }
    }
}

/// Records the names of notifications as they are posted.
final class NotificationRecorder {
    private(set) var names: [String] = []
    private var observers: [NSObjectProtocol] = []

    init(_ watched: [NSNotification.Name]) {
        for name in watched {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] in
                self?.names.append($0.name.rawValue)
            })
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }
}
