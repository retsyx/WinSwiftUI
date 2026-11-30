import Foundation
import ShimSupport
import WSUPlatform
import WSUUniformTypeIdentifiers

// Save and open panels, shown by the platform's file dialog.
//
// `runModal()` waits for the dialog. `begin` shows it on the next turn of the
// loop and returns at once, and `beginSheetModal(for:)` does the same with the
// window as the dialog's owner (Panels/Sheets.swift): the platform's dialog
// waits, AppKit's `begin` does not.
//
// Settings. The title, prompt, message, directory, suggested name, and what
// may be chosen are the dialog's. The allowed types are its type list: one
// entry per type for a save panel, the first chosen to start with; one entry
// for all of them for an open panel, so that every allowed file shows at
// once, as in AppKit. A type with no filename extension of its own (an
// abstract one such as `.image`) stands for the common extensions whose types
// conform to it; a type with none of those lets any file through.
//
// Accessory view. Windows' file dialogs take added check boxes and nothing
// else, so an accessory view is reduced to the check boxes in it: each
// `NSButton` of check-box type, in view order, is an option titled as the
// button and starting in its state. When the user confirms, each button whose
// state the user changed takes its new state and sends its action, as the
// clicks would have, and only then is the chosen location set. A cancelled
// dialog reports no states, so nothing changes. Everything else in the
// accessory view is not shown, which the panel says once in a diagnostic line.
//
// Delegate. When the user confirms a save panel, the delegate may change or
// refuse the typed name (`panel(_:userEnteredFilename:confirmed:)`); then it
// may refuse the location by throwing from `panel(_:validate:)`, whose error
// is presented in an alert. A refusal shows the dialog again, as AppKit's
// panel stays open. The platform's dialog does not report the user's moves
// inside it, so `shouldEnable`, `didChangeToDirectoryURL`, `willExpand` and
// `panelSelectionDidChange` are not called.
//
// A save panel's chosen name gets the first allowed type's extension when it
// has none, as Apple documents for the allowed types.

extension NSSavePanel {
    // MARK: Running the dialog

    /// Shows the dialog, owned by `parent` if one is given, and waits for it.
    /// Returns `.OK` with `url` (or an open panel's `urls`) set, or `.cancel`.
    func _runDialog(parent: NSWindow?) -> NSApplication.ModalResponse {
        _isExpanded = true
        while true {
            let (options, boxes) = _dialogOptions()
            _dialogIsRunning = true
            let answer = Platform.current.runFileDialog(options, parent: parent?._platformWindow)
            _dialogIsRunning = false
            guard let answer else { return .cancel }
            _applyOptionStates(answer.optionStates, to: boxes)
            if let open = self as? NSOpenPanel {
                let urls = answer.paths.map { URL(fileURLWithPath: $0) }
                guard _validate(urls) else { continue }
                open._urls = urls
                return .OK
            }
            guard let path = answer.paths.first, let url = _confirmedSaveURL(path), _validate([url]) else { continue }
            _url = url
            return .OK
        }
    }

    /// What `begin` does: the dialog is shown on the next turn of the loop.
    func _beginDialog(_ handler: @escaping (NSApplication.ModalResponse) -> Void) {
        precondition(_pendingCompletion == nil && !_dialogIsRunning, "the panel is already shown")
        _pendingCompletion = handler
        let box = _UncheckedBox(self)
        Platform.current.post {
            let panel = box.value
            guard let completion = panel._pendingCompletion else { return }
            panel._pendingCompletion = nil
            completion(panel._runDialog(parent: nil))
        }
    }

    /// What `beginSheetModal(for:)` does once the panel is the window's
    /// sheet: the dialog, owned by the window, on the next turn of the loop.
    func _presentAsSheet(on parent: NSWindow, session: _NSSheetSession) {
        let box = _UncheckedBox((panel: self, parent: parent, session: session))
        Platform.current.post {
            let (panel, parent, session) = box.value
            guard !session.isEnded else { return }
            let response = panel._runDialog(parent: parent)
            parent.endSheet(panel, returnCode: response)
        }
    }

    /// What `cancel(_:)` does.
    func _cancelDialog() {
        if let parent = sheetParent, !_dialogIsRunning {
            parent.endSheet(self, returnCode: .cancel)
            return
        }
        if let completion = _pendingCompletion {
            _pendingCompletion = nil
            completion(.cancel)
            return
        }
        guard _dialogIsRunning else { return }
        unimplemented("closing a file dialog on screen from code: the platform's dialog has no call for it")
    }

    // MARK: Settings

    /// The dialog's options, and the accessory view's check boxes in the
    /// order of its options.
    func _dialogOptions() -> (FileDialogOptions, [NSButton]) {
        let open = self as? NSOpenPanel
        var options = FileDialogOptions(isSave: open == nil)
        options.title = title.isEmpty ? nil : title
        options.prompt = prompt
        options.message = (message ?? "").isEmpty ? nil : message
        options.directory = directoryURL?.path
        if open == nil, !nameFieldStringValue.isEmpty { options.fileName = nameFieldStringValue }
        let types = allowedContentTypes.map { (name: $0.localizedDescription ?? $0.identifier, extensions: _extensions(of: $0)) }
        let typed = types.filter { !$0.extensions.isEmpty }
        if open != nil {
            if !typed.isEmpty {
                var extensions: [String] = []
                for type in typed { for ext in type.extensions where !extensions.contains(ext) { extensions.append(ext) } }
                options.types = [FileDialogOptions.FileType(name: typed.map(\.name).joined(separator: ", "), extensions: extensions)]
            }
        } else {
            options.types = typed.map { FileDialogOptions.FileType(name: $0.name, extensions: $0.extensions) }
        }
        options.allowsOtherTypes = allowsOtherFileTypes || typed.count < types.count || types.isEmpty
        if let open {
            options.canChooseFiles = open.canChooseFiles
            options.canChooseDirectories = open.canChooseDirectories
            options.allowsMultipleSelection = open.allowsMultipleSelection
        }
        options.canCreateDirectories = canCreateDirectories
        let boxes = _accessoryCheckBoxes()
        options.options = boxes.map { (title: $0.title, isOn: $0.state == .on) }
        return (options, boxes)
    }

    /// The filename extensions of a type: its own, or for a type that has
    /// none, the common extensions whose types conform to it.
    private func _extensions(of type: UTType) -> [String] {
        let own = type.tags[.filenameExtension] ?? []
        if !own.isEmpty { return own }
        return NSSavePanel._commonExtensions.filter { ext in
            UTType(filenameExtension: ext).map { $0 != type && $0.conforms(to: type) } ?? false
        }
    }

    /// Extensions tried for a type that has none of its own.
    private static let _commonExtensions = [
        "png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "heic", "heif", "webp", "ico", "svg",
        "pdf", "txt", "rtf", "html", "htm", "xml", "json", "csv", "md",
        "mp3", "m4a", "wav", "aiff", "mp4", "mov", "m4v", "avi", "zip",
    ]

    // MARK: The accessory view

    /// The accessory view's check boxes, in view order. Says once what else
    /// the accessory view holds, which the dialog cannot show.
    func _accessoryCheckBoxes() -> [NSButton] {
        guard let accessory = accessoryView else { return [] }
        var boxes: [NSButton] = []
        var unshown: [String] = []
        func visit(_ view: NSView) {
            if let button = view as? NSButton, button._buttonType == .switch {
                boxes.append(button)
            } else if !(view is NSControl), !view.subviews.isEmpty {
                for subview in view.subviews where !subview.isHidden { visit(subview) }
            } else if type(of: view) != NSView.self {
                // A plain view with nothing in it only takes room; anything
                // else shows something the dialog cannot.
                unshown.append(String(describing: type(of: view)))
            }
        }
        visit(accessory)
        if !unshown.isEmpty, !_reportedUnshownAccessory {
            _reportedUnshownAccessory = true
            print("WinSwiftUI: a file dialog shows only the check boxes of an accessory view; "
                  + "not shown: \(unshown.joined(separator: ", "))")
        }
        return boxes
    }

    /// Gives the check boxes the states the user left them in; each one
    /// that changed sends its action, in order.
    private func _applyOptionStates(_ states: [Bool], to boxes: [NSButton]) {
        for (box, isOn) in zip(boxes, states) {
            let state: NSControl.StateValue = isOn ? .on : .off
            guard box.state != state else { continue }
            box.state = state
            if let action = box.action { NSApplication.shared.sendAction(action, to: box.target, from: box) }
        }
    }

    // MARK: Confirming

    /// The save location for the path the user confirmed: with the first
    /// allowed type's extension when it has none, and with the name the
    /// delegate makes of it. Nil when the delegate refuses the name.
    private func _confirmedSaveURL(_ path: String) -> URL? {
        var url = URL(fileURLWithPath: path)
        if url.pathExtension.isEmpty, let ext = allowedContentTypes.first?.preferredFilenameExtension {
            url = url.appendingPathExtension(ext)
        }
        guard let delegate else { return url }
        let name = url.lastPathComponent
        guard let chosen = delegate.panel(self, userEnteredFilename: name, confirmed: true) else { return nil }
        return chosen == name ? url : url.deletingLastPathComponent().appendingPathComponent(chosen)
    }

    /// Whether the delegate accepts the locations. A refusal's error is
    /// presented in an alert.
    private func _validate(_ urls: [URL]) -> Bool {
        guard let delegate else { return true }
        do {
            for url in urls { try delegate.panel(self, validate: url) }
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }
}
