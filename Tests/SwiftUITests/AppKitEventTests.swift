import FoundationCompat
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// Mouse events an app makes and sends through AppKit (`NSApp.sendEvent`,
// `NSWindow.sendEvent`) reaching SwiftUI content in an `NSHostingView`, on
// the headless platform (Runtime/AppKitEvents.swift). Windows have 400 by
// 300 points of content; with a 10-point font a character is 10 points wide
// and a line 20 high. Points are found from the platform's elements, in the
// window's content coordinates, which are the hosting view's own.

/// What happened, in order.
@MainActor
private final class EventsLog {
    var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

/// A view that records the mouse-downs and scroll wheels that reach it.
private final class RecordingView: NSView {
    var received: [String] = []
    override func mouseDown(with event: NSEvent) { received.append("down") }
    override func mouseUp(with event: NSEvent) { received.append("up") }
    override func scrollWheel(with event: NSEvent) { received.append("scroll") }
}

private struct Shown<Hosting: NSView> {
    let window: NSWindow
    let hosting: Hosting
    let platformWindow: HeadlessWindow
}

/// How an event is sent: through the application, as LAD's tests send most,
/// or straight to the window.
private enum Route { case application, window }

@MainActor
final class AppKitEventTests: XCTestCase {
    private var platform: HeadlessPlatform!
    private var refusals: [String] = []
    private var savedRefuse: (@MainActor (StaticString) -> Void)?

    override func setUp() async throws {
        try await super.setUp()
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        // What synthetic dispatch refuses traps in an app; here it is seen.
        savedRefuse = _AppKitMouseDispatcher.refuse
        _AppKitMouseDispatcher.refuse = { [weak self] name in self?.refusals.append("\(name)") }
    }

    override func tearDown() async throws {
        if let savedRefuse { _AppKitMouseDispatcher.refuse = savedRefuse }
        try await super.tearDown()
    }

    /// A shown key window whose content view hosts `view`, after one pass.
    private func host<V: View>(_ view: V) -> Shown<NSHostingView<some View>> {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        return Shown(window: window, hosting: hosting, platformWindow: window._platformWindow as! HeadlessWindow)
    }

    private func text(_ string: String, in window: HeadlessWindow) throws -> HeadlessElement {
        try XCTUnwrap(window.firstElement { ($0 as? HeadlessTextElement)?.string == string }, "no text \"\(string)\"")
    }

    private func control(_ kind: ControlKind, in window: HeadlessWindow) throws -> HeadlessControl {
        try XCTUnwrap(window.firstElement { ($0 as? HeadlessControl)?.controlKind == kind } as? HeadlessControl,
                      "no \(kind)")
    }

    /// An element's frame in the window's content coordinates.
    private func frame(of element: HeadlessElement) -> CGRect {
        CGRect(origin: element.convertToWindow(.zero), size: element.frame.size)
    }

    private func center(of element: HeadlessElement) -> CGPoint {
        let frame = frame(of: element)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Makes a mouse event at a point of the window's content, as an app
    /// makes one, and sends it.
    private func send<H: NSView>(_ type: NSEvent.EventType, at point: CGPoint, in shown: Shown<H>,
                                 flags: NSEvent.ModifierFlags = [], route: Route = .application) {
        let location = shown.hosting.convert(point, to: nil)
        let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags, timestamp: 0,
                                       windowNumber: shown.window.windowNumber, context: nil, eventNumber: 1,
                                       clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
        switch route {
        case .application: NSApplication.shared.sendEvent(event)
        case .window: shown.window.sendEvent(event)
        }
    }

    private func click<H: NSView>(at point: CGPoint, in shown: Shown<H>, flags: NSEvent.ModifierFlags = [],
                                  route: Route = .application) {
        send(.leftMouseDown, at: point, in: shown, flags: flags, route: route)
        send(.leftMouseUp, at: point, in: shown, flags: flags, route: route)
    }

    // MARK: Buttons

    func testAClickThroughTheApplicationReachesAPlainButton() throws {
        let log = EventsLog()
        let shown = host(Button("Go") { log.add("go") }.buttonStyle(.plain))
        let point = center(of: try text("Go", in: shown.platformWindow))
        let hit = shown.window.contentView?.hitTest(shown.hosting.convert(point, to: nil))
        XCTAssertTrue(hit is any _StandInView && hit?.superview === shown.hosting,
                      "AppKit's hit view is the button's stand-in, which passes the click up to the hosting view")
        send(.leftMouseDown, at: point, in: shown)
        XCTAssertEqual(log.entries, [], "a button acts on the release")
        XCTAssertNil(shown.platformWindow.capturedElement, "the press's capture never reached the platform")
        send(.leftMouseUp, at: point, in: shown)
        XCTAssertEqual(log.entries, ["go"])
        XCTAssertNil(shown.platformWindow.capturedElement)
    }

    /// LAD's click: the release is posted first and fetched back with
    /// `nextEvent`, the press is sent, then the release.
    func testAClickWhoseReleaseWasPostedAndFetchedBackReachesTheButton() throws {
        let log = EventsLog()
        let shown = host(Button("Go") { log.add("go") }.buttonStyle(.plain))
        let location = shown.hosting.convert(center(of: try text("Go", in: shown.platformWindow)), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                             windowNumber: shown.window.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        let down = try event(.leftMouseDown), up = try event(.leftMouseUp)
        NSApplication.shared.postEvent(up, atStart: false)
        NSApplication.shared.sendEvent(down)
        let release = try XCTUnwrap(NSApplication.shared.nextEvent(matching: .leftMouseUp, until: Date(),
                                                                    inMode: .default, dequeue: true))
        NSApplication.shared.sendEvent(release)
        XCTAssertEqual(log.entries, ["go"])
    }

    func testAClickThroughTheWindowReachesASystemButton() throws {
        let log = EventsLog()
        let shown = host(Button("Save") { log.add("save") })
        let button = try control(.button, in: shown.platformWindow)
        click(at: center(of: button), in: shown, route: .window)
        XCTAssertEqual(log.entries, ["save"], "the stock button's own response: activated")
        XCTAssertFalse(button.isPressed, "the platform's control was never pressed")
    }

    func testAClickOnAViewOverTheButtonReachesItThroughTheResponderChain() throws {
        let log = EventsLog()
        let shown = host(Button("Go") { log.add("go") }.buttonStyle(.plain))
        let label = frame(of: try text("Go", in: shown.platformWindow))
        // An element-less leaf at the button, as a control's stand-in is: its
        // default sends mouse events up the responder chain.
        let standIn = NSView(frame: label)
        shown.hosting.addSubview(standIn)
        let point = CGPoint(x: label.midX, y: label.midY)
        XCTAssertTrue(shown.window.contentView?.hitTest(shown.hosting.convert(point, to: nil)) === standIn,
                      "AppKit's hit view is the view over the button")
        click(at: point, in: shown)
        XCTAssertEqual(log.entries, ["go"])
        click(at: point, in: shown, route: .window)
        XCTAssertEqual(log.entries, ["go", "go"])
    }

    func testTheShiftClicksEventIsTheApplicationsCurrentEventInTheAction() throws {
        let log = EventsLog()
        let shown = host(Button("Go") {
            let flags = NSApplication.shared.currentEvent?.modifierFlags ?? []
            log.add(flags.contains(.shift) ? "go with shift" : "go")
        }.buttonStyle(.plain))
        let point = center(of: try text("Go", in: shown.platformWindow))
        click(at: point, in: shown, flags: [.shift])
        click(at: point, in: shown)
        XCTAssertEqual(log.entries, ["go with shift", "go"])
    }

    func testAReleaseOutsideTheButtonDoesNotPerformIt() throws {
        let log = EventsLog()
        let shown = host(VStack {
            Button("Go") { log.add("go") }.buttonStyle(.plain)
            Button("Save") { log.add("save") }
        })
        let plain = center(of: try text("Go", in: shown.platformWindow))
        let system = center(of: try control(.button, in: shown.platformWindow))
        send(.leftMouseDown, at: plain, in: shown)
        send(.leftMouseDragged, at: CGPoint(x: 5, y: 5), in: shown)
        send(.leftMouseUp, at: CGPoint(x: 5, y: 5), in: shown)
        send(.leftMouseDown, at: system, in: shown)
        send(.leftMouseUp, at: CGPoint(x: 5, y: 5), in: shown)
        XCTAssertEqual(log.entries, [], "a press held by the button, released outside it")
    }

    func testADisabledButtonIsNotPerformed() throws {
        let log = EventsLog()
        let shown = host(Button("Go") { log.add("go") }.buttonStyle(.plain).disabled(true))
        click(at: center(of: try text("Go", in: shown.platformWindow)), in: shown)
        XCTAssertEqual(log.entries, [])
    }

    func testAToggleIsFlippedByAClick() throws {
        let log = EventsLog()
        let capture = BindingCapture<Bool>()
        let shown = host(ToggleHost(log: log, capture: capture))
        let box = try control(.checkBox, in: shown.platformWindow)
        click(at: center(of: box), in: shown)
        XCTAssertEqual(capture.binding?.wrappedValue, true)
        XCTAssertEqual(box.value, 1, "the platform's control shows the new value")
        shown.hosting.layoutSubtreeIfNeeded()
        click(at: center(of: box), in: shown)
        XCTAssertEqual(capture.binding?.wrappedValue, false)
        XCTAssertEqual(log.entries, ["on", "off"])
    }

    // MARK: Sliders

    func testASliderIsDraggedByEvents() throws {
        let log = EventsLog()
        let capture = BindingCapture<Double>()
        let shown = host(SliderHost(log: log, capture: capture))
        let slider = try control(.slider, in: shown.platformWindow)
        let track = frame(of: slider)
        // Fractions of the knob's travel, as LAD's slider test places them:
        // the knob is as wide as the track is high.
        let radius = track.height / 2
        func point(_ fraction: Double) -> CGPoint {
            CGPoint(x: track.minX + radius + (track.width - 2 * radius) * fraction, y: track.midY)
        }
        func drag(from start: Double, to end: Double) {
            send(.leftMouseDown, at: point(start), in: shown)
            for step in 1...10 {
                send(.leftMouseDragged, at: point(start + (end - start) * Double(step) / 10), in: shown)
            }
            send(.leftMouseUp, at: point(end), in: shown)
            shown.hosting.layoutSubtreeIfNeeded()
        }
        drag(from: 0.5, to: 1.4)
        XCTAssertEqual(capture.binding?.wrappedValue ?? -1, 100, accuracy: 1e-9, "past the end: the maximum")
        XCTAssertEqual(log.entries.first, "editing true")
        XCTAssertEqual(log.entries.last, "editing false")
        drag(from: 0.5, to: 0.25)
        XCTAssertEqual(capture.binding?.wrappedValue ?? -1, 25, accuracy: 1e-9)
        drag(from: 0.5, to: -0.4)
        XCTAssertEqual(capture.binding?.wrappedValue ?? -1, 0, accuracy: 1e-9, "past the start: the minimum")
        XCTAssertEqual(log.entries.filter { $0.hasPrefix("editing") },
                       ["editing true", "editing false", "editing true", "editing false", "editing true", "editing false"])
        XCTAssertNil(shown.platformWindow.capturedElement, "the slider's press never reached the platform")
        XCTAssertFalse(slider.isPressed)
    }

    // MARK: Other buttons

    func testASecondaryPressNothingTakesOpensTheContextMenuUnderIt() throws {
        let log = EventsLog()
        let shown = host(VStack(spacing: 20) {
            Text("menu").contextMenu { Button("Rename") { log.add("rename") } }
            Button("Go") { log.add("go") }.buttonStyle(.plain)
        })
        let label = try text("menu", in: shown.platformWindow)
        let holder = try XCTUnwrap(shown.platformWindow.firstElement { $0.contextMenu != nil })
        let menu = try XCTUnwrap(holder.contextMenu as? HeadlessMenu)
        let point = center(of: label)
        send(.rightMouseDown, at: point, in: shown)
        XCTAssertTrue(menu.isOpen, "the content's context menu opens on the press, as a view's menu(for:) does")
        XCTAssertTrue(menu.popUpElement === holder)
        XCTAssertEqual(menu.popUpLocation, CGPoint(x: point.x - frame(of: holder).minX, y: point.y - frame(of: holder).minY))
        send(.rightMouseUp, at: point, in: shown)
        // A secondary click on the plain button is not the button's.
        let go = center(of: try text("Go", in: shown.platformWindow))
        send(.rightMouseDown, at: go, in: shown)
        send(.rightMouseUp, at: go, in: shown)
        XCTAssertEqual(log.entries, [])
    }

    /// `menu(for:)` of the hosting view is the menu a secondary press there
    /// shows, with the content's actions.
    func testTheHostingViewsMenuForAnEventIsTheContentsContextMenu() throws {
        let log = EventsLog()
        let shown = host(VStack(spacing: 20) {
            Text("menu").contextMenu {
                Button("Rename") { log.add("rename") }
                Button("Delete") { log.add("delete") }.disabled(true)
                Menu("More") { Button("Copy") { log.add("copy") } }
            }
            Text("none")
        })
        func menu(at string: String) throws -> NSMenu? {
            let location = shown.hosting.convert(center(of: try text(string, in: shown.platformWindow)), to: nil)
            return shown.hosting.menu(for: NSEvent.mouseEvent(
                with: .rightMouseDown, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: shown.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        let found = try XCTUnwrap(try menu(at: "menu"))
        XCTAssertEqual(found.items.map(\.title), ["Rename", "Delete", "More"])
        XCTAssertEqual(found.items.map(\.isEnabled), [true, false, true])
        found.performActionForItem(at: 0)
        found.item(withTitle: "More")?.submenu?.performActionForItem(at: 0)
        XCTAssertEqual(log.entries, ["rename", "copy"])
        XCTAssertNil(try menu(at: "none"))
    }

    // MARK: What must not happen

    func testASyntheticDragPastItsThresholdIsRefusedAndDoesNotBegin() throws {
        let log = EventsLog()
        let shown = host(Text("handle").frame(width: 100, height: 40).onDrag {
            log.add("provider")
            return NSItemProvider()
        })
        let start = center(of: try text("handle", in: shown.platformWindow))
        send(.leftMouseDown, at: start, in: shown)
        send(.leftMouseDragged, at: CGPoint(x: start.x + 2, y: start.y), in: shown)
        XCTAssertEqual(refusals, [], "within the threshold, nothing")
        send(.leftMouseDragged, at: CGPoint(x: start.x + 20, y: start.y), in: shown)
        XCTAssertEqual(refusals, ["a drag started by events sent through AppKit"], "past it, refused by name")
        XCTAssertNil(platform.activeDrag, "no drag began")
        XCTAssertEqual(log.entries, [], "the provider was not asked")
        send(.leftMouseUp, at: CGPoint(x: start.x + 20, y: start.y), in: shown)
        XCTAssertNil(platform.activeDrag)
    }

    func testAPopUpPickerClickedThisWayIsRefusedByName() throws {
        let shown = host(PickerHost())
        let picker = try control(.picker, in: shown.platformWindow)
        click(at: center(of: picker), in: shown)
        XCTAssertEqual(refusals, ["a pop-up picker clicked by events sent through AppKit"])
    }

    // MARK: Routing

    func testWhatTheContentDoesNotTakeGoesUpTheResponderChain() throws {
        let container = RecordingView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = container
        let log = EventsLog()
        let hosting = NSHostingView(rootView: Button("Go") { log.add("go") }.buttonStyle(.plain).font(.system(size: 10)))
        hosting.frame = container.bounds
        container.addSubview(hosting)
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let shown = Shown(window: window, hosting: hosting, platformWindow: window._platformWindow as! HeadlessWindow)
        click(at: CGPoint(x: 5, y: 5), in: shown)
        XCTAssertEqual(container.received, ["down", "up"], "nothing in the content takes a click on empty space")
        send(.scrollWheel, at: CGPoint(x: 5, y: 5), in: shown)
        XCTAssertEqual(container.received, ["down", "up", "scroll"])
        click(at: center(of: try text("Go", in: shown.platformWindow)), in: shown)
        XCTAssertEqual(container.received, ["down", "up", "scroll"], "what the content takes stops there")
        XCTAssertEqual(log.entries, ["go"])
    }

    func testAnEventThePlatformDeliveredIsNotDeliveredAgain() throws {
        let log = EventsLog()
        let shown = host(Button("Go") { log.add("go") }.buttonStyle(.plain))
        let point = center(of: try text("Go", in: shown.platformWindow))
        shown.platformWindow.userClick(at: point)
        XCTAssertEqual(log.entries, ["go"], "a real click reaches the button through the platform")
        // An event AppKit made from the platform's input: the content has
        // had it already, so the hosting view passes it up, not back in.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            var record = NSEvent._Record()
            record.type = type
            record.locationInWindow = shown.hosting.convert(point, to: nil)
            record.windowNumber = shown.window.windowNumber
            record.clickCount = 1
            record.isFromPlatform = true
            NSApplication.shared.sendEvent(NSEvent(_record: record, window: shown.window))
        }
        XCTAssertEqual(log.entries, ["go"])
    }

    func testAPressIsCancelledWhenTheHostingViewLeavesItsWindow() throws {
        let log = EventsLog()
        let shown = host(Button("Go") { log.add("go") }.buttonStyle(.plain))
        func pressable() -> _PressableNode? {
            var found: _PressableNode?
            shown.hosting._core.host.root.walk { if let node = $0 as? _PressableNode { found = node } }
            return found
        }
        send(.leftMouseDown, at: center(of: try text("Go", in: shown.platformWindow)), in: shown)
        XCTAssertEqual(pressable()?.isPressed, true)
        shown.window.contentView = nil
        XCTAssertEqual(pressable()?.isPressed, false, "the press was cancelled")
        XCTAssertEqual(log.entries, [], "and the button was not performed")
    }

    func testAScrollWheelSentThroughAppKitScrollsContentInAPopover() throws {
        let shown = host(PopoverScrollHost())
        // A presentation follows its binding after the pass, from the
        // platform's queue.
        for _ in 0..<10 {
            shown.hosting.layoutSubtreeIfNeeded()
            if platform.runPostedWork() == 0 { break }
        }
        let popover = try XCTUnwrap(shown.platformWindow.popovers.first, "the popover is shown")
        let scroll = try XCTUnwrap(popover.content.first { $0 is HeadlessScrollElement } as? HeadlessScrollElement)
        let region = popover.frameInWindow
        let inside = CGPoint(x: region.midX, y: region.midY)
        XCTAssertTrue(shown.platformWindow.element(at: inside) === scroll)
        // The popover's content is in a window of its own, as on a Mac, and
        // its scroll view is an NSScrollView there: the event goes to that
        // window, at the scroll view.
        let popoverWindow = try XCTUnwrap(shown.window.childWindows?.first as? _NSPopoverWindow)
        let scrollView = try XCTUnwrap(popoverWindow.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let location = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
        let event = NSEvent(_record: {
            var record = NSEvent._Record()
            record.type = .scrollWheel
            record.locationInWindow = location
            record.windowNumber = popoverWindow.windowNumber
            record.scrollingDeltaY = -3
            record.deltaY = -3
            return record
        }())
        NSApplication.shared.sendEvent(event)
        XCTAssertEqual(scroll.offset.y, 30, "three lines of the scroll view's 10 points")
    }
}

// MARK: Hosts

@MainActor
private final class BindingCapture<Value> {
    var binding: Binding<Value>?
}

private struct ToggleHost: View {
    let log: EventsLog
    let capture: BindingCapture<Bool>
    @State private var isOn = false

    var body: some View {
        capture.binding = $isOn
        return Toggle("Wheel", isOn: Binding(get: { isOn }, set: { newValue in
            isOn = newValue
            log.add(newValue ? "on" : "off")
        }))
    }
}

private struct SliderHost: View {
    let log: EventsLog
    let capture: BindingCapture<Double>
    @State private var value = 50.0

    var body: some View {
        capture.binding = $value
        return Slider(value: $value, in: 0...100, onEditingChanged: { editing in log.add("editing \(editing)") })
            .frame(width: 300)
    }
}

private struct PickerHost: View {
    @State private var choice = 1
    var body: some View {
        Picker("Choice", selection: $choice) {
            Text("One").tag(1)
            Text("Two").tag(2)
        }
    }
}

private struct PopoverScrollHost: View {
    @State private var isShown = true
    var body: some View {
        Text("anchor").popover(isPresented: $isShown) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<40, id: \.self) { Text("row \($0)").frame(height: 20) }
                }
            }
            .frame(width: 120, height: 100)
        }
    }
}
