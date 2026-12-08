@testable import WSUAppKit
import WSUPlatform
import XCTest

/// A window that cannot become key or main, as LAD's region overlay is.
private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Counts the presses that reach it.
private final class ClickView: NSView {
    var downs: [NSPoint] = []
    override func mouseDown(with event: NSEvent) { downs.append(convert(event.locationInWindow, from: nil)) }
}

/// Fills a rectangle of itself with red.
private final class SpotView: NSView {
    var spot = NSRect.zero
    override func draw(_ dirtyRect: NSRect) {
        NSColor.red.setFill()
        spot.fill()
    }
}

final class WindowTransparencyTests: XCTestCase {
    func testOpacityAndMouseSettingsReachThePlatformWindow() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            window.isReleasedWhenClosed = false
            let headless = window.headless
            XCTAssertTrue(headless.isOpaque)
            XCTAssertEqual(headless.pointerPassThrough, .none)
            XCTAssertFalse(window.ignoresMouseEvents)

            window.isOpaque = false
            XCTAssertFalse(headless.isOpaque)
            XCTAssertEqual(headless.pointerPassThrough, .transparent,
                           "a window that is not opaque lets the mouse through where it draws nothing")
            XCTAssertFalse(window.ignoresMouseEvents, "and still says it does not ignore mouse events")
            window.ignoresMouseEvents = false
            XCTAssertEqual(headless.pointerPassThrough, .none, "told so, it takes the mouse everywhere")
            window.ignoresMouseEvents = true
            XCTAssertEqual(headless.pointerPassThrough, .all)
            XCTAssertTrue(window.ignoresMouseEvents)
            window.isOpaque = true
            XCTAssertEqual(headless.pointerPassThrough, .all, "what the application said stays whatever the opacity")
            XCTAssertTrue(headless.activatesOnClick, "a titled window can become key, and a click activates it")

            // A window shown again after closing has a new platform window,
            // which is given all of it.
            window.isOpaque = false
            window.alphaValue = 0.5
            window.close()
            window.makeKeyAndOrderFront(nil)
            XCTAssertFalse(window.headless === headless)
            XCTAssertFalse(window.headless.isOpaque)
            XCTAssertEqual(window.headless.pointerPassThrough, .all)
            XCTAssertEqual(window.headless.opacity, 0.5)
        }
    }

    func testABorderlessWindowIsNotActivatedByAClick() {
        onMainActor {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(100, 200, 200, 100), styleMask: [.borderless], backing: .buffered,
                                  defer: false)
            XCTAssertFalse(window.canBecomeKey)
            XCTAssertFalse(window.headless.activatesOnClick, "a window that cannot become key")
            window.styleMask = [.borderless, .resizable]
            XCTAssertTrue(window.headless.activatesOnClick, "a resizable one can")
        }
    }

    /// LAD's region screenshot (Sources/LAD/PromptScreenshot.swift): a
    /// borderless child window over the document window, clear, taking the
    /// mouse everywhere, never key.
    func testARegionOverlayOverItsWindow() {
        onMainActor {
            installHeadlessPlatform()
            let document = makeShownWindow()
            XCTAssertTrue(document.isKeyWindow)
            let overlay = OverlayWindow(contentRect: document.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            overlay.isReleasedWhenClosed = false
            overlay.isOpaque = false
            overlay.backgroundColor = .clear
            overlay.hasShadow = false
            overlay.isRestorable = false
            overlay.isExcludedFromWindowsMenu = true
            overlay.animationBehavior = .none
            overlay.ignoresMouseEvents = false
            let view = ClickView(frame: NSRect(origin: .zero, size: document.frame.size))
            overlay.contentView = view
            document.addChildWindow(overlay, ordered: .above)
            // On a Mac adding a child to a window on screen orders the child
            // in; the shim's does not yet.
            overlay.orderFront(nil)
            overlay.displayIfNeeded()

            let headless = overlay.headless
            XCTAssertFalse(headless.isOpaque)
            XCTAssertEqual(headless.pointerPassThrough, .none)
            XCTAssertFalse(headless.activatesOnClick)
            XCTAssertTrue(headless.isVisible)
            XCTAssertEqual(overlay.frame, document.frame)
            XCTAssertTrue(document.isKeyWindow, "showing the overlay leaves the document window key")

            // The overlay draws nothing (its clear background included) and
            // still takes the mouse everywhere.
            let middle = CGPoint(x: 200, y: 150)
            XCTAssertTrue(headless.takesPointer(at: middle))
            headless.userPointerDown(at: middle)
            headless.userPointerUp(at: middle)
            XCTAssertEqual(view.downs, [NSPoint(x: 200, y: document.frame.height - 150)])
            XCTAssertTrue(document.isKeyWindow, "the click leaves the document window key")
            XCTAssertFalse(overlay.isKeyWindow)
            XCTAssertFalse(headless.isActive)
            let inside = NSPoint(x: document.frame.midX, y: document.frame.midY)
            XCTAssertEqual(NSWindow.windowNumber(at: inside, belowWindowWithWindowNumber: 0), overlay.windowNumber)

            document.removeChildWindow(overlay)
            overlay.orderOut(nil)
            overlay.close()
            XCTAssertTrue(headless.isClosed, "nothing of it is left")
            XCTAssertEqual(NSWindow.windowNumber(at: inside, belowWindowWithWindowNumber: 0), document.windowNumber)
        }
    }

    /// A window that is not opaque, never told about mouse events, lets them
    /// through where it draws nothing.
    func testAWindowThatIsNotOpaqueLetsTheMouseThroughWhereItDrawsNothing() {
        onMainActor {
            installHeadlessPlatform()
            let document = makeShownWindow()
            let overlay = OverlayWindow(contentRect: document.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            overlay.isReleasedWhenClosed = false
            overlay.isOpaque = false
            overlay.backgroundColor = .clear
            let view = ClickView(frame: NSRect(origin: .zero, size: document.frame.size))
            let spot = SpotView(frame: NSRect(origin: .zero, size: document.frame.size))
            spot.spot = NSRect(x: 10, y: 10, width: 50, height: 50)
            view.addSubview(spot)
            overlay.contentView = view
            document.addChildWindow(overlay, ordered: .above)
            overlay.orderFront(nil)
            overlay.displayIfNeeded()
            let headless = overlay.headless
            XCTAssertEqual(headless.pointerPassThrough, .transparent)

            // The red spot is 10 to 60 points from the bottom left; the
            // platform measures from the top left.
            let height = overlay.frame.height
            let onSpot = CGPoint(x: 30, y: height - 30), elsewhere = CGPoint(x: 200, y: 100)
            XCTAssertTrue(headless.takesPointer(at: onSpot))
            XCTAssertFalse(headless.takesPointer(at: elsewhere), "its clear background draws nothing")
            headless.userClick(at: elsewhere)
            XCTAssertEqual(view.downs, [], "a click there passes through")
            let onScreenElsewhere = NSPoint(x: overlay.frame.minX + 200, y: overlay.frame.maxY - 100)
            XCTAssertEqual(NSWindow.windowNumber(at: onScreenElsewhere, belowWindowWithWindowNumber: 0), document.windowNumber,
                           "the window behind is the one hit there")
            let onScreenSpot = NSPoint(x: overlay.frame.minX + 30, y: overlay.frame.minY + 30)
            XCTAssertEqual(NSWindow.windowNumber(at: onScreenSpot, belowWindowWithWindowNumber: 0), overlay.windowNumber)

            // A translucent background is drawn, and takes the mouse.
            overlay.backgroundColor = NSColor(white: 0, alpha: 0.2)
            overlay.displayIfNeeded()
            XCTAssertTrue(headless.takesPointer(at: elsewhere))
            overlay.close()
        }
    }
}
