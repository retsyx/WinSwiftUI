@testable import WSUAppKit
import Synchronization
import WSUPlatform
import XCTest

/// Records the application's activation.
private final class ActivationLog: NSObject, NSApplicationDelegate {
    var events: [String] = []
    func applicationWillBecomeActive(_ notification: Notification) { events.append("willBecomeActive(\(NSApp.isActive))") }
    func applicationDidBecomeActive(_ notification: Notification) { events.append("didBecomeActive(\(NSApp.isActive))") }
    func applicationWillResignActive(_ notification: Notification) { events.append("willResignActive(\(NSApp.isActive))") }
    func applicationDidResignActive(_ notification: Notification) { events.append("didResignActive(\(NSApp.isActive))") }
}

/// Seam revision 2, B13 to B15: the application's icon, badge and
/// activation; a view's drawing cached in a bitmap; a window's theme.
final class Revision2ApplicationTests: XCTestCase {
    // MARK: B13

    func testTheIconAndBadgeReachThePlatformOnceItHasStarted() {
        onMainActor {
            let platform = installHeadlessPlatform()
            NSApp.applicationIconImage = nil
            NSApp.dockTile.badgeLabel = nil
            let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }
            NSApp.applicationIconImage = icon
            NSApp.dockTile.badgeLabel = "2"
            XCTAssertNil(platform.applicationIcon, "the platform has not started")
            platform.launch(delegate: NSApp._platformDelegate)
            XCTAssertNotNil(platform.applicationIcon, "what was set before launch is given at launch")
            XCTAssertEqual(platform.badgeLabel, "2")

            let other = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { _ in true }
            NSApp.applicationIconImage = other
            XCTAssertEqual(platform.applicationIcon?.size, CGSize(width: 32, height: 32))
            NSApp.dockTile.showsApplicationBadge = false
            XCTAssertNil(platform.badgeLabel)
            NSApp.dockTile.showsApplicationBadge = true
            NSApp.dockTile.badgeLabel = ""
            XCTAssertNil(platform.badgeLabel, "an empty label is none")
            NSApp.applicationIconImage = nil
            XCTAssertNil(platform.applicationIcon, "back to the executable's own")
            NSApp.dockTile.badgeLabel = nil
        }
    }

    func testTheApplicationIsActiveAsThePlatformSays() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let log = ActivationLog()
            NSApp.delegate = log
            defer { NSApp.delegate = nil }
            platform.launch(delegate: NSApp._platformDelegate)
            let notifications = Mutex<[String]>([])
            let names = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification]
            let tokens = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: nil) { note in
                    notifications.withLock { $0.append(note.name.rawValue) }
                }
            }
            defer { tokens.forEach(NotificationCenter.default.removeObserver) }

            let window = makeShownWindow()
            XCTAssertTrue(NSApp.isActive)
            XCTAssertTrue(window.isKeyWindow)
            platform.userSwitchesToAnotherApplication()
            XCTAssertFalse(NSApp.isActive)
            XCTAssertFalse(window.isKeyWindow)
            window.headless.userActivates()
            XCTAssertEqual(log.events, ["willBecomeActive(false)", "didBecomeActive(true)",
                                        "willResignActive(true)", "didResignActive(false)",
                                        "willBecomeActive(false)", "didBecomeActive(true)"])
            XCTAssertEqual(notifications.withLock { $0 }, ["NSApplicationDidBecomeActiveNotification", "NSApplicationDidResignActiveNotification",
                                                           "NSApplicationDidBecomeActiveNotification"])
        }
    }

    // MARK: B14

    func testABitmapForCachingAViewsDisplayIsTheRectanglesSizeAtTheBackingScale() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let view = NSView(frame: rect(10, 10, 120, 40))
            window.contentView?.addSubview(view)
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            XCTAssertEqual(bitmap?.pixelsWide, 120)
            XCTAssertEqual(bitmap?.pixelsHigh, 40)
            XCTAssertEqual(bitmap?.size, NSSize(width: 120, height: 40))
            XCTAssertEqual(bitmap?.bitsPerSample, 8)
            XCTAssertTrue(bitmap?.hasAlpha ?? false)
            window.headless.simulateScaleChange(to: 2)
            XCTAssertEqual(view.bitmapImageRepForCachingDisplay(in: rect(0, 0, 10, 5))?.pixelsWide, 20)
            XCTAssertNil(view.bitmapImageRepForCachingDisplay(in: .zero))
        }
    }

    func testCachingAViewsDisplayRendersItsElement() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let view = NSView(frame: rect(10, 10, 120, 40))
            window.contentView?.addSubview(view)
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: bitmap)
            XCTAssertEqual(view.headless.renderImageCount, 1, "the platform rendered the view's element")
            // The headless platform renders no pixels: the bitmap is cleared.
            XCTAssertEqual(bitmap.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        }
    }

    /// The geometry, with a rendering of known pixels: a 4 by 4 point
    /// element, red in its top-left quarter and blue elsewhere.
    func testTheRenderingsPartInTheRectangleFillsTheBitmap() {
        onMainActor {
            var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
            for y in 0..<4 {
                for x in 0..<4 {
                    let offset = (y * 4 + x) * 4
                    // B, G, R, A.
                    if x < 2, y < 2 { pixels[offset + 2] = 255 } else { pixels[offset] = 255 }
                    pixels[offset + 3] = 255
                }
            }
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            let image = CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info,
                                provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                                shouldInterpolate: false, intent: .defaultIntent)!
            let whole = NSBitmapImageRep(_premultipliedWidth: 4, height: 4)
            NSView._draw(image, ofElementSized: CGSize(width: 4, height: 4), area: CGRect(x: 0, y: 0, width: 4, height: 4), into: whole)
            XCTAssertEqual(whole.colorAt(x: 0, y: 0)?.redComponent, 1, "the bitmap's top-left is the element's")
            XCTAssertEqual(whole.colorAt(x: 3, y: 3)?.blueComponent, 1)
            XCTAssertEqual(whole.colorAt(x: 1, y: 2)?.blueComponent, 1)

            let corner = NSBitmapImageRep(_premultipliedWidth: 4, height: 4)
            NSView._draw(image, ofElementSized: CGSize(width: 4, height: 4), area: CGRect(x: 0, y: 0, width: 2, height: 2), into: corner)
            XCTAssertEqual(corner.colorAt(x: 3, y: 3)?.redComponent, 1, "the top-left quarter, scaled to fill")

            let bottom = NSBitmapImageRep(_premultipliedWidth: 2, height: 2)
            NSView._draw(image, ofElementSized: CGSize(width: 4, height: 4), area: CGRect(x: 0, y: 2, width: 2, height: 2), into: bottom)
            XCTAssertEqual(bottom.colorAt(x: 0, y: 0)?.blueComponent, 1, "the bottom-left quarter")
            XCTAssertEqual(bottom.colorAt(x: 0, y: 0)?.redComponent, 0)
        }
    }

    // MARK: B15

    func testAWindowsAppearanceIsItsPlatformWindowsTheme() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            XCTAssertEqual(window.headless.theme, .system)
            window.appearance = NSAppearance(named: .darkAqua)
            XCTAssertEqual(window.headless.theme, .dark)
            window.appearance = NSAppearance(named: .aqua)
            XCTAssertEqual(window.headless.theme, .light)
            window.appearance = nil
            XCTAssertEqual(window.headless.theme, .system, "the application's theme")

            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.close()
            window.makeKeyAndOrderFront(nil)
            XCTAssertEqual(window.headless.theme, .dark, "a new platform window takes the window's theme")
        }
    }
}
