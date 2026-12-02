import Foundation
import XCTest

@testable import WSUPlatform

/// `HeadlessWindow.setFullScreen(_:)`, the second amendment to version 2 of
/// the seam (`wsu_window_set_full_screen`): the window covers the screen most
/// of it is on, with the insets of its menu bar alone, and leaving gives back
/// its frame and maximized state; meanwhile nothing moves, resizes,
/// minimizes or maximizes it; a hidden or minimized window cannot enter, and
/// closing ends full screen unreported.
@MainActor
final class FullScreenTests: XCTestCase {
    /// Records the delegate calls full screen concerns, with the window as
    /// each `didChangeFullScreen` found it.
    @MainActor
    final class Recorder: PlatformWindowDelegate {
        var log: [String] = []
        var frames: [CGRect] = []
        var insets: [PlatformInsets] = []
        var states: [Bool] = []
        /// `isFullScreen` as each move and resize found it.
        var reportStates: [Bool] = []

        func windowShouldClose(_ window: any PlatformWindow) -> Bool { true }
        func windowDidClose(_ window: any PlatformWindow) { log.append("closed") }
        func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool) { log.append("active(\(isActive))") }
        func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize) {
            log.append("resize(\(Int(size.width))x\(Int(size.height)))")
            reportStates.append(window.isFullScreen)
        }
        func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint) {
            log.append("move(\(Int(origin.x)),\(Int(origin.y)))")
            reportStates.append(window.isFullScreen)
        }
        func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double) {}
        func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool) {
            log.append("minimized(\(isMinimized))")
        }
        func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool) {}
        func window(_ window: any PlatformWindow, didChangeLiveResize isResizing: Bool) { log.append("live(\(isResizing))") }
        func window(_ window: any PlatformWindow, didChangeFullScreen isFullScreen: Bool) {
            log.append("fullScreen(\(isFullScreen))")
            frames.append(window.frame)
            insets.append(window.contentInsets)
            states.append(window.isFullScreen)
        }
    }

    /// Windows hold their delegates weakly, so the test keeps them.
    private var recorders: [Recorder] = []

    /// A shown, inactive window of 400 x 300 content at (100, 100) on the
    /// platform's single 1920 x 1080 screen, with a title bar of 32.
    private func shownWindow(_ platform: HeadlessPlatform, style: WindowStyle = [.titled, .closable, .minimizable, .resizable])
        -> (HeadlessWindow, Recorder)
    {
        let window = platform.makeHeadlessWindow(style: style)
        window.contentSize = CGSize(width: 400, height: 300)
        window.frame = CGRect(origin: point(100, 100), size: window.frame.size)
        window.show(activating: false)
        let recorder = Recorder()
        recorders.append(recorder)
        window.delegate = recorder
        return (window, recorder)
    }

    private let screen = rect(0, 0, 1920, 1080)

    func testEnteringCoversTheScreenAndLeavingGivesTheFrameBack() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        let before = w.frame
        XCTAssertEqual(before, rect(100, 100, 400, 332))
        w.setFullScreen(true)
        XCTAssertTrue(w.isFullScreen)
        XCTAssertEqual(r.log, ["move(0,0)", "resize(1920x1080)", "fullScreen(true)"],
                       "the move and the resize come before the report")
        XCTAssertEqual(r.frames, [screen], "the frame holds when the delegate hears it")
        XCTAssertEqual(r.insets, [PlatformInsets()], "and so do the insets: none without a menu bar")
        XCTAssertEqual(r.states, [true])
        XCTAssertEqual(w.frame, screen)
        XCTAssertEqual(w.contentInsets, PlatformInsets())
        XCTAssertEqual(w.titleBarHeight, 0)
        XCTAssertEqual(w.contentSize, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(w.rootElement.frame, rect(0, 0, 1920, 1080), "the root fills the content area")
        XCTAssertEqual(w.contentOriginOnScreen, point(0, 0))

        r.log.removeAll()
        w.setFullScreen(false)
        XCTAssertFalse(w.isFullScreen)
        XCTAssertEqual(r.log, ["move(100,100)", "resize(400x300)", "fullScreen(false)"])
        XCTAssertEqual(r.frames.last, before)
        XCTAssertEqual(r.insets.last, PlatformInsets(top: 32))
        XCTAssertEqual(r.states.last, false)
        XCTAssertEqual(w.frame, before)
        XCTAssertEqual(w.contentSize, CGSize(width: 400, height: 300))
    }

    /// Version 3 (V2): the window is in its new state before any report of
    /// the change, and `didChangeFullScreen` is the last.
    func testTheMoveAndResizeSeeTheNewState() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        w.setFullScreen(true)
        XCTAssertEqual(r.reportStates, [true, true], "entering: the move and the resize see it in full screen")
        XCTAssertEqual(r.log.last, "fullScreen(true)")
        r.reportStates.removeAll()
        r.log.removeAll()
        w.setFullScreen(false)
        XCTAssertEqual(r.reportStates, [false, false], "leaving: they see it out of full screen")
        XCTAssertEqual(r.log.last, "fullScreen(false)")
    }

    /// Version 3 (V3): the system can minimize a window in full screen, as
    /// showing the desktop does; it is reported as any minimizing is, and
    /// `restore()` brings it back, in full screen throughout.
    func testTheSystemCanMinimizeAWindowInFullScreen() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        w.userActivates()
        w.setFullScreen(true)
        r.log.removeAll()
        w.simulateSystemMinimize()
        XCTAssertEqual(r.log, ["active(false)", "minimized(true)"])
        XCTAssertTrue(w.isMinimized)
        XCTAssertTrue(w.isFullScreen, "still in full screen")
        XCTAssertEqual(w.frame, screen)
        r.log.removeAll()
        w.simulateSystemMinimize()
        XCTAssertEqual(r.log, [], "a minimized window is not minimized again")
        w.restore()
        XCTAssertEqual(r.log, ["minimized(false)"], "restored, without activation, as full screen's changes are")
        XCTAssertFalse(w.isMinimized)
        XCTAssertTrue(w.isFullScreen)
        XCTAssertEqual(w.frame, screen, "over the screen again")

        // From the taskbar too.
        w.simulateSystemMinimize()
        w.userRestores()
        XCTAssertFalse(w.isMinimized)
        XCTAssertTrue(w.isFullScreen)
        w.setFullScreen(false)
    }

    /// Version 3 (V4): only entering fails on a hidden or minimized window;
    /// leaving always works. A window the system minimized in full screen
    /// leaves it minimized, and restored it has its frame back.
    func testAMinimizedWindowCanLeave() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        let before = w.frame
        w.setFullScreen(true)
        w.simulateSystemMinimize()
        r.log.removeAll()
        w.setFullScreen(false)
        XCTAssertFalse(w.isFullScreen)
        XCTAssertTrue(w.isMinimized, "it stays minimized")
        XCTAssertEqual(r.log.last, "fullScreen(false)")
        XCTAssertEqual(w.frame, before)
        w.restore()
        XCTAssertFalse(w.isMinimized)
        XCTAssertEqual(w.frame, before)
    }

    func testAskingForTheStateItIsInDoesNothing() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        w.setFullScreen(false)
        XCTAssertEqual(r.log, [], "a window not in full screen asked to leave")
        w.setFullScreen(true)
        r.log.removeAll()
        w.setFullScreen(true)
        XCTAssertEqual(r.log, [], "a window in full screen asked to enter")
        w.setFullScreen(false)
        r.log.removeAll()
        w.setFullScreen(false)
        XCTAssertEqual(r.log, [])
    }

    func testNothingMovesResizesMinimizesOrMaximizesTheWindowMeanwhile() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        let before = w.frame
        w.setFullScreen(true)
        r.log.removeAll()
        w.frame = rect(10, 10, 300, 200)
        w.contentSize = CGSize(width: 300, height: 200)
        w.toggleMaximize()
        w.minimize()
        w.restore()
        w.userMoves(to: point(50, 50))
        XCTAssertFalse(w.userResizes(to: CGSize(width: 500, height: 400)), "the user cannot resize it")
        w.userTogglesMaximize()
        w.userMinimizes()
        XCTAssertEqual(r.log, [], "no call changed anything")
        XCTAssertEqual(w.frame, screen)
        XCTAssertTrue(w.isFullScreen)
        XCTAssertFalse(w.isMinimized)
        XCTAssertFalse(w.isMaximized)
        w.setFullScreen(false)
        XCTAssertEqual(w.frame, before, "leaving gives back the frame it had before, not one asked for meanwhile")
        XCTAssertFalse(w.isMaximized)
    }

    func testAMaximizedWindowIsMaximizedAgainWhenItLeaves() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        let before = w.frame
        w.toggleMaximize()
        let maximized = w.frame
        XCTAssertEqual(maximized, rect(0, 0, 1920, 1040), "the work area")
        XCTAssertTrue(w.isMaximized)
        r.log.removeAll()
        w.setFullScreen(true)
        XCTAssertFalse(w.isMaximized, "a window in full screen is not maximized")
        XCTAssertEqual(w.frame, screen)
        XCTAssertEqual(r.log, ["resize(1920x1080)", "fullScreen(true)"], "it was at the screen's origin already")
        w.setFullScreen(false)
        XCTAssertTrue(w.isMaximized, "it leaves maximized")
        XCTAssertEqual(w.frame, maximized)
        w.toggleMaximize()
        XCTAssertFalse(w.isMaximized)
        XCTAssertEqual(w.frame, before, "and restoring it gives back the frame it had before it was maximized")
    }

    func testAHiddenOrMinimizedWindowCannotEnter() {
        let platform = HeadlessPlatform()
        let hidden = platform.makeHeadlessWindow()
        let hiddenRecorder = Recorder()
        hidden.delegate = hiddenRecorder
        let hiddenFrame = hidden.frame
        hidden.setFullScreen(true)
        XCTAssertFalse(hidden.isFullScreen)
        XCTAssertEqual(hidden.frame, hiddenFrame)
        XCTAssertEqual(hiddenRecorder.log, [])

        let (w, r) = shownWindow(platform)
        w.minimize()
        r.log.removeAll()
        let frame = w.frame
        w.setFullScreen(true)
        XCTAssertFalse(w.isFullScreen)
        XCTAssertTrue(w.isMinimized)
        XCTAssertEqual(w.frame, frame)
        XCTAssertEqual(r.log, [])
    }

    func testHidingKeepsFullScreenAndShowingAgainShowsItSo() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        let before = w.frame
        w.setFullScreen(true)
        w.hide()
        XCTAssertTrue(w.isFullScreen)
        XCTAssertFalse(w.isVisible)
        XCTAssertEqual(w.frame, screen)
        w.show(activating: false)
        XCTAssertTrue(w.isFullScreen)
        XCTAssertEqual(w.frame, screen)
        XCTAssertEqual(r.log.filter { $0.hasPrefix("fullScreen") }, ["fullScreen(true)"])
        // A hidden window can leave, and stays hidden.
        w.hide()
        w.setFullScreen(false)
        XCTAssertFalse(w.isFullScreen)
        XCTAssertFalse(w.isVisible)
        XCTAssertEqual(w.frame, before)
        XCTAssertEqual(r.log.last, "fullScreen(false)")
    }

    func testClosingEndsFullScreenWithoutAReport() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        w.setFullScreen(true)
        r.log.removeAll()
        w.close()
        XCTAssertFalse(w.isFullScreen)
        XCTAssertEqual(r.log, ["closed"])
        w.setFullScreen(true)
        w.setFullScreen(false)
        XCTAssertEqual(r.log, ["closed"], "a closed window neither enters nor leaves")
    }

    func testTheMenuBarStaysAtTheTop() {
        let platform = HeadlessPlatform()
        platform.menuBarHeight = 24
        platform.windowBorderWidth = 2
        let (w, r) = shownWindow(platform)
        w.menuBar = platform.makeMenu(title: "")
        let before = w.frame
        let insetsBefore = w.contentInsets
        XCTAssertEqual(insetsBefore, PlatformInsets(top: 56, leading: 2, bottom: 2, trailing: 2))
        r.log.removeAll()
        w.setFullScreen(true)
        XCTAssertEqual(r.insets, [PlatformInsets(top: 24)], "the menu bar's height above, and nothing else")
        XCTAssertEqual(w.frame, screen)
        XCTAssertEqual(w.contentSize, CGSize(width: 1920, height: 1056))
        XCTAssertEqual(w.titleBarHeight, 24)
        XCTAssertEqual(w.contentOriginOnScreen, point(0, 24))
        w.setFullScreen(false)
        XCTAssertEqual(w.frame, before)
        XCTAssertEqual(w.contentInsets, insetsBefore)
        XCTAssertEqual(w.contentSize, CGSize(width: 400, height: 300))
    }

    func testAMenuBarSetMeanwhileShrinksTheContentAndNotTheFrame() {
        let platform = HeadlessPlatform()
        platform.menuBarHeight = 24
        let (w, r) = shownWindow(platform)
        let before = w.frame
        w.setFullScreen(true)
        r.log.removeAll()
        w.menuBar = platform.makeMenu(title: "")
        XCTAssertEqual(w.frame, screen, "a window in full screen cannot grow")
        XCTAssertEqual(w.contentSize, CGSize(width: 1920, height: 1056))
        XCTAssertEqual(r.log, ["resize(1920x1056)"])
        w.setFullScreen(false)
        XCTAssertEqual(w.frame, before, "leaving gives back the frame")
        XCTAssertEqual(w.contentSize, CGSize(width: 400, height: 276), "and the content makes room for the bar")
    }

    func testTheScreenMostOfTheWindowIsOn() {
        let platform = HeadlessPlatform()
        platform.screens = [
            ScreenInfo(frame: rect(0, 0, 1920, 1080), workArea: rect(0, 0, 1920, 1040), scale: 1, isPrimary: true),
            ScreenInfo(frame: rect(1920, 0, 1280, 1024), workArea: rect(1920, 0, 1280, 984), scale: 1, isPrimary: false),
        ]
        let (w, r) = shownWindow(platform)
        w.frame = rect(1800, 100, 400, 332)
        let before = w.frame
        r.log.removeAll()
        w.setFullScreen(true)
        XCTAssertEqual(w.frame, rect(1920, 0, 1280, 1024), "280 of its 400 points are on the second screen")
        XCTAssertEqual(r.log, ["move(1920,0)", "resize(1280x1024)", "fullScreen(true)"])
        w.setFullScreen(false)
        XCTAssertEqual(w.frame, before)
    }

    func testAStyleSetMeanwhileTakesEffectWhenItLeaves() {
        let platform = HeadlessPlatform()
        platform.windowBorderWidth = 2
        let (w, _) = shownWindow(platform)
        let before = w.frame
        w.setFullScreen(true)
        w.style = [.borderless]
        XCTAssertEqual(w.contentInsets, PlatformInsets(), "nothing changes in full screen")
        XCTAssertEqual(w.frame, screen)
        w.setFullScreen(false)
        XCTAssertEqual(w.frame, before, "the frame it had")
        XCTAssertEqual(w.contentInsets, PlatformInsets(), "with the new style's insets: a borderless window has none")
        XCTAssertEqual(w.contentSize, before.size, "so its content is the whole frame")
    }

    func testFullScreenIsNotAnActivation() {
        let platform = HeadlessPlatform()
        let (w, r) = shownWindow(platform)
        w.setFullScreen(true)
        w.setFullScreen(false)
        XCTAssertFalse(w.isActive)
        XCTAssertFalse(r.log.contains { $0.hasPrefix("active") })
    }
}
