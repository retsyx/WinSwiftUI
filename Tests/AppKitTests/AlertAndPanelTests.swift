@testable import WSUAppKit
import WSUObjectiveC
import Synchronization
import WSUPlatform
import WSUUniformTypeIdentifiers
import XCTest

/// Receives the actions of alert buttons and accessory check boxes.
private final class ActionLog: NSObject {
    var log: [String] = []
    func clicked(_ sender: Any?) { log.append("clicked(\((sender as? NSButton)?.title ?? "?"))") }
    func changed(_ sender: Any?) {
        let button = sender as? NSButton
        log.append("changed(\(button?.title ?? "?"),\(button?.state == .on ? "on" : "off"))")
    }

    static let register: Void = {
        _objcRegisterMethod(ActionLog.self, "clicked:") { o, a in o.clicked(a[0]) }
        _objcRegisterMethod(ActionLog.self, "changed:") { o, a in o.changed(a[0]) }
    }()
}

/// A save panel delegate that refuses names and locations on request.
private final class PanelDelegate: NSObject, NSOpenSavePanelDelegate {
    var log: [String] = []
    var rename: String?
    var refuseFirst = false

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        log.append("name(\(filename))")
        return rename ?? filename
    }

    func panel(_ sender: Any, validate url: URL) throws {
        log.append("validate(\(url.lastPathComponent))")
        if refuseFirst {
            refuseFirst = false
            throw CocoaError(.fileWriteNoPermission)
        }
    }
}

/// Records how its sheets end.
private final class SheetWatcher: NSObject, NSWindowDelegate {
    var log: [String] = []
    func windowWillBeginSheet(_ notification: Notification) { log.append("willBegin") }
    func windowDidEndSheet(_ notification: Notification) { log.append("didEnd") }
}

final class AlertAndPanelTests: XCTestCase {
    @MainActor
    private func setUpPlatform() -> HeadlessPlatform {
        let platform = installHeadlessPlatform()
        NSApplication.shared._resetMenusAndPanels()
        _ = ActionLog.register
        return platform
    }

    // MARK: Alerts

    func testRunModalShowsThePlatformsAlertAndReturnsTheButton() {
        onMainActor {
            let platform = setUpPlatform()
            let alert = NSAlert()
            alert.messageText = "Save changes?"
            alert.informativeText = "Your changes could not be saved."
            alert.alertStyle = .critical
            alert.addButton(withTitle: "Save…")
            let discard = alert.addButton(withTitle: "Don’t Save")
            discard.keyEquivalent = "d"
            discard.keyEquivalentModifierMask = [.command]
            let cancel = alert.addButton(withTitle: "Cancel")
            XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Remember"

            platform.queueAlertResponse(button: 1, suppressed: true)
            XCTAssertEqual(alert.runModal(), .alertSecondButtonReturn)
            XCTAssertEqual(alert.suppressionButton?.state, .on)
            let shown = platform.alerts.last!
            XCTAssertTrue(shown.isModal)
            XCTAssertNil(shown.window, "an application-modal alert belongs to no window")
            XCTAssertEqual(shown.alert.title, "Save changes?")
            XCTAssertEqual(shown.alert.message, "Your changes could not be saved.")
            XCTAssertEqual(shown.alert.style, .critical)
            XCTAssertEqual(shown.alert.buttons.map(\.title), ["Save…", "Don’t Save", "Cancel"])
            XCTAssertEqual(shown.alert.buttons.map(\.role), [.default, .default, .cancel])
            XCTAssertEqual(shown.alert.suppressionTitle, "Remember")

            let bare = NSAlert()
            bare.messageText = "Done"
            platform.queueAlertResponse(button: 0)
            XCTAssertEqual(bare.runModal(), .alertFirstButtonReturn)
            XCTAssertEqual(platform.alerts.last?.alert.buttons.map(\.title), ["OK"], "an alert with no buttons has OK")
            XCTAssertEqual(platform.alerts.last?.alert.style, .warning)
            XCTAssertNil(platform.alerts.last?.alert.suppressionTitle)
        }
    }

    func testAlertAsASheet() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let watcher = SheetWatcher()
            window.delegate = watcher
            let alert = NSAlert()
            alert.messageText = "Overwrite?"
            alert.addButton(withTitle: "Overwrite")
            alert.addButton(withTitle: "Cancel")
            var responses: [NSApplication.ModalResponse] = []
            alert.beginSheetModal(for: window) { responses.append($0) }
            XCTAssertTrue(window.attachedSheet === alert.window)
            XCTAssertTrue(alert.window.sheetParent === window)
            XCTAssertTrue(alert.window.isVisible)
            XCTAssertEqual(watcher.log, ["willBegin"])
            let shown = platform.pendingAlerts.last!
            XCTAssertTrue(shown.window === window.headless)
            XCTAssertEqual(responses, [])

            shown.respond(buttonTitled: "Cancel")
            XCTAssertEqual(responses, [.alertSecondButtonReturn])
            XCTAssertNil(window.attachedSheet)
            XCTAssertNil(alert.window.sheetParent)
            XCTAssertEqual(watcher.log, ["willBegin", "didEnd"])
        }
    }

    func testEndingAnAlertSheetFromCode() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let alert = NSAlert()
            alert.addButton(withTitle: "Deny")
            alert.addButton(withTitle: "Allow")
            var responses: [NSApplication.ModalResponse] = []
            alert.beginSheetModal(for: window) { responses.append($0) }
            // As LAD's permission prompt ends its alert when the request goes away.
            if let owner = alert.window.sheetParent { owner.endSheet(alert.window, returnCode: .abort) }
            alert.window.orderOut(nil)
            XCTAssertEqual(responses, [.abort])
            XCTAssertNil(window.attachedSheet)
            XCTAssertTrue(platform.pendingAlerts.isEmpty, "the platform's dialog is closed")
            XCTAssertTrue(platform.alerts.last?.wasDismissedByApp ?? false)
            XCTAssertEqual(platform.alerts.last?.result?.button, -1, "with no button chosen")
        }
    }

    func testAnAlertsWindowShownAloneSendsItsButtonsActions() {
        onMainActor {
            let platform = setUpPlatform()
            let actions = ActionLog()
            let alert = NSAlert()
            alert.addButton(withTitle: "Deny")
            alert.addButton(withTitle: "Allow")
            alert.showsSuppressionButton = true
            alert.suppressionButton?.state = .off
            for button in alert.buttons {
                button.target = actions
                button.action = Selector("clicked:")
            }
            let accessory = NSView(frame: rect(0, 0, 500, 170))
            alert.accessoryView = accessory
            let closes = Mutex(0)
            let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                  object: alert.window, queue: nil) { _ in closes.withLock { $0 += 1 } }
            defer { NotificationCenter.default.removeObserver(observer) }

            alert.window.makeKeyAndOrderFront(nil)
            XCTAssertTrue(alert.window.isVisible)
            XCTAssertFalse(alert.window.headless.isVisible, "the alert's own window is never shown")
            let shown = platform.pendingAlerts.last!
            XCTAssertNil(shown.window)
            XCTAssertTrue(shown.alert.accessory === accessory._platformElement, "the accessory is shown through its element")
            XCTAssertEqual(shown.alert.accessorySize, CGSize(width: 500, height: 170))
            XCTAssertNil(shown.alert.accessory?.window, "the accessory's element is in no window's tree")

            shown.respond(button: 1, suppressed: true)
            XCTAssertEqual(actions.log, ["clicked(Allow)"])
            XCTAssertEqual(alert.suppressionButton?.state, .on, "the check box has its state before the action")
            XCTAssertFalse(alert.window.isVisible)
            XCTAssertEqual(closes.withLock { $0 }, 0)
            alert.window.close()
            XCTAssertEqual(closes.withLock { $0 }, 1)
        }
    }

    // MARK: Save and open panels

    func testSavePanelRunsTheDialog() {
        onMainActor {
            let platform = setUpPlatform()
            let panel = NSSavePanel()
            panel.title = "Export design"
            panel.allowedContentTypes = [UTType(filenameExtension: "step") ?? .data]
            panel.nameFieldStringValue = "Part.step"
            panel.directoryURL = URL(fileURLWithPath: "C:\\Designs")
            panel.message = "Choose where"
            XCTAssertEqual(panel.prompt, "Save")
            XCTAssertEqual(NSOpenPanel().prompt, "Open")

            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\Bracket"]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(panel.url?.lastPathComponent, "Bracket.step", "a name without an extension gets the first type's")
            let options = platform.fileDialogs.last!.options
            XCTAssertTrue(options.isSave)
            XCTAssertEqual(options.title, "Export design")
            XCTAssertEqual(options.prompt, "Save")
            XCTAssertEqual(options.message, "Choose where")
            XCTAssertEqual(options.fileName, "Part.step")
            XCTAssertEqual(options.directory, URL(fileURLWithPath: "C:\\Designs").path)
            XCTAssertEqual(options.types.map(\.extensions), [["step"]])
            XCTAssertFalse(options.allowsOtherTypes)
            XCTAssertTrue(panel.isExpanded)
            XCTAssertNil(platform.fileDialogs.last?.parent)

            platform.queueFileDialogResponse(nil)
            XCTAssertEqual(panel.runModal(), .cancel)
        }
    }

    func testAccessoryCheckBoxesBecomeOptions() {
        onMainActor {
            let platform = setUpPlatform()
            let actions = ActionLog()
            let panel = NSSavePanel()
            let printing = NSButton(checkboxWithTitle: "For 3D printing", target: actions, action: Selector("changed:"))
            let individual = NSButton(checkboxWithTitle: "Export individual parts", target: actions, action: Selector("changed:"))
            individual.state = .on
            let stack = NSStackView(views: [printing, individual])
            let accessory = NSView(frame: rect(0, 0, 280, 58))
            accessory.addSubview(stack)
            panel.accessoryView = accessory
            XCTAssertNil(panel.url)

            // The user ticks the first and leaves the second.
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\a.step"], optionStates: [true, true]))
            XCTAssertEqual(panel.runModal(), .OK)
            let options = platform.fileDialogs.last!.options.options
            XCTAssertEqual(options.map { $0.title }, ["For 3D printing", "Export individual parts"])
            XCTAssertEqual(options.map { $0.isOn }, [false, true])
            XCTAssertEqual(printing.state, .on)
            XCTAssertEqual(actions.log, ["changed(For 3D printing,on)"], "only a box the user changed sends its action")

            // Cancelling changes nothing.
            actions.log = []
            platform.queueFileDialogResponse(nil)
            panel.runModal()
            XCTAssertEqual(actions.log, [])
            XCTAssertEqual(printing.state, .on)
        }
    }

    func testTheDelegateMayRenameOrRefuse() {
        onMainActor {
            let platform = setUpPlatform()
            let panel = NSSavePanel()
            let delegate = PanelDelegate()
            delegate.rename = "Renamed.lad"
            delegate.refuseFirst = true
            panel.delegate = delegate
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\first.lad"]))
            platform.queueAlertResponse(button: 0)
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Out\\second.lad"]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(delegate.log, ["name(first.lad)", "validate(Renamed.lad)", "name(second.lad)", "validate(Renamed.lad)"])
            XCTAssertEqual(platform.fileDialogs.count, 2, "a refused location shows the dialog again")
            XCTAssertEqual(platform.alerts.count, 1, "the refusal's error is presented")
            XCTAssertEqual(panel.url?.lastPathComponent, "Renamed.lad")
        }
    }

    func testOpenPanelChoosesSeveralFiles() {
        onMainActor {
            let platform = setUpPlatform()
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.png, UTType(filenameExtension: "step")!]
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\a.png", "C:\\b.step"]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(panel.urls.map(\.lastPathComponent), ["a.png", "b.step"])
            XCTAssertEqual(panel.url?.lastPathComponent, "a.png")
            let options = platform.fileDialogs.last!.options
            XCTAssertFalse(options.isSave)
            XCTAssertTrue(options.allowsMultipleSelection)
            XCTAssertFalse(options.canChooseDirectories)
            XCTAssertEqual(options.types.count, 1, "an open panel shows every allowed file at once")
            XCTAssertEqual(options.types.first?.extensions, ["png", "step"])

            panel.allowedContentTypes = [.image]
            platform.queueFileDialogResponse(nil)
            panel.runModal()
            let abstract = platform.fileDialogs.last!.options
            XCTAssertTrue(abstract.types.first?.extensions.contains("png") ?? false, "an abstract type stands for its common extensions")
        }
    }

    func testBeginAndSheetsShowTheDialogOnTheNextTurn() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let panel = NSSavePanel()
            var responses: [NSApplication.ModalResponse] = []
            panel.begin { responses.append($0) }
            XCTAssertEqual(platform.fileDialogs.count, 0, "begin returns before the dialog is shown")
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\x.txt"]))
            platform.runPostedWork()
            XCTAssertEqual(responses, [.OK])

            panel.beginSheetModal(for: window) { responses.append($0) }
            XCTAssertTrue(window.attachedSheet === panel)
            platform.queueFileDialogResponse(nil)
            platform.runPostedWork()
            XCTAssertEqual(responses, [.OK, .cancel])
            XCTAssertTrue(platform.fileDialogs.last?.parent === window.headless, "a sheet's dialog is owned by the window")
            XCTAssertNil(window.attachedSheet)

            // Cancelled before it is shown, the dialog never appears.
            panel.begin { responses.append($0) }
            panel.cancel(nil)
            platform.runPostedWork()
            XCTAssertEqual(responses, [.OK, .cancel, .cancel])
            XCTAssertEqual(platform.fileDialogs.count, 2)
        }
    }

    // MARK: Sheets

    func testAWindowAsASheetOfAnother() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let watcher = SheetWatcher()
            window.delegate = watcher
            let sheet = NSWindow(contentRect: rect(0, 0, 200, 120), styleMask: [.titled], backing: .buffered, defer: false)
            let second = NSWindow(contentRect: rect(0, 0, 150, 90), styleMask: [.titled], backing: .buffered, defer: false)
            var ended: [String] = []
            window.beginSheet(sheet) { ended.append("first \($0.rawValue)") }
            window.beginSheet(second) { ended.append("second \($0.rawValue)") }
            XCTAssertTrue(window.attachedSheet === sheet, "the second sheet waits")
            XCTAssertTrue(sheet.isSheet)
            XCTAssertTrue(sheet.isVisible)
            let shown = window.headless.currentSheet!
            XCTAssertTrue(shown.content === sheet.contentView?.headless)
            XCTAssertEqual(shown.size, CGSize(width: 200, height: 120))

            window.endSheet(sheet, returnCode: .OK)
            XCTAssertEqual(ended, ["first 1"])
            XCTAssertFalse(shown.isShown)
            XCTAssertTrue(sheet.contentView?.headless.parent === sheet.headless.rootElement, "the content goes home")
            XCTAssertFalse(sheet.isVisible)
            XCTAssertTrue(window.attachedSheet === second, "the waiting sheet begins")
            XCTAssertEqual(window.headless.currentSheet?.size, CGSize(width: 150, height: 90))

            window.endSheet(second)
            XCTAssertEqual(ended, ["first 1", "second -1000"])
            XCTAssertEqual(watcher.log, ["willBegin", "didEnd", "willBegin", "didEnd"])
            _ = platform
        }
    }
}
