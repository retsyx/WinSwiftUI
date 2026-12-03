import Foundation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A popover's content in an AppKit window of its own (`_NSPopoverWindow`;
// Runtime/PresentationNodes.swift), presented from a hosting view, on the
// headless platform: everything that depends on the content having an owner
// view works there as in a hosting view.
//
// With the factors set below and a 10-point font, a character is 10 points
// wide and a line 20 high. The presenting window has 400 by 300 points of
// content, its bottom-left corner at (100, 200) on the screen; the hosting
// view fills it. The anchor is 100 by 40, centred: at (150, 130) of the
// content. A popover shown below it is centred under it, its top at 170.

/// A view that records what reaches it, and can be first responder.
private final class ProbeView: NSView {
    var label = ""
    var received: [NSEvent] = []
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { received.append(event) }
    override func mouseUp(with event: NSEvent) { received.append(event) }
    override func keyDown(with event: NSEvent) { received.append(event) }
}

private final class ProbeLog {
    var view: ProbeView?
}

private struct Probe: NSViewRepresentable {
    let log: ProbeLog
    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        log.view = view
        return view
    }
    func updateNSView(_ nsView: ProbeView, context: Context) { nsView.label = "updated" }
    static func dismantleNSView(_ nsView: ProbeView, coordinator: ()) { nsView.label = "dismantled" }
}

/// A colour well, as LAD's part colour popover hosts one.
private final class WellLog {
    var well: NSColorWell?
}

private struct WellProbe: NSViewRepresentable {
    let log: WellLog
    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(frame: .zero)
        well.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        log.well = well
        return well
    }
    func updateNSView(_ nsView: NSColorWell, context: Context) {}
}

/// An anchor whose popover shows `content`, while the test's binding says so.
private struct Presenter<Content: View>: View {
    @State private var isShown = false
    let shown: ControlCapture<Bool>
    @ViewBuilder let content: () -> Content

    var body: some View {
        shown.binding = $isShown
        return Text("Anchor").frame(width: 100, height: 40)
            .popover(isPresented: $isShown, arrowEdge: .bottom) { content() }
    }
}

/// A field focused as it appears, as LAD's inline rename field is.
private struct RenameField: View {
    @State private var text = "draft"
    @FocusState private var focused: Bool
    let log: DataFlowLog
    let textCapture: ControlCapture<String>
    var exits = true

    var body: some View {
        textCapture.binding = $text
        return TextField("Name", text: $text)
            .focused($focused)
            .onSubmit { log.add("submit \(text)") }
            .onExitCommand(perform: exits ? { log.add("exit") } : nil)
            .frame(width: 200)
            .onAppear { focused = true }
    }
}

/// Content whose width the test changes.
private struct Growing: View {
    @State private var wide = false
    let capture: ControlCapture<Bool>
    let log: ProbeLog
    var body: some View {
        capture.binding = $wide
        return Probe(log: log).frame(width: wide ? 160 : 80, height: 40)
    }
}

@MainActor
private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}

@MainActor
final class PopoverAppKitTests: XCTestCase {
    private var platform: HeadlessPlatform!

    override func setUp() async throws {
        try await super.setUp()
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
    }

    @MainActor
    private struct Shown<Root: View> {
        let window: NSWindow
        let hosting: NSHostingView<Root>
        let platform: HeadlessPlatform
        let isShown: ControlCapture<Bool>

        var platformWindow: HeadlessWindow { window._platformWindow as! HeadlessWindow }

        /// Runs passes and the platform's queue until the presentation has
        /// followed its binding.
        func settle() {
            for _ in 0..<10 {
                hosting.layoutSubtreeIfNeeded()
                if platform.runPostedWork() == 0 { break }
            }
            hosting.layoutSubtreeIfNeeded()
        }

        func present() {
            isShown.binding?.wrappedValue = true
            settle()
        }

        func dismiss() {
            isShown.binding?.wrappedValue = false
            settle()
        }

        /// The popover's window: a child window of the presenting one.
        func popoverWindow(file: StaticString = #filePath, line: UInt = #line) throws -> _NSPopoverWindow {
            try XCTUnwrap(window.childWindows?.compactMap { $0 as? _NSPopoverWindow }.first,
                          "no popover window", file: file, line: line)
        }

        /// The platform's popover, shown now.
        func platformPopover(file: StaticString = #filePath, line: UInt = #line) throws -> HeadlessPopoverPresentation {
            try XCTUnwrap(platformWindow.popovers.last, "no popover shown", file: file, line: line)
        }

        /// A view's top-left corner on the screen, as AppKit converts it.
        func screenTopLeft(of view: NSView) -> NSPoint {
            let corner = NSPoint(x: view.bounds.minX, y: view.isFlipped ? view.bounds.minY : view.bounds.maxY)
            return view.window!.convertPoint(toScreen: view.convert(corner, to: nil))
        }

        /// A point of the presenting window's content, where the platform
        /// shows things, on the screen, as AppKit converts it.
        func screenPoint(ofContentPoint point: CGPoint) -> NSPoint {
            window.convertPoint(toScreen: hosting.convert(point, to: nil))
        }

        /// The centre of a view in its window's coordinates.
        func windowCentre(of view: NSView) -> NSPoint {
            view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }

        /// The centre of an element in the presenting window's content.
        func contentCentre(of element: HeadlessElement) -> CGPoint {
            let origin = element.convertToWindow(.zero)
            return CGPoint(x: origin.x + element.frame.width / 2, y: origin.y + element.frame.height / 2)
        }

        /// Sends a click through the application to a point of a window.
        func click(at point: NSPoint, in window: NSWindow) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                               clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                NSApplication.shared.sendEvent(event)
            }
        }

        /// Sends a key-down through the application to a window, as LAD's tests do.
        func press(_ characters: String, keyCode: UInt16, in window: NSWindow) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            NSApplication.shared.sendEvent(event)
        }
    }

    /// A shown key window whose content view hosts `Presenter`, after one pass.
    private func show<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> Shown<some View> {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let isShown = ControlCapture<Bool>()
        let hosting = NSHostingView(rootView: Presenter(shown: isShown, content: content).font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        return Shown(window: window, hosting: hosting, platform: platform, isShown: isShown)
    }

    // MARK: The window

    func testAPopoversContentIsShownInAnAppKitWindowOfItsOwn() throws {
        let log = ProbeLog()
        let shown = show { Probe(log: log).frame(width: 80, height: 40) }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let holder = try XCTUnwrap(popoverWindow.contentView as? _PresentedContentView)
        let view = try XCTUnwrap(log.view)
        XCTAssertEqual(view.label, "updated")
        XCTAssertTrue(view.window === popoverWindow)
        XCTAssertTrue(view.superview === holder)
        XCTAssertTrue(popoverWindow.parent === shown.window)
        XCTAssertTrue(NSApplication.shared.keyWindow === shown.window)
        XCTAssertTrue(popoverWindow.isKeyWindow)

        // The platform shows the window's root; the view's element is in it,
        // at the node's frame.
        let platformPopover = try shown.platformPopover()
        XCTAssertTrue(platformPopover.content === popoverWindow._rootElement as? HeadlessElement)
        XCTAssertEqual(platformPopover.size, CGSize(width: 80, height: 40))
        // Centred under the anchor: (200 - 40, 170).
        XCTAssertEqual(platformPopover.frameInWindow, CGRect(x: 160, y: 170, width: 80, height: 40))
        XCTAssertEqual(holder.frame, NSRect(x: 0, y: 0, width: 80, height: 40))
        XCTAssertEqual(view.frame, NSRect(x: 0, y: 0, width: 80, height: 40))
        let element = try XCTUnwrap(view._platformElement as? HeadlessElement)
        XCTAssertTrue(platformPopover.content.subtree.contains { $0 === element })
        XCTAssertEqual(element.convertToWindow(.zero), CGPoint(x: 160, y: 170))

        // AppKit's coordinates agree with where the platform shows the view.
        XCTAssertEqual(shown.screenTopLeft(of: view), shown.screenPoint(ofContentPoint: CGPoint(x: 160, y: 170)))
        XCTAssertTrue(popoverWindow._hitView(at: shown.windowCentre(of: view)) === view)

        // Dismissed, the view is dismantled and leaves the window, which closes.
        shown.dismiss()
        XCTAssertEqual(view.label, "dismantled")
        XCTAssertNil(view.window)
        XCTAssertFalse(popoverWindow.isVisible)
        XCTAssertNil(shown.window.childWindows)
        XCTAssertTrue(shown.platformWindow.popovers.isEmpty)
    }

    func testAPopoverResizingWithItsContentKeepsItsWindowInStep() throws {
        let log = ProbeLog(), wide = ControlCapture<Bool>()
        let shown = show { Growing(capture: wide, log: log) }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        XCTAssertEqual(popoverWindow.frame.size, NSSize(width: 80, height: 40))

        wide.binding?.wrappedValue = true
        shown.settle()
        let platformPopover = try shown.platformPopover()
        XCTAssertEqual(platformPopover.sizes, [CGSize(width: 80, height: 40), CGSize(width: 160, height: 40)])
        XCTAssertEqual(popoverWindow.frame.size, NSSize(width: 160, height: 40))
        XCTAssertEqual(popoverWindow.contentView?.frame, NSRect(x: 0, y: 0, width: 160, height: 40))
        let view = try XCTUnwrap(log.view)
        XCTAssertEqual(view.frame, NSRect(x: 0, y: 0, width: 160, height: 40))
        XCTAssertEqual((view._platformElement as? HeadlessElement)?.frame.size, CGSize(width: 160, height: 40))
        // Centred under the anchor again, and the window's frame with it.
        XCTAssertEqual(platformPopover.frameInWindow.origin, CGPoint(x: 120, y: 170))
        XCTAssertEqual(shown.screenTopLeft(of: view), shown.screenPoint(ofContentPoint: CGPoint(x: 120, y: 170)))
    }

    // MARK: Owner-view content

    func testAScrollViewInAPopoverIsAnNSScrollView() throws {
        let log = ProbeLog()
        let shown = show {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { Text("row\($0)").frame(maxWidth: .infinity).frame(height: 30) }
                }
                .background(Probe(log: log))
            }
            .frame(width: 80, height: 100)
        }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let view = try XCTUnwrap(log.view)
        let scroll = try XCTUnwrap(view.enclosingScrollView, "the representable is inside an NSScrollView")
        XCTAssertTrue(scroll is _HostingScrollView)
        XCTAssertTrue(scroll.superview === popoverWindow.contentView)
        XCTAssertTrue(view.superview === scroll.documentView)
        XCTAssertEqual(scroll.frame, NSRect(x: 0, y: 0, width: 80, height: 100))
        XCTAssertEqual(scroll.documentView?.frame, NSRect(x: 0, y: 0, width: 80, height: 300))
        // The only scroll element in the popover is AppKit's.
        let content = try shown.platformPopover().content
        let scrollElements = content.subtree.compactMap { $0 as? HeadlessScrollElement }
        XCTAssertEqual(scrollElements.count, 1)
        let scrollElement = try XCTUnwrap(scrollElements.first)
        XCTAssertTrue((scroll._platformElement as? HeadlessElement)?.subtree.contains { $0 === scrollElement } ?? false)

        // A wheel sent through AppKit to the popover's window scrolls it:
        // three lines of the scroll view's 10 points.
        let event = NSEvent(_record: {
            var record = NSEvent._Record()
            record.type = .scrollWheel
            record.locationInWindow = shown.windowCentre(of: scroll)
            record.windowNumber = popoverWindow.windowNumber
            record.scrollingDeltaY = -3
            record.deltaY = -3
            return record
        }())
        NSApplication.shared.sendEvent(event)
        XCTAssertEqual(scroll.contentView.bounds.origin.y, 30)
        XCTAssertEqual(scrollElement.offset.y, 30)
        shown.settle()
        XCTAssertEqual(scroll.documentVisibleRect.minY, 30)
    }

    func testControlsInAPopoverHaveStandInsThatClicksSentThroughAppKitReach() throws {
        let log = DataFlowLog()
        let shown = show {
            VStack {
                Button("Go") { log.add("go") }
                Button("Link") { log.add("link") }.buttonStyle(.borderless)
            }
        }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let holder = try XCTUnwrap(popoverWindow.contentView)
        let standIns = descendants(of: holder).filter { $0 is any _StandInView }
        XCTAssertEqual(standIns.count, 2)
        XCTAssertTrue(standIns.allSatisfy { $0.superview === holder && $0.window === popoverWindow })
        let link = try XCTUnwrap(standIns.compactMap { $0 as? NSButton }.first)
        XCTAssertEqual(link.title, "Link")
        let go = try XCTUnwrap(standIns.first { !($0 is NSButton) })

        // A click sent through AppKit to the popover's window, at the stand-in.
        XCTAssertTrue(popoverWindow._hitView(at: shown.windowCentre(of: go)) === go)
        shown.click(at: shown.windowCentre(of: go), in: popoverWindow)
        XCTAssertEqual(log.take(), ["go"])
        link.performClick(nil)
        XCTAssertEqual(log.take(), ["link"])

        // The user's click, through the platform.
        let control = try XCTUnwrap(shown.platformPopover().content.first {
            ($0 as? HeadlessControl)?.controlKind == .button
        })
        shown.platformWindow.userClick(at: shown.contentCentre(of: control))
        XCTAssertEqual(log.take(), ["go"])
        XCTAssertEqual(shown.isShown.binding?.wrappedValue, true, "a click inside leaves the popover up")
    }

    func testTheUsersClicksAndKeysReachAnAppKitViewInAPopover() throws {
        let log = ProbeLog()
        let shown = show { Probe(log: log).frame(width: 80, height: 40) }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let view = try XCTUnwrap(log.view)
        // (170, 180) of the window's content is (10, 10) from the view's top-left.
        shown.platformWindow.userClick(at: CGPoint(x: 170, y: 180))
        XCTAssertEqual(view.received.map(\.type), [.leftMouseDown, .leftMouseUp])
        let down = try XCTUnwrap(view.received.first)
        XCTAssertTrue(down.window === popoverWindow)
        XCTAssertEqual(view.convert(down.locationInWindow, from: nil), NSPoint(x: 10, y: 30))
        // The click made the view first responder, which holds the platform's focus.
        XCTAssertTrue(popoverWindow.firstResponder === view)
        XCTAssertTrue(shown.platformWindow.focusedHeadlessElement === view._platformElement as? HeadlessElement)

        view.received = []
        shown.platformWindow.userPressesKey(VirtualKey.letter("a"), characters: "a")
        XCTAssertEqual(view.received.map(\.type), [.keyDown])
        XCTAssertEqual(view.received.first?.characters, "a")
        XCTAssertTrue(view.received.first?.window === popoverWindow)
    }

    func testAColorWellInAPopoverIsDrawnAndAClickShowsTheColorPanel() throws {
        NSApplication.shared._resetMenusAndPanels()
        let log = WellLog()
        let shown = show { WellProbe(log: log).frame(width: 44, height: 24) }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let well = try XCTUnwrap(log.well)
        XCTAssertTrue(well.window === popoverWindow)
        XCTAssertEqual(well.frame.size, NSSize(width: 44, height: 24))

        // It draws its colour.
        popoverWindow.displayIfNeeded()
        let canvas = (well._platformElement as? HeadlessElement)?.children.compactMap { $0 as? HeadlessCanvasElement }.first
        let fills = (canvas?.commands ?? []).compactMap { command -> PlatformColor? in
            guard case .fill(_, .color(let color), _) = command else { return nil }
            return color
        }
        XCTAssertTrue(fills.contains(PlatformColor(red: 0, green: 0, blue: 1)), "\(fills)")

        // The user's click, through the platform: the popover is centred
        // under the anchor, (178, 170), so the well's centre is (200, 182).
        shown.platformWindow.userClick(at: CGPoint(x: 200, y: 182))
        XCTAssertTrue(well.isActive)
        XCTAssertTrue(platform.colorPanel.isVisible)
        XCTAssertEqual(platform.colorPanel.color, PlatformColor(red: 0, green: 0, blue: 1))
        platform.colorPanel.userChooses(PlatformColor(red: 1, green: 0, blue: 0))
        XCTAssertEqual(well.color.usingColorSpace(.sRGB)?.redComponent, 1)
        shown.settle()
        XCTAssertEqual(shown.isShown.binding?.wrappedValue, true, "the popover stays")
        XCTAssertTrue(try shown.platformPopover().isShown)
    }

    // MARK: Text fields

    func testATextFieldInAPopoverIsAnNSTextFieldWithFocusReturnAndEscape() throws {
        let log = DataFlowLog(), text = ControlCapture<String>()
        let shown = show { RenameField(log: log, textCapture: text) }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let fields = descendants(of: try XCTUnwrap(popoverWindow.contentView)).compactMap { $0 as? NSTextField }
        let field = try XCTUnwrap(fields.first { $0 is _HostingTextField })
        XCTAssertTrue(field.window === popoverWindow)
        XCTAssertEqual(field.stringValue, "draft")

        // Focused as it appeared: its field editor is the popover window's
        // first responder, and the platform's focus is in its field.
        let editor = try XCTUnwrap(field.currentEditor())
        XCTAssertTrue(popoverWindow.firstResponder === editor)
        let platformField = try XCTUnwrap(shown.platformPopover().content.first { $0 is HeadlessField } as? HeadlessField)
        XCTAssertTrue(shown.platformWindow.focusedHeadlessElement === platformField)
        XCTAssertTrue(shown.window.firstResponder === shown.window)

        // The user types, presses Return, then Escape.
        platformField.selection = NSRange(location: 5, length: 0)
        platformField.userTypes("!")
        XCTAssertEqual(text.binding?.wrappedValue, "draft!")
        platformField.userTypes("\n")
        XCTAssertEqual(log.take(), ["submit draft!"])
        platformField.userTypes("\u{1B}")
        XCTAssertEqual(log.take(), ["exit"])
        shown.settle()
        XCTAssertEqual(shown.isShown.binding?.wrappedValue, true, "the exit command took Escape; the popover stays")
        XCTAssertTrue(try shown.platformPopover().isShown)

        // Keys sent through the application to the popover's window, as
        // LAD's rename tests send them.
        XCTAssertTrue(popoverWindow.makeFirstResponder(field))
        shown.press("\r", keyCode: 36, in: popoverWindow)
        XCTAssertEqual(log.take(), ["submit draft!"])
        shown.press("\u{1b}", keyCode: 53, in: popoverWindow)
        XCTAssertEqual(log.take(), ["exit"])
    }

    func testEscapeNothingTakesInAPopoversFieldClosesThePopover() throws {
        let log = DataFlowLog(), text = ControlCapture<String>()
        let shown = show { RenameField(log: log, textCapture: text, exits: false) }
        shown.present()
        let popoverWindow = try shown.popoverWindow()
        let platformField = try XCTUnwrap(shown.platformPopover().content.first { $0 is HeadlessField } as? HeadlessField)
        platformField.userTypes("\u{1B}")
        shown.settle()
        XCTAssertEqual(shown.isShown.binding?.wrappedValue, false)
        XCTAssertTrue(shown.platformWindow.popovers.isEmpty)
        XCTAssertTrue(popoverWindow.firstResponder === popoverWindow)
        XCTAssertNil(shown.platformWindow.focusedHeadlessElement)
        XCTAssertEqual(log.take(), [])
    }

    func testClosingAPopoverWhileItsFieldIsEditedLeavesNoFirstResponder() throws {
        let log = DataFlowLog(), text = ControlCapture<String>()
        let shown = show { RenameField(log: log, textCapture: text) }

        // Closed by the app, through the binding.
        shown.present()
        var popoverWindow = try shown.popoverWindow()
        var field = try XCTUnwrap(descendants(of: try XCTUnwrap(popoverWindow.contentView)).first { $0 is _HostingTextField }
                                  as? NSTextField)
        var platformField = try XCTUnwrap(shown.platformPopover().content.first { $0 is HeadlessField } as? HeadlessField)
        platformField.selection = NSRange(location: 5, length: 0)
        platformField.userTypes("x")
        XCTAssertEqual(text.binding?.wrappedValue, "draftx")
        XCTAssertNotNil(field.currentEditor())
        shown.dismiss()
        XCTAssertTrue(shown.platformWindow.popovers.isEmpty)
        XCTAssertTrue(popoverWindow.firstResponder === popoverWindow)
        XCTAssertNil(field.currentEditor())
        XCTAssertNil(field.window)
        XCTAssertNil(shown.platformWindow.focusedHeadlessElement)
        XCTAssertTrue(shown.window.firstResponder === shown.window)
        XCTAssertNil(shown.window.childWindows)

        // Closed by the user, with a press outside it.
        shown.present()
        popoverWindow = try shown.popoverWindow()
        field = try XCTUnwrap(descendants(of: try XCTUnwrap(popoverWindow.contentView)).first { $0 is _HostingTextField }
                              as? NSTextField)
        platformField = try XCTUnwrap(shown.platformPopover().content.first { $0 is HeadlessField } as? HeadlessField)
        platformField.selection = NSRange(location: 5, length: 0)
        platformField.userTypes("y")
        XCTAssertEqual(text.binding?.wrappedValue, "drafty", "a fresh presentation's state")
        shown.platformWindow.userClick(at: CGPoint(x: 10, y: 10))
        shown.settle()
        XCTAssertEqual(shown.isShown.binding?.wrappedValue, false)
        XCTAssertTrue(popoverWindow.firstResponder === popoverWindow)
        XCTAssertNil(field.currentEditor())
        XCTAssertNil(field.window)
        XCTAssertNil(shown.platformWindow.focusedHeadlessElement)
        XCTAssertTrue(shown.window.firstResponder === shown.window)
        XCTAssertEqual(log.take(), [])
    }
}
