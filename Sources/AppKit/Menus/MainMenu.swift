import Foundation
import WSUPlatform

// The main menu. Windows has no menu bar for the application, so
// `NSApp.mainMenu` is the menu bar of every ordinary window: a titled window
// that is not a panel. One platform menu serves them all. It is shown as the
// application built it, application menu included, less the items whose
// standard actions mean nothing here (see `NSMenuItem._isShownOnPlatform`).
// Its items' shortcuts are the platform's menu bar's, which the platform
// matches after the views have had the key as a key equivalent.
//
// A window can also be given a platform menu bar of its own, `_menuBar`: the
// SwiftUI layer builds one per window from the scenes' commands, since a
// SwiftUI app sets no main menu. A window shows the main menu when there is
// one and the window is an ordinary one, and its own bar otherwise (none when
// it has none). Its own bar is kept while the main menu is shown, and comes
// back when the main menu is set to nil.

enum _NSMainMenu {
    /// The actions of the application menu that mean nothing on Windows:
    /// there is no hiding an application.
    static let meaninglessActions: Set<Selector> = ["hide:", "hideOtherApplications:", "unhideAllApplications:"]

    /// The name the application menu shows, as macOS shows it: the bundle's
    /// name, or the process's.
    static var applicationName: String {
        if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty { return name }
        return ProcessInfo.processInfo.processName
    }
}

/// The menu bars windows were given of their own, by window.
@MainActor
enum _NSWindowMenuBars {
    struct Entry {
        weak var window: NSWindow?
        var menuBar: any PlatformMenu
    }

    static var entries: [ObjectIdentifier: Entry] = [:]
}

extension NSApplication {
    /// `mainMenu` changed: every window's menu bar follows it.
    func _mainMenuDidChange(from old: NSMenu?) {
        // Which menu is the main menu decides how the top-level items are titled.
        old?._menuDidChange()
        mainMenu?._menuDidChange()
        for window in windows { window._installMainMenu() }
    }
}

extension NSWindow {
    /// A platform menu bar of the window's own, shown while there is no main
    /// menu (or always, for a window that does not show the main menu). Nil
    /// for none. It may be set before the window has a platform window; it
    /// is shown when the window gets one. For the SwiftUI layer.
    public var _menuBar: (any PlatformMenu)? {
        get {
            let entry = _NSWindowMenuBars.entries[ObjectIdentifier(self)]
            return entry?.window === self ? entry?.menuBar : nil
        }
        set {
            _NSWindowMenuBars.entries = _NSWindowMenuBars.entries.filter { $0.value.window != nil }
            _NSWindowMenuBars.entries[ObjectIdentifier(self)] = newValue.map { _NSWindowMenuBars.Entry(window: self, menuBar: $0) }
            _installMainMenu()
        }
    }

    /// Whether the window shows the main menu: a titled window that is not a
    /// panel. A borderless window has no place for a menu bar.
    var _showsMainMenu: Bool { NSWindow._showsMainMenu(styleMask, isPanel: self is NSPanel) }

    /// The menu bar the window shows now: the main menu's, or the window's own.
    var _shownMenuBar: (any PlatformMenu)? {
        if let mainMenu = NSApplication.shared.mainMenu, _showsMainMenu { return mainMenu._ensurePlatformMenu() }
        return _menuBar
    }

    /// Gives a platform window the menu bar the window shows, and nothing
    /// else: the caller deals with the frame that changes with it.
    func _setPlatformMenuBar(on platformWindow: any PlatformWindow) {
        let bar = _shownMenuBar
        if platformWindow.menuBar !== bar { platformWindow.menuBar = bar }
    }

    /// Gives the platform window the menu bar it shows now: the main menu's,
    /// or the window's own.
    ///
    /// The menu bar is inside the frame. Adding one, the platform grows the
    /// frame and keeps the content size (a maximized window keeps its frame,
    /// and its content shrinks); removing one does the reverse. No callback
    /// reports the new frame, so it is read again here.
    func _installMainMenu() {
        guard let platformWindow = _platformWindow, platformWindow.menuBar !== _shownMenuBar else { return }
        _setPlatformMenuBar(on: platformWindow)
        _contentAreaDidChange()
    }
}
