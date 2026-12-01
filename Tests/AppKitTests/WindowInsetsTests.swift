@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A view that records where its mouse-downs were, in its own coordinates.
private final class PressRecorder: NSView {
    var presses: [NSPoint] = []
    override func mouseDown(with event: NSEvent) { presses.append(convert(event.locationInWindow, from: nil)) }
}

/// Records the window's resizes and moves.
private final class FrameLog: NSObject, NSWindowDelegate {
    var events: [String] = []
    func windowDidResize(_ notification: Notification) { events.append("didResize") }
    func windowDidMove(_ notification: Notification) { events.append("didMove") }
}

/// Seam revision 2, A2: a window's content inside its frame. The frame is the
/// content area grown by the platform's insets: the title bar and menu bar
/// above it, a border at the sides and bottom. The headless platform here has
/// a 32-point title bar, a 40-point menu bar and a 2-point border, so a
/// titled window with a menu bar has insets (top 72, sides and bottom 2).
final class WindowInsetsTests: XCTestCase {
    @MainActor
    private func setUpPlatform() -> HeadlessPlatform {
        let platform = installHeadlessPlatform()
        NSApplication.shared._resetMenusAndPanels()
        platform.menuBarHeight = 40
        platform.windowBorderWidth = 2
        return platform
    }

    @MainActor
    private func mainMenu() -> NSMenu {
        let main = NSMenu(title: "Main")
        let item = main.addItem(withTitle: "File", action: nil, keyEquivalent: "")
        item.submenu = NSMenu(title: "File")
        return main
    }

    func testTheFrameIsTheContentRectangleGrownByTheInsetsMenuBarIncluded() {
        onMainActor {
            let platform = setUpPlatform()
            NSApp.mainMenu = mainMenu()
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
            let headless = window.headless
            XCTAssertNotNil(headless.menuBar)
            XCTAssertEqual(headless.contentInsets, PlatformInsets(top: 72, leading: 2, bottom: 2, trailing: 2))
            // The content rectangle stays where it was asked for: the frame
            // starts 2 points left of and below it, and is 4 wider and 74 taller.
            XCTAssertEqual(window.frame, rect(98, 198, 404, 374))
            XCTAssertEqual(headless.contentSize, CGSize(width: 400, height: 300))
            XCTAssertEqual(window.contentRect(forFrameRect: window.frame), rect(100, 200, 400, 300))
            XCTAssertEqual(window.frameRect(forContentRect: rect(100, 200, 400, 300)), window.frame)
            XCTAssertEqual(window.contentLayoutRect, rect(2, 2, 400, 300))
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 400, 300))
            XCTAssertEqual(window.contentView?.headless.frame, CGRect(x: 0, y: 0, width: 400, height: 300),
                           "the content view's element fills the root element")
            // The platform's frame: 1080 - (198 + 374) = 508 from the top of the screen.
            XCTAssertEqual(headless.frame, CGRect(x: 98, y: 508, width: 404, height: 374))
            XCTAssertEqual(platform.windows.count, 1, "no probe window is made")

            // The class forms count the main menu's bar for an ordinary
            // window, and not for a panel.
            XCTAssertEqual(NSWindow.frameRect(forContentRect: rect(0, 0, 10, 10), styleMask: [.titled]),
                           rect(-2, -2, 14, 84))
            XCTAssertEqual(NSWindow.contentRect(forFrameRect: rect(-2, -2, 14, 84), styleMask: [.titled]),
                           rect(0, 0, 10, 10))
            XCTAssertEqual(NSPanel.frameRect(forContentRect: rect(0, 0, 10, 10), styleMask: [.titled]),
                           rect(-2, -2, 14, 44))
            XCTAssertEqual(NSWindow.frameRect(forContentRect: rect(0, 0, 10, 10), styleMask: []), rect(0, 0, 10, 10),
                           "a borderless window has no insets")
            NSApp.mainMenu = nil
            XCTAssertEqual(NSWindow.frameRect(forContentRect: rect(0, 0, 10, 10), styleMask: [.titled]),
                           rect(-2, -2, 14, 44), "no main menu, no menu bar")
            // Removing the main menu shrinks the frame and keeps the content.
            XCTAssertNil(headless.menuBar)
            XCTAssertEqual(window.frame, rect(98, 238, 404, 334))
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 400, 300))
        }
    }

    func testAMenuBarGivenLaterGrowsTheFrameAndKeepsTheContentSize() {
        onMainActor {
            let platform = setUpPlatform()
            // A SwiftUI window: its own menu bar, given after it is made.
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
            window.makeKeyAndOrderFront(nil)
            let log = FrameLog()
            window.delegate = log
            XCTAssertEqual(window.frame, rect(98, 198, 404, 334))
            window._menuBar = platform.makeMenu(title: "Bar")
            // The platform grew the frame downward and kept its top-left corner
            // and the content size; AppKit read the frame again.
            XCTAssertEqual(window.headless.contentSize, CGSize(width: 400, height: 300))
            XCTAssertEqual(window.frame, rect(98, 158, 404, 374))
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 400, 300))
            XCTAssertEqual(log.events, ["didResize"], "the frame grew; its top-left corner stayed")

            // What was LAD's 40 points: a frame set from AppKit's own record
            // keeps the content where it is, since the record is the platform's.
            window.setFrameOrigin(NSPoint(x: 0, y: 0))
            XCTAssertEqual(window.headless.contentSize, CGSize(width: 400, height: 300))
            window.setContentSize(NSSize(width: 500, height: 400))
            XCTAssertEqual(window.headless.contentSize, CGSize(width: 500, height: 400))
            XCTAssertEqual(window.frame.size, NSSize(width: 504, height: 474))
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 500, 400))

            window._menuBar = nil
            XCTAssertEqual(window.headless.contentSize, CGSize(width: 500, height: 400))
            XCTAssertEqual(window.frame.size, NSSize(width: 504, height: 434))
        }
    }

    func testAMaximizedWindowKeepsItsFrameAndItsContentShrinks() {
        onMainActor {
            let platform = setUpPlatform()
            let window = NSWindow(contentRect: rect(100, 200, 400, 300), styleMask: [.titled, .resizable],
                                  backing: .buffered, defer: false)
            window.makeKeyAndOrderFront(nil)
            window.zoom(nil)
            XCTAssertTrue(window.isZoomed)
            let frame = window.frame
            // The work area is 1920 by 1040, less the title bar and border.
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 1916, 1040 - 34))
            window._menuBar = platform.makeMenu(title: "Bar")
            XCTAssertEqual(window.frame, frame)
            XCTAssertEqual(window.headless.contentSize, CGSize(width: 1916, height: 1040 - 74))
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 1916, 1040 - 74))
            XCTAssertEqual(window.contentView?.headless.frame, CGRect(x: 0, y: 0, width: 1916, height: 1040 - 74))
        }
    }

    func testPointsAndScreenCoordinatesAccountForTheInsets() {
        onMainActor {
            let platform = setUpPlatform()
            NSApp.mainMenu = mainMenu()
            let window = makeShownWindow()
            let view = PressRecorder(frame: rect(10, 20, 100, 50))
            window.contentView?.addSubview(view)

            // The view's bottom-left corner on screen is where the platform
            // has the content area, moved by the view's place in it.
            let primary = _NSGeometry.primaryScreenFrame(platform.screens)
            let contentTopLeft = _NSGeometry.appKitScreenPoint(window.headless.contentOriginOnScreen, primary: primary)
            XCTAssertEqual(contentTopLeft, NSPoint(x: 100, y: 500), "the content rectangle asked for: (100, 200, 400, 300)")
            let viewOrigin = window.convertPoint(toScreen: view.convert(NSPoint.zero, to: nil))
            XCTAssertEqual(viewOrigin, NSPoint(x: 110, y: 220))
            XCTAssertEqual(window.convertToScreen(view.convert(view.bounds, to: nil)), rect(110, 220, 100, 50))
            XCTAssertEqual(window.convertPoint(fromScreen: NSPoint(x: 110, y: 220)), view.convert(NSPoint.zero, to: nil))

            // A press in the content area reaches the view at the right place:
            // 30 points below the content's top is 270 above its bottom.
            window.headless.userClick(at: CGPoint(x: 15, y: 255))
            XCTAssertEqual(view.presses, [NSPoint(x: 5, y: 25)])
            XCTAssertEqual(view.headless.frame, CGRect(x: 10, y: 230, width: 100, height: 50))
        }
    }

    func testAClosedWindowShownAgainKeepsItsFrameAndContentSize() {
        onMainActor {
            _ = setUpPlatform()
            NSApp.mainMenu = mainMenu()
            let window = makeShownWindow()
            let frame = window.frame
            window.isReleasedWhenClosed = false
            window.close()
            XCTAssertEqual(window.contentRect(forFrameRect: frame), rect(100, 200, 400, 300),
                           "a closed window has its style's insets with the menu bar it would show")
            window.makeKeyAndOrderFront(nil)
            XCTAssertEqual(window.frame, frame)
            XCTAssertEqual(window.headless.contentSize, CGSize(width: 400, height: 300))
            XCTAssertEqual(window.contentView?.frame, rect(2, 2, 400, 300))
        }
    }

    func testTheSmallestFrameIsTheSmallestContentGrownByTheInsets() {
        onMainActor {
            _ = setUpPlatform()
            NSApp.mainMenu = mainMenu()
            let window = makeShownWindow()
            window.minSize = NSSize(width: 204, height: 174)
            XCTAssertEqual(window.headless.minimumContentSize, CGSize(width: 200, height: 100))
            NSApp.mainMenu = nil
            XCTAssertEqual(window.headless.minimumContentSize, CGSize(width: 200, height: 140),
                           "without the menu bar, more of the frame is content")
        }
    }

    func testChangingTheStyleMovesTheMenuBar() {
        onMainActor {
            _ = setUpPlatform()
            NSApp.mainMenu = mainMenu()
            let window = makeShownWindow()
            XCTAssertNotNil(window.headless.menuBar)
            window.styleMask = []
            XCTAssertNil(window.headless.menuBar, "a borderless window shows no menu bar")
            XCTAssertEqual(window.headless.contentInsets, .zero)
            XCTAssertEqual(window.contentView?.frame, NSRect(origin: .zero, size: window.frame.size))
            XCTAssertEqual(window.contentView?.frame.size, window.headless.contentSize)
        }
    }
}
