import WSUPlatform

// Full screen, as `NSWindow.toggleFullScreen(_:)` gives it.
//
// Windows has no full-screen space. A window in full screen covers the whole
// of its monitor, above the taskbar, with no title bar or border; the menu
// bar a window shows stays at its top, since on Windows the menu bar is the
// window's (the seam's second amendment to version 2,
// `wsu_window_set_full_screen`). Leaving gives the window back its frame and
// its maximized state.
//
// The order, as AppKit's: the delegate and observers hear "will enter" (or
// "will exit"); the platform changes the window, whose new frame comes as a
// resize and a move; `styleMask` gains `.fullScreen` (or loses it) when the
// platform reports the change; then "did enter" (or "did exit"). On a Mac
// the change is animated and "did" comes later; here it comes before
// `toggleFullScreen(_:)` returns. Apple does not say when `styleMask`
// changes during the transition; here it is between "will" and "did".
//
// Which windows may enter (`collectionBehavior`): a window marked
// `.fullScreenPrimary` may; one marked `.fullScreenNone` or
// `.fullScreenAuxiliary` (a window that goes with another's full screen,
// not one that takes its own) may not; one marked with none of the three may
// when it is titled and resizable and not a panel, as resizable windows are
// full-screen windows by default on a Mac (Apple's documentation does not
// state the default; this is the behaviour of macOS since 10.11). Tiling
// (`.fullScreenAllowsTiling`, `.fullScreenDisallowsTiling`) has nothing to
// act on: Windows does not tile full-screen windows side by side.
//
// Apple's documentation asks an application that supports full screen to
// add an item with the action `toggleFullScreen:` to its View menu itself;
// AppKit validates that item (`_validateWindowMenuItem`), and so does this.

extension NSWindow {
    /// Whether the window may be made full screen, by its collection
    /// behaviour and its style (see the top of this file).
    var _canEnterFullScreen: Bool {
        let behavior = collectionBehavior
        if behavior.contains(.fullScreenNone) || behavior.contains(.fullScreenAuxiliary) { return false }
        if behavior.contains(.fullScreenPrimary) { return true }
        return styleMask.contains(.titled) && styleMask.contains(.resizable) && !(self is NSPanel)
    }

    /// A window that may not enter, is not on screen, or is miniaturized
    /// stays as it is, and nobody is told: on a Mac such a window does not
    /// take the action.
    func _enterFullScreen() {
        guard !styleMask.contains(.fullScreen), _canEnterFullScreen, isVisible, !isMiniaturized,
              let platformWindow = _platformWindow, !_fullScreenRequested else { return }
        _fullScreenRequested = true
        defer { _fullScreenRequested = false }
        _announce(NSWindow.willEnterFullScreenNotification) { $0.windowWillEnterFullScreen($1) }
        platformWindow.setFullScreen(true)
    }

    func _exitFullScreen() {
        guard styleMask.contains(.fullScreen), let platformWindow = _platformWindow, !_fullScreenRequested else { return }
        _fullScreenRequested = true
        defer { _fullScreenRequested = false }
        _announce(NSWindow.willExitFullScreenNotification) { $0.windowWillExitFullScreen($1) }
        platformWindow.setFullScreen(false)
    }

    /// The platform window entered or left full screen: by
    /// `toggleFullScreen(_:)`, which announced "will" already, or by itself,
    /// in which case "will" is announced now. The window reads its frame and
    /// insets again, takes or drops `.fullScreen`, and announces "did".
    func _platformDidChangeFullScreen(_ isFullScreen: Bool) {
        guard isFullScreen != styleMask.contains(.fullScreen) else { return }
        if !_fullScreenRequested {
            if isFullScreen {
                _announce(NSWindow.willEnterFullScreenNotification) { $0.windowWillEnterFullScreen($1) }
            } else {
                _announce(NSWindow.willExitFullScreenNotification) { $0.windowWillExitFullScreen($1) }
            }
        }
        // `styleMask`'s observer reads the frame and the content area again
        // and lays the content view out in it (`_chromeDidChange`).
        if isFullScreen { styleMask.insert(.fullScreen) } else { styleMask.remove(.fullScreen) }
        if isFullScreen {
            _announce(NSWindow.didEnterFullScreenNotification) { $0.windowDidEnterFullScreen($1) }
        } else {
            _announce(NSWindow.didExitFullScreenNotification) { $0.windowDidExitFullScreen($1) }
        }
    }

    /// Full screen ends with the platform window, as the window closes,
    /// and nobody is told: the window shown again is not in full screen.
    func _fullScreenEndedWithPlatformWindow() {
        if styleMask.contains(.fullScreen) { styleMask.remove(.fullScreen) }
    }
}
