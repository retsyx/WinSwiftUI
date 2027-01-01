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

    // MARK: The alert's window holds its buttons

    /// LAD's permission prompt: Deny and Allow, a suppression check box and
    /// an accessory view, which its tests find in the sheet's window.
    @MainActor
    private func permissionAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Allow this agent request?"
        alert.addButton(withTitle: "Deny")
        alert.addButton(withTitle: "Allow")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Remember for all future requests"
        alert.suppressionButton?.state = .off
        alert.accessoryView = NSView(frame: rect(0, 0, 500, 170))
        alert.window.title = "Agent Permission"
        return alert
    }

    @MainActor
    private func buttons(in window: NSWindow) -> [NSButton] {
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        return window.contentView.map(descendants)?.compactMap { $0 as? NSButton } ?? []
    }

    @MainActor
    private func click(_ view: NSView) {
        let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
            let event = NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                           windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: pressure)!
            NSApplication.shared.sendEvent(event)
        }
    }

    func testAnAlertSheetsWindowHoldsItsButtonsAndAClickEndsTheSheet() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let alert = permissionAlert()
            var responses: [NSApplication.ModalResponse] = []
            alert.beginSheetModal(for: window) { responses.append($0) }
            let sheet = try! XCTUnwrap(window.attachedSheet)
            let content = try! XCTUnwrap(sheet.contentView)

            // The buttons in order, the check box, the accessory view: the
            // alert's own objects, owning no platform element.
            XCTAssertEqual(buttons(in: sheet).map(\.title), ["Deny", "Allow", "Remember for all future requests"])
            XCTAssertTrue(content.subviews[0] === alert.buttons[0])
            XCTAssertTrue(content.subviews[1] === alert.buttons[1])
            XCTAssertTrue(content.subviews[2] === alert.suppressionButton)
            XCTAssertTrue(content.subviews[3] === alert.accessoryView)
            for button in buttons(in: sheet) {
                XCTAssertFalse(button._ownsPlatformElement)
                XCTAssertNil(button._platformElement)
                XCTAssertTrue(content.bounds.contains(button.frame), "\(button.title) lies in the window")
            }
            XCTAssertGreaterThan(alert.buttons[0].frame.minX, alert.buttons[1].frame.maxX, "the first button is on the right")
            XCTAssertNotNil(alert.accessoryView?._platformElement, "the dialog shows the accessory through its element")

            // The check box's state is the alert's; a click on Allow ends
            // the sheet with its return code through the platform's dialog.
            let shown = platform.pendingAlerts.last!
            alert.suppressionButton?.state = .on
            buttons(in: sheet).first { $0.title == "Allow" }!.performClick(nil)
            XCTAssertEqual(responses, [.alertSecondButtonReturn])
            XCTAssertEqual(shown.result?.button, 1, "the dialog is closed with that button")
            XCTAssertEqual(alert.suppressionButton?.state, .on, "the state the application set is the alert's")
            XCTAssertNil(window.attachedSheet)
            XCTAssertFalse(sheet.isVisible)

            // A mouse click sent through AppKit does the same.
            alert.suppressionButton?.state = .off
            alert.beginSheetModal(for: window) { responses.append($0) }
            click(alert.buttons[0])
            XCTAssertEqual(responses, [.alertSecondButtonReturn, .alertFirstButtonReturn])
            XCTAssertNil(window.attachedSheet)

            // The user's change to the dialog's own check box still wins.
            alert.beginSheetModal(for: window) { responses.append($0) }
            platform.pendingAlerts.last!.respond(button: 0, suppressed: true)
            XCTAssertEqual(alert.suppressionButton?.state, .on)

            // A disabled button cannot be clicked.
            alert.buttons[1].isEnabled = false
            alert.beginSheetModal(for: window) { responses.append($0) }
            alert.buttons[1].performClick(nil)
            XCTAssertNotNil(window.attachedSheet)
            window.endSheet(alert.window, returnCode: .abort)
        }
    }

    /// The window also holds what the alert says, and a picture taken of it
    /// shows the buttons, the one that destroys something in red.
    func testAnAlertsWindowHoldsItsTextAndDrawsItsButtons() throws {
        try onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let alert = NSAlert()
            alert.messageText = "“Bracket” was also changed elsewhere."
            alert.informativeText = String(repeating: "Keep both versions, or discard the other one. ", count: 6)
            alert.addButton(withTitle: "Keep Both")
            alert.addButton(withTitle: "Discard").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { _ in }
            let content = try XCTUnwrap(window.attachedSheet?.contentView)
            let texts = content.subviews.compactMap { $0 as? NSTextField }
            XCTAssertEqual(texts.map(\.stringValue), [alert.messageText, alert.informativeText])
            XCTAssertGreaterThan(texts[0].frame.minY, texts[1].frame.maxY, "the message is above the informative text")
            XCTAssertGreaterThan(texts[1].frame.height, 2 * texts[0].frame.height, "the informative text wraps")
            XCTAssertGreaterThan(texts[1].frame.minY, alert.buttons[0].frame.maxY)
            for text in texts {
                XCTAssertNil(text._platformElement)
                XCTAssertTrue(content.bounds.contains(text.frame))
            }

            func pixels(_ view: NSView, where matches: (NSColor) -> Bool) throws -> Int {
                let area = content.convert(view.bounds, from: view)
                let image = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: area))
                content.cacheDisplay(in: area, to: image)
                var count = 0
                for y in 0..<image.pixelsHigh {
                    for x in 0..<image.pixelsWide {
                        if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5, matches(color) { count += 1 }
                    }
                }
                return count
            }
            for (button, isRed) in zip(alert.buttons, [false, true, false]) {
                let red = try pixels(button) { $0.redComponent > 0.6 && $0.redComponent > max($0.greenComponent, $0.blueComponent) + 0.35 }
                XCTAssertEqual(red > 20, isRed, "\(button.title): \(red) red pixels")
                XCTAssertGreaterThan(try pixels(button) { _ in true }, 100, "\(button.title) is drawn")
            }
            XCTAssertGreaterThan(try pixels(texts[0]) { $0.brightnessComponent < 0.5 }, 20, "the message is drawn")

            // What is no longer said goes.
            alert.informativeText = ""
            alert.layout()
            XCTAssertEqual(content.subviews.compactMap { ($0 as? NSTextField)?.stringValue }, [alert.messageText])
            window.endSheet(alert.window, returnCode: .abort)
        }
    }

    /// The accessory view is in the picture at its place in the window,
    /// though the dialog has its element: a layer's colour in its upper
    /// third, and the text of a scrolled text view below.
    func testAPictureOfAnAlertsWindowShowsItsAccessoryView() throws {
        try onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let alert = NSAlert()
            alert.messageText = "Allow this?"
            alert.addButton(withTitle: "Allow")
            let accessory = NSView(frame: rect(0, 0, 240, 90)), band = NSView(frame: rect(0, 60, 240, 30))
            band.wantsLayer = true
            band.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
            let scroll = NSScrollView(frame: rect(0, 0, 240, 60)), text = NSTextView(frame: scroll.contentView.bounds)
            text.isEditable = false
            text.string = "What the agent asks for"
            text.textColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
            scroll.documentView = text
            accessory.addSubview(band)
            accessory.addSubview(scroll)
            alert.accessoryView = accessory
            alert.beginSheetModal(for: window) { _ in }
            let content = try XCTUnwrap(window.attachedSheet?.contentView)

            func pixels(_ area: NSRect, where matches: (NSColor) -> Bool) throws -> Int {
                let image = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: image)
                let scale = CGFloat(image.pixelsWide) / content.bounds.width
                let place = content.convert(area, from: accessory)
                let top = content.isFlipped ? place.minY : content.bounds.height - place.maxY
                var count = 0
                for y in Int(top * scale)..<Int((top + place.height) * scale) {
                    for x in Int(place.minX * scale)..<Int(place.maxX * scale) {
                        if let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), matches(color) { count += 1 }
                    }
                }
                return count
            }
            func isRed(_ color: NSColor) -> Bool { color.redComponent > 0.9 && color.blueComponent < 0.1 && color.alphaComponent > 0.9 }
            XCTAssertGreaterThanOrEqual(try pixels(band.frame, where: isRed), 240 * 30)
            XCTAssertEqual(try pixels(scroll.frame, where: isRed), 0)
            XCTAssertGreaterThan(try pixels(scroll.frame) { $0.redComponent - $0.greenComponent > 0.4 && $0.blueComponent - $0.greenComponent > 0.4 }, 20)

            // The message's label draws an attributed value in its own colour.
            func labels(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(labels) }
            let message = try XCTUnwrap(labels(content).first { $0.stringValue == "Allow this?" })
            let area = accessory.convert(message.bounds, from: message)
            func isCyan(_ color: NSColor) -> Bool { color.greenComponent - color.redComponent > 0.4 && color.blueComponent - color.redComponent > 0.4 }
            XCTAssertEqual(try pixels(area, where: isCyan), 0)
            message.attributedStringValue = NSAttributedString(string: "Allow this?", attributes: [.foregroundColor: NSColor.cyan])
            XCTAssertGreaterThan(try pixels(area, where: isCyan), 20)
            window.endSheet(alert.window, returnCode: .abort)
        }
    }

    func testAnAlertShownAloneEndsWithTheClickedButtonsAction() {
        onMainActor {
            let platform = setUpPlatform()
            let actions = ActionLog()
            let alert = permissionAlert()
            for button in alert.buttons {
                button.target = actions
                button.action = Selector("clicked:")
            }
            // LAD's fallback panel: the window shown by itself.
            alert.window.makeKeyAndOrderFront(nil)
            let panel = NSApplication.shared.windows.first { $0.title == "Agent Permission" && $0.isVisible }
            XCTAssertTrue(panel === alert.window)
            XCTAssertEqual(buttons(in: alert.window).map(\.title), ["Deny", "Allow", "Remember for all future requests"])
            let shown = platform.pendingAlerts.last!

            buttons(in: alert.window).first { $0.title == "Remember for all future requests" }!.state = .on
            alert.buttons[1].performClick(nil)
            XCTAssertEqual(actions.log, ["clicked(Allow)"], "the action is sent once, as the dialog's button sends it")
            XCTAssertEqual(shown.result?.button, 1)
            XCTAssertEqual(alert.suppressionButton?.state, .on)
            XCTAssertFalse(alert.window.isVisible)

            // A button of an alert that is not shown does what any button does.
            alert.buttons[0].performClick(nil)
            XCTAssertEqual(actions.log, ["clicked(Allow)", "clicked(Deny)"])
        }
    }

    func testAModalAlertsWindowHoldsItsButtons() {
        onMainActor {
            let platform = setUpPlatform()
            let alert = NSAlert()
            alert.addButton(withTitle: "Save…")
            alert.addButton(withTitle: "Cancel")
            platform.queueAlertResponse(button: 1)
            XCTAssertEqual(alert.runModal(), .alertSecondButtonReturn)
            XCTAssertEqual(buttons(in: alert.window).map(\.title), ["Save…", "Cancel"])
            XCTAssertFalse(alert.window.isVisible)

            // Laying out puts what changed in the window: the suppression
            // check box when shown, and no longer when hidden.
            alert.showsSuppressionButton = true
            alert.layout()
            XCTAssertEqual(buttons(in: alert.window).count, 3)
            alert.showsSuppressionButton = false
            alert.layout()
            XCTAssertEqual(buttons(in: alert.window).map(\.title), ["Save…", "Cancel"])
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

    /// A save panel's title is an optional in Mac code, which may set it to
    /// nil, and a window's string; it compiles as both, without a warning.
    func testAPanelsTitleIsAnOptionalAndTheWindows() {
        onMainActor {
            _ = setUpPlatform()
            for panel in [NSSavePanel(), NSOpenPanel()] {
                XCTAssertEqual(panel.title ?? "none", "")
                panel.title = "Export design"
                XCTAssertEqual("\(panel.title ?? ""): x", "Export design: x")
                XCTAssertEqual(panel.title, "Export design")
                XCTAssertEqual((panel as NSWindow).title, "Export design")
                let title: String = panel.title
                XCTAssertEqual(title.count, 13)
                if let title = panel.title { XCTAssertFalse(title.isEmpty) }
                panel.title = nil
                XCTAssertEqual((panel as NSWindow).title, "")
            }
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

    func testThePanelsFactoriesAnswerByName() {
        onMainActor {
            _ = setUpPlatform()
            let open = NSOpenPanel.perform(NSSelectorFromString("openPanel"))?.takeUnretainedValue()
            XCTAssertTrue(open is NSOpenPanel)
            let save = NSSavePanel.perform(NSSelectorFromString("savePanel"))?.takeUnretainedValue()
            XCTAssertTrue(save is NSSavePanel && !(save is NSOpenPanel))
            XCTAssertFalse(open === NSOpenPanel.perform(NSSelectorFromString("openPanel"))?.takeUnretainedValue(), "a new panel each time")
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

    /// Version 4 (W1, W2): a package type's items are chosen as files. An
    /// open panel gives its types as two entries when some are packages and
    /// some are not.
    func testPackageTypesReachTheDialog() {
        onMainActor {
            let platform = setUpPlatform()
            let rtfd = UTType("com.apple.rtfd")!
            XCTAssertTrue(rtfd.conforms(to: .package))
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.png, rtfd]
            platform.queueFileDialogResponse(FileDialogResult(paths: ["C:\\Notes.rtfd"]))
            XCTAssertEqual(panel.runModal(), .OK)
            XCTAssertEqual(panel.url?.lastPathComponent, "Notes.rtfd")
            var types = platform.fileDialogs.last!.options.types
            XCTAssertEqual(types.map(\.extensions), [["png"], ["rtfd"]])
            XCTAssertEqual(types.map(\.isPackage), [false, true])

            // Packages first when the first allowed type is one.
            panel.allowedContentTypes = [rtfd, .png]
            platform.queueFileDialogResponse(nil)
            panel.runModal()
            types = platform.fileDialogs.last!.options.types
            XCTAssertEqual(types.map(\.isPackage), [true, false])

            // A type made from a package's extension alone conforms to
            // `.data`, as on a Mac; a folder with that extension is still the
            // declared package.
            let byExtension = UTType(filenameExtension: "rtfd")!
            XCTAssertFalse(byExtension.conforms(to: .package))
            panel.allowedContentTypes = [byExtension]
            platform.queueFileDialogResponse(nil)
            panel.runModal()
            types = platform.fileDialogs.last!.options.types
            XCTAssertEqual(types.map(\.extensions), [["rtfd"]])
            XCTAssertEqual(types.map(\.isPackage), [true])
            XCTAssertFalse(types[0].name.hasPrefix("dyn."), "a dynamic type's identifier is not shown: \(types[0].name)")

            // Nothing declares this extension: no name, and the dialog shows the pattern.
            panel.allowedContentTypes = [UTType(filenameExtension: "wsupackagetest")!]
            platform.queueFileDialogResponse(nil)
            panel.runModal()
            types = platform.fileDialogs.last!.options.types
            XCTAssertEqual(types.map(\.name), [""])
            XCTAssertEqual(types.map(\.isPackage), [false])

            // Treated as directories, there are none.
            panel.treatsFilePackagesAsDirectories = true
            platform.queueFileDialogResponse(nil)
            panel.runModal()
            XCTAssertEqual(platform.fileDialogs.last!.options.types.map(\.isPackage), [false])

            // A save panel: one entry per type.
            let save = NSSavePanel()
            save.allowedContentTypes = [rtfd, .png]
            platform.queueFileDialogResponse(nil)
            save.runModal()
            types = platform.fileDialogs.last!.options.types
            XCTAssertEqual(types.map(\.extensions), [["rtfd"], ["png"]])
            XCTAssertEqual(types.map(\.isPackage), [true, false])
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

    /// A minimized window comes back for its sheet, which could not be seen
    /// otherwise; in front only if the application is active.
    func testASheetBringsItsMinimizedWindowBack() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            func sheet() -> NSWindow {
                NSWindow(contentRect: rect(0, 0, 200, 100), styleMask: [.titled], backing: .buffered, defer: false)
            }
            let first = sheet(), second = sheet()
            window.miniaturize(nil)
            XCTAssertFalse(NSApplication.shared.isActive)
            window.beginSheet(first)
            XCTAssertFalse(window.isMiniaturized)
            XCTAssertTrue(window.isVisible)
            XCTAssertTrue(first.isVisible)
            XCTAssertFalse(window.isKeyWindow)
            window.endSheet(first)

            let other = makeShownWindow()
            XCTAssertTrue(other.isKeyWindow)
            NSApplication.shared._setActive(true)
            window.miniaturize(nil)
            window.beginSheet(second)
            XCTAssertFalse(window.isMiniaturized)
            XCTAssertTrue(window.isKeyWindow)
            window.endSheet(second)
            withExtendedLifetime(other) {}
        }
    }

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
