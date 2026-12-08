@testable import WSUAppKit
import WSUObjectiveC
import WSUPlatform
import XCTest

/// Draws its bounds in the label colour.
private final class LabelView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.setFill()
        NSBezierPath(rect: bounds).fill()
    }
}

/// Receives colour actions.
private final class ColorLog: NSObject {
    var log: [String] = []
    func wellChanged(_ sender: Any?) { log.append("well") }
    func panelChanged(_ sender: Any?) { log.append("panel") }

    static let register: Void = {
        _objcRegisterMethod(ColorLog.self, "wellChanged:") { o, a in o.wellChanged(a[0]) }
        _objcRegisterMethod(ColorLog.self, "panelChanged:") { o, a in o.panelChanged(a[0]) }
    }()
}

/// A colour well that records its activations, as LAD's does to place the panel.
private final class RecordingWell: NSColorWell {
    var log: [String] = []
    override func activate(_ exclusive: Bool) {
        log.append("activate(\(exclusive))")
        super.activate(exclusive)
    }
    override func deactivate() {
        log.append("deactivate")
        super.deactivate()
    }
}

/// A view that drags a string out when the mouse is dragged in it.
private final class DragSourceView: NSView, NSDraggingSource {
    var mask: NSDragOperation = [.copy]
    var log: [String] = []
    var session: NSDraggingSession?

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        log.append("mask(\(context == .withinApplication ? "within" : "outside"))")
        return mask
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        log.append("willBegin(\(Int(screenPoint.x)),\(Int(screenPoint.y)))")
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        log.append("ended(\(operation.rawValue))")
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard session == nil else { return }
        let item = NSDraggingItem(pasteboardWriter: "Bracket" as NSString)
        item.setDraggingFrame(bounds, contents: nil)
        session = beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) { log.append("mouseUp") }
}

/// A destination that records who the drag came from.
private final class DropView: NSView {
    var sources: [Any?] = []
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        sources.append(sender.draggingSource)
        return .copy
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        sources.append(sender.draggingPasteboard.string(forType: .string))
        return true
    }
}

/// What LAD's application delegate does when launching finishes.
private final class LaunchDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.applicationIconImage = NSImage(size: NSSize(width: 16, height: 16))
        NSApp.dockTile.display()
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class ColorsCursorsDragsTests: XCTestCase {
    @MainActor
    private func setUpPlatform() -> HeadlessPlatform {
        let platform = installHeadlessPlatform()
        NSApplication.shared._resetMenusAndPanels()
        _ = ColorLog.register
        return platform
    }

    // MARK: Launching

    func testWhatLADsLaunchReaches() {
        onMainActor {
            let platform = setUpPlatform()
            let delegate = LaunchDelegate()
            NSApp.delegate = delegate
            platform.launch(delegate: NSApp._platformDelegate)
            XCTAssertEqual(NSApp.activationPolicy(), .regular)
            XCTAssertFalse(NSWindow.allowsAutomaticWindowTabbing)
            XCTAssertEqual(NSApp.applicationIconImage?.size, NSSize(width: 16, height: 16), "the icon is kept")
            XCTAssertEqual(platform.applicationIcon?.size, CGSize(width: 16, height: 16), "and shown, drawn as it draws")
            XCTAssertFalse(NSApp.setActivationPolicy(.accessory), "Windows has no accessory applications")
            XCTAssertEqual(NSApp.activationPolicy(), .regular)
            NSWindow.allowsAutomaticWindowTabbing = true
            NSApp.delegate = nil
        }
    }

    func testFrameAutosave() {
        onMainActor {
            _ = setUpPlatform()
            let name = "WSUTest-" + UUID().uuidString
            let key = "NSWindow Frame \(name)"
            defer { _wsuStandardDefaults.removeObject(forKey: key) }
            let window = makeShownWindow()
            XCTAssertTrue(window.setFrameAutosaveName(name))
            XCTAssertEqual(_wsuStandardDefaults.string(forKey: key), "100 200 400 332 0 40 1920 1040 ")
            window.setFrameOrigin(NSPoint(x: 300, y: 250))
            XCTAssertEqual(_wsuStandardDefaults.string(forKey: key)?.hasPrefix("300 250 400 332 "), true, "a move is saved")

            let other = makeShownWindow()
            XCTAssertFalse(other.setFrameAutosaveName(name), "another window has the name")
            XCTAssertTrue(window.setFrameAutosaveName(""))
            XCTAssertTrue(other.setFrameAutosaveName(name))
            XCTAssertEqual(other.frame, NSRect(x: 300, y: 250, width: 400, height: 332), "the saved frame is restored")
        }
    }

    // MARK: System colours

    func testSystemColorsFollowTheAppearance() {
        onMainActor {
            let platform = setUpPlatform()
            func components(_ color: NSColor) -> [CGFloat] {
                let rgb = color.usingColorSpace(.sRGB)!
                return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { ($0 * 1000).rounded() / 1000 }
            }
            let dark = NSAppearance(named: .darkAqua)!
            let light = NSAppearance(named: .aqua)!
            var values: [[CGFloat]] = []
            light.performAsCurrentDrawingAppearance { values.append(components(.labelColor)) }
            dark.performAsCurrentDrawingAppearance { values.append(components(.labelColor)) }
            light.performAsCurrentDrawingAppearance { values.append(components(.systemBlue)) }
            dark.performAsCurrentDrawingAppearance { values.append(components(.systemBlue)) }
            dark.performAsCurrentDrawingAppearance { values.append(components(.windowBackgroundColor)) }
            XCTAssertEqual(values, [
                [0, 0, 0, 0.85], [1, 1, 1, 0.85],
                [0, 0.478, 1, 1], [0.039, 0.518, 1, 1],
                [0.196, 0.196, 0.196, 1],
            ])
            XCTAssertEqual(components(.controlAccentColor), [0, 0.471, 0.831, 1], "the accent is the platform's")
            for color in [NSColor.labelColor, .secondaryLabelColor, .controlAccentColor, .systemRed, .systemOrange, .systemYellow,
                          .systemGreen, .systemMint, .systemTeal, .systemCyan, .systemBlue, .systemIndigo, .systemPurple,
                          .systemPink, .systemBrown, .systemGray, .separatorColor, .textBackgroundColor,
                          .controlBackgroundColor, .selectedContentBackgroundColor, .selectedTextBackgroundColor] {
                XCTAssertNotNil(color.usingColorSpace(.sRGB), "every system colour SwiftUI names has values")
            }
            _ = platform
        }
    }

    func testAViewDrawsSystemColorsInItsAppearance() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let view = LabelView(frame: rect(0, 0, 10, 10))
            view.appearance = NSAppearance(named: .darkAqua)
            window.contentView?.addSubview(view)
            window.displayIfNeeded()
            let fills = (view.headlessCanvas?.commands ?? []).compactMap { command -> PlatformColor? in
                guard case .fill(_, .color(let color), _) = command else { return nil }
                return color
            }
            XCTAssertEqual(fills, [PlatformColor(red: 1, green: 1, blue: 1, alpha: 0.85)])
        }
    }

    func testDynamicColorsAndCopies() {
        onMainActor {
            _ = setUpPlatform()
            let dynamic = NSColor(name: "Panel") { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .labelColor : NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            }
            XCTAssertEqual(dynamic.type, .catalog)
            var reds: [CGFloat] = []
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                reds.append(dynamic.usingColorSpace(.sRGB)!.redComponent)
            }
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
                let resolved = dynamic.usingColorSpace(.sRGB)!
                reds.append(resolved.redComponent)
                reds.append(resolved.alphaComponent)
            }
            XCTAssertEqual(reds, [1, 1, 0.85], "a provider that gives a system colour is resolved in turn")

            let copy = NSColor(_copying: dynamic)
            XCTAssertTrue(copy.isEqual(dynamic))
            XCTAssertEqual(copy.hash, dynamic.hash)
            XCTAssertTrue(NSColor(_copying: .labelColor).isEqual(NSColor.labelColor))
            let rgb = NSColor(srgbRed: 0.25, green: 0.5, blue: 0.75, alpha: 1)
            XCTAssertTrue(NSColor(_copying: rgb).isEqual(rgb))
        }
    }

    // MARK: The colour panel

    func testColorPanelAndWells() {
        onMainActor {
            let platform = setUpPlatform()
            let actions = ColorLog()
            let panel = NSColorPanel.shared
            panel.setTarget(actions)
            panel.setAction(Selector("panelChanged:"))
            panel.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            XCTAssertEqual(actions.log, [], "setting the colour sends no action")
            XCTAssertFalse(platform.colorPanel.isVisible)

            NSApp.orderFrontColorPanel(nil)
            XCTAssertTrue(platform.colorPanel.isVisible)
            XCTAssertTrue(panel.isVisible)
            XCTAssertFalse(panel.headless.isVisible, "the panel's own window is never shown")
            XCTAssertEqual(platform.colorPanel.color, PlatformColor(red: 1, green: 0, blue: 0))

            let notifications = NotificationRecorder([NSColorPanel.colorDidChangeNotification])
            platform.colorPanel.userChooses(PlatformColor(red: 0, green: 1, blue: 0))
            XCTAssertEqual(panel.color.usingColorSpace(.sRGB)?.greenComponent, 1)
            XCTAssertEqual(actions.log, ["panel"])
            XCTAssertEqual(notifications.names, ["NSColorPanelColorDidChangeNotification"])

            // A well connects to the panel.
            panel.setAction(nil)
            actions.log = []
            let well = NSColorWell(frame: rect(0, 0, 44, 24))
            well.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            well.target = actions
            well.action = Selector("wellChanged:")
            well.activate(true)
            XCTAssertTrue(well.isActive)
            XCTAssertEqual(platform.colorPanel.color, PlatformColor(red: 0, green: 0, blue: 1))
            platform.colorPanel.userChooses(PlatformColor(red: 1, green: 1, blue: 0))
            XCTAssertEqual(well.color.usingColorSpace(.sRGB)?.redComponent, 1)
            XCTAssertEqual(actions.log, ["well"])

            let other = NSColorWell(frame: .zero)
            other.activate(true)
            XCTAssertFalse(well.isActive, "an exclusive activation deactivates the others")
            other.deactivate()
            panel.orderOut(nil)
            XCTAssertFalse(platform.colorPanel.isVisible)
        }
    }

    /// The colours a view filled and stroked when it last drew.
    @MainActor
    private func paints(of view: NSView) -> (fills: [PlatformColor], strokes: [PlatformColor]) {
        var fills: [PlatformColor] = [], strokes: [PlatformColor] = []
        for command in view.headlessCanvas?.commands ?? [] {
            switch command {
            case .fill(_, .color(let color), _): fills.append(color)
            case .stroke(_, .color(let color), _): strokes.append(color)
            default: break
            }
        }
        return (fills, strokes)
    }

    func testAColorWellDrawsItsColorInABezelWhoseBorderShowsWhenItIsActive() {
        onMainActor {
            _ = setUpPlatform()
            let window = makeShownWindow()
            let well = NSColorWell(frame: rect(10, 20, 44, 24))
            well.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
            window.contentView?.addSubview(well)
            window.displayIfNeeded()
            let red = PlatformColor(red: 1, green: 0, blue: 0)
            let separator = NSColor.separatorColor._platformColor, accent = NSColor.controlAccentColor._platformColor
            XCTAssertNotEqual(separator, accent)
            var drawn = paints(of: well)
            XCTAssertEqual(drawn.fills, [NSColor.controlColor._platformColor, red], "the bezel, then the colour")
            XCTAssertEqual(drawn.strokes, [separator, separator], "the bezel's border, then the colour's")

            well.activate(true)
            window.displayIfNeeded()
            drawn = paints(of: well)
            XCTAssertEqual(drawn.fills.last, red)
            XCTAssertEqual(drawn.strokes, [accent, separator], "an active well's border is highlighted")

            well.deactivate()
            well.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            window.displayIfNeeded()
            drawn = paints(of: well)
            XCTAssertEqual(drawn.fills.last, PlatformColor(red: 0, green: 0, blue: 1), "a new colour is drawn")
            XCTAssertEqual(drawn.strokes.first, separator)

            // Borderless, the colour alone.
            well.isBordered = false
            window.displayIfNeeded()
            drawn = paints(of: well)
            XCTAssertEqual(drawn.fills, [PlatformColor(red: 0, green: 0, blue: 1)])
            XCTAssertEqual(drawn.strokes, [])
        }
    }

    func testAClickOnAColorWellActivatesItAndShowsTheColorPanel() {
        onMainActor {
            let platform = setUpPlatform()
            let actions = ColorLog()
            let window = makeShownWindow()
            let well = RecordingWell(frame: rect(10, 20, 44, 24))
            well.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
            well.target = actions
            well.action = Selector("wellChanged:")
            window.contentView?.addSubview(well)
            // Content (32, 268) is the well's centre: its top-left is at (10, 256).
            let centre = CGPoint(x: 32, y: 268)

            XCTAssertTrue(window.headless.userClick(at: centre))
            XCTAssertEqual(well.log, ["activate(true)"], "the subclass's override runs")
            XCTAssertTrue(well.isActive)
            XCTAssertTrue(platform.colorPanel.isVisible)
            XCTAssertEqual(platform.colorPanel.color, PlatformColor(red: 0, green: 0, blue: 1))
            XCTAssertEqual(actions.log, [], "a click sends no action")

            // The user picks a colour: the well takes it and sends its action.
            platform.colorPanel.userChooses(PlatformColor(red: 1, green: 1, blue: 0))
            XCTAssertEqual(well.color.usingColorSpace(.sRGB)?.redComponent, 1)
            XCTAssertEqual(actions.log, ["well"])

            // A second click deactivates it; the panel stays.
            XCTAssertTrue(window.headless.userClick(at: centre))
            XCTAssertEqual(well.log, ["activate(true)", "deactivate"])
            XCTAssertFalse(well.isActive)
            XCTAssertTrue(platform.colorPanel.isVisible)
            platform.colorPanel.userChooses(PlatformColor(red: 0, green: 1, blue: 0))
            XCTAssertEqual(actions.log, ["well"], "an inactive well does not follow the panel")

            // A press released outside the well is no click.
            well.log = []
            window.headless.userPointerDown(at: centre)
            window.headless.userPointerUp(at: CGPoint(x: 200, y: 100))
            XCTAssertEqual(well.log, [])

            // Disabled, or borderless, a click does nothing.
            well.isEnabled = false
            window.headless.userClick(at: centre)
            well.isEnabled = true
            well.isBordered = false
            window.headless.userClick(at: centre)
            XCTAssertEqual(well.log, [])
            XCTAssertFalse(well.isActive)

            // A minimal well with a pull-down target and action sends it.
            well.isBordered = true
            well.colorWellStyle = .minimal
            well.pulldownTarget = actions
            well.pulldownAction = Selector("panelChanged:")
            actions.log = []
            window.headless.userClick(at: centre)
            XCTAssertEqual(actions.log, ["panel"])
            XCTAssertEqual(well.log, [])
        }
    }

    // MARK: Cursors

    func testACursorFromAnImage() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let pixels = Data(repeating: 255, count: 16 * 16 * 4)
            let image = NSImage(_platformImage: platform.makeImage(pixels: pixels, width: 16, height: 16, bytesPerRow: 64,
                                                                   format: .rgba8Premultiplied, scale: 1)!)
            let cursor = NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 4))
            cursor.set()
            XCTAssertTrue(NSCursor.current === cursor)
            XCTAssertNotNil(window.headless.rootElement.cursorImage)
            XCTAssertEqual(window.headless.rootElement.cursorHotSpot, CGPoint(x: 3, y: 4), "measured from the top left, as AppKit does")
            let later = makeShownWindow()
            XCTAssertNotNil(later.headless.rootElement.cursorImage, "a new window shows the current cursor")

            NSCursor.pointingHand.set()
            XCTAssertNil(window.headless.rootElement.cursorImage)
            XCTAssertEqual(window.headless.rootElement.cursor, .pointingHand)
        }
    }

    func testHidingTheCursor() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            XCTAssertFalse(platform.isPointerHidden)
            NSCursor.hide()
            NSCursor.hide()
            XCTAssertTrue(platform.isPointerHidden)
            NSCursor.unhide()
            XCTAssertTrue(platform.isPointerHidden, "until every hide() is balanced")
            NSCursor.pointingHand.set()
            window.headless.userPointerMove(to: CGPoint(x: 10, y: 10))
            XCTAssertTrue(platform.isPointerHidden, "whichever cursor is current, and a move does not show it")
            NSCursor.unhide()
            XCTAssertFalse(platform.isPointerHidden)
            NSCursor.unhide()
            NSCursor.hide()
            XCTAssertTrue(platform.isPointerHidden, "an unhide() with nothing to balance is not counted")
            NSCursor.unhide()
            XCTAssertFalse(platform.isPointerHidden)

            NSCursor.setHiddenUntilMouseMoves(true)
            XCTAssertTrue(platform.isPointerHidden)
            window.headless.userPointerMove(to: CGPoint(x: 10, y: 10))
            XCTAssertTrue(platform.isPointerHidden, "a move to where the pointer is is no move")
            window.headless.userPointerMove(to: CGPoint(x: 20, y: 10))
            XCTAssertFalse(platform.isPointerHidden, "the mouse moving shows it")
            NSCursor.setHiddenUntilMouseMoves(true)
            platform.userMovesPointerOutside(to: CGPoint(x: -500, y: -500))
            XCTAssertFalse(platform.isPointerHidden, "outside the app's windows too")
            NSCursor.setHiddenUntilMouseMoves(true)
            NSCursor.setHiddenUntilMouseMoves(false)
            XCTAssertFalse(platform.isPointerHidden)

            NSCursor.hide()
            NSCursor.setHiddenUntilMouseMoves(true)
            window.headless.userPointerMove(to: CGPoint(x: 30, y: 10))
            XCTAssertTrue(platform.isPointerHidden, "hide() holds over a move")
            NSCursor.unhide()
            XCTAssertFalse(platform.isPointerHidden)
        }
    }

    // MARK: Dragging out

    func testDraggingOutOfAView() {
        onMainActor {
            let platform = setUpPlatform()
            let window = makeShownWindow()
            let source = DragSourceView(frame: rect(10, 20, 100, 50))
            source.mask = [.copy, .move]
            let target = DropView(frame: rect(200, 20, 100, 50))
            target.registerForDraggedTypes([.string])
            window.contentView?.addSubview(source)
            window.contentView?.addSubview(target)

            window.headless.userPointerDown(at: CGPoint(x: 30, y: 240))
            window.headless.userPointerMove(to: CGPoint(x: 35, y: 240))
            guard let drag = platform.activeDrag else { return XCTFail("no drag began") }
            XCTAssertEqual(drag.items, [DataItem(type: "public.utf8-plain-text", data: Data("Bracket".utf8))])
            XCTAssertEqual(drag.allowed, [.copy, .move])
            XCTAssertTrue(drag.source === source.headless)
            XCTAssertEqual(source.log, ["mask(outside)", "mask(within)", "willBegin(135,260)"])

            drag.drop(at: CGPoint(x: 250, y: 240))
            XCTAssertEqual(target.sources.count, 2)
            XCTAssertTrue(target.sources[0] as AnyObject === source, "a drag from the application has its source")
            XCTAssertEqual(target.sources[1] as? String, "Bracket")
            XCTAssertEqual(source.log.last, "ended(\(NSDragOperation.copy.rawValue))")
            window.headless.userPointerUp(at: CGPoint(x: 250, y: 240))
            XCTAssertFalse(source.log.contains("mouseUp"), "AppKit sends no mouse-up after a drag")
        }
    }
}
