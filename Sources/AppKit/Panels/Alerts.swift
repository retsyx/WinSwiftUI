import ShimSupport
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
// The alert's window holds what AppKit's does, as views, so that code finds
// them there: its content view has the buttons, in `buttons` order, the
// suppression check box while it is shown, the accessory view, and the
// message and informative text, each while there is any. All but the
// accessory view own no platform element (the dialog draws the real ones), as
// the SwiftUI runtime's control stand-ins do; a picture of the window taken
// with `cacheDisplay(in:to:)` shows them (Panels/AlertViews.swift). A click on a
// button, by `performClick(_:)`, by its key equivalent or by a mouse event
// sent through AppKit, chooses it as the dialog's button does: the dialog
// is closed with that button, through the alert's session, and its answer
// does the rest. The suppression check box is the alert's: what the
// application sets on it while the alert is up is what the alert reports,
// unless the user changes the dialog's own check box. A Mac's alert window
// also holds its icon and its help button; those are the dialog's alone here.
//
// The views are laid out in AppKit's classic arrangement, which Apple does
// not document: 20 points from the edges, the buttons in a row along the
// bottom, the first on the right, each at least 80 points wide and 12 apart;
// above them, on the left, the check box, the accessory view, the informative
// text and the message, 8 points apart, the texts as wide as the window
// allows; the window at least 260 points wide. The platform's dialog places
// its own.
//
// The accessory view is shown through its element: the view is put in the
// alert's window, which has a platform window like every window and so gives
// its views elements, with its element placed by the alert (see
// `NSView._elementIsPlacedByHost`); the platform's dialog shows that element.
// Native controls in it work; AppKit's own dispatch of pointer events does not
// reach it, since those arrive at a window's root element.

/// A button of an alert, or its suppression check box, as the alert's
/// window holds it.
@MainActor
final class _NSAlertButton: NSButton {
    weak var _alert: NSAlert?
    /// A press through AppKit is being tracked.
    private var _isPressed = false

    /// The platform's dialog shows the button; this view shows nothing.
    override var _ownsPlatformElement: Bool { false }
    /// The dialog's own button takes the keyboard focus.
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }

    /// Chooses the button while its alert is shown, as the dialog's button
    /// does. A button of an alert that is not shown does what any button
    /// does: on a Mac its action then ends no session.
    override func performClick(_ sender: Any?) {
        guard isEnabled else { return }
        if let alert = _alert, let index = alert.buttons.firstIndex(where: { $0 === self }), alert._choose(index) {
            return
        }
        super.performClick(sender)
    }

    /// A press and release inside the button clicks it, as AppKit's button
    /// tracks the mouse.
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        _isPressed = true
        highlight(true)
    }

    override func mouseUp(with event: NSEvent) {
        guard _isPressed else { return }
        _isPressed = false
        highlight(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { performClick(nil) }
    }
}

extension NSAlert {
    /// Ends the alert that is shown now with the button at `index`, as the
    /// dialog's button does: the platform's dialog closes with it, and its
    /// answer gives the suppression check box its state, sends the button's
    /// action if the application gave it one, and ends the sheet or the
    /// alert. False when the alert is not shown.
    func _choose(_ index: Int) -> Bool {
        guard let panel = _panel else { return false }
        if let session = panel._shownSession {
            session.dismiss(button: index)
            return true
        }
        if panel._isRunningModal {
            // The platform's modal alert cannot be closed by the application.
            unimplemented("NSButton.performClick(_:) on a button of an alert that runModal() is showing")
        }
        return false
    }

    /// Puts the buttons, the suppression check box when it is shown and
    /// the accessory view in the panel's content view, in that order, and
    /// sizes the panel around them (see the top of this file).
    func _layoutPanel() {
        guard let panel = window as? _NSAlertPanel, let content = panel.contentView else { return }
        let margin: CGFloat = 20, rowSpacing: CGFloat = 8, buttonSpacing: CGFloat = 12, minimumButtonWidth: CGFloat = 80

        // What the window holds now: what it held and no longer should goes.
        let suppression = showsSuppressionButton ? suppressionButton : nil
        if let hosted = panel._hostedAccessory, hosted !== accessoryView, hosted.superview === content {
            hosted.removeFromSuperview()
        }
        panel._hostedAccessory = accessoryView
        for view in content.subviews where view is _NSAlertButton {
            if !buttons.contains(where: { $0 === view }), view !== suppression { view.removeFromSuperview() }
        }
        var wanted: [NSView] = buttons
        if let suppression { wanted.append(suppression) }
        if let accessory = accessoryView {
            if accessory.superview !== content {
                accessory.removeFromSuperview()
                accessory._elementIsPlacedByHost = true
            }
            wanted.append(accessory)
        }
        let texts = [(panel._messageLabel, messageText), (panel._informativeLabel, informativeText)]
        for (label, text) in texts {
            if label.stringValue != text { label.stringValue = text }
            if text.isEmpty { label.removeFromSuperview() } else { wanted.append(label) }
        }
        for view in wanted where view.superview !== content { content.addSubview(view) }

        // Sizes.
        let buttonSizes = buttons.map { button -> NSSize in
            let size = button.intrinsicContentSize
            return NSSize(width: max(size.width, minimumButtonWidth), height: size.height)
        }
        let rowWidth = buttonSizes.map(\.width).reduce(0, +) + buttonSpacing * CGFloat(max(0, buttonSizes.count - 1))
        let rowHeight = buttonSizes.map(\.height).max() ?? 0
        let suppressionSize = suppression?.intrinsicContentSize ?? .zero
        let accessorySize = accessoryView?.frame.size ?? .zero
        let width = max(260, rowWidth + 2 * margin, suppressionSize.width + 2 * margin, accessorySize.width + 2 * margin)
        var height = margin + rowHeight + margin
        if suppression != nil { height += suppressionSize.height + rowSpacing }
        if accessoryView != nil { height += accessorySize.height + rowSpacing }
        let labels = texts.filter { !$0.1.isEmpty }.map { ($0.0, $0.0._height(forWidth: width - 2 * margin)) }
        for (_, labelHeight) in labels { height += labelHeight + rowSpacing }
        if panel.contentLayoutRect.size != NSSize(width: width, height: height) {
            panel.setContentSize(NSSize(width: width, height: height))
        }

        // Places, from the bottom: the content view is not flipped.
        var x = width - margin
        for (button, size) in zip(buttons, buttonSizes) {
            x -= size.width
            button.frame = NSRect(x: x, y: margin + (rowHeight - size.height) / 2, width: size.width, height: size.height)
            x -= buttonSpacing
        }
        var y = margin + rowHeight + rowSpacing
        if let suppression {
            suppression.frame = NSRect(origin: NSPoint(x: margin, y: y), size: suppressionSize)
            y += suppressionSize.height + rowSpacing
        }
        if let accessoryView {
            accessoryView.setFrameOrigin(NSPoint(x: margin, y: y))
            y += accessorySize.height + rowSpacing
        }
        for (label, labelHeight) in labels.reversed() {
            label.frame = NSRect(x: margin, y: y, width: width - 2 * margin, height: labelHeight)
            y += labelHeight + rowSpacing
        }
    }

    /// The alert as the platform's dialog shows it, with the panel laid out
    /// for it. An alert without buttons gets its OK button now.
    func _platformAlert() -> PlatformAlert {
        if buttons.isEmpty { addButton(withTitle: "OK") }
        _layoutPanel()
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
        _shownSuppressionChecked = showsSuppressionButton && suppressionButton?.state == .on
        var alert = PlatformAlert(style: style, title: messageText, message: informativeText, buttons: platformButtons,
                                  suppressionTitle: showsSuppressionButton ? suppressionButton?.title : nil,
                                  isSuppressionChecked: _shownSuppressionChecked,
                                  windowTitle: windowTitle.isEmpty ? nil : windowTitle)
        if let (element, size) = _accessoryElement() {
            alert.accessory = element
            alert.accessorySize = size
        }
        return alert
    }

    /// The accessory view's element, out of any tree, and its size. The
    /// view, which `_layoutPanel()` put in the panel, is laid out and drawn
    /// first: the alert's window is never on screen, so its display passes
    /// do not reach the view.
    func _accessoryElement() -> (any PlatformElement, CGSize)? {
        guard let accessory = accessoryView, accessory.superview === _panel?.contentView else { return nil }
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

    /// The suppression check box takes the state the user left the dialog's
    /// in, if the user changed it. Otherwise it keeps its own, which the
    /// application may have set while the alert was up.
    func _takeSuppressionState(_ result: AlertResult) {
        guard showsSuppressionButton, result.isSuppressed != _shownSuppressionChecked else { return }
        suppressionButton?.state = result.isSuppressed ? .on : .off
    }

    /// What `runModal()` does.
    func _runModal() -> NSApplication.ModalResponse {
        let alert = _platformAlert()
        let panel = _panel
        panel?._isRunningModal = true
        let result = Platform.current.runModalAlert(alert, in: nil)
        panel?._isRunningModal = false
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
    /// What shows the alert's message and informative text in the panel.
    let _messageLabel = _NSAlertPanel._makeLabel(.boldSystemFont(ofSize: NSFont.systemFontSize))
    let _informativeLabel = _NSAlertPanel._makeLabel(.systemFont(ofSize: NSFont.smallSystemFontSize))

    private static func _makeLabel(_ font: NSFont) -> _NSAlertLabel {
        let label = _NSAlertLabel(labelWithString: "")
        label.font = font
        label.textColor = .labelColor
        return label
    }

    /// Whether the alert is shown as a dialog of its own, from the panel
    /// being ordered front.
    var _isShownAlone = false
    /// Counts the times the alert was shown alone, so that an answer to one
    /// that was ordered out in the meantime is ignored.
    private var _showCount = 0
    /// The dialog shown alone, through which ordering the window out closes it.
    private var _aloneSession: (any PlatformAlertSession)?
    /// `runModal()` is waiting for the platform's modal alert.
    var _isRunningModal = false

    /// The dialog that shows the alert now, alone or as a sheet, through
    /// which the application can close it.
    var _shownSession: (any PlatformAlertSession)? {
        if _isShownAlone, let _aloneSession { return _aloneSession }
        if let session = _NSSheets.sessions[ObjectIdentifier(self)], !session.isEnded { return session.alert }
        return nil
    }

    /// Visible while the alert is shown alone, as a sheet, or modally.
    override var isVisible: Bool { _isShownAlone || sheetParent != nil || _isRunningModal }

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
