@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records the delegate calls a window makes, in order.
private final class WindowLog: NSObject, NSWindowDelegate {
    var events: [String] = []
    var allowsClose = true

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        events.append("shouldClose")
        return allowsClose
    }

    func windowWillClose(_ notification: Notification) { events.append("willClose") }
    func windowDidResize(_ notification: Notification) { events.append("didResize") }
    func windowDidMove(_ notification: Notification) { events.append("didMove") }
    func windowDidBecomeKey(_ notification: Notification) { events.append("didBecomeKey") }
    func windowDidResignKey(_ notification: Notification) { events.append("didResignKey") }
    func windowDidBecomeMain(_ notification: Notification) { events.append("didBecomeMain") }
    func windowDidResignMain(_ notification: Notification) { events.append("didResignMain") }
    func windowWillMiniaturize(_ notification: Notification) { events.append("willMiniaturize") }
    func windowDidMiniaturize(_ notification: Notification) { events.append("didMiniaturize") }
    func windowDidDeminiaturize(_ notification: Notification) { events.append("didDeminiaturize") }
    func windowDidChangeOcclusionState(_ notification: Notification) { events.append("didChangeOcclusionState") }
    func windowDidChangeBackingProperties(_ notification: Notification) { events.append("didChangeBackingProperties") }
}

/// Records the window notifications posted for one window, in order.
private final class NotificationLog {
    var names: [String] = []
    private var tokens: [NSObjectProtocol] = []

    init(window: NSWindow) {
        let watched: [NSNotification.Name] = [
            NSWindow.willCloseNotification, NSWindow.didResizeNotification, NSWindow.didMoveNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.didResignMainNotification, NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        for name in watched {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] note in
                self?.names.append(note.name.rawValue.replacingOccurrences(of: "NSWindow", with: "")
                    .replacingOccurrences(of: "Notification", with: ""))
            })
        }
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

final class WindowRuntimeTests: XCTestCase {
    // MARK: Geometry

    /// The conversion between AppKit's screen coordinates and the platform's,
    /// tested on its own: a 1920 by 1080 primary screen.
    func testScreenCoordinateConversion() {
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        // A 400 by 332 rectangle whose bottom-left corner is 200 above the
        // screen's bottom: its top is at 1080 - 200 - 332 = 548 from the top.
        let appKit = NSRect(x: 100, y: 200, width: 400, height: 332)
        let platform = _NSGeometry.platformScreenRect(appKit, primary: primary)
        XCTAssertEqual(platform, CGRect(x: 100, y: 548, width: 400, height: 332))
        XCTAssertEqual(_NSGeometry.appKitScreenRect(platform, primary: primary), appKit)

        XCTAssertEqual(_NSGeometry.platformScreenPoint(NSPoint(x: 10, y: 0), primary: primary), CGPoint(x: 10, y: 1080))
        XCTAssertEqual(_NSGeometry.appKitScreenPoint(CGPoint(x: 10, y: 1080), primary: primary), NSPoint(x: 10, y: 0))

        // A window's content area: 300 tall, y measured from the top by the
        // platform and from the bottom by AppKit.
        let area = rect(0, 0, 400, 300)
        XCTAssertEqual(_NSGeometry.windowPoint(fromContent: CGPoint(x: 5, y: 20), contentArea: area), NSPoint(x: 5, y: 280))
        XCTAssertEqual(_NSGeometry.contentPoint(fromWindow: NSPoint(x: 5, y: 280), contentArea: area), CGPoint(x: 5, y: 20))
        // Inside a 2-point border: the content area starts 2 points in.
        let bordered = rect(2, 2, 400, 300)
        XCTAssertEqual(_NSGeometry.windowPoint(fromContent: CGPoint(x: 5, y: 20), contentArea: bordered), NSPoint(x: 7, y: 282))
        XCTAssertEqual(_NSGeometry.contentPoint(fromWindow: NSPoint(x: 7, y: 282), contentArea: bordered), CGPoint(x: 5, y: 20))
    }

    func testFrameContentSizeAndTitleReachThePlatform() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
            let headless = window.headless
            XCTAssertEqual(platform.windows.count, 1)
            XCTAssertEqual(headless.style, [.titled, .resizable])

            // The headless title bar is 32 points, above the content.
            XCTAssertEqual(window.frame, rect(100, 200, 400, 332))
            XCTAssertEqual(window.contentLayoutRect, rect(0, 0, 400, 300))
            XCTAssertEqual(headless.contentSize, CGSize(width: 400, height: 300))
            // 1080 - (200 + 332) = 548 from the top of the screen.
            XCTAssertEqual(headless.frame, CGRect(x: 100, y: 548, width: 400, height: 332))
            XCTAssertEqual(NSWindow.frameRect(forContentRect: rect(0, 0, 10, 10), styleMask: [.titled]), rect(0, 0, 10, 42))
            XCTAssertEqual(NSWindow.contentRect(forFrameRect: rect(0, 0, 10, 42), styleMask: [.titled]), rect(0, 0, 10, 10))

            window.title = "Design"
            XCTAssertEqual(headless.title, "Design")
            window.isDocumentEdited = true
            XCTAssertTrue(headless.isDocumentEdited)
            window.alphaValue = 0.5
            XCTAssertEqual(headless.opacity, 0.5)
            window.level = .floating
            XCTAssertTrue(headless.isAlwaysOnTop)
            window.contentMinSize = NSSize(width: 200, height: 150)
            XCTAssertEqual(headless.minimumContentSize, CGSize(width: 200, height: 150))

            // Setting the content size keeps the top-left corner in place.
            window.setContentSize(NSSize(width: 500, height: 400))
            XCTAssertEqual(headless.contentSize, CGSize(width: 500, height: 400))
            XCTAssertEqual(headless.frame.origin, CGPoint(x: 100, y: 548))
            XCTAssertEqual(window.frame, rect(100, 100, 500, 432))
            XCTAssertEqual(window.contentView?.frame, rect(0, 0, 500, 400))

            window.setFrameOrigin(NSPoint(x: 0, y: 0))
            XCTAssertEqual(headless.frame.origin, CGPoint(x: 0, y: 1080 - 432))
        }
    }

    func testWindowFollowsThePlatformWindow() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let headless = window.headless

            // The user drags the window so that its top-left corner is at (10, 20).
            headless.userMoves(to: CGPoint(x: 10, y: 20))
            XCTAssertEqual(window.frame, rect(10, 1080 - 20 - 332, 400, 332))

            // The user drags the bottom-right corner out. The top-left stays.
            headless.userResizes(to: CGSize(width: 600, height: 500))
            XCTAssertEqual(window.frame, rect(10, 1080 - 20 - 532, 600, 532))
            XCTAssertEqual(window.contentView?.frame, rect(0, 0, 600, 500))

            // Screen and window coordinates, both ways.
            let onScreen = window.convertPoint(toScreen: NSPoint(x: 5, y: 6))
            XCTAssertEqual(onScreen, NSPoint(x: 15, y: 1080 - 20 - 532 + 6))
            XCTAssertEqual(window.convertPoint(fromScreen: onScreen), NSPoint(x: 5, y: 6))
            XCTAssertTrue(window.screen === NSScreen.screens.first)
            XCTAssertEqual(NSScreen.screens.first?.frame, rect(0, 0, 1920, 1080))
            // The headless task bar takes the bottom 40 points.
            XCTAssertEqual(NSScreen.main?.visibleFrame, rect(0, 40, 1920, 1040))

            headless.simulateScaleChange(to: 2)
            XCTAssertEqual(window.backingScaleFactor, 2)
        }
    }

    /// A titled window placed on screen, or resized by `setFrame`, is kept
    /// on its screen: its top edge on it, and the height of a resizable one
    /// no more than the screen's.
    func testATitledWindowIsKeptOnItsScreen() {
        onMainActor {
            let platform = installHeadlessPlatform()
            func window(_ style: NSWindow.StyleMask, _ frame: NSRect) -> NSWindow {
                let window = NSWindow(contentRect: rect(0, 0, 400, 300), styleMask: style, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.setFrameOrigin(NSPoint(x: 100, y: 200))
                window.setFrame(frame, display: false)
                return window
            }
            // The headless screen, 1920 by 1080 with a task bar of 40 at the
            // bottom: a frame may be as tall as the screen, over the task bar.
            XCTAssertEqual(window([.titled, .resizable], rect(-50, -900, 3000, 2500)).frame, rect(-50, 0, 3000, 1080))
            XCTAssertEqual(window([.titled, .resizable], rect(100, 600, 500, 700)).frame, rect(100, 380, 500, 700))
            XCTAssertEqual(window([.titled, .resizable], rect(100, -650, 500, 680)).frame, rect(100, 68 - 680, 500, 680))
            XCTAssertEqual(window([.titled], rect(100, -900, 500, 2500)).frame, rect(100, 1080 - 2500, 500, 2500),
                           "A window that is not resizable keeps its size.")
            XCTAssertEqual(window([.borderless, .resizable], rect(100, -900, 500, 2500)).frame, rect(100, -900, 500, 2500))
            XCTAssertEqual(window([.titled, .resizable], rect(100, -5000, 500, 2500)).frame, rect(100, -5000, 500, 2500),
                           "A frame off every screen is left there.")

            // A move alone is constrained when the window is shown.
            let moved = window([.titled, .resizable], rect(100, 200, 500, 400))
            moved.setFrameOrigin(NSPoint(x: 100, y: 900))
            XCTAssertEqual(moved.frame, rect(100, 900, 500, 400))
            moved.orderFront(nil)
            XCTAssertEqual(moved.frame, rect(100, 680, 500, 400))
            XCTAssertEqual(moved.headless.frame, CGRect(x: 100, y: 0, width: 500, height: 400))
            moved.close()

            // The minimum of the window's size goes before the screen's.
            let tall = window([.titled, .resizable], rect(100, 200, 500, 400))
            tall.minSize = NSSize(width: 100, height: 1200)
            tall.setFrame(rect(100, -300, 500, 1500), display: false)
            XCTAssertEqual(tall.frame, rect(100, -120, 500, 1200))

            // The bar at the top of a screen, as the menu bar on a Mac.
            platform.screens = [ScreenInfo(frame: CGRect(x: 0, y: 0, width: 1000, height: 600),
                                           workArea: CGRect(x: 0, y: 30, width: 1000, height: 570), scale: 1, isPrimary: true)]
            XCTAssertEqual(window([.titled, .resizable], rect(10, -100, 300, 900)).frame, rect(10, 0, 300, 570))
        }
    }

    /// A subclass decides what its windows are constrained to.
    func testASubclassConstrainsItsWindowsOtherwise() {
        final class FreeWindow: NSWindow {
            var asked: [NSScreen?] = []
            override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
                asked.append(screen)
                return frameRect
            }
        }
        onMainActor {
            installHeadlessPlatform()
            let window = FreeWindow(contentRect: rect(100, 100, 400, 300), styleMask: [.titled, .resizable], backing: .buffered,
                                    defer: false)
            window.isReleasedWhenClosed = false
            window.setFrame(rect(100, -900, 500, 2500), display: true)
            XCTAssertEqual(window.asked, [NSScreen.screens.first])
            window.makeKeyAndOrderFront(nil)
            XCTAssertEqual(window.frame, rect(100, -900, 500, 2500))
            XCTAssertEqual(window.asked.count, 2)
            window.close()
        }
    }

    /// A rectangle aligned to the backing store's pixels: whole points at a
    /// scale of 1, half points at 2, by the options Foundation's
    /// `NSIntegralRectWithOptions` takes.
    func testBackingAlignedRectsFallOnPixels() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let view = NSView(frame: rect(0, 0, 100, 100))
            window.contentView?.addSubview(view)
            let loose = rect(0.3, 0.6, 10.4, 5.2)
            XCTAssertEqual(window.backingAlignedRect(loose, options: .alignAllEdgesNearest), rect(0, 1, 11, 5))
            XCTAssertEqual(view.backingAlignedRect(loose, options: .alignAllEdgesNearest), rect(0, 1, 11, 5))
            XCTAssertEqual(window.backingAlignedRect(loose, options: .alignAllEdgesOutward), rect(0, 0, 11, 6))
            XCTAssertEqual(window.backingAlignedRect(loose, options: .alignAllEdgesInward), rect(1, 1, 9, 4))
            XCTAssertEqual(NSScreen.screens.first?.backingAlignedRect(loose, options: .alignAllEdgesNearest), rect(0, 1, 11, 5))

            window.headless.simulateScaleChange(to: 2)
            XCTAssertEqual(window.backingAlignedRect(loose, options: .alignAllEdgesNearest), rect(0.5, 0.5, 10, 5.5))
            XCTAssertEqual(view.backingAlignedRect(loose, options: .alignAllEdgesNearest), rect(0.5, 0.5, 10, 5.5))
        }
    }

    // MARK: Delegate calls and notifications

    func testDelegateCallsAndNotificationsInOrder() {
        onMainActor {
            let platform = installHeadlessPlatform()
            // Launched, so that the platform reports the application's activation.
            platform.launch(delegate: NSApp._platformDelegate)
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .closable, .resizable],
                                  backing: .buffered, defer: false)
            let log = WindowLog()
            window.delegate = log
            let notifications = NotificationLog(window: window)
            var visibility: [Bool] = []
            let observation = window.observe(\.isVisible) { window, _ in visibility.append(window.isVisible) }
            let headless = window.headless

            // Show and make key.
            XCTAssertFalse(window.isVisible)
            window.makeKeyAndOrderFront(nil)
            XCTAssertEqual(log.events, ["didChangeOcclusionState", "didBecomeKey", "didBecomeMain"])
            XCTAssertEqual(notifications.names, ["DidBecomeKey", "DidBecomeMain"])
            XCTAssertEqual(visibility, [true], "isVisible announces its change")
            XCTAssertTrue(window.isVisible && window.isKeyWindow && window.isMainWindow)
            XCTAssertTrue(window.occlusionState.contains(.visible))
            XCTAssertTrue(NSApp.keyWindow === window && NSApp.mainWindow === window)
            XCTAssertTrue(NSApp.isActive)

            // The user resizes: a resize, not a move, though the origin changed.
            log.events = []
            notifications.names = []
            headless.userResizes(to: CGSize(width: 500, height: 350))
            XCTAssertEqual(log.events, ["didResize"])
            XCTAssertEqual(notifications.names, ["DidResize"])

            // The user moves.
            log.events = []
            headless.userMoves(to: CGPoint(x: 50, y: 60))
            XCTAssertEqual(log.events, ["didMove"])

            // A programmatic frame change: the resize is announced before the move.
            log.events = []
            window.setFrame(rect(0, 0, 300, 232), display: true)
            XCTAssertEqual(log.events, ["didResize", "didMove"])

            // Close refused, by the user and by performClose.
            log.events = []
            notifications.names = []
            log.allowsClose = false
            XCTAssertFalse(headless.userCloses())
            window.performClose(nil)
            XCTAssertEqual(log.events, ["shouldClose", "shouldClose"])
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(notifications.names, [])

            // Close accepted.
            log.events = []
            log.allowsClose = true
            XCTAssertTrue(headless.userCloses())
            XCTAssertEqual(log.events, ["shouldClose", "willClose", "didResignKey", "didResignMain", "didChangeOcclusionState"])
            XCTAssertEqual(notifications.names, ["WillClose", "DidResignKey", "DidResignMain"])
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(visibility, [true, false])
            XCTAssertNil(NSApp.keyWindow)
            XCTAssertTrue(platform.windows.isEmpty)

            // The platform says the application is no longer active.
            XCTAssertFalse(NSApp.isActive)
            observation.invalidate()
        }
    }

    func testCloseDoesNotAskAndAClosedWindowCanBeShownAgain() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let log = WindowLog()
            log.allowsClose = false
            window.delegate = log
            window.isReleasedWhenClosed = false
            let view = NSView(frame: rect(10, 20, 100, 50))
            window.contentView?.addSubview(view)

            window.close()
            XCTAssertEqual(log.events, ["willClose", "didResignKey", "didResignMain", "didChangeOcclusionState"])
            XCTAssertFalse(window.isVisible)
            XCTAssertTrue(platform.windows.isEmpty)
            window.close()
            XCTAssertEqual(log.events.count, 4, "closing a closed window does nothing")

            // AppKit's windows can be reopened; the platform's cannot, so the
            // window gets a new one and its views move into it.
            window.title = "Again"
            window.makeKeyAndOrderFront(nil)
            XCTAssertEqual(platform.windows.count, 1)
            XCTAssertTrue(window.isVisible && window.isKeyWindow)
            XCTAssertEqual(window.headless.title, "Again")
            XCTAssertEqual(window.headless.frame, CGRect(x: 100, y: 548, width: 400, height: 332))
            XCTAssertTrue(view.headless.headlessWindow === window.headless)
            XCTAssertEqual(view.headless.frame, CGRect(x: 10, y: 230, width: 100, height: 50))
        }
    }

    func testMiniaturizeAndZoom() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let log = WindowLog()
            window.delegate = log

            window.miniaturize(nil)
            XCTAssertEqual(log.events, ["willMiniaturize", "didResignKey", "didResignMain", "didChangeOcclusionState", "didMiniaturize"])
            XCTAssertTrue(window.isMiniaturized)
            XCTAssertFalse(window.isVisible, "a miniaturized window is not on screen")

            log.events = []
            window.deminiaturize(nil)
            XCTAssertFalse(window.isMiniaturized)
            XCTAssertTrue(window.isVisible)
            XCTAssertTrue(log.events.contains("didDeminiaturize"))
            // Version 4 (W3): the platform's restore does not activate; the
            // window asks, and comes back key, as on a Mac.
            XCTAssertTrue(window.isKeyWindow)
            XCTAssertTrue(log.events.firstIndex(of: "didDeminiaturize")! < log.events.firstIndex(of: "didBecomeKey")!)

            // The user minimizes: "will" comes late, but before "did".
            log.events = []
            window.headless.userMinimizes()
            XCTAssertTrue(log.events.firstIndex(of: "willMiniaturize")! < log.events.firstIndex(of: "didMiniaturize")!)
            window.headless.userRestores()

            XCTAssertFalse(window.isZoomed)
            window.zoom(nil)
            XCTAssertTrue(window.isZoomed)
            // The work area of the 1920 by 1080 screen, less the title bar.
            XCTAssertEqual(window.frame, rect(0, 40, 1920, 1040))
            window.performZoom(nil)
            XCTAssertFalse(window.isZoomed)
            XCTAssertEqual(window.frame, rect(100, 200, 400, 332))
        }
    }

    func testKeyAndMainFollowActivation() {
        onMainActor {
            let platform = installHeadlessPlatform()
            platform.launch(delegate: NSApp._platformDelegate)
            let document = makeShownWindow()
            let panel = NSPanel(contentRect: rect(0, 0, 200, 100), styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
            XCTAssertTrue(NSApp.windows.contains { $0 === document } && NSApp.windows.contains { $0 === panel })

            // A panel becomes key and leaves the document window main.
            panel.makeKeyAndOrderFront(nil)
            XCTAssertTrue(panel.isKeyWindow)
            XCTAssertFalse(document.isKeyWindow)
            XCTAssertTrue(document.isMainWindow)
            XCTAssertFalse(panel.isMainWindow)
            XCTAssertTrue(NSApp.keyWindow === panel && NSApp.mainWindow === document)
            platform.runPostedWork()
            XCTAssertTrue(NSApp.isActive, "moving between the application's own windows does not deactivate it")

            document.headless.userActivates()
            XCTAssertTrue(document.isKeyWindow)
            XCTAssertFalse(panel.isKeyWindow)

            // Ordering out a key window resigns key.
            document.orderOut(nil)
            XCTAssertFalse(document.isVisible || document.isKeyWindow || document.isMainWindow)
        }
    }

    func testChildWindowsAndStandardButtons() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let child = NSPanel(contentRect: rect(0, 0, 100, 100), styleMask: [.titled], backing: .buffered, defer: true)
            window.addChildWindow(child, ordered: .above)
            XCTAssertTrue(child.parent === window)
            XCTAssertTrue(child.headless.owner === window.headless)
            XCTAssertEqual(window.childWindows?.count, 1)
            // Added to a window on screen, the child is ordered in, and not made key.
            XCTAssertTrue(child.isVisible)
            XCTAssertFalse(child.isKeyWindow)
            XCTAssertTrue(window.isKeyWindow)
            window.removeChildWindow(child)
            XCTAssertNil(child.parent)
            XCTAssertNil(child.headless.owner)
            // A window not on screen orders no child in.
            let hidden = NSWindow(contentRect: rect(0, 0, 100, 100), styleMask: [.titled], backing: .buffered, defer: true)
            let attached = NSPanel(contentRect: rect(0, 0, 50, 50), styleMask: [.titled], backing: .buffered, defer: true)
            hidden.addChildWindow(attached, ordered: .above)
            XCTAssertFalse(attached.isVisible)

            // The title bar's buttons are objects in AppKit's arrangement:
            // button, title bar view, container, frame view.
            let close = window.standardWindowButton(.closeButton)
            let miniaturize = window.standardWindowButton(.miniaturizeButton)
            XCTAssertNotNil(close)
            XCTAssertTrue(close?.superview?.superview?.superview === window.contentView?.superview)
            XCTAssertEqual((miniaturize?.frame.minX ?? 0) - (close?.frame.minX ?? 0), 20)
            close?.isHidden = true
            close?.setFrameOrigin(NSPoint(x: 40, y: 4))
            // They own no elements: the platform draws the title bar. Beside
            // the content view's element the root has only the canvas the
            // window's background is drawn on, since the window was displayed
            // as it was ordered in.
            XCTAssertNil(close?._platformElement)
            XCTAssertEqual(window.headless.rootElement.children.filter { !($0 is HeadlessCanvasElement) }.count, 1,
                           "only the content view's element")

            let borderless = NSWindow(contentRect: rect(0, 0, 50, 50), styleMask: [], backing: .buffered, defer: true)
            XCTAssertNil(borderless.standardWindowButton(.closeButton))
            XCTAssertEqual(borderless.frame, rect(0, 0, 50, 50), "no title bar")
        }
    }
}
