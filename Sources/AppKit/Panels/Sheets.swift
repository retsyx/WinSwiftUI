import WSUPlatform

// Sheets: a window shown as a sheet of another until `endSheet`.
//
// Three kinds of window can be a sheet, each shown the platform's way:
//
// - an alert's window: the platform's alert over the parent window;
// - a save or open panel: the platform's file dialog, owned by the parent
//   window, shown on the next turn of the loop since it waits;
// - any other window: its content view's element in the parent window's
//   platform sheet. The view is placed by the sheet (see
//   `NSView._elementIsPlacedByHost`), and taken back into its own window
//   when the sheet ends. While it is a sheet the window counts as visible,
//   so its display passes run. Native controls in it work; AppKit's own
//   dispatch of pointer and key events does not reach its views, since
//   those arrive at a window's root element.
//
// A window has one sheet at a time. A sheet begun while another is up waits
// until it ends, as in AppKit; a critical sheet goes to the front of those
// waiting (the platform shows one sheet at a time, so it cannot go over the
// sheet that is up). When a sheet ends, the parent forgets it and posts that
// it ended, then the completion handler is called, then the next waiting
// sheet begins if the handler began none.
//
// A sheet begun on a minimized window brings the window back, as on a Mac,
// where the sheet could not be seen otherwise: in front only while the
// application is active.

/// One sheet on a window.
@MainActor
final class _NSSheetSession {
    let sheet: NSWindow
    weak var parent: NSWindow?
    let handler: ((NSApplication.ModalResponse) -> Void)?
    var isEnded = false
    /// For a window's content: the element shown in the parent's sheet.
    var element: (any PlatformElement)?
    /// For an alert: the platform's dialog, through which ending the sheet
    /// closes it.
    var alert: (any PlatformAlertSession)?

    init(sheet: NSWindow, parent: NSWindow, handler: ((NSApplication.ModalResponse) -> Void)?) {
        self.sheet = sheet
        self.parent = parent
        self.handler = handler
    }
}

/// The sheets up, by sheet window, and the sheets waiting, by parent window.
@MainActor
enum _NSSheets {
    static var sessions: [ObjectIdentifier: _NSSheetSession] = [:]
    static var waiting: [ObjectIdentifier: [(sheet: NSWindow, handler: ((NSApplication.ModalResponse) -> Void)?)]] = [:]

    static func reset() {
        sessions = [:]
        waiting = [:]
    }
}

extension NSWindow {
    /// What `beginSheet(_:completionHandler:)` and
    /// `beginCriticalSheet(_:completionHandler:)` do.
    func _beginSheet(_ sheet: NSWindow, critical: Bool, completionHandler handler: ((NSApplication.ModalResponse) -> Void)?) {
        precondition(sheet !== self, "a window cannot be its own sheet")
        guard _NSSheets.sessions[ObjectIdentifier(sheet)] == nil else { return }
        if _attachedSheet != nil {
            var queue = _NSSheets.waiting[ObjectIdentifier(self)] ?? []
            if critical { queue.insert((sheet, handler), at: 0) } else { queue.append((sheet, handler)) }
            _NSSheets.waiting[ObjectIdentifier(self)] = queue
            return
        }
        _deminiaturize(activating: NSApplication.shared.isActive)
        let session = _NSSheetSession(sheet: sheet, parent: self, handler: handler)
        _NSSheets.sessions[ObjectIdentifier(sheet)] = session
        sheet._sheetParent = self
        _attachedSheet = sheet
        _announce(NSWindow.willBeginSheetNotification) { $0.windowWillBeginSheet($1) }
        switch sheet {
        case let alert as _NSAlertPanel: alert._presentAsSheet(on: self, session: session)
        case let panel as NSSavePanel: panel._presentAsSheet(on: self, session: session)
        default: sheet._presentContentAsSheet(on: self, session: session)
        }
    }

    /// What `endSheet(_:returnCode:)` does. A sheet that is not this
    /// window's is left alone.
    func _endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        guard let session = _NSSheets.sessions[ObjectIdentifier(sheet)], session.parent === self, !session.isEnded else {
            return
        }
        session.isEnded = true
        _NSSheets.sessions[ObjectIdentifier(sheet)] = nil
        if sheet is _NSAlertPanel {
            // Closed by the application, or already closed by the user's answer.
            session.alert?.dismiss(button: -1)
            session.alert = nil
        } else if !(sheet is NSSavePanel) {
            sheet._dismissContentSheet(session)
        }
        sheet._sheetParent = nil
        if _attachedSheet === sheet { _attachedSheet = nil }
        _announce(NSWindow.didEndSheetNotification) { $0.windowDidEndSheet($1) }
        session.handler?(returnCode)
        guard _attachedSheet == nil, var queue = _NSSheets.waiting[ObjectIdentifier(self)], !queue.isEmpty else { return }
        let next = queue.removeFirst()
        _NSSheets.waiting[ObjectIdentifier(self)] = queue.isEmpty ? nil : queue
        _beginSheet(next.sheet, critical: false, completionHandler: next.handler)
    }

    /// Shows the window's content view in the parent's platform sheet.
    func _presentContentAsSheet(on parent: NSWindow, session: _NSSheetSession) {
        _ensurePlatformWindow()
        guard let content = contentView, let parentWindow = parent._platformWindow else { return }
        content._elementIsPlacedByHost = true
        guard let element = content._element else { return }
        element.removeFromParent()
        _isVisible = true
        content.layoutSubtreeIfNeeded()
        displayIfNeeded()
        if parentWindow.showSheet(element, size: contentLayoutRect.size) {
            session.element = element
        } else {
            content._elementIsPlacedByHost = false
        }
    }

    /// The window's content area changed size: if the window is shown as a
    /// sheet, the parent's sheet takes the new size.
    func _sheetContentDidResize() {
        guard let session = _NSSheets.sessions[ObjectIdentifier(self)], !session.isEnded, let element = session.element,
              let parentWindow = session.parent?._platformWindow else { return }
        parentWindow.setSheetSize(_contentArea.size, for: element)
    }

    /// Takes the content view's element back from the parent's sheet.
    func _dismissContentSheet(_ session: _NSSheetSession) {
        if let element = session.element { session.parent?._platformWindow?.dismissSheet(element) }
        contentView?._elementIsPlacedByHost = false
        _isVisible = false
    }
}
