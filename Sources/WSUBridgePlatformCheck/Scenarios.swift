import Foundation
import WSUBridgePlatform
import WSUPlatform

/// What happened, in order, for checking sequences of callbacks.
@MainActor
final class EventLog {
    var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
    func count(_ entry: String) -> Int { entries.filter { $0 == entry }.count }
}

@MainActor
final class WindowRecorder: PlatformWindowDelegate {
    var resizes: [CGSize] = []
    var moves: [CGPoint] = []
    var activations: [Bool] = []
    var closes = 0
    var shouldCloseAnswer = true

    func windowShouldClose(_ window: any PlatformWindow) -> Bool { shouldCloseAnswer }
    func windowDidClose(_ window: any PlatformWindow) { closes += 1 }
    func window(_ window: any PlatformWindow, didChangeActivation isActive: Bool) { activations.append(isActive) }
    func window(_ window: any PlatformWindow, didResizeContentTo size: CGSize) { resizes.append(size) }
    func window(_ window: any PlatformWindow, didMoveTo origin: CGPoint) { moves.append(origin) }
    func window(_ window: any PlatformWindow, didChangeScaleTo scale: Double) {}
    func window(_ window: any PlatformWindow, didChangeMinimized isMinimized: Bool) {}
    func window(_ window: any PlatformWindow, didChangeOcclusion isVisible: Bool) {}
}

let red = PlatformColor(red: 1, green: 0, blue: 0)
let green = PlatformColor(red: 0, green: 1, blue: 0)
let blue = PlatformColor(red: 0, green: 0, blue: 1)

func same(_ a: AnyObject?, _ b: AnyObject?) -> Bool { a === b }

func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1) -> Bool { abs(a - b) <= tolerance }

/// A scenario: a name, whether it waits on parts of the bridge other
/// packages are writing, and its body.
struct Scenario {
    var name: String
    /// Runs only when named: it needs bridge functions that answer "not
    /// implemented" on this branch, and so stops the program there.
    var isPending = false
    var run: @MainActor (Harness, Runner) async -> Void
}

@MainActor
let scenarios: [Scenario] = [
    Scenario(name: "launch", run: launchScenario),
    Scenario(name: "window", run: windowScenario),
    Scenario(name: "elements", run: elementsScenario),
    Scenario(name: "shadow-casters", run: shadowCasterScenario),
    Scenario(name: "text", run: textScenario),
    Scenario(name: "focus", run: focusScenario),
    Scenario(name: "input", run: inputScenario),
    Scenario(name: "callbacks", run: callbackSafetyScenario),
    Scenario(name: "clipboard", run: clipboardScenario),
    Scenario(name: "images", run: imagesScenario),
    Scenario(name: "lifetime", run: lifetimeScenario),
    Scenario(name: "revision2", run: revisionTwoScenario),
    Scenario(name: "revision2-controls", run: revisionTwoControlsScenario),
    Scenario(name: "element-at", run: elementAtScenario),
    Scenario(name: "full-screen", run: fullScreenScenario),
    Scenario(name: "cg-text", run: coreGraphicsTextScenario),
    Scenario(name: "automation", run: automationScenario),
    Scenario(name: "transparency", run: transparencyScenario),
    Scenario(name: "pointer-hiding", run: pointerHidingScenario),
    Scenario(name: "file-promises", run: filePromiseScenario),
    Scenario(name: "web-page", run: webPageScenario),
    Scenario(name: "controls", isPending: true, run: controlsScenario),
    Scenario(name: "fields", isPending: true, run: fieldsScenario),
    Scenario(name: "scroll", isPending: true, run: scrollScenario),
    Scenario(name: "menus", isPending: true, run: menusScenario),
    Scenario(name: "canvas", isPending: true, run: canvasScenario),
    Scenario(name: "popover", isPending: true, run: popoverScenario),
    Scenario(name: "swapchain", isPending: true, run: swapChainScenario),
    Scenario(name: "missing-export", isPending: true, run: missingExportScenario),
]

// MARK: Application and main queue

@MainActor
final class Flags: @unchecked Sendable {
    var mainQueue: Bool?
    var task = false
    var posted: Bool?
    var hop: Bool?
}

@MainActor
func launchScenario(_ h: Harness, _ runner: Runner) async {
    h.check(runner.launches == 1, "applicationDidLaunch was called once (\(runner.launches))")
    if h.isHeadless {
        h.check(Platform.current is HeadlessPlatform, "the headless platform is installed")
    } else {
        h.check(Platform.current is BridgePlatform, "linking WSUBridgePlatform made it the default platform: "
            + "\(type(of: Platform.current))")
        if let bridge = Platform.current as? BridgePlatform {
            Harness.log("  note the bridge was loaded from \(bridge.library.path)")
            if !bridge.library.missingFunctions.isEmpty {
                Harness.log("  note the DLL lacks \(bridge.library.missingFunctions.joined(separator: ", "))")
            }
        }
    }
    let flags = Flags()
    DispatchQueue.main.async { MainActor.assumeIsolated { flags.mainQueue = Thread.isMainThread } }
    Task { @MainActor in flags.task = true }
    let platform = h.platform
    DispatchQueue.global().async {
        platform.post { flags.posted = Thread.isMainThread }
        DispatchQueue.main.async { MainActor.assumeIsolated { flags.hop = Thread.isMainThread } }
    }
    await h.waitUntil { flags.mainQueue != nil && flags.task && flags.posted != nil && flags.hop != nil }
    h.check(flags.mainQueue == true, "DispatchQueue.main runs on the main thread under the platform's loop")
    h.check(flags.task, "Task { @MainActor } runs under the platform's loop")
    h.check(flags.posted == true, "post from a background thread runs on the main thread")
    h.check(flags.hop == true, "a background thread's DispatchQueue.main.async lands on the main thread")

    let waits = runner.willWaits
    await h.turns(3)
    await h.waitUntil { runner.willWaits > waits }
    h.check(runner.willWaits > waits, "applicationWillWait runs as the loop goes idle (\(waits) -> \(runner.willWaits))")
    let appearance = h.platform.appearance
    h.check(appearance.accent.alpha > 0, "the system appearance has an accent colour (dark: \(appearance.isDark))")
    let screens = h.platform.screens
    h.check(screens.contains(where: \.isPrimary) && screens.allSatisfy { $0.scale > 0 },
            "there is a primary screen, and every screen has a scale (\(screens.count) screens)")
}

// MARK: Windows

@MainActor
func windowScenario(_ h: Harness, _ runner: Runner) async {
    let window = h.platform.makeWindow(style: [.titled, .closable, .resizable])
    let recorder = WindowRecorder()
    window.delegate = recorder
    window.title = "WSU platform check"
    h.check(window.title == "WSU platform check", "the title reads back")
    h.check(window.style == [.titled, .closable, .resizable], "the style reads back")

    window.contentSize = CGSize(width: 240, height: 160)
    let resizedAtOnce = recorder.resizes.last == CGSize(width: 240, height: 160)
    Harness.log("  note the delegate hears a programmatic resize " + (resizedAtOnce ? "before the setter returns" : "later"))
    await h.waitUntil { recorder.resizes.last == CGSize(width: 240, height: 160) }
    h.check(recorder.resizes.last == CGSize(width: 240, height: 160),
            "the delegate hears the content resize (\(recorder.resizes))")
    h.check(window.contentSize == CGSize(width: 240, height: 160), "contentSize reads back: \(window.contentSize)")
    h.check(window.root.frame == CGRect(x: 0, y: 0, width: 240, height: 160), "the root fills the content area: \(window.root.frame)")
    let titleBar = window.titleBarHeight
    h.check(titleBar > 0, "a titled window has a title bar (\(titleBar) points)")

    let target = h.cornerFrame(width: 240, height: 160 + titleBar)
    window.frame = target
    await h.waitUntil { !recorder.moves.isEmpty }
    let frame = window.frame
    h.check(close(frame.minX, target.minX) && close(frame.minY, target.minY) && close(frame.width, target.width)
            && close(frame.height, target.height), "the frame reads back: set \(target), read \(frame)")
    h.check(!recorder.moves.isEmpty, "the delegate hears the move (\(recorder.moves))")
    let content = window.contentSize
    let border = (width: frame.width - content.width, height: frame.height - titleBar - content.height)
    // The bridge's frame is the window's visible bounds, which include the
    // thin border Windows draws round the sides and bottom; the headless
    // window has none.
    h.check(border.width >= 0 && border.width <= 4 && border.height >= 0 && border.height <= 4,
            "the content is the frame less the title bar and a thin border: frame \(frame.size), "
            + "content \(content), border \(border)")
    if border.width != 0 || border.height != 0 {
        Harness.log("  note DIFFERENCE: the frame is wider than the content by \(border.width) and taller than content "
            + "and title bar by \(border.height) points; the headless window has no side or bottom border")
    }

    window.minimumContentSize = CGSize(width: 100, height: 80)
    window.isDocumentEdited = true
    window.opacity = 0.9
    h.check(window.minimumContentSize == CGSize(width: 100, height: 80) && window.isDocumentEdited && window.opacity == 0.9,
            "minimum size, document-edited and opacity read back")

    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    h.check(window.isVisible, "shown")
    h.check(!window.isActive && !recorder.activations.contains(true), "shown without being activated")
    window.contentSize = CGSize(width: 260, height: 170)
    await h.waitUntil { recorder.resizes.last == CGSize(width: 260, height: 170) }
    h.check(recorder.resizes.last == CGSize(width: 260, height: 170), "resized while shown, the delegate hears it")
    h.check(window.scale > 0, "the window has a scale (\(window.scale))")

    window.hide()
    await h.waitUntil { !window.isVisible }
    h.check(!window.isVisible, "hidden")
    window.close()
    await h.waitUntil { recorder.closes > 0 }
    await h.turns(2)
    h.check(recorder.closes == 1, "close() calls windowDidClose once (\(recorder.closes))")
    h.check(!window.isVisible, "a closed window is not visible")
    h.check(window.contentSize == CGSize(width: 260, height: 170), "a closed window keeps its last size: \(window.contentSize)")
}

// MARK: Elements, rendered

/// A hidden window to hang elements in for rendering. Never shown.
@MainActor
func makeStage(_ h: Harness, size: CGSize = CGSize(width: 200, height: 150)) -> any PlatformWindow {
    let stage = h.platform.makeWindow(style: [.titled])
    stage.contentSize = size
    return stage
}

@MainActor
func elementsScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let board = h.platform.makeContainer()
    board.frame = CGRect(x: 0, y: 0, width: 120, height: 80)
    board.background = .white
    stage.root.insertChild(board, at: nil)

    let box = h.platform.makeContainer()
    box.frame = CGRect(x: 10, y: 10, width: 30, height: 20)
    box.background = red
    board.insertChild(box, at: nil)

    let shape = h.platform.makeShape()
    shape.frame = CGRect(x: 10, y: 40, width: 30, height: 30)
    shape.setShape(PlatformPath([.ellipse(in: CGRect(x: 0, y: 0, width: 30, height: 30))]), fill: .color(green),
                   usesEvenOddFill: false, stroke: .color(.black), strokeStyle: StrokeStyle(lineWidth: 1))
    board.insertChild(shape, at: nil)

    var pixels = Data()
    for _ in 0..<(8 * 8) { pixels.append(contentsOf: [255, 0, 0, 255]) }
    let image = h.platform.makeImage(pixels: pixels, width: 8, height: 8, bytesPerRow: 32, format: .bgra8Premultiplied,
                                     scale: 1)
    h.check(image != nil, "an image is made from pixels")
    let imageView = h.platform.makeImageElement()
    imageView.frame = CGRect(x: 60, y: 40, width: 20, height: 20)
    imageView.setImage(image, interpolation: .none, tint: nil)
    board.insertChild(imageView, at: nil)

    let runs = [TextRun("Hi", font: FontDescription(size: 20, weight: 700), color: .black)]
    let measured = h.platform.measureText(runs, options: TextLayoutOptions(), proposed: CGSize(width: CGFloat.infinity,
                                                                                               height: .infinity))
    let text = h.platform.makeText()
    text.frame = CGRect(origin: CGPoint(x: 50, y: 6), size: measured)
    text.setText(runs, options: TextLayoutOptions())
    board.insertChild(text, at: nil)

    let clipped = h.platform.makeContainer()
    clipped.frame = CGRect(x: 90, y: 10, width: 20, height: 20)
    clipped.background = blue
    clipped.clip = .rect(CGRect(x: 0, y: 0, width: 10, height: 20))
    board.insertChild(clipped, at: nil)

    let faded = h.platform.makeContainer()
    faded.frame = CGRect(x: 90, y: 50, width: 20, height: 20)
    faded.background = .black
    faded.opacity = 0.5
    board.insertChild(faded, at: nil)

    // Read back.
    h.check(box.frame == CGRect(x: 10, y: 10, width: 30, height: 20) && box.background == red, "frame and background read back")
    h.check(clipped.clip == .rect(CGRect(x: 0, y: 0, width: 10, height: 20)), "the clip reads back")
    h.check(faded.opacity == 0.5, "opacity reads back")
    box.transform = PlatformTransform(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    box.shadow = PlatformShadow(color: .black, radius: 0, offset: .zero)
    box.shadow = nil
    box.cursor = .pointingHand
    box.tooltip = "a red box"
    box.isHitTestable = false
    box.isHitTestable = true
    box.accessibility = PlatformAccessibility(role: .group, label: "red box", identifier: "box")
    h.check(box.transform.isIdentity && box.shadow == nil && box.cursor == .pointingHand && box.tooltip == "a red box"
            && box.isHitTestable && box.accessibility.identifier == "box",
            "transform, shadow, cursor, tooltip, hit testing and accessibility read back")
    h.check(same(board.window, stage), "an element knows its window, as the same object")
    h.check(box.convertToWindow(CGPoint(x: 1, y: 1)) == CGPoint(x: 11, y: 11),
            "a point converts to window coordinates: \(box.convertToWindow(CGPoint(x: 1, y: 1)))")
    let detached = h.platform.makeContainer()
    h.check(detached.window == nil, "an element in no tree has no window")

    guard let bitmap = await h.render(board) else {
        if h.isHeadless { h.skip("pixels: the headless platform renders nothing") } else { h.check(false, "render gave pixels") }
        return
    }
    h.check(bitmap.width > 0 && close(CGFloat(Double(bitmap.width) / bitmap.scale), 120),
            "the render is the frame: \(bitmap.width)x\(bitmap.height) at \(bitmap.scale)")
    let checks: [(String, CGPoint, (Int, Int, Int))] = [
        ("the container's background", CGPoint(x: 25, y: 20), (255, 0, 0)),
        ("the shape's fill", CGPoint(x: 25, y: 55), (0, 255, 0)),
        ("the image", CGPoint(x: 70, y: 50), (0, 0, 255)),
        ("the board's white", CGPoint(x: 115, y: 75), (255, 255, 255)),
        ("the clip keeps the left half", CGPoint(x: 94, y: 20), (0, 0, 255)),
        ("the clip cuts the right half", CGPoint(x: 106, y: 20), (255, 255, 255)),
    ]
    for (what, point, (r, g, b)) in checks {
        let color = bitmap.color(at: point)
        h.check(color.isClose(to: r, g, b), "\(what) at \(point): \(color)")
    }
    let grey = bitmap.color(at: CGPoint(x: 100, y: 60))
    h.check(grey.isClose(to: 128, 128, 128, tolerance: 12), "half-opaque black over white is grey: \(grey)")
    h.check(bitmap.hasInk(in: text.frame), "the text draws ink inside its measured frame")
    stage.close()
}

// MARK: Text

@MainActor
func textScenario(_ h: Harness, _ runner: Runner) async {
    let runs = [TextRun("The quick brown fox ", font: FontDescription(size: 15), color: .black),
                TextRun("jumps", font: FontDescription(size: 15, weight: 700, isItalic: true), color: blue)]
    let options = TextLayoutOptions(lineSpacing: 2)
    let proposed = CGSize(width: 120, height: CGFloat.infinity)
    let before = h.platform.measureText(runs, options: options, proposed: proposed)
    h.check(before.width > 0 && before.width <= 120 && before.height > 0, "text is measured within the width: \(before)")
    let baselines = h.platform.textBaselines(runs, options: options, proposed: proposed)
    h.check(baselines.first > 0 && baselines.last > baselines.first && baselines.last < Double(before.height),
            "two lines: the baselines are inside the text (\(baselines))")
    let metrics = h.platform.metrics(for: FontDescription(size: 15))
    h.check(metrics.ascent > 0 && metrics.descent > 0 && metrics.lineHeight >= metrics.ascent,
            "font metrics: ascent \(metrics.ascent), descent \(metrics.descent), line \(metrics.lineHeight)")
    let unknown = h.platform.metrics(for: FontDescription(family: "No Such Family WSU", size: 15))
    h.check(unknown.ascent > 0, "an unknown family falls back to the system font")

    let window = h.platform.makeWindow(style: [.titled])
    window.contentSize = CGSize(width: 160, height: 80)
    window.frame = h.cornerFrame(width: 160, height: window.frame.height)
    let text = h.platform.makeText()
    text.frame = CGRect(origin: CGPoint(x: 10, y: 10), size: before)
    text.setText(runs, options: options)
    window.root.insertChild(text, at: nil)
    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    await h.turns(3)
    let after = h.platform.measureText(runs, options: options, proposed: proposed)
    h.check(after == before, "measured the same before and after it is shown: \(before), \(after)")
    if let bitmap = await h.render(text) {
        h.check(bitmap.hasInk(in: CGRect(origin: .zero, size: before)), "the shown text draws ink")
    } else if h.isHeadless {
        h.skip("pixels: the headless platform renders nothing")
    } else {
        h.check(false, "render gave pixels")
    }

    // A run's background: behind the run, and no part of what the text measures.
    let marked = [TextRun("one ", font: FontDescription(size: 15), color: .black),
                  TextRun("two", font: FontDescription(size: 15), color: .black, backgroundColor: red)]
    let plain = marked.map { TextRun($0.text, font: $0.font, color: $0.color) }
    let unlimited = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
    let size = h.platform.measureText(marked, options: TextLayoutOptions(), proposed: unlimited)
    h.check(size == h.platform.measureText(plain, options: TextLayoutOptions(), proposed: unlimited) && plain[1].backgroundColor == nil,
            "a run's background changes no measurement: \(size)")
    text.frame = CGRect(origin: CGPoint(x: 10, y: 10), size: size)
    text.setText(marked, options: TextLayoutOptions())
    await h.turns(3)
    if let bitmap = await h.render(text) {
        // Above the letters of each run: nothing is behind the first, its background behind the second.
        let before = bitmap.color(at: CGPoint(x: 2, y: 1)), behind = bitmap.color(at: CGPoint(x: size.width - 3, y: 1))
        h.check(behind.isClose(to: 255, 0, 0) && !before.isClose(to: 255, 0, 0),
                "the background is behind its run and not the one before it: \(behind), \(before)")
    } else if h.isHeadless {
        h.skip("a background's pixels: the headless platform renders nothing")
    } else {
        h.check(false, "render gave pixels")
    }
    text.isSelectable = true
    h.check(text.isSelectable, "selectable reads back")
    window.close()
}

// MARK: Focus

@MainActor
func focusScenario(_ h: Harness, _ runner: Runner) async {
    let window = makeStage(h)
    let log = EventLog()
    func focusable(_ name: String, x: Double) -> any PlatformElement {
        let element = h.platform.makeContainer()
        element.frame = CGRect(x: x, y: 10, width: 30, height: 30)
        element.isFocusable = true
        element.input.focusChanged = { log.add("\(name):\($0)") }
        window.root.insertChild(element, at: nil)
        return element
    }
    let a = focusable("a", x: 10)
    let b = focusable("b", x: 50)
    h.check(a.isFocusable, "focusable reads back")
    h.check(a.focus(), "focus() succeeds in a window that was never shown")
    h.check(same(window.focusedElement, a), "the window's focused element is the same object, at once")
    await h.waitUntil { log.entries.contains("a:true") }
    h.check(log.entries == ["a:true"], "focusChanged(true) (\(log.entries))")
    h.check(b.focus(), "focus moves to another element")
    await h.waitUntil { log.entries.contains("b:true") }
    h.check(log.entries == ["a:true", "a:false", "b:true"], "the old element hears the loss first (\(log.entries))")
    let plain = h.platform.makeContainer()
    window.root.insertChild(plain, at: nil)
    h.check(!plain.focus(), "an element that is not focusable cannot take focus")
    b.isHidden = true
    await h.waitUntil { log.entries.last == "b:false" }
    h.check(log.entries.last == "b:false" && window.focusedElement == nil,
            "a hidden element loses focus, and nothing takes its place (\(log.entries))")
    window.close()
}

// MARK: Input

@MainActor
func inputScenario(_ h: Harness, _ runner: Runner) async {
    let window = h.platform.makeWindow(style: [.titled])
    window.contentSize = CGSize(width: 200, height: 120)
    window.frame = h.cornerFrame(width: 200, height: window.frame.height)
    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    let log = EventLog()
    var downEvent: PointerEvent?

    let parent = h.platform.makeContainer()
    parent.frame = CGRect(x: 0, y: 0, width: 200, height: 120)
    parent.input.pointerDown = { _ in log.add("parent down"); return true }
    window.root.insertChild(parent, at: nil)

    let target = h.platform.makeContainer()
    target.frame = CGRect(x: 20, y: 20, width: 60, height: 40)
    var handlesDown = true
    target.input.pointerDown = { event in
        downEvent = event
        log.add("down")
        return handlesDown
    }
    target.input.pointerUp = { _ in log.add("up"); return true }
    parent.insertChild(target, at: nil)

    h.driver.press(window, at: CGPoint(x: 30, y: 35), button: .primary)
    h.driver.release(window, at: CGPoint(x: 30, y: 35), button: .primary)
    await h.turns(1)
    h.check(log.entries == ["down", "up"], "a press and release reach the element (\(log.entries))")
    if let event = downEvent {
        h.check(event.location == CGPoint(x: 10, y: 15) && event.windowLocation == CGPoint(x: 30, y: 35),
                "in the element's and the window's coordinates: \(event.location), \(event.windowLocation)")
        h.check(event.button == .primary && event.buttons.contains(.primary) && event.clickCount >= 1,
                "the button, the buttons held and the click count (\(event.clickCount))")
    } else {
        h.check(false, "the press carried an event")
    }

    log.entries = []
    handlesDown = false
    h.driver.press(window, at: CGPoint(x: 30, y: 35), button: .primary)
    h.driver.release(window, at: CGPoint(x: 30, y: 35), button: .primary)
    await h.turns(1)
    h.check(log.entries.prefix(2) == ["down", "parent down"], "an unhandled press goes on to the parent (\(log.entries))")

    let tracker = h.platform.makeContainer()
    tracker.frame = CGRect(x: 100, y: 20, width: 40, height: 40)
    tracker.tracksPointer = true
    tracker.input.pointerEntered = { _ in log.add("entered") }
    tracker.input.pointerExited = { _ in log.add("exited") }
    tracker.input.pointerMoved = { _ in log.add("moved"); return true }
    window.root.insertChild(tracker, at: nil)
    log.entries = []
    h.driver.move(window, to: CGPoint(x: 110, y: 30))
    h.driver.move(window, to: CGPoint(x: 112, y: 32))
    h.driver.move(window, to: CGPoint(x: 180, y: 100))
    await h.turns(1)
    h.check(log.entries == ["entered", "moved", "moved", "exited"], "tracking: enter, moves, exit (\(log.entries))")
    h.driver.leave(window)

    // Changing the tree from inside a callback.
    let added = EventLog()
    target.input.pointerDown = { _ in
        let child = h.platform.makeContainer()
        child.frame = CGRect(x: 0, y: 0, width: 5, height: 5)
        target.insertChild(child, at: nil)
        tracker.removeFromParent()
        added.add("changed")
        return true
    }
    h.driver.press(window, at: CGPoint(x: 30, y: 35), button: .primary)
    h.driver.release(window, at: CGPoint(x: 30, y: 35), button: .primary)
    await h.turns(1)
    h.check(added.entries == ["changed"] && tracker.window == nil, "a handler changes the tree under itself")
    window.close()
}

// MARK: Callbacks and lifetime

@MainActor
func callbackSafetyScenario(_ h: Harness, _ runner: Runner) async {
    let window = h.platform.makeWindow(style: [.titled])
    window.contentSize = CGSize(width: 200, height: 120)
    window.frame = h.cornerFrame(width: 200, height: window.frame.height)
    window.show(activating: false)
    await h.waitUntil { window.isVisible }
    let log = EventLog()
    let background = h.platform.makeContainer()
    background.frame = CGRect(x: 0, y: 0, width: 200, height: 120)
    background.input.pointerDown = { _ in log.add("background"); return true }
    window.root.insertChild(background, at: nil)

    // An object released from inside its own callback. Earlier scenarios'
    // objects are released on the main queue: let that run first.
    await h.turns(3)
    let handlesBefore = BridgePlatform.liveHandleCount
    var doomed: (any PlatformElement)? = h.platform.makeContainer()
    doomed?.frame = CGRect(x: 10, y: 10, width: 40, height: 40)
    doomed?.input.pointerDown = { _ in
        doomed?.removeFromParent()
        doomed = nil
        log.add("doomed")
        return true
    }
    background.insertChild(doomed!, at: nil)
    h.driver.press(window, at: CGPoint(x: 20, y: 20), button: .primary)
    h.driver.release(window, at: CGPoint(x: 20, y: 20), button: .primary)
    await h.turns(3)
    h.check(log.entries == ["doomed"] && doomed == nil, "an element releases itself from its own handler (\(log.entries))")
    if !h.isHeadless {
        h.check(BridgePlatform.liveHandleCount == handlesBefore,
                "and its handle is released afterwards (\(handlesBefore) -> \(BridgePlatform.liveHandleCount))")
    }

    // A callback arriving after the object is gone, before its release has run.
    log.entries = []
    var late: (any PlatformElement)? = h.platform.makeContainer()
    late?.frame = CGRect(x: 60, y: 10, width: 40, height: 40)
    late?.input.pointerDown = { _ in log.add("late"); return true }
    background.insertChild(late!, at: nil)
    late = nil
    // The element stays in the tree. Its Swift object is gone, and the work
    // that clears its callbacks is queued but has not run.
    h.driver.press(window, at: CGPoint(x: 70, y: 20), button: .primary)
    h.driver.release(window, at: CGPoint(x: 70, y: 20), button: .primary)
    let lateEntries = log.entries
    await h.turns(3)
    log.entries = []
    h.driver.press(window, at: CGPoint(x: 70, y: 20), button: .primary)
    h.driver.release(window, at: CGPoint(x: 70, y: 20), button: .primary)
    await h.turns(1)
    if h.isHeadless {
        // The headless tree holds its elements, and with them their handlers.
        h.check(lateEntries == ["late"] && log.entries == ["late"],
                "DIFFERENCE: on the headless platform an element its Swift owner dropped keeps its handlers while in the tree (\(lateEntries), \(log.entries))")
    } else {
        h.check(lateEntries == ["background"],
                "a late callback finds the box with no owner, is not handled, and the press goes on (\(lateEntries))")
        h.check(log.entries == ["background"], "once released, the element has no callbacks (\(log.entries))")
    }

    // A window closed from inside its own element's callback.
    let other = h.platform.makeWindow(style: [.titled])
    let recorder = WindowRecorder()
    other.delegate = recorder
    other.contentSize = CGSize(width: 120, height: 60)
    other.frame = h.cornerFrame(width: 120, height: other.frame.height)
    other.show(activating: false)
    await h.waitUntil { other.isVisible }
    let closer = h.platform.makeContainer()
    closer.frame = CGRect(x: 0, y: 0, width: 120, height: 60)
    closer.input.pointerUp = { [weak other] _ in
        other?.close()
        return true
    }
    closer.input.pointerDown = { _ in true }
    other.root.insertChild(closer, at: nil)
    h.driver.press(other, at: CGPoint(x: 10, y: 10), button: .primary)
    h.driver.release(other, at: CGPoint(x: 10, y: 10), button: .primary)
    await h.waitUntil { recorder.closes > 0 }
    h.check(recorder.closes == 1, "a handler closes its own window (\(recorder.closes))")

    // A render that completes after its element is gone.
    var element: (any PlatformElement)? = h.platform.makeContainer()
    element?.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
    element?.background = red
    var calls = 0
    var result: PlatformBitmap?
    element?.render { bitmap in
        calls += 1
        result = bitmap
    }
    element = nil
    await h.waitUntil { calls > 0 }
    await h.turns(3)
    h.check(calls == 1, "a render whose element was released completes once (\(calls))")
    if h.isHeadless {
        h.skip("pixels: the headless platform renders nothing")
    } else {
        h.check(result.map { $0.color(at: CGPoint(x: 5, y: 5)).isClose(to: 255, 0, 0) } ?? false,
                "with the element's pixels")
    }
    h.check(PendingCallbacks.count == 0 || h.isHeadless, "no callback is left pending (\(PendingCallbacks.count))")
    window.close()
}

// MARK: Clipboard

@MainActor
func clipboardScenario(_ h: Harness, _ runner: Runner) async {
    let saved = h.isHeadless ? nil : SavedClipboard.save()
    if let saved { Harness.log("  note saved \(saved.count) clipboard formats to put back") }
    defer { saved?.restore() }

    let clipboard = h.platform.clipboard
    let before = clipboard.changeCount
    let text = "WSU platform check \u{2713} \(UUID().uuidString)"
    let custom = Data([1, 2, 3, 0, 4])
    clipboard.set([
        DataItem(type: "public.utf8-plain-text", data: Data(text.utf8)),
        DataItem(type: "com.example.wsu-check", data: custom),
        // Keeps this test's contents out of the clipboard history.
        DataItem(type: "org.nspasteboard.TransientType", data: Data()),
    ])
    h.check(clipboard.changeCount > before, "the change count goes up (\(before) -> \(clipboard.changeCount))")
    let transient = "org.nspasteboard.TransientType"
    let types = clipboard.types
    h.check(types.filter { $0 != transient } == ["public.utf8-plain-text", "com.example.wsu-check"],
            "the types, in the order given: \(types)")
    if types.contains(transient) {
        // WSUBridge.h says the marker "is not listed among the types".
        Harness.log("  note FINDING: the transient marker is listed among the types, which the header says it is not")
    }
    h.check(clipboard.hasType("com.example.wsu-check") && !clipboard.hasType("public.png"), "hasType")
    let readText = clipboard.data(forType: "public.utf8-plain-text").map { String(decoding: $0, as: UTF8.self) }
    h.check(readText == text, "text round-trips: \(readText ?? "nil")")
    h.check(clipboard.data(forType: "com.example.wsu-check") == custom, "bytes of a custom type round-trip")
    h.check(clipboard.data(forType: "public.png") == nil, "a type not offered reads as nil")
    clipboard.set([])
    h.check(clipboard.types.isEmpty, "no items empties it")
}

// MARK: Images

@MainActor
func imagesScenario(_ h: Harness, _ runner: Runner) async {
    var bgra = Data()
    for index in 0..<8 { bgra.append(contentsOf: index % 2 == 0 ? [255, 0, 0, 255] : [0, 0, 255, 255]) }
    guard let image = h.platform.makeImage(pixels: bgra, width: 4, height: 2, bytesPerRow: 16,
                                           format: .bgra8Premultiplied, scale: 2) else {
        h.check(false, "an image is made from pixels")
        return
    }
    h.check(image.size == CGSize(width: 2, height: 1), "its size is in points: \(image.size)")
    h.check(!image.isTemplate, "an image from pixels is not a template")
    image.isTemplate = true
    h.check(image.isTemplate, "template reads back")
    if let pixels = image.pixels {
        let first = pixels.pixel(x: 0, y: 0), second = pixels.pixel(x: 1, y: 0)
        h.check(pixels.width == 4 && pixels.height == 2 && first.blue == 255 && second.red == 255,
                "the pixels read back (\(pixels.width)x\(pixels.height), \(first), \(second))")
    } else {
        h.check(false, "the pixels read back")
    }
    var rgba = Data()
    for _ in 0..<4 { rgba.append(contentsOf: [255, 0, 0, 255]) }
    let converted = h.platform.makeImage(pixels: rgba, width: 2, height: 2, bytesPerRow: 8, format: .rgba8Premultiplied,
                                         scale: 1)
    h.check(converted?.pixels?.pixel(x: 1, y: 1).red == 255, "RGBA pixels read back as BGRA")
    h.check(h.platform.makeImage(pixels: Data(count: 4), width: 4, height: 4, bytesPerRow: 16, format: .bgra8Premultiplied,
                                 scale: 1) == nil, "too few bytes make no image")

    guard let png = image.encoded(as: "public.png", quality: 1) else {
        h.check(false, "the image encodes as PNG")
        return
    }
    let decoded = h.platform.makeImage(encoded: png, scale: 1)
    h.check(decoded?.size == CGSize(width: 4, height: 2), "the PNG decodes at its pixel size: \(decoded?.size ?? .zero)")
    if h.isHeadless {
        h.skip("decoded pixels: the headless platform decodes nothing")
    } else {
        h.check(decoded?.pixels?.pixel(x: 1, y: 0).red == 255, "and its pixels survive the round trip")
    }
    h.check(h.platform.makeImage(encoded: Data([1, 2, 3, 4]), scale: 1) == nil, "data that is no image makes no image")

    // An image's contents are read on a worker while the main thread waits for that worker: reading them must
    // not wait for the main thread in turn.
    final class Read: @unchecked Sendable {
        var size = CGSize.zero
        var pixels: PlatformBitmap?
        var png: Data?
    }
    let read = Read()
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        read.size = image.size
        read.pixels = image.pixels
        read.png = image.encoded(as: "public.png", quality: 1)
        done.signal()
    }
    let finished = done.wait(timeout: .now() + 20) == .success
    h.check(finished, "a worker reads an image's size, pixels and encoding while the main thread waits for it")
    if finished {
        h.check(read.size == image.size && read.pixels == image.pixels && read.png == png,
                "and it reads what the main thread reads (\(read.size), \(read.pixels?.width ?? 0) pixels wide, \(read.png?.count ?? 0) bytes)")
    }
    let symbol = h.platform.makeSymbolImage(named: "U+E721", pointSize: 16, weight: 400)
    h.check(symbol?.isTemplate == true && symbol?.size.width ?? 0 > 0,
            "a symbol is a template of about its point size: \(symbol?.size ?? .zero)")
}

// MARK: Lifetime

@MainActor
func lifetimeScenario(_ h: Harness, _ runner: Runner) async {
    let stage = makeStage(h)
    let parent = h.platform.makeContainer()
    parent.frame = CGRect(x: 0, y: 0, width: 50, height: 50)
    stage.root.insertChild(parent, at: nil)
    let square = PlatformPath.rect(CGRect(x: 0, y: 0, width: 10, height: 10))
    let run = [TextRun("text", font: FontDescription(size: 13), color: .black)]

    func churn(_ count: Int) async {
        for index in 0..<count {
            let element: any PlatformElement
            switch index % 4 {
            case 0:
                element = h.platform.makeContainer()
                element.background = red
            case 1:
                let text = h.platform.makeText()
                text.setText(run, options: TextLayoutOptions())
                element = text
            case 2:
                let shape = h.platform.makeShape()
                shape.setShape(square, fill: .color(green), usesEvenOddFill: false, stroke: nil, strokeStyle: StrokeStyle())
                element = shape
            default:
                element = h.platform.makeContainer()
                element.input.pointerDown = { _ in true }
            }
            element.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
            if index % 2 == 0 {
                parent.insertChild(element, at: nil)
                element.removeFromParent()
            }
            if index % 500 == 499 { await h.nextTurn() }
        }
        await h.turns(5)
        await h.sleep(0.3)
        await h.turns(2)
    }

    await churn(2000)
    // Where the time goes: 200 of each kind, made, configured and released.
    var timings: [String] = []
    for (kind, make) in [("container", { () -> any PlatformElement in
                             let element = h.platform.makeContainer()
                             element.background = red
                             return element
                         }),
                         ("text", { () -> any PlatformElement in
                             let text = h.platform.makeText()
                             text.setText(run, options: TextLayoutOptions())
                             return text
                         }),
                         ("shape", { () -> any PlatformElement in
                             let shape = h.platform.makeShape()
                             shape.setShape(square, fill: .color(green), usesEvenOddFill: false, stroke: nil,
                                            strokeStyle: StrokeStyle())
                             return shape
                         })] as [(String, @MainActor () -> any PlatformElement)] {
        let start = Date()
        for _ in 0..<200 { _ = make() }
        let made = Date()
        await h.turns(2)
        timings.append(kind + String(format: " %.2f ms made, %.2f ms released", made.timeIntervalSince(start) * 5,
                                     Date().timeIntervalSince(made) * 5))
    }
    Harness.log("  note per element: " + timings.joined(separator: "; "))
    let handlesBefore = BridgePlatform.liveHandleCount
    let usageBefore = h.usage()
    let started = Date()
    await churn(10_000)
    let usageAfter = h.usage()
    Harness.log("  note 10,000 elements made and released in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    if h.isHeadless {
        h.skip("handle counts: the headless platform has no bridge handles")
        return
    }
    h.check(BridgePlatform.liveHandleCount == handlesBefore,
            "the Swift side holds as many handles as before (\(handlesBefore) -> \(BridgePlatform.liveHandleCount))")
    let handleGrowth = Int(usageAfter.handles) - Int(usageBefore.handles)
    h.check(handleGrowth < 20, "the process's handle count is back where it started (\(usageBefore.handles) -> \(usageAfter.handles))")
    let growth = Double(usageAfter.privateBytes - usageBefore.privateBytes) / (1024 * 1024)
    h.check(growth < 8, "private memory grew \(String(format: "%.2f", growth)) MB")
    stage.close()
}
