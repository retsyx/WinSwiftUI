@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Draws whatever its closure draws.
private final class ClosureView: NSView {
    var flipped = false
    var drawCount = 0
    var drawing: (NSRect) -> Void = { _ in }

    override var isFlipped: Bool { flipped }

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        drawing(dirtyRect)
    }
}

/// A short form of a draw command, for comparing lists of them.
private func describe(_ command: DrawCommand) -> String {
    func number(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
    func describe(_ color: PlatformColor) -> String {
        "(\(number(Double(color.red))),\(number(Double(color.green))),\(number(Double(color.blue))),\(number(Double(color.alpha))))"
    }
    func describe(_ paint: Paint) -> String {
        if case .color(let color) = paint { return describe(color) }
        return "paint"
    }
    func describe(_ rect: CGRect) -> String {
        "[\(number(Double(rect.minX))),\(number(Double(rect.minY))),\(number(Double(rect.width))),\(number(Double(rect.height)))]"
    }
    switch command {
    case .saveState: return "save"
    case .restoreState: return "restore"
    case .concatenate(let t): return "concat(\(number(t.a)),\(number(t.b)),\(number(t.c)),\(number(t.d)),\(number(t.tx)),\(number(t.ty)))"
    case .clip(let path, _): return "clip(\(path.elements.count))"
    case .setOpacity(let opacity): return "opacity(\(number(opacity)))"
    case .fill(let path, let paint, let evenOdd): return "fill(\(path.elements.count),\(describe(paint))\(evenOdd ? ",evenOdd" : ""))"
    case .stroke(let path, let paint, let style): return "stroke(\(path.elements.count),\(describe(paint)),\(number(style.lineWidth)))"
    case .image(_, let rect, _, _): return "image\(describe(rect))"
    case .text(let runs, _, let rect): return "text(\(runs.map(\.text).joined()))\(describe(rect))"
    }
}

final class DrawingTests: XCTestCase {
    /// A view that draws through `NSGraphicsContext.current?.cgContext`, as
    /// Mac views do, draws into a bitmap of its bounds at the backing scale,
    /// shown over what it drew before it asked.
    func testAViewsCoreGraphicsDrawingIsShownAsItsBitmap() throws {
        try onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            window.headless.simulateScaleChange(to: 2)
            let view = ClosureView(frame: rect(0, 0, 40, 20))
            view.drawing = { _ in
                NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 40, height: 20)).fill()
                let context = NSGraphicsContext.current!.cgContext
                // The left half, in the view's coordinates: y up, as the view is not flipped.
                context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
                // The drawing classes go into the bitmap too, from now on.
                NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: 30, y: 10, width: 10, height: 10)).fill()
            }
            window.contentView?.addSubview(view)
            platform.runPostedWork()

            let commands = try XCTUnwrap(view.headlessCanvas?.commands)
            // The fill recorded before the context was asked for, then the bitmap over it.
            XCTAssertEqual(commands.filter { if case .fill = $0 { return true }; return false }.count, 1)
            let image = try XCTUnwrap(commands.lazy.compactMap { command -> (HeadlessImage, CGRect)? in
                if case .image(let image as HeadlessImage, let rect, _, _) = command { return (image, rect) }
                return nil
            }.first)
            XCTAssertEqual(image.1, rect(0, 0, 40, 20))
            XCTAssertEqual(image.0.scale, 2)
            let bitmap = try XCTUnwrap(image.0.pixels)
            XCTAssertEqual(bitmap.width, 80)
            XCTAssertEqual(bitmap.height, 40)
            // BGRA, top row first: the red is at the bottom left, the green at the top right.
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                let at = y * bitmap.bytesPerRow + x * 4
                return Array(bitmap.data[at..<at + 4])
            }
            XCTAssertEqual(pixel(10, 30), [0, 0, 255, 255], "red at the bottom left")
            XCTAssertEqual(pixel(70, 10), [0, 255, 0, 255], "green at the top right")
            XCTAssertEqual(pixel(50, 30), [0, 0, 0, 0], "the bitmap starts empty: the blue below shows through")
        }
    }

    func testDrawProducesCommandsOnACanvas() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = ClosureView(frame: rect(10, 20, 100, 50))
            view.drawing = { _ in
                NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 100, height: 50)).fill()
                NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setStroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 0, y: 0))
                line.line(to: NSPoint(x: 100, y: 50))
                line.lineWidth = 3
                line.stroke()
            }
            window.contentView?.addSubview(view)

            // Nothing is drawn inside a setter: the pass runs from the main queue.
            XCTAssertEqual(view.drawCount, 0)
            XCTAssertNil(view.headlessCanvas)
            platform.runPostedWork()
            XCTAssertEqual(view.drawCount, 1)

            let canvas = view.headlessCanvas
            XCTAssertNotNil(canvas)
            XCTAssertEqual(canvas?.frame, CGRect(x: 0, y: 0, width: 100, height: 50))
            XCTAssertEqual(canvas?.canvasSize, CGSize(width: 100, height: 50))
            // The view is unflipped and 50 tall: its drawing is mirrored onto
            // the canvas, whose origin is at the top left.
            XCTAssertEqual(canvas?.commands.map(describe), [
                "save", "concat(1,0,0,-1,0,50)",
                "fill(5,(1,0,0,1))", "stroke(2,(0,0,1,1),3)",
                "restore",
            ])
            guard case .fill(let path, _, _)? = canvas?.commands[2] else { return XCTFail("expected a fill") }
            XCTAssertEqual(path.elements.first, .move(to: CGPoint(x: 0, y: 0)))
            XCTAssertEqual(path.elements.last, .closeSubpath)

            // Setting needsDisplay twice draws once.
            view.needsDisplay = true
            view.needsDisplay = true
            XCTAssertEqual(view.drawCount, 1)
            platform.runPostedWork()
            XCTAssertEqual(view.drawCount, 2)
            XCTAssertEqual(canvas?.drawCount, 2)
            platform.runPostedWork()
            XCTAssertEqual(view.drawCount, 2, "nothing needs display, nothing is drawn")

            // A resize redraws at the new size.
            view.setFrameSize(NSSize(width: 100, height: 80))
            platform.runPostedWork()
            XCTAssertEqual(view.drawCount, 3)
            XCTAssertEqual(view.headlessCanvas?.canvasSize, CGSize(width: 100, height: 80))
            XCTAssertEqual(view.headlessCanvas?.commands.map(describe)[1], "concat(1,0,0,-1,0,80)")

            // A flipped view's drawing needs no transform.
            view.flipped = true
            view.needsDisplay = true
            platform.runPostedWork()
            XCTAssertEqual(view.headlessCanvas?.commands.map(describe), ["fill(5,(1,0,0,1))", "stroke(2,(0,0,1,1),3)"])

            // A view that stops drawing gives up its canvas.
            view.drawing = { _ in }
            view.needsDisplay = true
            platform.runPostedWork()
            XCTAssertNil(view.headlessCanvas)
        }
    }

    func testAViewThatDrawsNothingHasNoCanvas() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let plain = NSView(frame: rect(0, 0, 50, 50))
            let silent = ClosureView(frame: rect(0, 0, 50, 50))
            window.contentView?.addSubview(plain)
            window.contentView?.addSubview(silent)
            platform.runPostedWork()
            XCTAssertEqual(silent.drawCount, 1, "draw is called")
            XCTAssertNil(silent.headlessCanvas)
            XCTAssertNil(plain.headlessCanvas)
            XCTAssertTrue(plain.headless.children.isEmpty)
            XCTAssertFalse(window.viewsNeedDisplay)

            // A hidden view is not drawn until it is shown.
            let hidden = ClosureView(frame: rect(0, 0, 50, 50))
            hidden.isHidden = true
            window.contentView?.addSubview(hidden)
            platform.runPostedWork()
            XCTAssertEqual(hidden.drawCount, 0)
            hidden.isHidden = false
            platform.runPostedWork()
            XCTAssertEqual(hidden.drawCount, 1)

            // A window that is not on screen does not draw; showing it does.
            let offscreen = NSWindow(contentRect: rect(0, 0, 100, 100), styleMask: [.titled], backing: .buffered, defer: true)
            let waiting = ClosureView(frame: rect(0, 0, 50, 50))
            offscreen.contentView?.addSubview(waiting)
            platform.runPostedWork()
            XCTAssertEqual(waiting.drawCount, 0)
            offscreen.orderFront(nil)
            platform.runPostedWork()
            XCTAssertEqual(waiting.drawCount, 1)
        }
    }

    func testGraphicsStateTransformsClipsAndCurves() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let view = ClosureView(frame: rect(0, 0, 100, 100))
            view.flipped = true
            view.drawing = { _ in
                NSColor.white.setFill()
                NSGraphicsContext.saveGraphicsState()
                let transform = NSAffineTransform()
                transform.translateX(by: 10, yBy: 20)
                transform.concat()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 5, height: 5)).addClip()
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 10, height: 10)).fill()
                NSGraphicsContext.restoreGraphicsState()
                // The fill colour is part of the saved state.
                let rounded = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 20, height: 20), xRadius: 4, yRadius: 4)
                rounded.windingRule = .evenOdd
                rounded.fill()
                // A save left open is closed for the view.
                NSGraphicsContext.saveGraphicsState()
            }
            window.contentView?.addSubview(view)
            platform.runPostedWork()
            XCTAssertNil(NSGraphicsContext.current, "the context is current only while drawing")
            XCTAssertEqual(view.headlessCanvas?.commands.map(describe), [
                "save", "concat(1,0,0,1,10,20)", "clip(5)",
                // An oval: a move, four curves and a close.
                "fill(6,(0,0,0,1))",
                "restore",
                // A rounded rectangle: a move, four lines, four curves and a close.
                "fill(10,(1,1,1,1),evenOdd)",
                "save", "restore",
            ])
        }
    }

    func testTextAndImagesAreDrawnUpright() {
        onMainActor {
            let platform = installHeadlessPlatform()
            let window = makeShownWindow()
            let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
                NSColor.red.setFill()
                NSBezierPath(rect: rect).fill()
                return true
            }
            let view = ClosureView(frame: rect(0, 0, 200, 100))
            view.flipped = true
            view.drawing = { _ in
                let text = NSAttributedString(string: "ab", attributes: [
                    .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1),
                ])
                text.draw(at: NSPoint(x: 5, y: 7))
                image.draw(in: NSRect(x: 20, y: 30, width: 16, height: 16))
            }
            window.contentView?.addSubview(view)
            platform.runPostedWork()

            // Headless text is 0.6 of the font size wide a character and 1.2
            // of it tall: "ab" at 10 points is 12 by 12.
            XCTAssertEqual(NSAttributedString(string: "ab", attributes: [.font: NSFont.systemFont(ofSize: 10)]).size(),
                           NSSize(width: 12, height: 12))
            // In a flipped view text goes down as it is.
            XCTAssertEqual(view.headlessCanvas?.commands.map(describe), [
                "text(ab)[5,7,12,12]",
                // The image's handler draws in an unflipped 8 by 8 space,
                // scaled by 2 and mirrored into the rectangle at (20, 30).
                "save", "concat(2,0,0,-2,20,46)", "fill(5,(1,0,0,1))", "restore",
            ])
            guard case .text(let runs, _, _)? = view.headlessCanvas?.commands.first else { return XCTFail("expected text") }
            XCTAssertEqual(runs.first?.color, PlatformColor(red: 0, green: 1, blue: 0))
            XCTAssertEqual(runs.first?.font.size, 10)

            // A background colour is filled first, as high as the line.
            view.drawing = { _ in
                let text = NSMutableAttributedString(string: "ab", attributes: [.font: NSFont.systemFont(ofSize: 10)])
                text.addAttribute(.backgroundColor, value: NSColor.red, range: NSRange(location: 1, length: 1))
                text.draw(in: NSRect(x: 5, y: 7, width: 50, height: 20))
            }
            view.needsDisplay = true
            platform.runPostedWork()
            let marked = view.headlessCanvas?.commands ?? []
            XCTAssertEqual(marked.count, 2)
            guard case .fill(let path, _, _)? = marked.first, case .rect(let box)? = path.elements.first else {
                return XCTFail("expected a fill, not \(marked.map(describe))")
            }
            XCTAssertGreaterThan(box.minX, 9)
            XCTAssertEqual(box.minY, 7)
            XCTAssertEqual(box.height, 12, accuracy: 0.1)
            view.drawing = { _ in
                NSAttributedString(string: "ab", attributes: [.font: NSFont.systemFont(ofSize: 10)]).draw(at: NSPoint(x: 5, y: 7))
            }

            // In an unflipped view the text's box is turned the right way up:
            // mirrored about its own midline, 7 + 19 = 26.
            view.flipped = false
            view.needsDisplay = true
            platform.runPostedWork()
            XCTAssertEqual(Array(view.headlessCanvas?.commands.map(describe).prefix(6) ?? []), [
                "save", "concat(1,0,0,-1,0,100)",
                "save", "concat(1,0,0,-1,0,26)", "text(ab)[5,7,12,12]", "restore",
            ])
        }
    }

    func testColorConversionAndBlending() {
        // Calibrated (generic) RGB is taken as sRGB: an approximation.
        let calibrated = NSColor(calibratedRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        let converted = calibrated.usingColorSpace(.sRGB)
        XCTAssertEqual([converted?.redComponent, converted?.greenComponent, converted?.blueComponent], [0.2, 0.4, 0.6])
        XCTAssertEqual(converted?.colorSpace, .sRGB)

        // A grey becomes three equal components, and back.
        let gray = NSColor(white: 0.25, alpha: 0.5).usingColorSpace(.sRGB)
        XCTAssertEqual([gray?.redComponent, gray?.greenComponent, gray?.blueComponent, gray?.alphaComponent], [0.25, 0.25, 0.25, 0.5])
        XCTAssertEqual(NSColor.white.usingColorSpace(.genericGray)?.whiteComponent, 1)
        XCTAssertEqual(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1).usingColorSpace(.genericGamma22Gray)?.whiteComponent ?? 0, 1, accuracy: 1e-9)

        // Display P3 has its own primaries: its red is outside sRGB, and
        // sRGB's red is inside it.
        let p3Red = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1).usingColorSpace(.extendedSRGB)
        XCTAssertEqual(p3Red?.redComponent ?? 0, 1.093, accuracy: 0.001)
        XCTAssertEqual(p3Red?.greenComponent ?? 0, -0.227, accuracy: 0.001)
        let back = p3Red?.usingColorSpace(.displayP3)
        XCTAssertEqual(back?.redComponent ?? 0, 1, accuracy: 1e-4)
        XCTAssertEqual(back?.greenComponent ?? 1, 0, accuracy: 1e-4)

        // Blending mixes the components and gives calibrated RGB.
        let gold = NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)
        let blended = gold.blended(withFraction: 0.25, of: .white)
        XCTAssertEqual(blended?.colorSpace, .genericRGB)
        XCTAssertEqual(blended?.redComponent ?? 0, 1, accuracy: 1e-12)
        XCTAssertEqual(blended?.greenComponent ?? 0, 0.85, accuracy: 1e-12)
        XCTAssertEqual(blended?.blueComponent ?? 0, 0.25, accuracy: 1e-12)
        XCTAssertEqual(gold.blended(withFraction: 0, of: .black)?.greenComponent, 0.8)
        XCTAssertEqual(gold.blended(withFraction: 2, of: .black)?.redComponent, 0)

        // Core Graphics colours, both ways.
        XCTAssertEqual(gold.cgColor, CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1))
        XCTAssertTrue(NSColor(cgColor: CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1))?.isEqual(gold) == true)
        XCTAssertEqual(NSColor.black.cgColor.components, [0, 1])
    }

    func testBezierPathGeometry() {
        let oval = NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 20, height: 10))
        XCTAssertEqual(oval.elementCount, 6)
        XCTAssertEqual(oval.bounds.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(oval.bounds.width, 20, accuracy: 1e-9)
        XCTAssertEqual(oval.bounds.height, 10, accuracy: 1e-9)
        XCTAssertTrue(oval.contains(NSPoint(x: 10, y: 5)))
        XCTAssertFalse(oval.contains(NSPoint(x: 1, y: 1)), "the corner of the bounding box is outside the oval")

        let rounded = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 20, height: 20), xRadius: 6, yRadius: 6)
        XCTAssertTrue(rounded.contains(NSPoint(x: 10, y: 1)))
        XCTAssertFalse(rounded.contains(NSPoint(x: 0.5, y: 0.5)))

        // A quarter circle of radius 10 about the origin, counterclockwise from 0 to 90 degrees.
        let arc = NSBezierPath()
        arc.appendArc(withCenter: .zero, radius: 10, startAngle: 0, endAngle: 90)
        XCTAssertEqual(arc.elementCount, 2)
        XCTAssertEqual(arc.currentPoint.x, 0, accuracy: 1e-9)
        XCTAssertEqual(arc.currentPoint.y, 10, accuracy: 1e-9)
        // Clockwise from 0 to 90 goes the long way round: three quarters.
        let long = NSBezierPath()
        long.appendArc(withCenter: .zero, radius: 10, startAngle: 0, endAngle: 90, clockwise: true)
        XCTAssertEqual(long.elementCount, 4)
        XCTAssertEqual(long.bounds.minY, -10, accuracy: 1e-3)

        XCTAssertEqual(NSBezierPath(cgPath: oval.cgPath).elementCount, 6)
    }
}
