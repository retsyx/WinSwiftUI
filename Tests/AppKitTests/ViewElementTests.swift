@testable import WSUAppKit
import WSUMetal
import WSUPlatform
import XCTest

final class ViewElementTests: XCTestCase {
    // MARK: The conversion, on its own

    func testPlacementOfASubviewsElement() {
        // A 400 by 300 superview; a subview 100 by 50 at (10, 20).
        let frame = NSRect(x: 10, y: 20, width: 100, height: 50)
        let size = NSSize(width: 400, height: 300)
        let bounds = NSRect(origin: .zero, size: size)

        // Unflipped: the subview's top edge is at y = 70, which is
        // 300 - 70 = 230 below the superview's top.
        let unflipped = _NSGeometry.ViewSpace(bounds: bounds, elementSize: size, isFlipped: false)
        XCTAssertEqual(_NSGeometry.placement(ofSubviewFrame: frame, in: unflipped).frame, CGRect(x: 10, y: 230, width: 100, height: 50))

        // Flipped: the frame's origin is already measured from the top.
        let flipped = _NSGeometry.ViewSpace(bounds: bounds, elementSize: size, isFlipped: true)
        XCTAssertEqual(_NSGeometry.placement(ofSubviewFrame: frame, in: flipped).frame, CGRect(x: 10, y: 20, width: 100, height: 50))
        XCTAssertTrue(_NSGeometry.placement(ofSubviewFrame: frame, in: flipped).transform.isIdentity)

        // A bounds origin moves the contents the other way.
        let scrolled = _NSGeometry.ViewSpace(bounds: NSRect(x: 5, y: 8, width: 400, height: 300), elementSize: size, isFlipped: true)
        XCTAssertEqual(_NSGeometry.placement(ofSubviewFrame: frame, in: scrolled).frame.origin, CGPoint(x: 5, y: 12))
        let scrolledUp = _NSGeometry.ViewSpace(bounds: NSRect(x: 5, y: 8, width: 400, height: 300), elementSize: size, isFlipped: false)
        // The top of the bounds is y = 308; the subview's top is 70.
        XCTAssertEqual(_NSGeometry.placement(ofSubviewFrame: frame, in: scrolledUp).frame.origin, CGPoint(x: 5, y: 238))

        // Bounds half the size of the frame: everything inside is doubled.
        let scaled = _NSGeometry.ViewSpace(bounds: NSRect(x: 0, y: 0, width: 200, height: 150), elementSize: size, isFlipped: true)
        let placement = _NSGeometry.placement(ofSubviewFrame: frame, in: scaled)
        XCTAssertEqual(placement.frame, CGRect(x: 20, y: 40, width: 100, height: 50))
        XCTAssertEqual(placement.transform, PlatformTransform(a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0))

        // Drawing in an unflipped 100 by 50 view: y is mirrored about its height.
        let own = _NSGeometry.ViewSpace(bounds: NSRect(x: 0, y: 0, width: 100, height: 50), elementSize: frame.size, isFlipped: false)
        XCTAssertEqual(_NSGeometry.drawingTransform(for: own), PlatformTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 50))
    }

    // MARK: Frames

    func testViewFramesArriveAsElementFrames() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let content = window.contentView!
            let root = window.headless.rootElement

            // The content view fills the root.
            XCTAssertTrue(content.headless.parent === root)
            XCTAssertEqual(content.headless.frame, CGRect(x: 0, y: 0, width: 400, height: 300))

            // In the unflipped content view, 300 tall.
            let plain = TestView(frame: rect(50, 40, 200, 100))
            XCTAssertNil(plain._platformElement, "no element outside a window")
            content.addSubview(plain)
            XCTAssertTrue(plain.headless.parent === content.headless)
            XCTAssertEqual(plain.headless.kind, .container)
            XCTAssertEqual(plain.headless.frame, CGRect(x: 50, y: 300 - 140, width: 200, height: 100))

            // In a flipped view the frame's origin is used as it is.
            let flipped = TestView(frame: rect(0, 0, 200, 100))
            flipped.flipped = true
            content.addSubview(flipped)
            let inFlipped = NSView(frame: rect(10, 20, 30, 40))
            flipped.addSubview(inFlipped)
            XCTAssertEqual(inFlipped.headless.frame, CGRect(x: 10, y: 20, width: 30, height: 40))

            // And in an unflipped one it is measured from the top: 100 - 60.
            let inPlain = NSView(frame: rect(10, 20, 30, 40))
            plain.addSubview(inPlain)
            XCTAssertEqual(inPlain.headless.frame, CGRect(x: 10, y: 40, width: 30, height: 40))

            // Resizing the superview moves the subview's element, though the
            // subview's frame did not change: 150 - 60.
            plain.setFrameSize(NSSize(width: 200, height: 150))
            XCTAssertEqual(inPlain.frame, rect(10, 20, 30, 40))
            XCTAssertEqual(inPlain.headless.frame, CGRect(x: 10, y: 90, width: 30, height: 40))
            XCTAssertEqual(inFlipped.headless.frame, CGRect(x: 10, y: 20, width: 30, height: 40))

            // Resizing the window resizes the content view, and with it the
            // place of everything in it: 400 - 190.
            window.headless.userResizes(to: CGSize(width: 400, height: 400))
            XCTAssertEqual(content.headless.frame, CGRect(x: 0, y: 0, width: 400, height: 400))
            XCTAssertEqual(plain.headless.frame, CGRect(x: 50, y: 210, width: 200, height: 150))

            // A bounds origin shifts the subviews.
            flipped.setBoundsOrigin(NSPoint(x: 4, y: 6))
            XCTAssertEqual(inFlipped.headless.frame.origin, CGPoint(x: 6, y: 14))

            // Hidden and alpha carry across.
            plain.isHidden = true
            plain.alphaValue = 0.25
            XCTAssertTrue(plain.headless.isHidden)
            XCTAssertEqual(plain.headless.opacity, 0.25)
            plain.identifier = NSUserInterfaceItemIdentifier("viewport")
            XCTAssertTrue(window.headless.element(withIdentifier: "viewport") === plain.headless)
        }
    }

    func testElementsFollowTheViewTree() {
        onMainActor {
            installHeadlessPlatform()
            let window = makeShownWindow()
            let content = window.contentView!
            let a = NSView(frame: rect(0, 0, 10, 10)), b = NSView(frame: rect(0, 0, 10, 10)), c = NSView(frame: rect(0, 0, 10, 10))
            let inner = NSView(frame: rect(0, 0, 5, 5))
            a.addSubview(inner)
            content.addSubview(a)
            content.addSubview(b)
            content.addSubview(c, positioned: .below, relativeTo: a)

            @MainActor func order() -> [HeadlessElement] { content.headless.children }
            XCTAssertTrue(order().elementsEqual([c.headless, a.headless, b.headless], by: ===))
            XCTAssertTrue(inner.headless.parent === a.headless, "a subtree gets its elements together")

            // Reordering and replacing the list of subviews.
            content.addSubview(c)
            XCTAssertTrue(order().elementsEqual([a.headless, b.headless, c.headless], by: ===))
            content.subviews = [c, a, b]
            XCTAssertTrue(order().elementsEqual([c.headless, a.headless, b.headless], by: ===))

            // Moving within the window keeps the element.
            let element = inner.headless
            b.addSubview(inner)
            XCTAssertTrue(inner.headless === element)
            XCTAssertTrue(element.parent === b.headless)

            // Leaving the window releases the elements of the whole subtree.
            b.removeFromSuperview()
            XCTAssertNil(b._platformElement)
            XCTAssertNil(inner._platformElement)
            XCTAssertNil(element.parent)
            XCTAssertTrue(order().elementsEqual([c.headless, a.headless], by: ===))

            // A new content view takes the old one's place.
            let replacement = NSView(frame: .zero)
            window.contentView = replacement
            XCTAssertNil(content._platformElement)
            // Beside the canvas the window's background is drawn on.
            XCTAssertTrue(window.headless.rootElement.children.filter { !($0 is HeadlessCanvasElement) }
                .elementsEqual([replacement.headless], by: ===))
            XCTAssertEqual(replacement.headless.frame, CGRect(x: 0, y: 0, width: 400, height: 300))
        }
    }

    // MARK: Hooks for a host

    func testHostedElement() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let host = DrawingProbe(frame: rect(10, 20, 100, 50))
            let subview = NSView(frame: rect(0, 0, 10, 10))
            host.addSubview(subview)
            var changes = 0
            host._platformElementDidChange = { changes += 1 }

            let hosted = platform.makeContainer() as! HeadlessElement
            host._hostedElement = hosted
            XCTAssertNil(hosted.parent, "nothing to be in before the view is in a window")

            window.contentView?.addSubview(host)
            XCTAssertEqual(changes, 1)
            XCTAssertTrue(hosted.parent === host.headless)
            XCTAssertEqual(hosted.frame, CGRect(x: 0, y: 0, width: 100, height: 50))
            XCTAssertTrue(host.headless.children.elementsEqual([hosted, subview.headless], by: ===))

            // Once the view draws, its canvas is behind the hosted element.
            platform.runPostedWork()
            XCTAssertEqual(host.headless.children.map(\.kind), [.canvas, .container, .container])
            XCTAssertTrue(host.headless.children[1] === hosted)

            // It keeps the bounds' size through a resize.
            host.setFrameSize(NSSize(width: 140, height: 70))
            XCTAssertEqual(hosted.frame, CGRect(x: 0, y: 0, width: 140, height: 70))

            // It survives the view leaving and re-entering a window.
            host.removeFromSuperview()
            XCTAssertEqual(changes, 2)
            XCTAssertNil(host._platformElement)
            XCTAssertNil(hosted.parent)
            window.contentView?.addSubview(host)
            XCTAssertEqual(changes, 3)
            XCTAssertTrue(hosted.parent === host.headless)
            XCTAssertTrue(host.headless.children.first === hosted)

            // Setting another removes the old one; setting nil removes it.
            let other = platform.makeContainer() as! HeadlessElement
            host._hostedElement = other
            XCTAssertNil(hosted.parent)
            XCTAssertTrue(other.parent === host.headless)
            host._hostedElement = nil
            XCTAssertNil(other.parent)
            XCTAssertTrue(host.headless.children.elementsEqual([subview.headless], by: ===))
        }
    }

    func testElementPlacedByItsHost() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let content = window.contentView!
            let before = NSView(frame: rect(0, 0, 10, 10))
            let hosted = NSView(frame: rect(20, 30, 100, 50))
            let after = NSView(frame: rect(0, 0, 10, 10))
            content.addSubview(before)
            content.addSubview(hosted)
            content.addSubview(after)
            XCTAssertTrue(content.headless.children.elementsEqual([before.headless, hosted.headless, after.headless], by: ===))

            // The host takes the element and puts it among its own.
            let hostElement = platform.makeContainer() as! HeadlessElement
            content.headless.insertChild(hostElement, at: nil)
            hosted._elementIsPlacedByHost = true
            let element = hosted.headless
            hostElement.insertChild(element, at: nil)
            element.frame = CGRect(x: 7, y: 9, width: 100, height: 50)

            // AppKit neither moves it nor reorders it, but sizes it.
            hosted.frame = rect(60, 70, 120, 80)
            XCTAssertTrue(element.parent === hostElement)
            XCTAssertEqual(element.frame, CGRect(x: 7, y: 9, width: 120, height: 80))
            content.addSubview(hosted, positioned: .below, relativeTo: before)
            content.setFrameSize(NSSize(width: 400, height: 250))
            XCTAssertTrue(element.parent === hostElement)
            XCTAssertEqual(element.frame.origin, CGPoint(x: 7, y: 9))
            // It is not counted among the subviews' elements either.
            XCTAssertTrue(content.headless.children.elementsEqual([before.headless, after.headless, hostElement], by: ===))
            // It is still a subview for hit testing: (70, 100) is inside its frame.
            XCTAssertTrue(content.hitTest(NSPoint(x: 70, y: 100)) === hosted)

            // An element made while the flag is set is not inserted at all.
            var changes = 0
            hosted._platformElementDidChange = { changes += 1 }
            let other = NSWindow(contentRect: rect(0, 0, 200, 200), styleMask: [], backing: .buffered, defer: true)
            let holder = NSView(frame: rect(0, 0, 200, 200))
            holder.addSubview(hosted)
            XCTAssertFalse(hosted._elementIsPlacedByHost, "removal from the superview gives the element back")
            hosted._elementIsPlacedByHost = true
            other.contentView?.addSubview(holder)
            XCTAssertEqual(changes, 2, "released with the old window, made in the new")
            XCTAssertNil(hosted.headless.parent)
            XCTAssertEqual(hosted.headless.frame.size, CGSize(width: 120, height: 80))

            // Clearing the flag returns the element to normal treatment:
            // in the superview's element, placed by the frame. 200 - 150.
            hosted._elementIsPlacedByHost = false
            XCTAssertTrue(hosted.headless.parent === holder.headless)
            XCTAssertEqual(hosted.headless.frame, CGRect(x: 60, y: 50, width: 120, height: 80))
        }
    }

    // MARK: Layers

    func testLayerPropertiesAndMetalLayer() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = NSView(frame: rect(0, 0, 100, 50))
            view.wantsLayer = true
            window.contentView?.addSubview(view)
            view.layer?.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            view.layer?.masksToBounds = true
            view.layer?.opacity = 0.5

            // Layer changes are committed at the end of a turn of the loop.
            XCTAssertEqual(view.headless.background, .clear)
            platform.launch(delegate: NSApplication.shared._platformDelegate)
            platform.simulateLoopTurn()
            XCTAssertEqual(view.headless.background, PlatformColor(red: 1, green: 0, blue: 0))
            XCTAssertEqual(view.headless.clip, .rect(CGRect(x: 0, y: 0, width: 100, height: 50)))
            XCTAssertEqual(view.headless.opacity, 0.5)
            XCTAssertNil(view.headlessCanvas, "a plain background needs no canvas")

            // A rounded corner and a border are drawn.
            view.layer?.cornerRadius = 6
            view.layer?.borderWidth = 1
            platform.simulateLoopTurn()
            XCTAssertEqual(view.headless.background, .clear)
            XCTAssertEqual(view.headlessCanvas?.commands.count, 2)

            // A Metal layer is shown by a swap-chain element, which the layer
            // is given while its view is in a window.
            let metalView = NSView(frame: rect(0, 60, 200, 100))
            let metalLayer = CAMetalLayer()
            metalView.layer = metalLayer
            XCTAssertNil(metalLayer._element, "no window, no element")
            XCTAssertNil(metalLayer.nextDrawable(), "no device, no drawable")
            window.contentView?.addSubview(metalView)
            let swapChain = try XCTUnwrap(metalView.headless.children.first as? HeadlessSwapChainElement)
            XCTAssertEqual(swapChain.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
            XCTAssertTrue(metalLayer._element === swapChain)
            XCTAssertEqual(metalLayer.drawableSize, CGSize(width: 200, height: 100), "bounds times scale until it is set")
            XCTAssertNil(swapChain.swapChain, "a layer with no device has no swap chain to give")

            // With a device the layer makes the swap chain and the element is given it.
            metalLayer.device = MTLCreateSystemDefaultDevice()
            XCTAssertNotNil(metalLayer.device)
            let drawable = try XCTUnwrap(metalLayer.nextDrawable())
            XCTAssertEqual([drawable.texture.width, drawable.texture.height], [200, 100])
            XCTAssertNotNil(swapChain.swapChain)

            // Another layer on the same view: the first is disconnected.
            let second = CAMetalLayer()
            metalView.layer = second
            XCTAssertNil(metalLayer._element)
            XCTAssertNotNil(second._element)

            metalView.removeFromSuperview()
            XCTAssertNil(second._element, "the swap-chain element goes with the view's element")
        }
    }
}

/// Draws a rectangle, so that it owns a canvas.
final class DrawingProbe: NSView {
    var drawCount = 0

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        NSColor.red.setFill()
        NSBezierPath(rect: bounds).fill()
    }
}
