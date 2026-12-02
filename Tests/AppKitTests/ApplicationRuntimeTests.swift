@testable import WSUAppKit
import Synchronization
import WSUCoreFoundation
import WSUPlatform
import XCTest

/// Records the application delegate calls, and answers as it is set to.
private final class ApplicationLog: NSObject, NSApplicationDelegate {
    var events: [String] = []
    var terminateReply: NSApplication.TerminateReply = .terminateNow
    var terminatesAfterLastWindow = false
    var opened: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) { events.append("willFinishLaunching") }
    func applicationDidFinishLaunching(_ notification: Notification) { events.append("didFinishLaunching") }
    func applicationWillBecomeActive(_ notification: Notification) { events.append("willBecomeActive") }
    func applicationDidBecomeActive(_ notification: Notification) { events.append("didBecomeActive") }
    func applicationWillResignActive(_ notification: Notification) { events.append("willResignActive") }
    func applicationDidResignActive(_ notification: Notification) { events.append("didResignActive") }
    func applicationWillTerminate(_ notification: Notification) { events.append("willTerminate") }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        events.append("shouldTerminate")
        return terminateReply
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        events.append("shouldTerminateAfterLastWindowClosed")
        return terminatesAfterLastWindow
    }

    func application(_ application: NSApplication, open urls: [URL]) { opened += urls }
}

final class ApplicationRuntimeTests: XCTestCase {
    /// A launched application with a recording delegate.
    @MainActor
    private func launch() -> (HeadlessPlatform, ApplicationLog) {
        let platform = installHeadlessPlatform()
        let log = ApplicationLog()
        NSApp.delegate = log
        platform.launch(delegate: NSApp._platformDelegate)
        return (platform, log)
    }

    func testLaunchingAndTheLoop() {
        onMainActor {
            let notifications = Mutex<[String]>([])
            let names = [NSApplication.willFinishLaunchingNotification, NSApplication.didFinishLaunchingNotification]
            let tokens = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { note in
                    notifications.withLock { $0.append(note.name.rawValue) }
                }
            }
            let (platform, log) = launch()
            tokens.forEach(NotificationCenter.default.removeObserver)
            XCTAssertEqual(log.events, ["willFinishLaunching", "didFinishLaunching"])
            XCTAssertEqual(notifications.withLock { $0 }, names.map(\.rawValue))
            NSApp.finishLaunching()
            XCTAssertEqual(log.events.count, 2, "launching finishes once")

            // The platform's open request is the delegate's.
            let url = URL(fileURLWithPath: "C:/designs/bracket.lad")
            platform.userOpens([url])
            XCTAssertEqual(log.opened, [url])

            // Run-loop observers hear "before waiting" on each turn of the loop.
            var turns = 0
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in turns += 1 }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, CFRunLoopMode.commonModes)
            platform.simulateLoopTurn()
            platform.simulateLoopTurn()
            CFRunLoopObserverInvalidate(observer)
            XCTAssertEqual(turns, 2)

            // Activation is the platform's to report: the application is
            // active while one of its windows is.
            log.events = []
            let window = makeShownWindow()
            XCTAssertEqual(log.events, ["willBecomeActive", "didBecomeActive"])
            XCTAssertTrue(NSApp.isActive)
            let other = makeShownWindow()
            XCTAssertTrue(other.isKeyWindow)
            XCTAssertEqual(log.events.count, 2, "moving between the application's windows changes nothing")
            other.orderOut(nil)
            window.orderOut(nil)
            XCTAssertEqual(log.events, ["willBecomeActive", "didBecomeActive", "willResignActive", "didResignActive"])
            XCTAssertFalse(NSApp.isActive)
        }
    }

    func testTerminationCancelNowAndLater() {
        onMainActor {
            // Cancel.
            var (platform, log) = launch()
            log.terminateReply = .terminateCancel
            NSApp.terminate(nil)
            XCTAssertFalse(platform.isTerminated)
            XCTAssertEqual(Array(log.events.suffix(1)), ["shouldTerminate"])
            // The system asking through the platform is answered the same way.
            platform.terminate(force: false)
            XCTAssertFalse(platform.isTerminated)

            // Now.
            log.terminateReply = .terminateNow
            NSApp.terminate(nil)
            XCTAssertTrue(platform.isTerminated)
            XCTAssertEqual(Array(log.events.suffix(2)), ["shouldTerminate", "willTerminate"])

            // Later, with a reply.
            (platform, log) = launch()
            log.terminateReply = .terminateLater
            NSApp.terminate(nil)
            XCTAssertFalse(platform.isTerminated)
            NSApp.terminate(nil)
            XCTAssertEqual(log.events.filter { $0 == "shouldTerminate" }.count, 1, "the delegate is not asked again while it is deciding")
            NSApp.reply(toApplicationShouldTerminate: true)
            XCTAssertTrue(platform.isTerminated)
            XCTAssertEqual(Array(log.events.suffix(1)), ["willTerminate"])

            // Later, with a refusal: the application goes on, and can be asked again.
            (platform, log) = launch()
            log.terminateReply = .terminateLater
            platform.terminate(force: false)
            XCTAssertFalse(platform.isTerminated, "the platform is refused while the delegate decides")
            NSApp.reply(toApplicationShouldTerminate: false)
            XCTAssertFalse(platform.isTerminated)
            log.terminateReply = .terminateNow
            NSApp.terminate(nil)
            XCTAssertTrue(platform.isTerminated)
        }
    }

    func testTheLastWindowClosing() {
        onMainActor {
            var (platform, log) = launch()
            let first = makeShownWindow(), second = makeShownWindow()
            first.close()
            platform.runPostedWork()
            XCTAssertFalse(log.events.contains("shouldTerminateAfterLastWindowClosed"), "a window is still open")
            second.close()
            platform.runPostedWork()
            XCTAssertTrue(log.events.contains("shouldTerminateAfterLastWindowClosed"))
            XCTAssertFalse(platform.isTerminated, "the delegate said no")

            (platform, log) = launch()
            log.terminatesAfterLastWindow = true
            let window = makeShownWindow()
            window.headless.userCloses()
            XCTAssertFalse(platform.isTerminated, "asked on the next turn")
            platform.runPostedWork()
            XCTAssertTrue(platform.isTerminated)
            XCTAssertEqual(Array(log.events.suffix(3)), ["shouldTerminateAfterLastWindowClosed", "shouldTerminate", "willTerminate"])
        }
    }

    /// Where an app with no window is gone (Windows), closing the last one
    /// quits whatever the delegate says about last windows, and the delegate
    /// can still refuse the quit itself.
    func testTheLastWindowClosingWhereThatEndsAnApplication() {
        onMainActor {
            var (platform, log) = launch()
            platform.quitsWithLastWindow = true
            let first = makeShownWindow(), second = makeShownWindow()
            second.miniaturize(nil)
            first.close()
            platform.runPostedWork()
            XCTAssertFalse(platform.isTerminated, "a minimized window is still open")
            second.close()
            platform.runPostedWork()
            XCTAssertTrue(platform.isTerminated, "the delegate's answer about last windows is not asked for")
            XCTAssertFalse(log.events.contains("shouldTerminateAfterLastWindowClosed"))
            XCTAssertEqual(Array(log.events.suffix(2)), ["shouldTerminate", "willTerminate"])

            (platform, log) = launch()
            platform.quitsWithLastWindow = true
            log.terminateReply = .terminateCancel
            makeShownWindow().close()
            platform.runPostedWork()
            XCTAssertFalse(platform.isTerminated, "the delegate may still refuse to quit")
            XCTAssertEqual(log.events.last, "shouldTerminate")

            (platform, log) = launch()
            platform.quitsWithLastWindow = true
            let window = makeShownWindow()
            NSApp.hide(nil)
            window.close()
            platform.runPostedWork()
            XCTAssertFalse(platform.isTerminated, "an application that hid itself is left alone")
            NSApp.unhide(nil)
        }
    }

    func testSmallSystemPieces() {
        onMainActor {
            let platform = installHeadlessPlatform()
            NSSound.beep()
            XCTAssertEqual(platform.beepCount, 1)

            let url = URL(string: "https://example.com/help")!
            XCTAssertTrue(NSWorkspace.shared.open(url))
            XCTAssertEqual(platform.openedURLs, [url])
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "C:/designs/bracket.lad")])
            XCTAssertEqual(platform.revealedPaths.count, 1)

            // App code names files in a Mac app's form; the platform is given Windows'.
            XCTAssertTrue(NSWorkspace.shared.selectFile("/C:/designs/bracket.lad", inFileViewerRootedAtPath: ""))
            XCTAssertEqual(platform.revealedPaths.last, "C:/designs/bracket.lad")
            let icon = NSWorkspace.shared.icon(forFile: "/C:/designs/bracket.lad")
            guard case .fileIcon(let iconPath)? = (icon._platformImage() as? HeadlessImage)?.source else {
                return XCTFail("the icon is the platform's file icon")
            }
            XCTAssertEqual(iconPath, "C:/designs/bracket.lad")

            // The appearance is the system's until one is set.
            XCTAssertEqual(NSApp.effectiveAppearance.name, .aqua)
            var changes = 0
            let observation = NSApp.observe(\.effectiveAppearance) { _, _ in changes += 1 }
            platform.launch(delegate: NSApp._platformDelegate)
            platform.simulateAppearanceChange(to: SystemAppearance(isDark: true, accent: PlatformColor(red: 1, green: 0, blue: 0)))
            XCTAssertEqual(NSApp.effectiveAppearance.name, .darkAqua)
            XCTAssertEqual(changes, 1)
            XCTAssertEqual(NSColor.controlAccentColor.usingColorSpace(.sRGB)?.redComponent, 1)
            observation.invalidate()

            // Screens: the second is to the right of the primary and 120
            // lower at its top, so 1080 - (120 + 800) = 160 above its bottom.
            platform.screens.append(ScreenInfo(frame: CGRect(x: 1920, y: 120, width: 1280, height: 800),
                                               workArea: CGRect(x: 1920, y: 120, width: 1280, height: 760), scale: 2, isPrimary: false))
            XCTAssertEqual(NSScreen.screens.map(\.frame), [rect(0, 0, 1920, 1080), rect(1920, 160, 1280, 800)])
            XCTAssertEqual(NSScreen.screens.last?.visibleFrame, rect(1920, 200, 1280, 760))
            XCTAssertEqual(NSScreen.screens.last?.backingScaleFactor, 2)
        }
    }
}
