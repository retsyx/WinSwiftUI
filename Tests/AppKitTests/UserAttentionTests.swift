@testable import WSUAppKit
import WSUPlatform
import XCTest

/// `NSApplication.requestUserAttention(_:)` and
/// `cancelUserAttentionRequest(_:)`: the taskbar button of one of the app's
/// windows asks, as a Mac's Dock icon does, while the user works elsewhere.
/// The headless platform records what each window is asked to show.
final class UserAttentionTests: XCTestCase {
    /// A launched app with a shown window, the user gone to another program.
    @MainActor
    private func launchInBackground() -> (platform: HeadlessPlatform, window: NSWindow) {
        let platform = installHeadlessPlatform()
        platform.launch(delegate: NSApp._platformDelegate)
        let window = makeShownWindow()
        platform.userSwitchesToAnotherApplication()
        XCTAssertFalse(NSApp.isActive)
        return (platform, window)
    }

    func testAnActiveAppAsksNothing() {
        onMainActor {
            let platform = installHeadlessPlatform()
            platform.launch(delegate: NSApp._platformDelegate)
            let window = makeShownWindow()
            XCTAssertTrue(NSApp.isActive)
            XCTAssertEqual(NSApp.requestUserAttention(.informationalRequest), 0)
            XCTAssertEqual(NSApp.requestUserAttention(.criticalRequest), 0)
            XCTAssertTrue(window.headless.attentionRequests.isEmpty)
            NSApp.cancelUserAttentionRequest(0)
            XCTAssertTrue(window.headless.attentionRequests.isEmpty, "cancelling what was never asked does nothing")
        }
    }

    func testAnInformationalRequestStandsUntilItIsCancelled() {
        onMainActor {
            let (_, window) = launchInBackground()
            let request = NSApp.requestUserAttention(.informationalRequest)
            XCTAssertNotEqual(request, 0)
            XCTAssertEqual(window.headless.attention, .informational)
            XCTAssertFalse(NSApp.isActive, "asking activates nothing")
            XCTAssertFalse(window.headless.isActive)

            NSApp.cancelUserAttentionRequest(request + 100)
            XCTAssertEqual(window.headless.attention, .informational, "another number cancels nothing")
            NSApp.cancelUserAttentionRequest(request)
            XCTAssertNil(window.headless.attention)
            XCTAssertEqual(window.headless.attentionRequests, [.informational, nil])
            NSApp.cancelUserAttentionRequest(request)
            XCTAssertEqual(window.headless.attentionRequests.count, 2, "cancelling again does nothing")
        }
    }

    func testTheMostUrgentRequestThatStandsIsShown() {
        onMainActor {
            let (_, window) = launchInBackground()
            let first = NSApp.requestUserAttention(.informationalRequest)
            let second = NSApp.requestUserAttention(.informationalRequest)
            XCTAssertNotEqual(first, second)
            XCTAssertEqual(window.headless.attentionRequests, [.informational, .informational], "each one flashes once more")

            let critical = NSApp.requestUserAttention(.criticalRequest)
            XCTAssertEqual(window.headless.attention, .critical)
            _ = NSApp.requestUserAttention(.informationalRequest)
            XCTAssertEqual(window.headless.attentionRequests.count, 3, "a critical request already flashes")

            NSApp.cancelUserAttentionRequest(first)
            XCTAssertEqual(window.headless.attention, .critical, "a lesser one's going changes nothing")
            NSApp.cancelUserAttentionRequest(critical)
            XCTAssertEqual(window.headless.attention, .informational, "the critical one gone, the others stand")
            XCTAssertEqual(window.headless.attentionRequests.count, 4)
        }
    }

    func testTheAppsBecomingActiveEndsEveryRequest() {
        onMainActor {
            let (platform, window) = launchInBackground()
            let other = makeShownWindow()
            platform.userSwitchesToAnotherApplication()
            let request = NSApp.requestUserAttention(.criticalRequest)
            // The main window asks, which is the one shown last.
            XCTAssertTrue(NSApp.mainWindow === other)
            XCTAssertEqual(other.headless.attention, .critical)
            XCTAssertNil(window.headless.attention)

            // The user comes back by the other window: the one that asked stops.
            window.headless.userActivates()
            XCTAssertTrue(NSApp.isActive)
            XCTAssertNil(other.headless.attention)
            XCTAssertEqual(other.headless.attentionRequests, [.critical, nil])
            XCTAssertNil(window.headless.attention)

            // The request is over: cancelling it later takes nothing back,
            // and a new one has a new number.
            platform.userSwitchesToAnotherApplication()
            NSApp.cancelUserAttentionRequest(request)
            XCTAssertEqual(other.headless.attentionRequests.count, 2)
            XCTAssertEqual(window.headless.attentionRequests.count, 0)
            let next = NSApp.requestUserAttention(.informationalRequest)
            XCTAssertGreaterThan(next, request)
            XCTAssertEqual(window.headless.attention, .informational, "the window the user was last in asks")
            NSApp.cancelUserAttentionRequest(next)
        }
    }

    func testAMinimizedWindowAsksAndAnAppWithNoWindowShowsNothing() {
        onMainActor {
            let (platform, window) = launchInBackground()
            window.miniaturize(nil)
            platform.userSwitchesToAnotherApplication()
            let request = NSApp.requestUserAttention(.informationalRequest)
            XCTAssertEqual(window.headless.attention, .informational, "its taskbar button is still there")
            NSApp.cancelUserAttentionRequest(request)
            XCTAssertNil(window.headless.attention)

            window.close()
            let alone = NSApp.requestUserAttention(.criticalRequest)
            XCTAssertNotEqual(alone, 0, "the request is made, with nothing to show it")
            NSApp.cancelUserAttentionRequest(alone)
        }
    }
}
