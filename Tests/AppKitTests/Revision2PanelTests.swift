@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records how a menu's tracking goes.
private final class MenuLog: NSObject, NSMenuDelegate {
    var log: [String] = []
    func menuWillOpen(_ menu: NSMenu) { log.append("open(\(menu.title))") }
    func menuDidClose(_ menu: NSMenu) { log.append("close(\(menu.title))") }
}

/// Seam revision 2, B10 and B11: menus closed from code and section headers;
/// alerts closed from code, with their suppression state, key equivalents,
/// enabled buttons and window title; sheets resized.
final class Revision2PanelTests: XCTestCase {
    @MainActor
    private func setUpPlatform() -> HeadlessPlatform {
        let platform = installHeadlessPlatform()
        NSApplication.shared._resetMenusAndPanels()
        return platform
    }

    // MARK: B10

    func testCancelTrackingClosesTheOpenMenusAndChoosesNothing() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let log = MenuLog()
            let main = NSMenu(title: "Main")
            let appItem = main.addItem(withTitle: "App", action: nil, keyEquivalent: "")
            appItem.submenu = NSMenu(title: "App")
            let fileItem = main.addItem(withTitle: "File", action: nil, keyEquivalent: "")
            let file = NSMenu(title: "File")
            let recent = NSMenu(title: "Recent")
            file.addItem(withTitle: "Close", action: Selector("performClose:"), keyEquivalent: "")
            file.addItem(withTitle: "Recent", action: nil, keyEquivalent: "").submenu = recent
            fileItem.submenu = file
            file.delegate = log
            recent.delegate = log
            NSApp.mainMenu = main
            let bar = window.headless.menuBar as! HeadlessMenu
            let platformFile = bar.items[1].submenu as! HeadlessMenu
            let platformRecent = platformFile.items[1].submenu as! HeadlessMenu

            file.cancelTracking()
            XCTAssertEqual(log.log, [], "a menu that is not open has nothing to cancel")
            platformFile.userOpens()
            platformRecent.userOpens()
            recent.cancelTracking()
            XCTAssertEqual(log.log, ["open(File)", "open(Recent)", "close(Recent)", "close(File)"],
                           "the whole session ends, innermost first")
            XCTAssertFalse(platformFile.isOpen || platformRecent.isOpen)
            _ = platform
        }
    }

    func testASectionHeaderIsThePlatformsTitledSeparator() {
        onMainActor {
            _ = setUpPlatform()
            let menu = NSMenu(title: "View")
            menu.addItem(.sectionHeader(title: "Layout"))
            menu.addItem(withTitle: "Grid", action: Selector("grid:"), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Theme"))
            menu.addItem(withTitle: "Dark", action: Selector("dark:"), keyEquivalent: "")
            menu.addItem(.separator())
            XCTAssertTrue(menu.items[0].isSectionHeader)
            XCTAssertFalse(menu.items[0].isSeparatorItem)
            XCTAssertFalse(menu.items[0].isEnabled)
            menu.update()
            XCTAssertFalse(menu.items[0].isEnabled, "a header is never validated into an enabled item")
            let shown = menu._ensurePlatformMenu() as! HeadlessMenu
            XCTAssertEqual(shown.items.map { $0.isSectionHeader ? "## \($0.title)" : $0.isSeparator ? "---" : $0.title },
                           ["## Layout", "Grid", "---", "## Theme", "Dark"])
        }
    }

    // MARK: B11

    func testEndingAnAlertsSheetClosesItsDialogAndKeepsTheSuppressionState() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let alert = NSAlert()
            alert.messageText = "Allow this agent request?"
            alert.addButton(withTitle: "Deny")
            alert.addButton(withTitle: "Allow")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.state = .on
            alert.window.title = "Agent Permission"
            var responses: [NSApplication.ModalResponse] = []
            alert.beginSheetModal(for: window) { responses.append($0) }
            let shown = platform.pendingAlerts.last!
            XCTAssertEqual(shown.alert.windowTitle, "Agent Permission")
            XCTAssertTrue(shown.alert.isSuppressionChecked, "the check box starts as the application left it")

            window.endSheet(alert.window, returnCode: .abort)
            XCTAssertTrue(shown.wasDismissedByApp)
            XCTAssertEqual(shown.result?.button, -1)
            XCTAssertEqual(responses, [.abort])
            XCTAssertEqual(alert.suppressionButton?.state, .on)
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(platform.pendingAlerts.isEmpty)
        }
    }

    func testAnAlertShownAloneIsClosedByOrderingItsWindowOut() {
        onMainActor {
            let platform = setUpPlatform()
            let alert = NSAlert()
            alert.addButton(withTitle: "OK")
            alert.window.makeKeyAndOrderFront(nil)
            let shown = platform.pendingAlerts.last!
            XCTAssertNil(shown.alert.windowTitle, "an empty title is the application's name")
            alert.window.orderOut(nil)
            XCTAssertTrue(shown.wasDismissedByApp)
            XCTAssertFalse(alert.window.isVisible)
        }
    }

    func testAnAlertsButtonsCarryTheirKeyEquivalentsAndEnabledState() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            // LAD's quit prompt: Save…, Don't Save on Command-D, Cancel on Escape.
            let alert = NSAlert()
            alert.addButton(withTitle: "Save…")
            let discard = alert.addButton(withTitle: "Don’t Save")
            discard.keyEquivalent = "d"
            discard.keyEquivalentModifierMask = [.command]
            let cancel = alert.addButton(withTitle: "Cancel")
            cancel.keyEquivalent = "\u{1b}"
            alert.buttons[0].isEnabled = false
            var responses: [NSApplication.ModalResponse] = []
            alert.beginSheetModal(for: window) { responses.append($0) }
            let shown = platform.pendingAlerts.last!
            XCTAssertEqual(shown.alert.buttons.map(\.isEnabled), [false, true, true])
            XCTAssertEqual(shown.alert.buttons.map(\.shortcut), [
                KeyShortcut(virtualKey: VirtualKey.enter, modifiers: []),
                KeyShortcut(virtualKey: VirtualKey.letter("D"), modifiers: [.control]),
                KeyShortcut(virtualKey: VirtualKey.escape, modifiers: []),
            ])
            XCTAssertFalse(shown.userPressesKey(VirtualKey.enter), "the default button is disabled")
            XCTAssertTrue(shown.userPressesKey(VirtualKey.letter("D"), modifiers: .control))
            XCTAssertEqual(responses, [.alertSecondButtonReturn])
        }
    }

    func testAWindowShownAsASheetResizesTheSheet() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let sheet = NSWindow(contentRect: rect(0, 0, 200, 100), styleMask: [.titled], backing: .buffered, defer: false)
            window.beginSheet(sheet)
            guard let shown = window.headless.currentSheet else { return XCTFail("no sheet") }
            XCTAssertEqual(shown.sizes, [CGSize(width: 200, height: 100)])
            sheet.setContentSize(NSSize(width: 300, height: 150))
            XCTAssertEqual(shown.sizes, [CGSize(width: 200, height: 100), CGSize(width: 300, height: 150)])
            window.endSheet(sheet)
            sheet.setContentSize(NSSize(width: 100, height: 100))
            XCTAssertEqual(shown.sizes.count, 2, "an ended sheet is not resized")
        }
    }
}
