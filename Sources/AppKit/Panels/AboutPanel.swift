import Foundation

// The standard About panel.
//
// On macOS it is a small window of its own that stays open. A Windows app
// shows the same facts in a dialog, and so does this: an informational
// alert over the key window, or on its own when the application has no
// window. It has the application's name, its version and build, its credits
// and its copyright, each from the options or else from the main bundle's
// information, as AppKit documents, and what is not known is left out.

extension NSApplication {
    /// A key of the dictionary `orderFrontStandardAboutPanel(options:)` takes.
    public struct AboutPanelOptionKey: Hashable, RawRepresentable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// An `NSAttributedString` shown as the credits.
        public static let credits = AboutPanelOptionKey(rawValue: "Credits")
        /// The application's name, in place of the bundle's `CFBundleName`.
        public static let applicationName = AboutPanelOptionKey(rawValue: "ApplicationName")
        /// An `NSImage`, in place of the application's icon.
        public static let applicationIcon = AboutPanelOptionKey(rawValue: "ApplicationIcon")
        /// The build version, in place of the bundle's `CFBundleVersion`.
        public static let version = AboutPanelOptionKey(rawValue: "Version")
        /// The version shown to users, in place of `CFBundleShortVersionString`.
        public static let applicationVersion = AboutPanelOptionKey(rawValue: "ApplicationVersion")
    }

    /// Shows the About panel with the facts in `optionsDictionary`, and the
    /// main bundle's for those it leaves out.
    public func orderFrontStandardAboutPanel(options optionsDictionary: [AboutPanelOptionKey: Any] = [:]) {
        // One at a time: asking again while it is up changes nothing.
        guard !_NSAboutPanel.isShown else { return }
        let facts = _NSAboutPanel.Facts(options: optionsDictionary)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = facts.name
        alert.informativeText = facts.details
        if let icon = optionsDictionary[.applicationIcon] as? NSImage ?? applicationIconImage { alert.icon = icon }
        alert.addButton(withTitle: "OK")
        _NSAboutPanel.isShown = true
        if let window = keyWindow ?? mainWindow, !(window is NSPanel), window.attachedSheet == nil {
            alert.beginSheetModal(for: window) { _ in _NSAboutPanel.isShown = false }
        } else {
            _ = alert.runModal()
            _NSAboutPanel.isShown = false
        }
    }
}

@MainActor
enum _NSAboutPanel {
    static var isShown = false

    /// What the panel says.
    struct Facts {
        var name: String
        /// The lines under the name: version, credits, copyright.
        var details: String

        init(options: [NSApplication.AboutPanelOptionKey: Any], bundle: Bundle = .main) {
            func information(_ key: String) -> String? {
                guard let value = bundle.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
                return value
            }
            name = options[.applicationName] as? String ?? information("CFBundleName") ?? ProcessInfo.processInfo.processName
            let short = options[.applicationVersion] as? String ?? information("CFBundleShortVersionString")
            let build = options[.version] as? String ?? information("CFBundleVersion")
            // AppKit's form: "Version 1.2 (345)", or whichever half there is.
            let version: String?
            switch (short, build) {
            case let (short?, build?): version = "Version \(short) (\(build))"
            case let (short?, nil): version = "Version \(short)"
            case let (nil, build?): version = "Version \(build)"
            case (nil, nil): version = nil
            }
            let credits = (options[.credits] as? NSAttributedString)?.string
            let copyright = information("NSHumanReadableCopyright")
            details = [version, credits, copyright].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }
}
