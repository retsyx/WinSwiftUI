import WSUAppKit
import XCTest

/// Records the tree callbacks a view receives, in order.
private final class RecordingView: NSView {
    var log: [String] = []
    var flipped = false
    var refusesToResign = false

    override var isFlipped: Bool { flipped }
    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool { !refusesToResign }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        log.append("willMoveToWindow(\(newWindow == nil ? "nil" : "window"))")
    }

    override func viewDidMoveToWindow() {
        log.append("didMoveToWindow(\(window == nil ? "nil" : "window"))")
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        log.append("willMoveToSuperview(\(newSuperview == nil ? "nil" : "view"))")
    }

    override func viewDidMoveToSuperview() {
        log.append("didMoveToSuperview(\(superview == nil ? "nil" : "view"))")
    }

    override func didAddSubview(_ subview: NSView) { log.append("didAddSubview") }
    override func willRemoveSubview(_ subview: NSView) { log.append("willRemoveSubview") }
}

/// Shaped like SwiftUI's hosting view: generic, with a designated initializer
/// of its own that calls `super.init(frame:)`.
private final class HostingLikeView<Content>: NSView {
    var rootView: Content

    init(rootView: Content) {
        self.rootView = rootView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// An application delegate that implements nothing: every requirement has a
/// default.
private final class SilentDelegate: NSObject, NSApplicationDelegate {}

final class ViewTreeTests: XCTestCase {
    /// What the SwiftUI shim builds on: `NSView`'s initializers, the
    /// application delegate protocol, and colour components.
    func testWhatSwiftUIBuildsOn() {
        onMain {
            XCTAssertEqual(NSView().frame, .zero)
            XCTAssertEqual(NSView(frame: rect(1, 2, 3, 4)).bounds, rect(0, 0, 3, 4))
            XCTAssertEqual(HostingLikeView(rootView: 7).rootView, 7)

            let delegate = SilentDelegate()
            let application = NSApplication.shared
            application.delegate = delegate
            XCTAssertEqual(delegate.applicationShouldTerminate(application), .terminateNow)
            XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(application))
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            application.delegate = nil
        }

        let gray = NSColor(white: 0.25, alpha: 0.5)
        XCTAssertEqual(gray.whiteComponent, 0.25)
        XCTAssertEqual(gray.alphaComponent, 0.5)

        let calibrated = NSColor(calibratedRed: 0.1, green: 0.2, blue: 0.3, alpha: 0.4)
        XCTAssertEqual([calibrated.redComponent, calibrated.greenComponent, calibrated.blueComponent, calibrated.alphaComponent],
                       [0.1, 0.2, 0.3, 0.4])
        XCTAssertEqual(calibrated.colorSpace, .genericRGB)

        // sRGB and extended sRGB share their component values; leaving the
        // extended space clips to the unit range.
        let extended = NSColor(red: 1.5, green: -0.25, blue: 0.5, alpha: 1)
        XCTAssertTrue(extended.usingColorSpace(.extendedSRGB) === extended)
        let clipped = extended.usingColorSpace(.sRGB)
        XCTAssertEqual([clipped?.redComponent, clipped?.greenComponent, clipped?.blueComponent], [1, 0, 0.5])
        let widened = NSColor(srgbRed: 0.92, green: 0.61, blue: 0.24, alpha: 1).usingColorSpace(.extendedSRGB)
        XCTAssertEqual([widened?.redComponent, widened?.greenComponent, widened?.blueComponent], [0.92, 0.61, 0.24])

        let faded = extended.withAlphaComponent(0.3)
        XCTAssertEqual(faded.alphaComponent, 0.3)
        XCTAssertEqual(faded.redComponent, 1.5)
        XCTAssertEqual(faded.colorSpace, .extendedSRGB)
    }

    private func onMain(_ body: @MainActor () -> Void) {
        MainActor.assumeIsolated(body)
    }

    func testAddingAndRemovingSubviews() {
        onMain {
            let parent = RecordingView(frame: rect(0, 0, 100, 100))
            let child = RecordingView(frame: rect(10, 10, 20, 20))

            parent.addSubview(child)
            XCTAssertTrue(child.superview === parent)
            XCTAssertEqual(parent.subviews.count, 1)
            XCTAssertTrue(child.nextResponder === parent)
            XCTAssertNil(child.window)
            XCTAssertEqual(child.log, ["willMoveToSuperview(view)", "didMoveToSuperview(view)"])
            XCTAssertEqual(parent.log, ["didAddSubview"])

            child.log = []
            parent.log = []
            child.removeFromSuperview()
            XCTAssertNil(child.superview)
            XCTAssertTrue(parent.subviews.isEmpty)
            XCTAssertNil(child.nextResponder)
            XCTAssertEqual(child.log, ["willMoveToSuperview(nil)", "didMoveToSuperview(nil)"])
            XCTAssertEqual(parent.log, ["willRemoveSubview"])
        }
    }

    func testAddingASubviewAgainOnlyReordersIt() {
        onMain {
            let parent = NSView(frame: rect(0, 0, 100, 100))
            let first = RecordingView(frame: .zero)
            let second = RecordingView(frame: .zero)
            parent.addSubview(first)
            parent.addSubview(second)
            first.log = []

            parent.addSubview(first)
            XCTAssertTrue(parent.subviews[0] === second)
            XCTAssertTrue(parent.subviews[1] === first)
            XCTAssertEqual(first.log, [], "moving within the same superview sends no callbacks")

            parent.addSubview(first, positioned: .below, relativeTo: second)
            XCTAssertTrue(parent.subviews[0] === first)
            parent.addSubview(first, positioned: .above, relativeTo: nil)
            XCTAssertTrue(parent.subviews[1] === first)
        }
    }

    func testMovingBetweenSuperviewsRemovesFromTheOldOne() {
        onMain {
            let a = RecordingView(frame: .zero)
            let b = RecordingView(frame: .zero)
            let child = NSView(frame: .zero)
            a.addSubview(child)
            b.addSubview(child)
            XCTAssertTrue(a.subviews.isEmpty)
            XCTAssertTrue(child.superview === b)
            XCTAssertEqual(a.log, ["didAddSubview", "willRemoveSubview"])
            XCTAssertTrue(child.isDescendant(of: b))
            XCTAssertFalse(child.isDescendant(of: a))
        }
    }

    func testWindowReachesTheWholeSubtree() {
        onMain {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(100, 100, 400, 300), styleMask: [], backing: .buffered, defer: true)
            let content = window.contentView!
            XCTAssertTrue(content.window === window)
            XCTAssertNotNil(content.superview, "the content view sits inside the window's frame view")
            XCTAssertTrue(content.superview?.nextResponder === window)
            XCTAssertEqual(content.frame, rect(0, 0, 400, 300))

            let parent = RecordingView(frame: rect(0, 0, 50, 50))
            let child = RecordingView(frame: rect(0, 0, 10, 10))
            parent.addSubview(child)
            child.log = []
            parent.log = []

            content.addSubview(parent)
            XCTAssertTrue(parent.window === window)
            XCTAssertTrue(child.window === window)
            XCTAssertEqual(parent.log, [
                "willMoveToWindow(window)", "willMoveToSuperview(view)",
                "didMoveToWindow(window)", "didMoveToSuperview(view)",
            ])
            XCTAssertEqual(child.log, ["willMoveToWindow(window)", "didMoveToWindow(window)"])

            child.log = []
            parent.removeFromSuperview()
            XCTAssertNil(parent.window)
            XCTAssertNil(child.window)
            XCTAssertEqual(child.log, ["willMoveToWindow(nil)", "didMoveToWindow(nil)"])
        }
    }

    func testReplacingTheContentView() {
        onMain {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(0, 0, 200, 100), styleMask: [], backing: .buffered, defer: true)
            let old = window.contentView!
            let new = NSView(frame: rect(0, 0, 10, 10))
            window.contentView = new
            XCTAssertNil(old.window)
            XCTAssertTrue(new.window === window)
            XCTAssertEqual(new.frame, rect(0, 0, 200, 100), "the content view fills the content area")

            window.setFrame(rect(0, 0, 300, 150), display: false)
            XCTAssertEqual(new.frame, rect(0, 0, 300, 150), "and follows the window's size")

            window.contentView = nil
            XCTAssertNil(new.window)
        }
    }

    func testFirstResponder() {
        onMain {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(0, 0, 200, 100), styleMask: [], backing: .buffered, defer: true)
            let view = RecordingView(frame: rect(0, 0, 10, 10))
            let other = RecordingView(frame: rect(0, 0, 10, 10))
            window.contentView?.addSubview(view)
            window.contentView?.addSubview(other)
            XCTAssertTrue(window.firstResponder === window)

            XCTAssertTrue(window.makeFirstResponder(view))
            XCTAssertTrue(window.firstResponder === view)

            view.refusesToResign = true
            XCTAssertFalse(window.makeFirstResponder(other))
            XCTAssertTrue(window.firstResponder === view)

            view.refusesToResign = false
            XCTAssertTrue(window.makeFirstResponder(nil))
            XCTAssertTrue(window.firstResponder === window)

            window.makeFirstResponder(other)
            other.removeFromSuperview()
            XCTAssertTrue(window.firstResponder === window, "a view that leaves the window gives up the first responder")
        }
    }

    func testCoordinateConversion() {
        onMain {
            installHeadlessPlatform()
            let window = NSWindow(contentRect: rect(0, 0, 400, 300), styleMask: [], backing: .buffered, defer: true)
            let content = window.contentView!
            let plain = NSView(frame: rect(50, 40, 200, 100))
            content.addSubview(plain)
            let flipped = RecordingView(frame: rect(10, 20, 100, 50))
            flipped.flipped = true
            plain.addSubview(flipped)

            // Unflipped: offsets add up.
            XCTAssertEqual(plain.convert(NSPoint(x: 5, y: 6), to: nil), NSPoint(x: 55, y: 46))
            XCTAssertEqual(plain.convert(NSPoint(x: 55, y: 46), from: nil), NSPoint(x: 5, y: 6))

            // A flipped view measures y down from its top edge, which is at
            // y = 20 + 50 in its superview.
            XCTAssertEqual(flipped.convert(NSPoint(x: 1, y: 2), to: plain), NSPoint(x: 11, y: 68))
            XCTAssertEqual(flipped.convert(NSPoint(x: 11, y: 68), from: plain), NSPoint(x: 1, y: 2))
            XCTAssertEqual(flipped.convert(NSPoint(x: 1, y: 2), to: nil), NSPoint(x: 61, y: 108))

            // A rectangle keeps its size and comes back standardized.
            XCTAssertEqual(flipped.convert(rect(0, 0, 10, 5), to: plain), rect(10, 65, 10, 5))

            // A scrolled bounds origin shifts the contents.
            plain.setBoundsOrigin(NSPoint(x: 100, y: 0))
            XCTAssertEqual(plain.convert(NSPoint(x: 100, y: 0), to: nil), NSPoint(x: 50, y: 40))
        }
    }

    func testHitTestingAndVisibility() {
        onMain {
            let root = NSView(frame: rect(0, 0, 100, 100))
            let back = NSView(frame: rect(10, 10, 50, 50))
            let front = NSView(frame: rect(30, 30, 50, 50))
            root.addSubview(back)
            root.addSubview(front)

            XCTAssertTrue(root.hitTest(NSPoint(x: 15, y: 15)) === back)
            XCTAssertTrue(root.hitTest(NSPoint(x: 40, y: 40)) === front, "the frontmost sibling wins")
            XCTAssertTrue(root.hitTest(NSPoint(x: 95, y: 5)) === root)
            XCTAssertNil(root.hitTest(NSPoint(x: 150, y: 5)))

            front.isHidden = true
            XCTAssertTrue(root.hitTest(NSPoint(x: 40, y: 40)) === back)
            XCTAssertTrue(front.isHiddenOrHasHiddenAncestor)
            XCTAssertEqual(front.visibleRect, .zero)

            // Half of `back` lies outside a smaller clipping parent.
            let clip = NSView(frame: rect(0, 0, 30, 100))
            clip.addSubview(back)
            XCTAssertEqual(back.visibleRect, rect(0, 0, 20, 50))
        }
    }

    func testAutoresizing() {
        onMain {
            let parent = NSView(frame: rect(0, 0, 100, 100))
            let filling = NSView(frame: rect(0, 0, 100, 100))
            filling.autoresizingMask = [.width, .height]
            let pinnedRight = NSView(frame: rect(80, 0, 20, 20))
            pinnedRight.autoresizingMask = [.minXMargin]
            let fixed = NSView(frame: rect(5, 5, 10, 10))
            parent.addSubview(filling)
            parent.addSubview(pinnedRight)
            parent.addSubview(fixed)

            parent.frame = rect(0, 0, 160, 140)
            XCTAssertEqual(filling.frame, rect(0, 0, 160, 140))
            XCTAssertEqual(pinnedRight.frame, rect(140, 0, 20, 20))
            XCTAssertEqual(fixed.frame, rect(5, 5, 10, 10))
            XCTAssertEqual(parent.bounds.size, NSSize(width: 160, height: 140))

            parent.autoresizesSubviews = false
            parent.frame = rect(0, 0, 50, 50)
            XCTAssertEqual(filling.frame, rect(0, 0, 160, 140))
        }
    }

    func testFrameChangeNotification() {
        onMain {
            final class Counter: @unchecked Sendable { var value = 0 }
            let view = NSView(frame: rect(0, 0, 10, 10))
            let counter = Counter()
            let observer = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: view, queue: nil) { _ in counter.value += 1 }
            view.setFrameSize(NSSize(width: 20, height: 20))
            view.setFrameSize(NSSize(width: 20, height: 20))
            view.postsFrameChangedNotifications = false
            view.setFrameOrigin(NSPoint(x: 5, y: 5))
            NotificationCenter.default.removeObserver(observer)
            XCTAssertEqual(counter.value, 1, "one real change while posting was on")
        }
    }

    func testBackingLayerIsCreatedWhenWanted() {
        onMain {
            let view = NSView(frame: .zero)
            XCTAssertNil(view.layer)
            view.wantsLayer = true
            XCTAssertNotNil(view.layer)
        }
    }

    func testTextViewStringAndSelection() {
        onMain {
            installHeadlessPlatform()
            let text = NSTextView(frame: rect(0, 0, 100, 100))
            text.string = "hello world"
            XCTAssertEqual(text.string, "hello world")
            XCTAssertEqual(text.textStorage?.length, 11)
            text.setSelectedRange(NSRange(location: 6, length: 5))
            XCTAssertEqual(text.selectedRange(), NSRange(location: 6, length: 5))
            text.string = "hi"
            XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0), "the selection stays inside the text")
            text.selectAll(nil)
            XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 2))

            let scroll = NSScrollView(frame: rect(0, 0, 100, 100))
            scroll.documentView = text
            XCTAssertTrue(text.enclosingScrollView === scroll)
            XCTAssertTrue(scroll.contentView.documentView === text)
        }
    }

    func testMenuItems() {
        onMain {
            let menu = NSMenu(title: "Edit")
            let paste = menu.addItem(withTitle: "Paste", action: Selector("paste:"), keyEquivalent: "v")
            menu.addItem(.separator())
            let sub = NSMenu(title: "More")
            let parentItem = menu.addItem(withTitle: "More", action: nil, keyEquivalent: "")
            parentItem.submenu = sub
            XCTAssertEqual(menu.numberOfItems, 3)
            XCTAssertTrue(paste.menu === menu)
            XCTAssertTrue(menu.item(at: 1)?.isSeparatorItem == true)
            XCTAssertTrue(sub.supermenu === menu)
            menu.removeItem(paste)
            XCTAssertNil(paste.menu)
            XCTAssertEqual(menu.index(of: parentItem), 1)
        }
    }

    func testBezierPathElements() {
        let path = NSBezierPath(rect: NSRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(path.elementCount, 5)
        XCTAssertEqual(path.element(at: 0), .moveTo)
        XCTAssertEqual(path.element(at: 4), .closePath)
        XCTAssertEqual(path.bounds, NSRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(path.currentPoint, NSPoint(x: 1, y: 2), "closing returns to the subpath's start")
        var points = [NSPoint](repeating: .zero, count: 3)
        XCTAssertEqual(path.element(at: 2, associatedPoints: &points), .lineTo)
        XCTAssertEqual(points[0], NSPoint(x: 4, y: 6))
    }

    func testColorComponentsAndEquality() {
        let color = NSColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        XCTAssertEqual(color.redComponent, 0.25)
        XCTAssertEqual(color.withAlphaComponent(0.5).alphaComponent, 0.5)
        XCTAssertTrue(color.isEqual(NSColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 1)))
        XCTAssertFalse(color.isEqual(NSColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)), "a different colour space")
        XCTAssertTrue(color.usingColorSpace(.sRGB) === color)
        let extended = color.usingColorSpace(.extendedSRGB)
        XCTAssertEqual(extended?.blueComponent, 0.75)
        XCTAssertEqual(NSColor(hue: 0, saturation: 1, brightness: 1, alpha: 1).greenComponent, 0)
        XCTAssertEqual(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).hueComponent, 1.0 / 3, accuracy: 1e-12)
    }
}
