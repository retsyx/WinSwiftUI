import WSUPlatform

// Alerts, shown by the platform's dialog.
//
// `runModal()` waits for the platform's modal alert; `beginSheetModal(for:)`
// shows the alert over the window and returns, its handler called with the
// chosen button's return code (Panels/Sheets.swift). Showing the alert's
// window itself (`alert.window.makeKeyAndOrderFront`) shows the alert as a
// dialog of the application's, not tied to a window.
//
// Buttons: the first is the default; one whose key equivalent is Escape is
// the cancel button; one with a destructive action is destructive. Each
// button's key equivalent (with its modifier mask) chooses it while the alert
// is up, and a disabled button cannot be chosen. An alert with no buttons gets
// an OK button when it is shown, as AppKit's does. The suppression check box
// starts in the state the application gave it, and the window's title is the
// dialog's. When the user chooses a button, the suppression check box takes
// the state the user left it in, then a button the application gave an
// action sends it (as a click does), and the alert ends with the button's
// tag. In AppKit a button with an action of the application's does not end a
// modal alert by itself; here the platform's dialog has closed, so it does.
//
// The application can close a shown alert: `endSheet` on its sheet's parent,
// or ordering its window out when it is shown alone. The dialog closes with no
// button chosen; the suppression check box still takes the user's state.
//
// The accessory view is shown through its element: the view is put in the
// alert's window, which has a platform window like every window and so gives
// its views elements, with its element placed by the alert (see
// `NSView._elementIsPlacedByHost`); the platform's dialog shows that element.
// Native controls in it work; AppKit's own dispatch of pointer events does not
// reach it, since those arrive at a window's root element.

extension NSAlert {
    /// The alert as the platform's dialog shows it. An alert without buttons
    /// gets its OK button now.
    func _platformAlert() -> PlatformAlert {
        if buttons.isEmpty { addButton(withTitle: "OK") }
        let style: AlertStyle
        switch alertStyle {
        case .informational: style = .informational
        case .warning: style = .warning
        case .critical: style = .critical
        }
        let platformButtons = buttons.enumerated().map { index, button -> PlatformAlert.Button in
            let role: AlertButtonRole
            if button.hasDestructiveAction {
                role = .destructive
            } else if index > 0, button.keyEquivalent == "\u{1b}" {
                role = .cancel
            } else {
                role = .default
            }
            return PlatformAlert.Button(title: button.title, role: role, isEnabled: button.isEnabled,
                                        shortcut: _NSKeyEquivalent.shortcut(button.keyEquivalent,
                                                                            mask: button.keyEquivalentModifierMask))
        }
        let windowTitle = _panel?.title ?? ""
        var alert = PlatformAlert(style: style, title: messageText, message: informativeText, buttons: platformButtons,
                                  suppressionTitle: showsSuppressionButton ? suppressionButton?.title : nil,
                                  isSuppressionChecked: showsSuppressionButton && suppressionButton?.state == .on,
                                  windowTitle: windowTitle.isEmpty ? nil : windowTitle)
        if let (element, size) = _accessoryElement() {
            alert.accessory = element
            alert.accessorySize = size
        }
        return alert
    }

    /// The accessory view's element, out of any tree, and its size. The
    /// view is laid out and drawn first: the alert's window is never on
    /// screen, so its display passes do not reach the view.
    func _accessoryElement() -> (any PlatformElement, CGSize)? {
        guard let panel = window as? _NSAlertPanel, let content = panel.contentView else { return nil }
        if let hosted = panel._hostedAccessory, hosted !== accessoryView { hosted.removeFromSuperview() }
        panel._hostedAccessory = accessoryView
        guard let accessory = accessoryView else { return nil }
        if accessory.superview !== content {
            accessory.removeFromSuperview()
            accessory._elementIsPlacedByHost = true
            content.addSubview(accessory)
        }
        accessory.layoutSubtreeIfNeeded()
        accessory.display()
        guard let element = accessory._element else { return nil }
        element.removeFromParent()
        return (element, accessory.frame.size)
    }

    /// What follows the user's answer: the suppression check box's state,
    /// the chosen button's action if the application gave it one, and the
    /// response, which is the button's tag.
    func _finish(_ result: AlertResult) -> NSApplication.ModalResponse {
        _takeSuppressionState(result)
        guard buttons.indices.contains(result.button) else { return .cancel }
        let button = buttons[result.button]
        if let action = button.action { NSApplication.shared.sendAction(action, to: button.target, from: button) }
        return NSApplication.ModalResponse(rawValue: button.tag)
    }

    /// The suppression check box takes the state the user left it in.
    func _takeSuppressionState(_ result: AlertResult) {
        if showsSuppressionButton { suppressionButton?.state = result.isSuppressed ? .on : .off }
    }

    /// What `runModal()` does.
    func _runModal() -> NSApplication.ModalResponse {
        let result = Platform.current.runModalAlert(_platformAlert(), in: nil)
        return _finish(result)
    }
}

/// The window of an alert. It is never shown itself: when it is shown or
/// begun as a sheet, the platform's dialog shows the alert instead.
@MainActor
final class _NSAlertPanel: NSPanel {
    weak var _alert: NSAlert?
    /// The accessory view now in the panel.
    weak var _hostedAccessory: NSView?
    /// Whether the alert is shown as a dialog of its own, from the panel
    /// being ordered front.
    var _isShownAlone = false
    /// Counts the times the alert was shown alone, so that an answer to one
    /// that was ordered out in the meantime is ignored.
    private var _showCount = 0
    /// The dialog shown alone, through which ordering the window out closes it.
    private var _aloneSession: (any PlatformAlertSession)?

    /// Visible while the alert is shown alone or as a sheet.
    override var isVisible: Bool { _isShownAlone || sheetParent != nil }

    override func makeKeyAndOrderFront(_ sender: Any?) { _showAlone() }
    override func orderFront(_ sender: Any?) { _showAlone() }
    override func orderFrontRegardless() { _showAlone() }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out { orderOut(nil) } else { _showAlone() }
    }

    /// Closes the dialog shown alone, with no button chosen.
    override func orderOut(_ sender: Any?) {
        _isShownAlone = false
        let session = _aloneSession
        _aloneSession = nil
        session?.dismiss(button: -1)
    }

    override func close() {
        _announce(NSWindow.willCloseNotification) { $0.windowWillClose($1) }
        orderOut(nil)
    }

    /// Shows the alert as a dialog of the application's. Its answer does
    /// what the chosen button does, and the alert is gone.
    private func _showAlone() {
        guard let alert = _alert, !_isShownAlone, sheetParent == nil else { return }
        _isShownAlone = true
        _showCount += 1
        let shown = _showCount
        let box = _UncheckedBox(self)
        _aloneSession = Platform.current.presentAlert(alert._platformAlert(), in: nil) { result in
            let panel = box.value
            guard panel._isShownAlone, panel._showCount == shown else {
                alert._takeSuppressionState(result)
                return
            }
            panel._isShownAlone = false
            panel._aloneSession = nil
            _ = alert._finish(result)
        }
    }

    /// Shows the alert over `parent` as its sheet; its answer ends the sheet
    /// with the chosen button's tag. A sheet the application ends closes the
    /// dialog (see `NSWindow._endSheet`), whose answer then only gives the
    /// suppression check box its state.
    func _presentAsSheet(on parent: NSWindow, session: _NSSheetSession) {
        guard let alert = _alert else { return }
        let box = _UncheckedBox((parent: parent, panel: self, session: session))
        session.alert = Platform.current.presentAlert(alert._platformAlert(), in: parent._platformWindow) { result in
            let (parent, panel, session) = box.value
            guard !session.isEnded else {
                alert._takeSuppressionState(result)
                return
            }
            parent.endSheet(panel, returnCode: alert._finish(result))
        }
    }
}
