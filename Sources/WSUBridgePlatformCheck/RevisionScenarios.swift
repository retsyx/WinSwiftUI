import CWSUBridge
import Foundation
import WinSDK
import WSUBridgePlatform
import WSUPlatform

// Version 2 of the seam for windows, input and the application (work package
// 3.16A), checked through the protocols on both platforms: a window's theme,
// its content insets and limits, live resize, the app's activation and the
// press that activated a window, clearing focus, a pinch's phases, and the
// app's icon and badge.
//
// The user's part is played without touching the desktop: on the bridge,
// through its test-only exports `wsu_testing_window_message` (the bridge's
// own handling of WM_ACTIVATE, WM_ENTERSIZEMOVE, WM_SIZING and
// WM_EXITSIZEMOVE, passed on to nothing) and `wsu_testing_magnify`; on the
// headless platform, through its `user…` methods.

/// Plays the user's activation, resizing and pinching.
@MainActor
protocol RevisionDriver {
    /// The user clicks the window, which was not active, at a point: the
    /// click activates it, and its press follows.
    func clickActivating(_ window: any PlatformWindow, at point: CGPoint, driver: PointerDriver)
    /// The user switches to another app.
    func switchToAnotherApplication(_ window: any PlatformWindow)
    /// The user drags the window's border through these content sizes.
    func liveResize(_ window: any PlatformWindow, through sizes: [CGSize])
    /// The user pinches by these steps (0.1 is 10% larger).
    func pinch(_ window: any PlatformWindow, at point: CGPoint, steps: [Double])
}

@MainActor
final class BridgeRevisionDriver: RevisionDriver {
    typealias TestingMessage = @convention(c) (OpaquePointer?, UInt32, UInt, Int) -> Int
    typealias TestingMagnify = @convention(c) (OpaquePointer?, WSUPoint, Double, Int32) -> Int32

    private func function<F>(_ name: String, as type: F.Type) -> F {
        guard let library = try? BridgeLoader.shared(), let address = library.testingFunction(named: name) else {
            fatalError("the loaded WSUBridge.dll has no \(name) export")
        }
        return unsafeBitCast(address, to: type)
    }

    private lazy var message = function("wsu_testing_window_message", as: TestingMessage.self)
    private lazy var magnify = function("wsu_testing_magnify", as: TestingMagnify.self)

    private func handle(_ window: any PlatformWindow) -> OpaquePointer {
        guard let window = window as? BridgeWindow else { fatalError("not a bridge window") }
        return window.handle
    }

    func clickActivating(_ window: any PlatformWindow, at point: CGPoint, driver: PointerDriver) {
        _ = message(handle(window), UInt32(WM_ACTIVATE), UInt(WA_CLICKACTIVE), 0)
        driver.press(window, at: point, button: .primary)
    }

    func switchToAnotherApplication(_ window: any PlatformWindow) {
        // A window of another process, named only as where activation went.
        let elsewhere = Int(bitPattern: UnsafeRawPointer(GetDesktopWindow()))
        _ = message(handle(window), UInt32(WM_ACTIVATE), UInt(WA_INACTIVE), elsewhere)
        _ = message(handle(window), UInt32(WM_ACTIVATEAPP), 0, 0)
    }

    func liveResize(_ window: any PlatformWindow, through sizes: [CGSize]) {
        var sizing = RECT()
        _ = message(handle(window), UInt32(WM_ENTERSIZEMOVE), 0, 0)
        for size in sizes {
            withUnsafeMutablePointer(to: &sizing) {
                _ = message(handle(window), UInt32(WM_SIZING), UInt(WMSZ_RIGHT), Int(bitPattern: UnsafeRawPointer($0)))
            }
            // The border's drag sizes the window, as Windows' sizing loop would.
            window.contentSize = size
        }
        _ = message(handle(window), UInt32(WM_EXITSIZEMOVE), 0, 0)
    }

    func pinch(_ window: any PlatformWindow, at point: CGPoint, steps: [Double]) {
        for step in steps { _ = magnify(handle(window), WSUPoint(x: Double(point.x), y: Double(point.y)), 1 + step, 1) }
        _ = magnify(handle(window), WSUPoint(x: Double(point.x), y: Double(point.y)), 1, 2)
    }
}

@MainActor
final class HeadlessRevisionDriver: RevisionDriver {
    private func headless(_ window: any PlatformWindow) -> HeadlessWindow {
        guard let window = window as? HeadlessWindow else { fatalError("not a headless window") }
        return window
    }

    func clickActivating(_ window: any PlatformWindow, at point: CGPoint, driver: PointerDriver) {
        // A press on an inactive window activates it first.
        driver.press(window, at: point, button: .primary)
    }

    func switchToAnotherApplication(_ window: any PlatformWindow) {
        headless(window).platform.userSwitchesToAnotherApplication()
    }

    func liveResize(_ window: any PlatformWindow, through sizes: [CGSize]) {
        headless(window).userResizes(through: sizes)
    }

    func pinch(_ window: any PlatformWindow, at point: CGPoint, steps: [Double]) {
        headless(window).userPinch(at: point, steps: steps)
    }
}

/// Logs what a window's delegate hears, into a shared log.
@MainActor
final class LoggingWindowDelegate: PlatformWindowDelegate {
    let name: String
    let log: EventLog

    init(_ name: String, log: EventLog) {
        self.name = name
        self.log = log
    }

    func windowShouldClose(_ window: any PlatformWindow) -> Bool { true }
    func windowDidClose(_ window: any PlatformWindow) {}
    func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool) { log.add("\(name).active(\(isActive))") }
    func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize) {
        log.add("\(name).resize(\(Int(size.width))x\(Int(size.height)))")
    }
    func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint) {}
    func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double) {}
    func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool) {}
    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool) {}
    func window(_ window: any PlatformWindow, didChangeLiveResize isResizing: Bool) { log.add("\(name).live(\(isResizing))") }
}

@MainActor
func revisionTwoScenario(_ h: Harness, _ runner: Runner) async {
    let user: RevisionDriver = h.isHeadless ? HeadlessRevisionDriver() : BridgeRevisionDriver()
    let log = EventLog()
    runner.activityLog = log
    defer { runner.activityLog = nil }
    let style: WindowStyle = [.titled, .closable, .resizable]
    let window = h.platform.makeWindow(style: style)
    let delegate = LoggingWindowDelegate("w", log: log)
    window.delegate = delegate
    window.contentSize = CGSize(width: 240, height: 160)
    window.frame = h.cornerFrame(width: window.frame.width, height: window.frame.height)
    await h.turns(2)

    // B15: the window's own theme.
    h.check(window.theme == .system, "a window's theme is its app's by default")
    window.theme = .dark
    h.check(window.theme == .dark, "a theme of its own reads back")
    window.theme = .system

    // A2: the content inside the frame.
    let insets = window.contentInsets
    let frame = window.frame
    let content = window.contentSize
    h.check(close(frame.width, content.width + insets.leading + insets.trailing, 0.05)
            && close(frame.height, content.height + insets.top + insets.bottom, 0.05),
            "the frame is the content size plus the insets: \(frame.size) = \(content) + \(insets)")
    h.check(window.titleBarHeight == insets.top, "the title bar height is the insets' top (\(insets.top))")
    let ofStyle = h.platform.windowContentInsets(for: style, hasMenuBar: false)
    h.check(close(ofStyle.top, insets.top, 0.01) && close(ofStyle.leading, insets.leading, 0.01)
            && close(ofStyle.bottom, insets.bottom, 0.01), "a style's insets are its window's: \(ofStyle)")

    // A2, B4: the limits bind the user only.
    h.check(window.maximumContentSize.width.isInfinite && window.maximumContentSize.height.isInfinite,
            "no maximum content size by default")
    window.minimumContentSize = CGSize(width: 300, height: 200)
    window.maximumContentSize = CGSize(width: 400, height: 300)
    h.check(window.maximumContentSize == CGSize(width: 400, height: 300), "the maximum reads back")
    await h.turns(1)
    h.check(window.contentSize == CGSize(width: 240, height: 160), "setting the limits resizes nothing: \(window.contentSize)")

    // B4: live resize, in a window shown but not activated.
    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    log.entries.removeAll()
    user.liveResize(window, through: [CGSize(width: 320, height: 220), CGSize(width: 350, height: 250)])
    await h.waitUntil { log.entries.contains("w.live(false)") }
    h.check(log.entries == ["w.live(true)", "w.resize(320x220)", "w.resize(350x250)", "w.live(false)"],
            "a drag of the border is one live resize around its resizes (\(log.entries))")

    // B5, B13: the press that activates a window, and the app's activation.
    let target = h.platform.makeContainer()
    target.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
    var presses: [Bool] = []
    target.input.pointerDown = { presses.append($0.activatedWindow); return true }
    target.input.pointerUp = { presses.append($0.activatedWindow); return true }
    window.root.insertChild(target, at: nil)
    log.entries.removeAll()
    user.clickActivating(window, at: CGPoint(x: 10, y: 10), driver: h.driver)
    h.driver.release(window, at: CGPoint(x: 10, y: 10), button: .primary)
    h.driver.press(window, at: CGPoint(x: 10, y: 10), button: .primary)
    h.driver.release(window, at: CGPoint(x: 10, y: 10), button: .primary)
    await h.turns(1)
    h.check(log.entries == ["app.active(true)", "w.active(true)"],
            "a click activates the app, then the window (\(log.entries))")
    h.check(presses == [true, false, false, false], "only the click's press says it activated the window (\(presses))")
    log.entries.removeAll()
    user.switchToAnotherApplication(window)
    await h.turns(1)
    h.check(log.entries == ["w.active(false)", "app.active(false)"],
            "switching to another app deactivates the window, then the app (\(log.entries))")

    // B6: clearing focus.
    let focusable = h.platform.makeContainer()
    focusable.frame = CGRect(x: 0, y: 110, width: 40, height: 30)
    focusable.isFocusable = true
    var focus: [Bool] = []
    focusable.input.focusChanged = { focus.append($0) }
    window.root.insertChild(focusable, at: nil)
    h.check(focusable.focus(), "an element takes focus")
    await h.waitUntil { focus == [true] }
    window.clearFocus()
    h.check(window.focusedElement == nil, "clearing focus leaves nothing focused, at once")
    await h.waitUntil { focus == [true, false] }
    h.check(focus == [true, false], "and the element hears it (\(focus))")

    // B3: a pinch's phases reach the handler.
    var phases: [GesturePhase] = []
    target.input.magnified = { phases.append($0.phase); return true }
    user.pinch(window, at: CGPoint(x: 10, y: 10), steps: [0.1])
    await h.turns(1)
    h.check(phases == [.began, .changed, .ended], "a pinch: began, changed, ended (\(phases))")

    // B13: the app's icon and badge.
    let icon = h.platform.makeSymbolImage(named: "Home", pointSize: 32, weight: 400)
    h.platform.applicationIcon = icon
    h.platform.badgeLabel = "3"
    h.check(h.platform.applicationIcon === icon && h.platform.badgeLabel == "3", "the app's icon and badge read back")
    h.platform.applicationIcon = nil
    h.platform.badgeLabel = nil
    h.check(h.platform.applicationIcon == nil && h.platform.badgeLabel == nil, "and go away")

    window.close()
    await h.turns(2)
}
