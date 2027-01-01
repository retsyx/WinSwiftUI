import WSUObjectiveC
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// One AppKit stand-in view per SwiftUI control in a hosting view (the design
// "SwiftUI content seen from AppKit", section 4.2; Runtime/StandIns.swift),
// on the headless platform.
//
// With the factors set below and a 10-point font, a character is 10 points
// wide and a line 20 high; a regular stock control is 32 high. Windows have
// 400 by 300 points of content, which is the hosting view's own coordinate
// space (flipped, at the window's content origin).

/// What happened, in order.
@MainActor
private final class StandInLog {
    var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

/// A view a representable makes.
private final class StandInProbeView: NSView {}

private struct StandInProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> StandInProbeView { StandInProbeView(frame: .zero) }
    func updateNSView(_ nsView: StandInProbeView, context: Context) {}
}

@MainActor
private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}

@MainActor
final class StandInTests: XCTestCase {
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
        let platformWindow: HeadlessWindow

        var host: _ViewHost { hosting._core.host }

        func layOut() { hosting.layoutSubtreeIfNeeded() }

        /// Every stand-in among the hosting view's descendants, in tree order.
        var standIns: [NSView] { descendants(of: hosting).filter { $0 is any _StandInView } }

        /// The stand-in of the control whose label's text is `title`.
        func standIn(_ title: String, file: StaticString = #filePath, line: UInt = #line) throws -> NSView {
            try XCTUnwrap(standIns.first { _textTitle(of: ($0 as? any _StandInView)?.control) == title },
                          "no stand-in for \(title)", file: file, line: line)
        }

        /// A view's frame in the hosting view's coordinates.
        func frame(of view: NSView) -> NSRect { hosting.convert(view.bounds, from: view) }

        /// The centre of a view, in the hosting view's coordinates.
        func centre(of view: NSView) -> NSPoint {
            let frame = frame(of: view)
            return NSPoint(x: frame.midX, y: frame.midY)
        }

        /// An element's frame in the window's content coordinates, which are
        /// the hosting view's.
        func frame(of element: HeadlessElement) -> CGRect {
            CGRect(origin: element.convertToWindow(.zero), size: element.frame.size)
        }

        func text(_ string: String, file: StaticString = #filePath, line: UInt = #line) throws -> HeadlessElement {
            try XCTUnwrap(platformWindow.firstElement { ($0 as? HeadlessTextElement)?.string == string },
                          "no text \(string)", file: file, line: line)
        }

        func control(_ kind: ControlKind, file: StaticString = #filePath, line: UInt = #line) throws -> HeadlessControl {
            try XCTUnwrap(platformWindow.firstElement { ($0 as? HeadlessControl)?.controlKind == kind } as? HeadlessControl,
                          "no \(kind)", file: file, line: line)
        }

        /// What AppKit's hit testing finds at a point of the hosting view.
        func hitView(at point: NSPoint) -> NSView? { window._hitView(at: hosting.convert(point, to: nil)) }

        /// Sends a mouse event through the application, as LAD's tests do.
        func send(_ type: NSEvent.EventType, at point: NSPoint) {
            let event = NSEvent.mouseEvent(with: type, location: hosting.convert(point, to: nil), modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
            NSApplication.shared.sendEvent(event)
        }

        func click(at point: NSPoint) {
            send(.leftMouseDown, at: point)
            send(.leftMouseUp, at: point)
        }
    }

    /// A shown key window whose content view hosts `view`, after one pass.
    private func show<V: View>(_ view: V) -> Shown<some View> {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        return Shown(window: window, hosting: hosting, platformWindow: window._platformWindow as! HeadlessWindow)
    }

    // MARK: The rule

    /// One stand-in per control, of every kind the runtime shows; none for
    /// text, images, shapes, colours, backgrounds, rows or fields.
    func testOneStandInPerControlAndNoneForAnythingElse() throws {
        let shown = show(VStack(spacing: 0) {
            Text("text")
            Image(systemName: "cube")
            Rectangle().frame(width: 10, height: 10)
            Color.red.frame(width: 10, height: 10)
            TextField("field", text: .constant(""))
            ProgressView()
            HStack { Text("row") }.background(Color.gray)
            Button("plain") {}.buttonStyle(.plain)
            Button("default") {}
            Button("borderless") {}.buttonStyle(.borderless)
            Button("link") {}.buttonStyle(.link)
            Button("prominent") {}.buttonStyle(.borderedProminent)
            Toggle("check", isOn: .constant(true))
            Toggle("switch", isOn: .constant(true)).toggleStyle(.switch)
            Toggle("press", isOn: .constant(true)).toggleStyle(.button)
            Slider(value: .constant(0.5))
            Picker("menu", selection: .constant(1)) { Text("one").tag(1); Text("two").tag(2) }
            Picker("segments", selection: .constant(1)) { Text("one").tag(1); Text("two").tag(2) }
                .pickerStyle(.segmented)
            Picker("radios", selection: .constant(1)) { Text("one").tag(1); Text("two").tag(2) }
                .pickerStyle(.radioGroup)
            Menu("actions") { Button("item") {} }
            DisclosureGroup("group") { Text("inside") }
        })
        let standIns = shown.standIns
        XCTAssertEqual(standIns.map { ($0 as? any _StandInView)?.control?.debugName ?? "?" },
                       ["ProgressView", "Button", "Button", "Button", "Button", "Button", "Toggle", "Toggle", "Toggle", "Slider",
                        "Picker", "Picker", "Picker", "Menu", "DisclosureGroup"])
        // Nothing else is an AppKit view but the text field, which is a real
        // `NSTextField` (3.18E): the content's other views are layers.
        XCTAssertEqual(descendants(of: shown.hosting).count, 1 + standIns.count + 1)
        XCTAssertEqual(descendants(of: shown.hosting).filter { $0 is NSTextField }.count, 1)
        XCTAssertTrue(standIns.allSatisfy { $0.superview === shown.hosting && $0.subviews.isEmpty })
        // Those that are of a class on a Mac are of that class; the rest are
        // plain views.
        let buttons = standIns.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.title), ["borderless", "link", "one", "actions"])
        XCTAssertEqual(buttons.compactMap { ($0 as? NSPopUpButton)?.pullsDown }, [false, true])
        XCTAssertEqual(standIns.filter { $0 is NSSwitch }.count, 1)
        XCTAssertEqual(standIns.filter { $0 is NSProgressIndicator }.count, 1)
        XCTAssertEqual(standIns.filter { $0 is _ControlStandIn }.count, 9)
    }

    /// LAD's revision rows (`ProjectRevisionPickerViewTests`): a checkmark,
    /// a name button as wide as it can be and a pencil button, on a selected
    /// background, in a lazy stack in a scroll view. Exactly two leaves per
    /// row, the first more than twice as wide as the second.
    func testARowOfTwoButtonsHasExactlyTwoLeaves() throws {
        let log = StandInLog()
        let shown = show(ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(0..<3, id: \.self) { index in
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").frame(width: 14).opacity(index == 1 ? 1 : 0)
                        Button { log.add("select \(index)") } label: {
                            Text("Version \(index)").frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button { log.add("rename \(index)") } label: {
                            Image(systemName: "pencil").frame(width: 22, height: 26)
                        }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(index == 1 ? Color.gray : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
            }
            .padding(6)
        }.frame(width: 300, height: 200))
        let scroll = try XCTUnwrap(descendants(of: shown.hosting).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let leaves: [NSRect] = descendants(of: document)
            .filter { $0.subviews.isEmpty && !$0.isHiddenOrHasHiddenAncestor }
            .map { shown.frame(of: $0) }
        var rows: [[NSRect]] = []
        for frame in leaves.sorted(by: { $0.midY < $1.midY }) {
            if let index = rows.firstIndex(where: { abs($0[0].midY - frame.midY) < 1 }) {
                rows[index].append(frame)
            } else {
                rows.append([frame])
            }
        }
        rows = rows.map { row in row.sorted { $0.midX < $1.midX } }
        XCTAssertEqual(rows.count, 3)
        for row in rows {
            XCTAssertEqual(row.count, 2)
            XCTAssertGreaterThan(row[0].width, row[1].width * 2)
            XCTAssertEqual(row[1].size, NSSize(width: 22, height: 26))
        }
        guard rows.count == 3, rows.allSatisfy({ $0.count == 2 }) else { return }
        // LAD's click: a press and a release sent straight to the window, at
        // the centre of the first row's name, then of the last row's pencil.
        for point in [NSPoint(x: rows[0][0].midX, y: rows[0][0].midY), NSPoint(x: rows[2][1].midX, y: rows[2][1].midY)] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: shown.hosting.convert(point, to: nil), modifierFlags: [],
                                               timestamp: 0, windowNumber: shown.window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                shown.window.sendEvent(event)
            }
        }
        XCTAssertEqual(log.entries, ["select 0", "rename 2"])
    }

    // MARK: Frames

    /// A button's whole frame, label included and after its offset; a check
    /// box with its label; a slider's track and not its label.
    func testAStandInCoversWhatAppKitsControlWould() throws {
        let shown = show(VStack(spacing: 10) {
            Button("Go") {}.buttonStyle(.plain)
            Button("Save") {}
            Toggle("Check", isOn: .constant(true))
            Slider(value: .constant(0.5)) { Text("Size") }.frame(width: 300)
            Button("Moved") {}.buttonStyle(.plain).offset(x: 30, y: 5)
        })
        XCTAssertEqual(shown.frame(of: try shown.standIn("Go")), shown.frame(of: try shown.text("Go")))
        XCTAssertEqual(shown.frame(of: try shown.standIn("Save")), shown.frame(of: try shown.control(.button)))
        let checkBox = shown.frame(of: try shown.control(.checkBox))
        let toggle = shown.frame(of: try shown.standIn("Check"))
        XCTAssertEqual(toggle, checkBox.union(shown.frame(of: try shown.text("Check"))))
        XCTAssertGreaterThan(toggle.width, checkBox.width)
        let slider = try XCTUnwrap(shown.standIns.first { ($0 as? any _StandInView)?.control is any _AnySliderNode })
        let track = shown.frame(of: try shown.control(.slider))
        XCTAssertEqual(shown.frame(of: slider), track)
        XCTAssertGreaterThan(track.minX, shown.frame(of: try shown.text("Size")).maxX, "the label is not the slider's")
        XCTAssertEqual(track.height, 32)
        // The offset moves the button, and its stand-in with it.
        let moved = shown.frame(of: try shown.standIn("Moved"))
        XCTAssertEqual(moved, shown.frame(of: try shown.text("Moved")))
        let unmoved = try XCTUnwrap(shown.host.layoutNodes(of: _OffsetNode.self).first?.layoutBounds)
        XCTAssertEqual(moved.origin, NSPoint(x: unmoved.minX + 30, y: unmoved.minY + 5))
    }

    /// A disclosure group's indicator has a stand-in at the indicator; the
    /// label and content have their own controls' stand-ins only.
    func testADisclosureGroupsIndicatorHasAStandIn() throws {
        let expanded = ControlCapture<Bool>()
        struct Group: View {
            @State var isExpanded = false
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isExpanded
                return DisclosureGroup(isExpanded: $isExpanded) {
                    Button("Inside") {}.buttonStyle(.plain)
                } label: {
                    Text("Folder")
                }
            }
        }
        let shown = show(Group(capture: expanded))
        let indicator = try XCTUnwrap(shown.host.layoutNodes(of: _ImageNode.self).first)
        XCTAssertEqual(shown.standIns.count, 1)
        // On whole pixels, as the indicator is drawn.
        let drawn = shown.host.pixelGrid(from: .zero).nearest(indicator.frame)
        XCTAssertEqual(shown.frame(of: try XCTUnwrap(shown.standIns.first)), drawn)
        XCTAssertGreaterThan(indicator.frame.width, 0)

        expanded.binding?.wrappedValue = true
        shown.layOut()
        XCTAssertEqual(shown.standIns.count, 2)
        XCTAssertEqual(shown.frame(of: try shown.standIn("Inside")), shown.frame(of: try shown.text("Inside")))
    }

    /// A click on a disclosure group's indicator expands the group, and
    /// another collapses it, through its binding or its own state; a click
    /// on the label does neither.
    func testClickingADisclosureGroupsIndicatorTogglesIt() throws {
        let expanded = ControlCapture<Bool>()
        struct Groups: View {
            @State var isExpanded = false
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isExpanded
                return VStack(alignment: .leading) {
                    DisclosureGroup(isExpanded: $isExpanded) { Text("Bound") } label: { Text("First") }
                    DisclosureGroup("Second") { Text("Own") }
                }
            }
        }
        let shown = show(Groups(capture: expanded))
        func indicator(_ index: Int) throws -> NSPoint {
            let standIns = shown.standIns.filter { ($0 as? any _StandInView)?.control is _DisclosureGroupNode<Text, Text> }
            return shown.centre(of: try XCTUnwrap(standIns.count > index ? standIns[index] : nil))
        }

        shown.click(at: try indicator(0))
        shown.layOut()
        XCTAssertEqual(expanded.binding?.wrappedValue, true)
        XCTAssertNoThrow(try shown.text("Bound"))

        shown.click(at: try indicator(1))
        shown.layOut()
        XCTAssertNoThrow(try shown.text("Own"))

        shown.click(at: try indicator(0))
        shown.layOut()
        XCTAssertEqual(expanded.binding?.wrappedValue, false)
        XCTAssertNil(shown.platformWindow.firstElement { ($0 as? HeadlessTextElement)?.string == "Bound" })

        let label = shown.frame(of: try shown.text("Second"))
        shown.click(at: NSPoint(x: label.midX, y: label.midY))
        shown.layOut()
        XCTAssertNoThrow(try shown.text("Own"), "the label does not toggle the group")
    }

    /// A radio-group picker is one control: one stand-in over its radio
    /// buttons and their titles, without the picker's label. A menu picker's
    /// covers the drop-down.
    func testAPickersStandInCoversItsChoices() throws {
        let shown = show(VStack {
            Picker("Size", selection: .constant(1)) { Text("Small").tag(1); Text("Large").tag(2) }
                .pickerStyle(.radioGroup)
            Picker("Kind", selection: .constant(1)) { Text("One").tag(1); Text("Two").tag(2) }
        })
        let pickers = shown.standIns
        XCTAssertEqual(pickers.count, 2)
        let radios = shown.platformWindow.rootElement.subtree.compactMap { $0 as? HeadlessControl }
            .filter { $0.controlKind == .radioButton }
        XCTAssertEqual(radios.count, 2)
        let choices = shown.frame(of: radios[0]).union(shown.frame(of: radios[1]))
            .union(shown.frame(of: try shown.text("Small"))).union(shown.frame(of: try shown.text("Large")))
        XCTAssertEqual(shown.frame(of: pickers[0]), choices)
        XCTAssertGreaterThan(choices.minX, shown.frame(of: try shown.text("Size")).maxX)
        XCTAssertEqual(shown.frame(of: pickers[1]), shown.frame(of: try shown.control(.picker)))
    }

    /// Inside a scroll view a stand-in is a subview of the document view,
    /// whose frame in the document stays as the content scrolls, and moves
    /// when layout moves the control.
    func testStandInsFollowScrollingAndLayout() throws {
        let width = ControlCapture<CGFloat>()
        struct Rows: View {
            @State var width: CGFloat = 200
            let capture: ControlCapture<CGFloat>
            var body: some View {
                capture.binding = $width
                return ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<10, id: \.self) { index in
                            Button("b\(index)") {}.buttonStyle(.plain)
                                .frame(maxWidth: .infinity)
                                .frame(height: 60)
                        }
                    }
                }
                .frame(width: width, height: 100)
            }
        }
        let shown = show(Rows(capture: width))
        let scroll = try XCTUnwrap(descendants(of: shown.hosting).compactMap { $0 as? NSScrollView }.first)
        let document = try XCTUnwrap(scroll.documentView)
        let rows = shown.standIns
        XCTAssertEqual(rows.count, 10)
        XCTAssertTrue(rows.allSatisfy { $0.superview === document })
        // Each label is 20 by 20, centred in its 200 by 60 row.
        XCTAssertEqual(rows.map(\.frame), (0..<10).map { NSRect(x: 90, y: CGFloat($0) * 60 + 20, width: 20, height: 20) })
        // The scroll view is at (100, 100) in the hosting view.
        XCTAssertEqual(shown.frame(of: rows[5]), NSRect(x: 190, y: 420, width: 20, height: 20))

        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        shown.layOut()
        XCTAssertEqual(rows.map(\.frame), (0..<10).map { NSRect(x: 90, y: CGFloat($0) * 60 + 20, width: 20, height: 20) },
                       "scrolling moves no stand-in in its document")
        XCTAssertEqual(shown.frame(of: rows[5]), NSRect(x: 190, y: 120, width: 20, height: 20))
        XCTAssertEqual(shown.frame(of: rows[5]), shown.frame(of: try shown.text("b5")))

        width.binding?.wrappedValue = 300
        shown.layOut()
        XCTAssertEqual(shown.standIns.map { $0 === rows[shown.standIns.firstIndex(of: $0)!] }, Array(repeating: true, count: 10),
                       "the same stand-ins")
        XCTAssertEqual(rows.map(\.frame), (0..<10).map { NSRect(x: 140, y: CGFloat($0) * 60 + 20, width: 20, height: 20) })
        XCTAssertEqual(shown.frame(of: rows[5]), shown.frame(of: try shown.text("b5")))
    }

    // MARK: Order

    /// Stand-ins are kept among their container's views in drawing order,
    /// representables' views included, so that AppKit's hit testing finds
    /// what SwiftUI draws in front.
    func testStandInsAreInDrawingOrder() throws {
        let order = ControlCapture<Bool>()
        struct Stack: View {
            @State var reversed = false
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $reversed
                return ZStack {
                    Button("Back") {}.buttonStyle(.plain).frame(width: 60, height: 40).zIndex(reversed ? 2 : 0)
                    StandInProbe().frame(width: 40, height: 40).zIndex(1)
                    Button("Front") {}.buttonStyle(.plain).frame(width: 60, height: 40).zIndex(reversed ? 0 : 2)
                }
            }
        }
        let shown = show(Stack(capture: order))
        let back = try shown.standIn("Back"), front = try shown.standIn("Front")
        let probe = try XCTUnwrap(shown.hosting.subviews.first { $0 is StandInProbeView })
        XCTAssertTrue(shown.hosting.subviews.elementsEqual([back, probe, front], by: ===))
        // The buttons' labels overlap at the centre; the one in front is hit.
        XCTAssertTrue(shown.hitView(at: NSPoint(x: 200, y: 150)) === front)

        order.binding?.wrappedValue = true
        shown.layOut()
        XCTAssertTrue(shown.hosting.subviews.elementsEqual([front, probe, back], by: ===))
        XCTAssertTrue(shown.hitView(at: NSPoint(x: 200, y: 150)) === back)
    }

    // MARK: Hit testing

    /// A hidden control's stand-in is hidden; one under `allowsHitTesting(false)`
    /// is shown and takes no hits; a disabled one is still hit.
    func testHiddenAndNonHitTestableContentAndADisabledControl() throws {
        let shown = show(VStack(spacing: 10) {
            Button("Shown") {}.buttonStyle(.plain)
            Button("Hidden") {}.buttonStyle(.plain).hidden()
            VStack { Button("Inner") {}.buttonStyle(.plain) }.hidden()
            Button("Through") {}.buttonStyle(.plain).allowsHitTesting(false)
            VStack { Toggle("Under", isOn: .constant(true)) }.allowsHitTesting(false)
            Button("Off") {}.buttonStyle(.plain).disabled(true)
        })
        let shownButton = try shown.standIn("Shown")
        XCTAssertFalse(shownButton.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(shown.hitView(at: shown.centre(of: shownButton)) === shownButton)
        XCTAssertTrue(shownButton.hitTest(shownButton.superview!.convert(shown.centre(of: shownButton), from: shown.hosting))
                      === shownButton)

        for title in ["Hidden", "Inner"] {
            let standIn = try shown.standIn(title)
            XCTAssertTrue(standIn.isHidden, title)
            XCTAssertTrue(shown.hitView(at: shown.centre(of: standIn)) === shown.hosting, title)
        }
        for title in ["Through", "Under"] {
            let standIn = try shown.standIn(title)
            XCTAssertFalse(standIn.isHiddenOrHasHiddenAncestor, title)
            XCTAssertNil(standIn.hitTest(standIn.superview!.convert(shown.centre(of: standIn), from: shown.hosting)), title)
            XCTAssertTrue(shown.hitView(at: shown.centre(of: standIn)) === shown.hosting, title)
        }
        let off = try shown.standIn("Off")
        XCTAssertTrue(shown.hitView(at: shown.centre(of: off)) === off, "a disabled control's stand-in is hit")
    }

    // MARK: NSButton

    /// A borderless or link button's stand-in is an `NSButton` whose title is
    /// the label's text and whose `performClick` performs the button, not
    /// while it is disabled.
    func testABorderlessOrLinkButtonsStandInIsAnNSButton() throws {
        let log = StandInLog()
        let enabled = ControlCapture<Bool>()
        struct Buttons: View {
            @State var isEnabled = true
            @State var name = "Save New"
            let log: StandInLog
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isEnabled
                return HStack {
                    Button { log.add("save") } label: {
                        Label(name, systemImage: "square.and.arrow.down").frame(height: 30)
                    }
                    .disabled(!isEnabled)
                    Button("Learn more") { log.add("learn") }.buttonStyle(.link)
                }
                .buttonStyle(.borderless)
            }
        }
        let shown = show(Buttons(log: log, capture: enabled))
        let buttons = descendants(of: shown.hosting).compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.title), ["Save New", "Learn more"])
        let save = buttons[0], learn = buttons[1]
        XCTAssertTrue(save.isEnabled)
        save.performClick(nil)
        learn.performClick(nil)
        XCTAssertEqual(log.entries, ["save", "learn"])

        enabled.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertFalse(save.isEnabled)
        save.performClick(nil)
        XCTAssertEqual(log.entries, ["save", "learn"], "a disabled button does nothing")
        XCTAssertTrue(shown.hitView(at: shown.centre(of: save)) === save, "and is still hit")
        XCTAssertEqual(shown.frame(of: save), shown.frame(of: try shown.control(.button)))
    }

    /// The title follows the label; a button whose style changes between a
    /// plain one and a borderless one changes class, keeping one stand-in.
    func testAButtonStandInFollowsItsLabelAndStyle() throws {
        let name = ControlCapture<String>(), borderless = ControlCapture<Bool>()
        struct Changing: View {
            @State var name = "Save"
            @State var isBorderless = true
            let nameCapture: ControlCapture<String>
            let styleCapture: ControlCapture<Bool>
            var body: some View {
                nameCapture.binding = $name
                styleCapture.binding = $isBorderless
                let button = Button(name) {}
                return Group {
                    if isBorderless { button.buttonStyle(.borderless) } else { button.buttonStyle(.plain) }
                }
            }
        }
        let shown = show(Changing(nameCapture: name, styleCapture: borderless))
        let first = try XCTUnwrap(shown.standIns.first as? NSButton)
        XCTAssertEqual(first.title, "Save")
        name.binding?.wrappedValue = "Save As"
        shown.layOut()
        XCTAssertTrue(shown.standIns.elementsEqual([first], by: ===))
        XCTAssertEqual(first.title, "Save As")
        XCTAssertEqual(shown.frame(of: first), shown.frame(of: try shown.control(.button)))

        borderless.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertEqual(shown.standIns.count, 1)
        XCTAssertTrue(shown.standIns.first is _ControlStandIn)
        XCTAssertNil(first.superview)
        XCTAssertEqual(shown.frame(of: try XCTUnwrap(shown.standIns.first)), shown.frame(of: try shown.text("Save As")))
    }

    // MARK: Menus

    /// The items of a menu, as the platform shows them, for a comparison.
    private func describe(_ menu: NSMenu?) -> [String] {
        menu?.items.map { item in
            if item.isSeparatorItem { return "-" }
            if item.isSectionHeader { return "# \(item.title)" }
            return item.title + (item.state == .on ? " on" : "") + (item.isEnabled ? "" : " off limits")
                + (item.submenu.map { " (\(describe($0).joined(separator: ", ")))" } ?? "")
        } ?? []
    }

    /// A menu's stand-in is a pull-down `NSPopUpButton` with the label's
    /// text as its title. Its menu has the SwiftUI menu's items as they are
    /// when it is asked for, and performing one does what choosing it does.
    func testAMenusStandInIsAPullDownButton() throws {
        struct Actions: View {
            @State var isOn = false
            @State var choice = 1
            @State var isEnabled = true
            let log: StandInLog
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isEnabled
                return Menu("More " + (isOn ? "on" : "off")) {
                    Button("Cut") { log.add("cut") }
                    Button("Paste") {}.disabled(true)
                    Section("Choice") {
                        Picker("Choice", selection: $choice) { Text("One").tag(1); Text("Two").tag(2) }
                            .pickerStyle(.inline).labelsHidden()
                    }
                    Divider()
                    Toggle("Flag", isOn: $isOn)
                    Menu("Inner") { Button("Deep") { log.add("deep") } }
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(!isEnabled)
            }
        }
        let log = StandInLog(), enabled = ControlCapture<Bool>()
        let shown = show(Actions(log: log, capture: enabled))
        let button = try XCTUnwrap(shown.standIns.first as? NSPopUpButton)
        XCTAssertEqual(shown.standIns.count, 1)
        XCTAssertTrue(button.pullsDown)
        XCTAssertEqual(button.title, "More off")
        XCTAssertEqual(shown.frame(of: button), shown.frame(of: try shown.control(.button)))
        XCTAssertTrue(button.cell is NSPopUpButtonCell)

        let menu = try XCTUnwrap(button.menu)
        XCTAssertEqual(describe(menu), ["Cut", "Paste off limits", "-", "# Choice", "One on", "Two", "-", "Flag", "Inner (Deep)"])
        XCTAssertEqual(button.itemTitles, menu.items.map(\.title))
        menu.performActionForItem(at: 0)
        XCTAssertEqual(log.entries, ["cut"])
        let two = try XCTUnwrap(menu.item(withTitle: "Two"))
        menu.performActionForItem(at: menu.index(of: two))
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Flag"))
        let inner = try XCTUnwrap(menu.item(withTitle: "Inner")?.submenu)
        inner.performActionForItem(at: 0)
        XCTAssertEqual(log.entries, ["cut", "deep"])
        shown.layOut()
        XCTAssertEqual(button.title, "More on")
        XCTAssertTrue(button.menu === menu)
        XCTAssertEqual(describe(menu), ["Cut", "Paste off limits", "-", "# Choice", "One", "Two on", "-", "Flag on", "Inner (Deep)"])
        XCTAssertTrue(menu.item(withTitle: "Two") === two, "an item stays while the menu keeps its items")

        enabled.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertFalse(button.isEnabled)
        XCTAssertTrue(shown.hitView(at: shown.centre(of: button)) === button, "and is still hit")
    }

    /// A menu whose title changes, in a container that chooses among two
    /// labels and starts again with each title, is as wide as a new one
    /// with that title, in a window that is shown and in one that is not.
    func testAMenuIsAsWideAsItsPresentTitle() throws {
        // It says itself that it changes.
        final class Title: ObservableObject { var text = "Ask each time" { willSet { objectWillChange.send() } } }
        struct Choice: View {
            @ObservedObject var title: Title
            let hasIdentity: Bool
            @ViewBuilder var body: some View {
                let menus = ViewThatFits(in: .horizontal) {
                    menu { Text(title.text).lineLimit(1) }
                    menu { Image(systemName: "hand.raised") }
                }
                if hasIdentity { menus.id(title.text) } else { menus }
            }
            func menu(@ViewBuilder label: () -> some View) -> some View {
                Menu { Button("item") {} } label: { label().font(.system(size: 11)).padding(.vertical, 6) }
                    .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize(horizontal: true, vertical: true)
                    .accessibilityValue(title.text).help(title.text)
            }
        }
        struct Bar: View {
            let title: Title
            let hasIdentity: Bool
            var body: some View {
                HStack(spacing: 4) {
                    Choice(title: title, hasIdentity: hasIdentity)
                    Menu("Model") { Button("item") {} }.menuStyle(.borderlessButton).fixedSize().layoutPriority(1)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        for (hasIdentity, isShown) in [(true, true), (false, true), (true, false), (false, false)] {
            let what = "\(hasIdentity) \(isShown)"
            func host(_ title: Title) -> NSHostingView<Bar> {
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                      backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                let hosting = NSHostingView(rootView: Bar(title: title, hasIdentity: hasIdentity))
                window.contentView = hosting
                if isShown { window.orderFrontRegardless() }
                addTeardownBlock { @MainActor in window.close() }
                return hosting
            }
            func menus(_ hosting: NSView) -> [NSRect] {
                for _ in 0..<3 {
                    hosting.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
                }
                hosting.layoutSubtreeIfNeeded()
                return hosting.subviews.filter { $0 is NSPopUpButton }.map { $0.convert($0.bounds, to: hosting) }
            }
            let title = Title(), fresh = Title()
            fresh.text = "Always deny"
            let used = host(title), new = host(fresh)
            let before = menus(used)
            XCTAssertEqual(before.count, 2, what)
            title.text = "Always deny"
            XCTAssertEqual(menus(used), menus(new), what)
            XCTAssertLessThan(menus(used)[0].width, before[0].width, what)
        }
    }

    /// Mac code that wants the menu filled asks its delegate, as SwiftUI's
    /// menus are filled on a Mac; nothing fills a menu nobody asked for.
    func testAMenusItemsAreMadeWhenTheyAreAskedFor() throws {
        let shown = show(Menu("Menu") { ForEach(0..<2, id: \.self) { Text("item \($0)") } })
        let button = try XCTUnwrap(shown.standIns.first as? NSPopUpButton)
        shown.layOut()
        XCTAssertEqual(button._popUpMenu?.numberOfItems, 0)
        let menu = try XCTUnwrap(button.menu)
        XCTAssertEqual(menu.numberOfItems, 2)
        let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        let filler = try XCTUnwrap(menu.delegate as? NSObject)
        XCTAssertTrue(filler.responds(to: fill))
        menu.removeAllItems()
        _ = filler.perform(fill, with: button.cell, with: menu)
        XCTAssertEqual(menu.items.map(\.title), ["item 0", "item 1"])
    }

    /// Two menus in a row, one of which says as much as has room: the title
    /// is that of the label shown, whether the menu or its label chooses.
    /// The candidates not shown have no stand-in.
    func testAMenusTitleIsTheLabelShown() throws {
        struct Row: View {
            let width: CGFloat
            func menu(_ title: String) -> some View { Menu(title) { Button("Item") {} }.fixedSize() }
            var body: some View {
                HStack(spacing: 0) {
                    ViewThatFits(in: .horizontal) { menu("A long title"); menu("Short") }
                    Spacer(minLength: 0)
                }
                .frame(width: width)
                Menu { Button("Item") {} } label: {
                    ViewThatFits(in: .horizontal) { Text("A long label"); Text("Label") }
                }
                .frame(width: width)
            }
        }
        for (width, titles) in [(CGFloat(300), ["A long title", "A long label"]), (CGFloat(100), ["Short", "Label"])] {
            let shown = show(VStack { Row(width: width) })
            XCTAssertEqual(shown.standIns.compactMap { ($0 as? NSPopUpButton)?.title }, titles, "\(width)")
            XCTAssertEqual(shown.standIns.count, 2)
        }
    }

    /// `performClick` opens the SwiftUI menu where a click does, or performs
    /// its primary action.
    func testPerformingAMenusStandInOpensTheMenu() throws {
        let log = StandInLog()
        let shown = show(VStack {
            Menu("Plain") { Button("Item") { log.add("item") } }
            Menu("Primary") { Button("Other") {} } primaryAction: { log.add("primary") }
            Menu("Dead") { Button("Dead") { log.add("dead") } }.disabled(true)
        })
        let buttons = shown.standIns.compactMap { $0 as? NSPopUpButton }
        XCTAssertEqual(buttons.map(\.title), ["Plain", "Primary", "Dead"])
        platform.queueMenuResponse(.choose(tag: 1))
        buttons[0].performClick(nil)
        XCTAssertEqual(log.entries, ["item"])
        buttons[1].performClick(nil)
        XCTAssertEqual(log.entries, ["item", "primary"])
        buttons[2].performClick(nil)
        XCTAssertEqual(log.entries, ["item", "primary"])
    }

    /// Hidden content's menu is hidden and takes no hits; one whose content
    /// takes none is shown and not hit.
    func testAMenusStandInIsHitWhereTheMenuIs() throws {
        let shown = show(VStack(spacing: 10) {
            Menu("Shown") { Button("Item") {} }
            Menu("Hidden") { Button("Item") {} }.hidden()
            Menu("Untouched") { Button("Item") {} }.allowsHitTesting(false)
        })
        let content = try XCTUnwrap(shown.window.contentView)
        let menus = descendants(of: content).compactMap { $0 as? NSPopUpButton }
        XCTAssertEqual(menus.map(\.isHiddenOrHasHiddenAncestor), [false, true, false])
        let hit = menus.map { menu in
            let area = menu.convert(menu.bounds, to: nil)
            let place = content.superview?.convert(NSPoint(x: area.midX, y: area.midY), from: nil) ?? .zero
            return content.hitTest(place)?.isDescendant(of: menu) == true
        }
        XCTAssertEqual(hit, [true, false, false])
        for menu in menus {
            XCTAssertNil(menu._platformElement)
            XCTAssertFalse(menu.acceptsFirstResponder)
            XCTAssertFalse(menu.isAccessibilityElement())
        }
    }

    /// A picker in the menu style is a pop-up button titled by the selected
    /// option.
    func testAMenuPickersStandInIsAPopUpButton() throws {
        let choice = ControlCapture<Int>()
        struct Choosing: View {
            @State var choice = 2
            let capture: ControlCapture<Int>
            var body: some View {
                capture.binding = $choice
                return Picker("Size", selection: $choice) { Text("Small").tag(1); Text("Large").tag(2) }
            }
        }
        let shown = show(Choosing(capture: choice))
        let button = try XCTUnwrap(shown.standIns.first as? NSPopUpButton)
        XCTAssertFalse(button.pullsDown)
        XCTAssertEqual(button.title, "Large")
        XCTAssertEqual(button.titleOfSelectedItem, "Large")
        XCTAssertEqual(button.indexOfSelectedItem, 1)
        XCTAssertEqual(describe(button.menu), ["Small", "Large on"])
        button.menu?.performActionForItem(at: 0)
        XCTAssertEqual(choice.binding?.wrappedValue, 1)
        shown.layOut()
        XCTAssertEqual(button.title, "Small")
        XCTAssertEqual(button.indexOfSelectedItem, 0)
        choice.binding?.wrappedValue = 3
        shown.layOut()
        XCTAssertEqual(button.title, "")
        XCTAssertNil(button.selectedItem)
    }

    // MARK: Switches and progress

    /// A toggle in the switch style is an `NSSwitch` at the switch, without
    /// its label: its state is the toggle's, and `performClick` flips it.
    func testASwitchsStandInIsAnNSSwitch() throws {
        struct Rows: View {
            @State var chosen: Set<Int> = []
            @State var isEnabled = true
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isEnabled
                return VStack {
                    ForEach(0..<3, id: \.self) { index in
                        Toggle("Row \(index)", isOn: Binding(
                            get: { chosen.contains(index) },
                            set: { if $0 { chosen.insert(index) } else { chosen.remove(index) } }))
                    }
                }
                .toggleStyle(.switch).disabled(!isEnabled)
            }
        }
        let enabled = ControlCapture<Bool>()
        let shown = show(Rows(capture: enabled))
        let rows = descendants(of: shown.hosting).compactMap { $0 as? NSSwitch }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(shown.standIns.count, 3)
        let label = shown.frame(of: try shown.text("Row 0"))
        XCTAssertEqual(shown.frame(of: rows[0]), shown.frame(of: try shown.control(.toggle)))
        XCTAssertGreaterThan(shown.frame(of: rows[0]).minX, label.maxX)
        XCTAssertEqual(rows.map(\.state), [.off, .off, .off])
        rows[1].performClick(nil)
        XCTAssertEqual(rows[1].state, .on, "at once")
        shown.layOut()
        XCTAssertEqual(rows.map(\.state), [.off, .on, .off])
        XCTAssertEqual(descendants(of: shown.hosting).compactMap { $0 as? NSSwitch }, rows)
        // A click sent through AppKit is the hosting view's to deliver.
        XCTAssertTrue(shown.hitView(at: shown.centre(of: rows[2])) === rows[2])
        shown.click(at: shown.centre(of: rows[2]))
        shown.layOut()
        XCTAssertEqual(rows.map(\.state), [.off, .on, .on])
        enabled.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertEqual(rows.map(\.isEnabled), [false, false, false])
        rows[1].performClick(nil)
        XCTAssertEqual(rows[1].state, .on)
    }

    /// In a grouped form a toggle with no style of its own is a switch, so it
    /// is an `NSSwitch` there and nowhere else.
    func testAGroupedFormsTogglesAreSwitches() throws {
        let shown = show(VStack {
            Form { Section { Toggle("In a form", isOn: .constant(true)) } }.formStyle(.grouped)
            Toggle("Apart", isOn: .constant(true))
        })
        XCTAssertEqual(shown.standIns.map { $0 is NSSwitch }, [true, false])
        let row = try XCTUnwrap(shown.standIns.first as? NSSwitch)
        XCTAssertEqual(row.state, .on)
        XCTAssertEqual(shown.frame(of: row), shown.frame(of: try shown.control(.toggle)))
        XCTAssertNotNil(row.enclosingScrollView, "the form scrolls")
    }

    /// A progress view is an `NSProgressIndicator` while it is shown, in a
    /// hosting view in no window as well, at the indicator without its label.
    func testAProgressViewsStandInIsAnNSProgressIndicator() throws {
        func indicators(_ view: some View) -> [NSProgressIndicator] {
            let hosting = NSHostingView(rootView: view.frame(width: 300))
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            return descendants(of: hosting).compactMap { $0 as? NSProgressIndicator }
        }
        func row(isBusy: Bool) -> some View {
            HStack {
                Text("Files")
                if isBusy { ProgressView().controlSize(.mini).frame(width: 20, height: 20) }
                Button("Send") {}
            }
        }
        XCTAssertEqual(indicators(row(isBusy: false)).count, 0)
        let busy = indicators(row(isBusy: true))
        XCTAssertEqual(busy.map(\.style), [.spinning])
        XCTAssertEqual(busy.map(\.isIndeterminate), [true])
        XCTAssertEqual(busy.map(\.controlSize), [.mini])
        XCTAssertEqual(indicators(ProgressView().hidden()).map(\.isHidden), [true])

        let shown = show(ProgressView("Reading", value: 3, total: 4))
        let bar = try XCTUnwrap(shown.standIns.first as? NSProgressIndicator)
        XCTAssertEqual(bar.style, .bar)
        XCTAssertFalse(bar.isIndeterminate)
        XCTAssertEqual((bar.doubleValue - bar.minValue) / (bar.maxValue - bar.minValue), 0.75)
        XCTAssertEqual(shown.frame(of: bar), shown.frame(of: try shown.control(.progress)))
        XCTAssertNil(bar._platformElement)
    }

    // MARK: NSSplitView

    /// LAD's workspace: three panes, the middle one taking what is left.
    private struct ThreePanes: View {
        var clicked: () -> Void = {}
        var body: some View {
            HSplitView {
                Color.red.frame(minWidth: 50, idealWidth: 80, maxWidth: 120, maxHeight: .infinity)
                Button("Middle", action: clicked).buttonStyle(.plain).frame(minWidth: 60, maxWidth: .infinity, maxHeight: .infinity)
                Button("Last") {}.buttonStyle(.borderless).frame(minWidth: 60, idealWidth: 90, maxWidth: 200, maxHeight: .infinity)
            }
        }
    }

    private func split<Root>(in shown: Shown<Root>) throws -> NSSplitView {
        try XCTUnwrap(descendants(of: shown.hosting).compactMap { $0 as? NSSplitView }.first)
    }

    /// An `HSplitView` is an `NSSplitView` with a view at each pane. What
    /// the panes show is where it was, behind the split view.
    func testASplitViewsStandInIsAnNSSplitView() throws {
        let shown = show(ThreePanes())
        let split = try split(in: shown)
        XCTAssertTrue(split.isVertical)
        XCTAssertEqual(split.dividerThickness, 1)
        XCTAssertEqual(split.frame, NSRect(x: 0, y: 0, width: 400, height: 300))
        XCTAssertNil(split._platformElement)
        XCTAssertEqual(split.arrangedSubviews.count, 3)
        XCTAssertEqual(split.subviews.count, 3)
        let node = try XCTUnwrap(shown.host.layoutNodes(of: _SplitViewNode.self).first)
        func check(_ message: String, line: UInt = #line) {
            var start: CGFloat = 0
            for (pane, length) in zip(split.arrangedSubviews, node.paneLengths) {
                XCTAssertEqual(pane.frame, NSRect(x: start, y: 0, width: length, height: split.bounds.height), message, line: line)
                start += length + 1
            }
            XCTAssertEqual(start - 1, split.bounds.width, message, line: line)
        }
        check("as first laid out")
        XCTAssertTrue(shown.hosting.subviews.last === split)
        XCTAssertTrue(try shown.standIn("Middle").superview === shown.hosting)
        XCTAssertEqual(shown.centre(of: try shown.standIn("Middle")).x, split.arrangedSubviews[1].frame.midX, accuracy: 0.5)

        shown.window.setContentSize(NSSize(width: 500, height: 200))
        shown.layOut()
        XCTAssertEqual(split.frame.size, NSSize(width: 500, height: 200))
        check("after the window's size changed")
    }

    func testAVerticalSplitViewsStandInHasItsPanesFromTheTop() throws {
        let shown = show(VSplitView { Color.red.frame(maxHeight: 99); Color.blue })
        let split = try split(in: shown)
        XCTAssertFalse(split.isVertical)
        XCTAssertEqual(split.arrangedSubviews.map(\.frame),
                       [NSRect(x: 0, y: 0, width: 400, height: 99), NSRect(x: 0, y: 100, width: 400, height: 200)])
        split.setPosition(60, ofDividerAt: 0)
        XCTAssertEqual(split.arrangedSubviews.map(\.frame.height), [60, 239])
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews.map(\.frame.height), [60, 239])
    }

    /// Moving a divider moves SwiftUI's, as far as the panes' limits let it,
    /// and the panes' content with it.
    func testMovingTheDividerOfASplitViewsStandInMovesItsPanes() throws {
        let shown = show(ThreePanes())
        let split = try split(in: shown), last = try shown.standIn("Last")
        let resized = ControlBox(0)
        let observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: nil) { _ in
            MainActor.assumeIsolated { resized.value += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let first = split.arrangedSubviews[0].frame

        // LAD's tests: a width for the last pane.
        split.setPosition(split.bounds.width - 151, ofDividerAt: 1)
        XCTAssertEqual(split.arrangedSubviews[2].frame, NSRect(x: 250, y: 0, width: 150, height: 300), "at once")
        XCTAssertEqual(resized.value, 1)
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 150)
        XCTAssertEqual(split.arrangedSubviews[0].frame, first)
        XCTAssertEqual(shown.centre(of: last).x, 325, accuracy: 0.5)

        // The last pane is 60 to 200 wide.
        split.setPosition(390, ofDividerAt: 1)
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 60)
        split.setPosition(0, ofDividerAt: 1)
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 200)
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 200)
        XCTAssertEqual(shown.centre(of: last).x, 300, accuracy: 0.5)
        // Nor does AppKit's own adjustment move them.
        split.adjustSubviews()
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 200)
    }

    /// A split view's stand-in is hit at its dividers only, and the user's
    /// drag of one, which no element of SwiftUI's takes, moves it. What a
    /// pane shows is clicked as before.
    func testTheUserDragsASplitViewsDivider() throws {
        let clicks = ControlBox(0)
        let shown = show(ThreePanes { clicks.value += 1 })
        let split = try split(in: shown)
        split.setPosition(249, ofDividerAt: 1)
        shown.layOut()
        XCTAssertTrue(shown.hitView(at: NSPoint(x: 249.5, y: 150)) === split)
        XCTAssertTrue(shown.hitView(at: NSPoint(x: 300, y: 20)) === shown.hosting)
        let middle = try shown.standIn("Middle")
        XCTAssertTrue(shown.hitView(at: shown.centre(of: middle)) === middle)
        shown.click(at: shown.centre(of: middle))
        XCTAssertEqual(clicks.value, 1)

        // The platform's own press, moves and release, in the window.
        let root = shown.platformWindow.rootElement
        func pointer(_ x: CGFloat, _ button: PointerButtons, _ buttons: PointerButtons) -> PointerEvent {
            PointerEvent(location: CGPoint(x: x, y: 150), windowLocation: CGPoint(x: x, y: 150), button: button, buttons: buttons)
        }
        XCTAssertEqual(root.input.pointerDown?(pointer(249.5, .primary, .primary)), true)
        _ = root.input.pointerMoved?(pointer(229.5, [], .primary))
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 170)
        _ = root.input.pointerMoved?(pointer(20, [], .primary))
        _ = root.input.pointerUp?(pointer(20, .primary, []))
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 200)
        XCTAssertEqual(shown.host.layoutNodes(of: _SplitViewNode.self).first?.paneLengths.last, 200)

        // The same by events an app sends.
        shown.send(.leftMouseDown, at: NSPoint(x: 199.5, y: 150))
        shown.send(.leftMouseDragged, at: NSPoint(x: 299.5, y: 150))
        shown.send(.leftMouseUp, at: NSPoint(x: 299.5, y: 150))
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews[2].frame.width, 100)
    }

    /// The panes follow the content's, and the stand-in goes with it.
    func testASplitViewsStandInFollowsItsPanes() throws {
        let count = ControlCapture<Int>()
        struct Panes: View {
            @State var count = 2
            let capture: ControlCapture<Int>
            var body: some View {
                capture.binding = $count
                return Group {
                    if count > 0 { HSplitView { ForEach(0..<count, id: \.self) { _ in Color.red } } }
                }
            }
        }
        let shown = show(Panes(capture: count))
        let split = try split(in: shown)
        XCTAssertEqual(split.arrangedSubviews.map(\.frame.width), [199.5, 199.5])
        count.binding?.wrappedValue = 3
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews.count, 3)
        XCTAssertEqual(try XCTUnwrap(split.arrangedSubviews.last).frame.maxX, 400, accuracy: 1e-9)
        count.binding?.wrappedValue = 2
        shown.layOut()
        XCTAssertEqual(split.arrangedSubviews.count, 2)
        count.binding?.wrappedValue = 0
        shown.layOut()
        XCTAssertNil(split.superview)
        XCTAssertTrue(shown.standIns.isEmpty)
    }

    /// What a stand-in is not: an element, a first responder, an
    /// accessibility element, or a poster of frame notifications.
    func testAStandInIsLight() throws {
        let shown = show(HStack {
            Button("Plain") {}.buttonStyle(.plain)
            Button("Borderless") {}.buttonStyle(.borderless)
        })
        let elements = shown.platformWindow.rootElement.subtree.count
        for standIn in shown.standIns {
            XCTAssertNil(standIn._platformElement)
            XCTAssertFalse(standIn.acceptsFirstResponder)
            XCTAssertFalse(standIn.canBecomeKeyView)
            XCTAssertFalse(standIn.isAccessibilityElement())
            XCTAssertFalse(standIn.postsFrameChangedNotifications)
        }
        // The platform's tree is what the content shows, and no more: the
        // root and the canvas the window's background is drawn on, the
        // hosting view's element, the content's container, a pressable and
        // its text, a stock button and its label's container and text.
        XCTAssertEqual(elements, 9, shown.platformWindow.describe())
        // A click on a stand-in leaves the first responder alone.
        let before = shown.window.firstResponder
        shown.click(at: shown.centre(of: try shown.standIn("Plain")))
        XCTAssertTrue(shown.window.firstResponder === before)
    }

    // MARK: Clicks

    /// A click sent through `NSApp.sendEvent` at a stand-in's centre reaches
    /// AppKit's hit view, the stand-in, which passes it up the responder
    /// chain to the hosting view, which performs the control.
    func testAClickAtAStandInsCentrePerformsItsControl() throws {
        let log = StandInLog()
        let isOn = ControlBox(false), value = ControlBox(0.0)
        let shown = show(VStack(spacing: 10) {
            Button("Plain") { log.add("plain") }.buttonStyle(.plain)
            Button("System") { log.add("system") }
            Button("Borderless") { log.add("borderless") }.buttonStyle(.borderless)
            Toggle("Check", isOn: Binding(get: { isOn.value }, set: { isOn.value = $0 }))
            Slider(value: Binding(get: { value.value }, set: { value.value = $0 })).frame(width: 300)
        })
        for title in ["Plain", "System", "Borderless"] {
            let standIn = try shown.standIn(title)
            XCTAssertTrue(shown.hitView(at: shown.centre(of: standIn)) === standIn, title)
            shown.click(at: shown.centre(of: standIn))
        }
        XCTAssertEqual(log.entries, ["plain", "system", "borderless"])
        shown.click(at: shown.centre(of: try shown.standIn("Check")))
        XCTAssertTrue(isOn.value)

        // A press three quarters along the knob's travel: the knob is as wide
        // as the track is high.
        let track = shown.frame(of: try XCTUnwrap(shown.standIns.last))
        let point = NSPoint(x: track.minX + track.height / 2 + (track.width - track.height) * 0.75, y: track.midY)
        XCTAssertTrue(shown.hitView(at: point) === shown.standIns.last)
        shown.click(at: point)
        XCTAssertEqual(value.value, 0.75, accuracy: 1e-9)
    }

    /// Inside a scrolled `NSScrollView` the stand-in is AppKit's hit view;
    /// the click goes up through the document, clip and scroll views to the
    /// hosting view, and reaches the row shown there.
    func testAClickAtAStandInsCentreInAScrolledScrollViewPerformsItsControl() throws {
        let log = StandInLog()
        let shown = show(ScrollView {
            VStack(spacing: 0) {
                ForEach(0..<10, id: \.self) { index in
                    Button("b\(index)") { log.add("b\(index)") }.buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .frame(height: 60)
                }
            }
        }.frame(width: 200, height: 100))
        let scroll = try XCTUnwrap(descendants(of: shown.hosting).compactMap { $0 as? NSScrollView }.first)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        scroll.reflectScrolledClipView(scroll.contentView)
        shown.layOut()
        let row = try shown.standIn("b5")
        let point = shown.centre(of: row)
        XCTAssertEqual(point, NSPoint(x: 200, y: 130))
        XCTAssertTrue(shown.hitView(at: point) === row)
        // A stand-in scrolled out of the viewport is not hit there.
        XCTAssertFalse(shown.hitView(at: shown.centre(of: try shown.standIn("b0"))) === (try shown.standIn("b0")))
        shown.click(at: point)
        XCTAssertEqual(log.entries, ["b5"])
        XCTAssertEqual(scroll.contentView.bounds.origin, NSPoint(x: 0, y: 300), "the click does not scroll")
    }

    // MARK: Lifetime

    /// A stand-in comes and goes with its control.
    func testAStandInComesAndGoesWithItsControl() throws {
        let showsButton = ControlCapture<Bool>()
        struct Optional: View {
            @State var shows = true
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $shows
                return VStack {
                    Text("Title")
                    if shows { Button("Gone") {}.buttonStyle(.plain) }
                    Button("Stays") {}.buttonStyle(.plain)
                }
            }
        }
        let shown = show(Optional(capture: showsButton))
        let stays = try shown.standIn("Stays")
        XCTAssertEqual(shown.standIns.count, 2)
        showsButton.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertTrue(shown.standIns.elementsEqual([stays], by: ===))
        XCTAssertEqual(shown.hosting.subviews.count, 1)
        showsButton.binding?.wrappedValue = true
        shown.layOut()
        XCTAssertEqual(shown.standIns.count, 2)
        XCTAssertTrue(try shown.standIn("Stays") === stays)
        XCTAssertTrue(shown.hosting.subviews.last === stays, "in drawing order")
    }

    /// A host in no view has no stand-ins; when an owner view arrives they
    /// are made in it, and when it goes they go.
    func testAHostWithoutAnOwnerViewHasNone() throws {
        let host = _ViewHost(services: platform)
        var environment = EnvironmentValues()
        environment.font = .system(size: 10)
        host.environment = environment
        let root = platform.makeContainer() as! HeadlessElement
        host.rootElement = root
        host.size = CGSize(width: 400, height: 300)
        host.setRoot(VStack {
            Button("One") {}.buttonStyle(.plain)
            ScrollView { Button("Two") {}.buttonStyle(.plain) }.frame(height: 50)
        })
        host.update()
        XCTAssertEqual(host.layoutNodes(of: (any _ControlStandInNode).self).count, 2)
        XCTAssertTrue(host.layoutNodes(of: (any _ControlStandInNode).self).allSatisfy { _StandIns.existing(for: $0) == nil })

        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let owner = _PresentedContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = owner
        window.makeKeyAndOrderFront(nil)
        owner._hostedElement = root
        host.ownerView = owner
        host.update()
        let all = descendants(of: owner).filter { $0 is any _StandInView }
        XCTAssertEqual(all.count, 2)
        let scroll = try XCTUnwrap(owner.subviews.compactMap { $0 as? NSScrollView }.first)
        XCTAssertTrue(all[0].superview === owner)
        XCTAssertTrue(all[1].superview === scroll.documentView)

        host.ownerView = nil
        host.update()
        XCTAssertTrue(all.allSatisfy { $0.superview == nil })
        XCTAssertTrue(descendants(of: owner).allSatisfy { !($0 is any _StandInView) })
        XCTAssertTrue(host.layoutNodes(of: (any _ControlStandInNode).self).allSatisfy { _StandIns.existing(for: $0) == nil })
    }

    /// The motion slider of LAD's `AssemblyMotionSliderInteractionTests`: a
    /// mini slider across a padded pane, found as the only view wider than
    /// three quarters of the hosting view and lower than 30 points, and
    /// dragged by events sent through the application.
    func testAMiniSliderAcrossAPaneIsTheOnlyWideLowView() throws {
        let value = ControlBox(0.0)
        let shown = show(VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("MOTION")
                Spacer()
                Button("Reset") {}.buttonStyle(.plain)
            }
            HStack(spacing: 4) {
                Text("Wheel")
                Spacer(minLength: 4)
                TextField("Wheel", text: .constant("0")).frame(width: 64)
            }
            Slider(value: Binding(get: { value.value }, set: { value.value = $0 }), in: -180...180)
                .controlSize(.mini)
        }.padding(16))
        let host = shown.hosting
        let frames = descendants(of: host).dropFirst().map { $0.convert($0.bounds, to: nil) }
            .filter { $0.width > host.bounds.width * 0.75 && $0.height < 30 }
        XCTAssertEqual(frames.count, 1)
        let track = try XCTUnwrap(frames.first)
        XCTAssertEqual(track.height, 20, "the headless platform's mini slider")
        XCTAssertEqual(track.width, 368)
        // LAD's drag: from the middle of the knob's travel past its end.
        let radius = track.height / 2
        func point(_ fraction: Double) -> NSPoint {
            host.convert(NSPoint(x: track.minX + radius + (track.width - 2 * radius) * fraction, y: track.midY), from: nil)
        }
        shown.send(.leftMouseDown, at: point(0.5))
        XCTAssertEqual(value.value, 0, accuracy: 1e-9)
        for step in 1...10 { shown.send(.leftMouseDragged, at: point(0.5 + 0.9 * Double(step) / 10)) }
        shown.send(.leftMouseUp, at: point(1.4))
        XCTAssertEqual(value.value, 180, accuracy: 1e-9)
    }
}
