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
            // A view that draws nothing leaves the bitmap clear.
            XCTAssertEqual(bitmap.colorAt(x: 0, y: 0)?.alphaComponent, 0)
        }
    }

    /// A view draws for `cacheDisplay` what it hasn't drawn yet: in a window
    /// that was never on screen, and in no window at all, which it is in
    /// afterwards too.
    func testCachingTheDisplayOfAViewThatWasNeverShownDrawsIt() throws {
        final class Marked: NSView {
            override func draw(_ dirtyRect: NSRect) {
                NSColor.red.setFill()
                NSRect(x: 0, y: 0, width: 10, height: 10).fill()
            }
        }
        try onMainActor {
            installHeadlessPlatform()
            /// A plain view with a marked one at (20, 10) in it, and another
            /// with a layer's background beside that.
            func makeView() -> NSView {
                let view = NSView(frame: rect(30, 40, 100, 50)), marked = Marked(frame: rect(20, 10, 10, 10))
                let layered = NSView(frame: rect(40, 10, 10, 10))
                layered.wantsLayer = true
                layered.layer?.backgroundColor = NSColor.blue.cgColor
                view.addSubview(marked)
                view.addSubview(layered)
                return view
            }
            func check(_ view: NSView, _ message: String) throws {
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let mark = bitmap.colorAt(x: 25, y: 35), layer = bitmap.colorAt(x: 45, y: 35)
                XCTAssertEqual(mark?.redComponent, 1, message)
                XCTAssertEqual(mark?.alphaComponent, 1, message)
                XCTAssertEqual(layer?.blueComponent, 1, message)
                XCTAssertEqual(layer?.alphaComponent, 1, message)
                XCTAssertEqual(bitmap.colorAt(x: 15, y: 35)?.alphaComponent, 0, message)
            }
            let window = NSWindow(contentRect: rect(0, 0, 200, 100), styleMask: [.titled], backing: .buffered, defer: false)
            let view = makeView()
            window.contentView?.addSubview(view)
            try check(view, "in a window that isn't shown")
            view.subviews[1].layer?.backgroundColor = NSColor(srgbRed: 0, green: 0.5, blue: 1, alpha: 1).cgColor
            try check(view, "a layer's change since")

            let alone = makeView()
            try check(alone, "in no window")
            XCTAssertNil(alone._element)
            XCTAssertNil(alone.subviews[0]._element)
            try check(alone.subviews[0].superview!, "once more")
            window.contentView?.addSubview(alone)
            XCTAssertNotNil(alone._element)
            try check(alone, "in a window after all")
        }
    }

    /// Every view in a window has a layer, whether or not it asked for one,
    /// which renders what the view showed when it last drew.
    func testAViewInAWindowHasALayerThatRendersWhatItShows() throws {
        final class Filled: NSView {
            var color = NSColor.red
            var flipped = false
            override var isFlipped: Bool { flipped }
            override func draw(_ dirtyRect: NSRect) {
                color.setFill()
                NSRect(x: 0, y: 0, width: bounds.width, height: 10).fill()
            }
        }
        try onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow(), view = Filled(frame: rect(0, 0, 40, 30)), flipped = Filled(frame: rect(20, 10, 20, 20))
            flipped.flipped = true
            flipped.color = .blue
            XCTAssertNil(view.layer, "in no window, and none was asked for")
            view.addSubview(flipped)
            window.contentView?.addSubview(view)
            window.displayIfNeeded()
            let layer = try XCTUnwrap(view.layer)
            XCTAssertTrue(view.layer === layer)
            XCTAssertFalse(view.wantsLayer)
            XCTAssertEqual(layer.bounds.size, CGSize(width: 40, height: 30))
            /// The colour at a point of a context with Core Graphics's own
            /// coordinates, from the bottom left, 2 pixels to the point.
            func color(_ layer: CALayer, _ x: Int, _ y: Int) throws -> NSColor? {
                let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.scaleBy(x: 2, y: 2)
                layer.render(in: context)
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
                return bitmap.colorAt(x: 2 * x, y: 59 - 2 * y)
            }
            XCTAssertEqual(try color(layer, 5, 5)?.redComponent, 1)
            XCTAssertEqual(try color(layer, 5, 15)?.alphaComponent, 0)
            XCTAssertEqual(try color(layer, 30, 25)?.blueComponent, 1, "the subview draws from its top")
            XCTAssertEqual(try color(layer, 30, 15)?.alphaComponent, 0)
            // In its own coordinates, in which its top is at 0.
            XCTAssertEqual(try color(XCTUnwrap(flipped.layer), 5, 5)?.blueComponent, 1)
            XCTAssertEqual(try color(XCTUnwrap(flipped.layer), 5, 15)?.alphaComponent, 0)
            // What the view would draw now isn't in the layer until it does.
            view.color = .blue
            view.needsDisplay = true
            XCTAssertEqual(try color(layer, 5, 5)?.redComponent, 1)
            window.displayIfNeeded()
            XCTAssertEqual(try color(layer, 5, 5)?.redComponent, 0)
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
