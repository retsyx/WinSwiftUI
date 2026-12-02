import Foundation
import WSUPlatform

// The second amendment to version 2 of the seam (work package 3.19), checked
// through the protocol on both platforms: `PlatformWindow.setFullScreen(_:)`,
// `isFullScreen` and the delegate's `didChangeFullScreen`. On the bridge full
// screen covers the user's screen, so the window enters and leaves in one
// turn, with every check that needs it in full screen made in between. It is
// shown without activation and never activated, hidden or shown again.

@MainActor
final class FullScreenRecorder: PlatformWindowDelegate {
    var log: [String] = []
    /// The window as each `didChangeFullScreen` found it.
    var frames: [CGRect] = []
    var insets: [PlatformInsets] = []
    var states: [Bool] = []
    var activations = 0
    /// `isFullScreen` as each move and resize found it, and how many came
    /// after the change was reported (version 3, V2: none; it is the last
    /// report). `begin()` starts a change.
    var reportStates: [Bool] = []
    var reportsAfterChange = 0
    private var changeHeard = false

    func begin() {
        reportStates.removeAll()
        reportsAfterChange = 0
        changeHeard = false
    }

    private func report(_ window: any PlatformWindow) {
        reportStates.append(window.isFullScreen)
        if changeHeard { reportsAfterChange += 1 }
    }

    func windowShouldClose(_ window: any PlatformWindow) -> Bool { true }
    func windowDidClose(_ window: any PlatformWindow) { log.append("closed") }
    func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool) { if isActive { activations += 1 } }
    func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize) { report(window) }
    func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint) { report(window) }
    func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double) {}
    func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool) { log.append("minimized(\(isMinimized))") }
    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool) {}
    func window(_ window: any PlatformWindow, didChangeFullScreen isFullScreen: Bool) {
        log.append("full(\(isFullScreen))")
        frames.append(window.frame)
        insets.append(window.contentInsets)
        states.append(window.isFullScreen)
        changeHeard = true
    }
}

/// The screen whose frame shares the most area with `rect`.
private func screenShowingMost(of rect: CGRect, in screens: [ScreenInfo]) -> ScreenInfo? {
    var best: (ScreenInfo, CGFloat)?
    for screen in screens {
        let overlap = screen.frame.intersection(rect)
        guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { continue }
        let area = overlap.width * overlap.height
        if best == nil || area > best!.1 { best = (screen, area) }
    }
    return best?.0 ?? screens.first(where: \.isPrimary)
}

private func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
    close(a.minX, b.minX) && close(a.minY, b.minY) && close(a.width, b.width) && close(a.height, b.height)
}

private func sameInsets(_ a: PlatformInsets, _ b: PlatformInsets) -> Bool {
    abs(a.top - b.top) < 0.05 && abs(a.leading - b.leading) < 0.05 && abs(a.bottom - b.bottom) < 0.05
        && abs(a.trailing - b.trailing) < 0.05
}

@MainActor
func fullScreenScenario(_ h: Harness, _ runner: Runner) async {
    let window = h.platform.makeWindow(style: [.titled, .closable, .minimizable, .resizable])
    let recorder = FullScreenRecorder()
    window.delegate = recorder
    window.title = "WSU platform check: full screen"
    window.contentSize = CGSize(width: 240, height: 160)
    window.frame = h.cornerFrame(width: window.frame.width, height: window.frame.height)
    await h.turns(2)

    // A hidden window cannot enter.
    window.setFullScreen(true)
    h.check(!window.isFullScreen && recorder.log.isEmpty, "a hidden window does not enter full screen (\(recorder.log))")

    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    await h.turns(2)
    let before = window.frame
    let insetsBefore = window.contentInsets
    let contentBefore = window.contentSize
    let screen = screenShowingMost(of: before, in: h.platform.screens)

    // Entering and leaving, in one turn.
    recorder.begin()
    window.setFullScreen(true)
    let statesEntering = recorder.reportStates
    let lateEntering = recorder.reportsAfterChange
    let heardEntering = recorder.log
    let fullFrame = window.frame
    let fullInsets = window.contentInsets
    let fullContent = window.contentSize
    let fullState = window.isFullScreen
    let neitherInFull = !window.isMinimized && !window.isMaximized
    window.setFullScreen(true)
    let heardAgain = recorder.log
    window.frame = CGRect(x: 10, y: 10, width: 300, height: 200)
    window.contentSize = CGSize(width: 300, height: 200)
    window.toggleMaximize()
    window.minimize()
    let frameAfterCalls = window.frame
    let stateAfterCalls = window.isFullScreen && !window.isMinimized && !window.isMaximized
    recorder.begin()
    window.setFullScreen(false)
    let statesLeaving = recorder.reportStates
    let lateLeaving = recorder.reportsAfterChange
    let heardLeaving = recorder.log
    let back = window.frame
    let insetsBack = window.contentInsets
    let contentBack = window.contentSize
    let stateBack = window.isFullScreen
    if stateBack || sameFrame(back, screen?.frame ?? .zero) {
        // A failure left it covering the screen: closed at once.
        Harness.log("  closing a window that did not leave full screen")
        window.close()
    }
    window.setFullScreen(false)
    let heardLeavingAgain = recorder.log

    h.check(heardEntering == ["full(true)"] && fullState && recorder.states.first == true,
            "entering is reported once, before setFullScreen returns, and isFullScreen already says so (\(heardEntering))")
    h.check(!statesEntering.isEmpty && statesEntering.allSatisfy { $0 } && lateEntering == 0,
            "the moves and resizes of entering see isFullScreen true, and come before the report (\(statesEntering))")
    h.check(!statesLeaving.isEmpty && statesLeaving.allSatisfy { !$0 } && lateLeaving == 0,
            "the moves and resizes of leaving see isFullScreen false, and come before the report (\(statesLeaving))")
    if let screen {
        h.check(sameFrame(recorder.frames.first ?? .zero, screen.frame) && sameFrame(fullFrame, screen.frame),
                "the frame is the screen's when the delegate hears it and after: \(fullFrame), screen \(screen.frame)")
        h.check(close(fullContent.width, screen.frame.width) && close(fullContent.height, screen.frame.height),
                "the content is the whole screen: \(fullContent)")
    } else {
        h.check(false, "the platform has a screen to fill")
    }
    h.check(sameInsets(recorder.insets.first ?? PlatformInsets(top: -1), PlatformInsets()) && sameInsets(fullInsets, PlatformInsets()),
            "without a menu bar there are no insets: \(fullInsets)")
    h.check(neitherInFull, "in full screen the window is neither minimized nor maximized")
    h.check(heardAgain == ["full(true)"], "asking again does nothing (\(heardAgain))")
    h.check(sameFrame(frameAfterCalls, fullFrame) && stateAfterCalls,
            "setting the frame or the content size, maximizing and minimizing do nothing meanwhile: \(frameAfterCalls)")
    h.check(heardLeaving == ["full(true)", "full(false)"] && !stateBack && recorder.states.last == false,
            "leaving is reported once, before setFullScreen returns (\(heardLeaving))")
    h.check(sameFrame(recorder.frames.last ?? .zero, before) && sameFrame(back, before),
            "leaving gives the frame back by the time it is reported: \(back), before \(before)")
    h.check(sameInsets(insetsBack, insetsBefore) && close(contentBack.width, contentBefore.width)
            && close(contentBack.height, contentBefore.height),
            "and the insets and the content size: \(insetsBack), \(contentBack)")
    h.check(heardLeavingAgain == heardLeaving, "leaving again does nothing")
    await h.turns(2)
    h.check(sameFrame(window.frame, before) && !window.isMaximized && !window.isMinimized,
            "a moment later the frame is still the one it had: \(window.frame)")
    h.check(recorder.activations == 0 && !window.isActive, "the window was never activated")

    // Closing in full screen ends it without a report.
    recorder.log.removeAll()
    window.setFullScreen(true)
    window.close()
    h.check(recorder.log == ["full(true)", "closed"] && !window.isFullScreen,
            "closing a window in full screen ends it without a report (\(recorder.log))")
    window.setFullScreen(false)
    await h.turns(1)
    h.check(recorder.log == ["full(true)", "closed"], "and a closed window is not reported again")
}
