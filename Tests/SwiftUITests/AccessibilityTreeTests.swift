import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// SwiftUI's content in AppKit's accessibility tree, as Mac code reads it from
// a hosting view (Runtime/AccessibilityElements.swift), on the headless
// platform.
//
// A character is 10 points wide and a line 20 high. Windows have 400 by 300
// points of content, whose bottom-left corner is at (100, 200) on the screen.

/// An element and what is inside it, on one line: `Role.Subrole "label" = value [children]`.
@MainActor
private func described(_ element: Any) -> String {
    guard let element = element as? any NSAccessibilityProtocol else { return "no element" }
    var line = element.accessibilityRole().map { String($0.rawValue.dropFirst(2)) } ?? "\(type(of: element))"
    if let subrole = element.accessibilitySubrole() { line += ".\(subrole.rawValue.dropFirst(2))" }
    if let label = element.accessibilityLabel() { line += " \"\(label)\"" }
    if let value = element.accessibilityValue() { line += " = \(value)" }
    let children = element.accessibilityChildren() ?? []
    return children.isEmpty ? line : line + " [" + children.map(described).joined(separator: ", ") + "]"
}

private final class Probe: NSView {}

private struct ProbeView: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateNSView(_ nsView: Probe, context: Context) {}
}

@MainActor
private final class Model: ObservableObject {
    @Published var titles = ["one", "two"]
    @Published var isOn = false
    @Published var text = "lid"
    var pressed: [String] = []
}

@MainActor
final class AccessibilityTreeTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
    }

    @MainActor
    private struct Shown {
        let window: NSWindow
        let hosting: NSView
        var children: [Any] { hosting.accessibilityChildren() ?? [] }
        var read: [String] { children.map(described) }

        func element(_ index: Int = 0, file: StaticString = #filePath, line: UInt = #line) throws -> NSAccessibilityElement {
            try XCTUnwrap(children.dropFirst(index).first as? NSAccessibilityElement, "no element \(index)", file: file, line: line)
        }
    }

    private func show<V: View>(_ view: V) -> Shown {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        return Shown(window: window, hosting: hosting)
    }

    // MARK: What there is

    func testWhatIsShownIsRead() {
        let shown = show(VStack(spacing: 0) {
            Text("one")
            HStack { Text("two"); Image(systemName: "cube") }
            Rectangle().frame(width: 10, height: 10)
            Color.red.frame(width: 10, height: 10)
            Text("drawn").accessibilityLabel("said")
            Text("3").accessibilityLabel("parts").accessibilityValue("three")
            Circle().frame(width: 10, height: 10).accessibilityLabel("dot")
            HStack { Text("a"); Text("b") }.accessibilityElement(children: .contain).accessibilityLabel("pair")
            HStack { Text("c"); Text("d") }.accessibilityElement(children: .combine)
            HStack { Text("e"); Text("f") }.accessibilityElement(children: .ignore).accessibilityLabel("both")
        })
        XCTAssertEqual(shown.read, [
            "StaticText = one", "StaticText = two", "Image \"cube\"", "StaticText = said", "StaticText \"parts\" = three",
            "Group \"dot\"", "Group \"pair\" [StaticText = a, StaticText = b]", "Group \"c, d\"", "Group \"both\"",
        ])
    }

    /// A control is one element, named by its label, whose value is what it
    /// shows. A progress view's label is read as the text it is, as the
    /// platform reads it.
    func testControls() {
        let shown = show(VStack(spacing: 0) {
            Button("plain") {}.buttonStyle(.plain)
            Button("stock") {}
            Toggle("check", isOn: .constant(true))
            Toggle("switch", isOn: .constant(false)).toggleStyle(.switch)
            Toggle("press", isOn: .constant(true)).toggleStyle(.button)
            Slider(value: .constant(0.5)) { Text("size") }
            Picker("menu", selection: .constant(2)) { Text("x").tag(1); Text("y").tag(2) }
            Picker("segments", selection: .constant(1)) { Text("x").tag(1); Text("y").tag(2) }.pickerStyle(.segmented)
            ProgressView("loading", value: 0.25)
            Menu("more") { Button("item") {} }
            TextField("name", text: .constant("lid"))
            SecureField("key", text: .constant("abc"))
        })
        XCTAssertEqual(shown.read, [
            "Button \"plain\"", "Button \"stock\"", "CheckBox \"check\" = 1", "CheckBox.Switch \"switch\" = 0",
            "CheckBox.Toggle \"press\" = 1", "Slider \"size\" = 0.5", "PopUpButton \"menu\" = y",
            "RadioGroup \"segments\" = x", "StaticText = loading", "ProgressIndicator = 0.25", "MenuButton \"more\"",
            "TextField \"name\" = lid", "TextField.SecureTextField \"key\" = \u{2022}\u{2022}\u{2022}",
        ])
    }

    /// What is not shown is not read: hidden, transparent, left out or gone.
    func testWhatIsNotShownIsNotRead() {
        let shown = show(VStack(spacing: 0) {
            Text("hidden").hidden()
            Text("clear").opacity(0)
            Text("faint").opacity(0.5)
            Text("decoration").accessibilityHidden(true)
            HStack { Text("drawn"); ProbeView() }.accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                Text(String(repeating: "wide", count: 20)).fixedSize()
                Text("fits")
            }
        })
        XCTAssertEqual(shown.read, ["StaticText = faint", "StaticText = fits"])
    }

    func testARepresentationIsReadInPlaceOfItsView() {
        let shown = show(VStack {
            Color.clear.frame(width: 200, height: 50).accessibilityRepresentation {
                VStack { ForEach(["a", "b"], id: \.self) { Text($0).lineLimit(1) } }
            }
            Text("drawn").accessibilityRepresentation { Toggle("loud", isOn: .constant(true)) }
        })
        XCTAssertEqual(shown.read, ["StaticText = a", "StaticText = b", "CheckBox \"loud\" = 1"])
    }

    func testAppKitViewsSpeakForThemselves() throws {
        let shown = show(VStack { Text("above"); ProbeView().frame(height: 20) })
        XCTAssertEqual(shown.children.count, 2)
        XCTAssertTrue(shown.children[1] is Probe)
        // So does a view the app puts over the content; the controls'
        // stand-ins are not read beside the controls.
        let over = Probe(frame: .zero), unseen = Probe(frame: .zero)
        unseen.isHidden = true
        let buttons = show(Button("press") {})
        buttons.hosting.addSubview(over)
        buttons.hosting.addSubview(unseen)
        XCTAssertEqual(buttons.children.count, 2)
        XCTAssertTrue(buttons.children.last as? NSView === over)
    }

    // MARK: Modifiers

    /// Modifiers around one element describe it; they make no group around it.
    func testModifiersDescribeTheElementInside() throws {
        let model = Model()
        let shown = show(VStack {
            Button { model.pressed.append("close") } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Close")
                .padding(2)
                .accessibilityIdentifier("closeButton")
                .help("Closes the part")
            HStack { Text("a"); Text("b") }.help("Letters")
        })
        XCTAssertEqual(shown.read, ["Button \"Close\"", "StaticText = a", "StaticText = b"])
        let button = try shown.element()
        XCTAssertEqual(button.accessibilityIdentifier(), "closeButton")
        XCTAssertEqual(button.accessibilityHelp(), "Closes the part")
        XCTAssertEqual(try shown.element(1).accessibilityHelp(), "Letters")
        XCTAssertTrue(button.accessibilityPerformPress())
        XCTAssertEqual(model.pressed, ["close"])
    }

    func testPressing() throws {
        let model = Model()
        struct Page: View {
            @ObservedObject var model: Model
            var body: some View {
                VStack {
                    Toggle("check", isOn: $model.isOn)
                    Button("off") { model.pressed.append("off") }.disabled(true)
                    Text("open").accessibilityAction { model.pressed.append("open") }
                    Text("still")
                }
            }
        }
        let shown = show(Page(model: model))
        XCTAssertTrue(try shown.element(0).accessibilityPerformPress())
        XCTAssertTrue(model.isOn)
        XCTAssertEqual(shown.read[0], "CheckBox \"check\" = 1")
        XCTAssertTrue(try shown.element(0).accessibilityPerformPress())
        XCTAssertFalse(model.isOn)
        XCTAssertFalse(try shown.element(1).isAccessibilityEnabled())
        XCTAssertFalse(try shown.element(1).accessibilityPerformPress())
        XCTAssertTrue(try shown.element(2).accessibilityPerformPress())
        XCTAssertFalse(try shown.element(3).accessibilityPerformPress())
        XCTAssertEqual(model.pressed, ["open"])
    }

    // MARK: In step

    /// Elements stay their views', and follow them with no pass asked for.
    func testElementsFollowTheContent() throws {
        struct Page: View {
            @ObservedObject var model: Model
            var body: some View {
                VStack {
                    ForEach(model.titles, id: \.self) { Text($0) }
                    TextField("name", text: $model.text)
                    Text("is \(model.isOn ? "on" : "off")")
                }
            }
        }
        let model = Model()
        let shown = show(Page(model: model))
        XCTAssertEqual(shown.read, ["StaticText = one", "StaticText = two", "TextField \"name\" = lid", "StaticText = is off"])
        let before = try (0..<4).map { try shown.element($0) }
        model.titles = ["two", "three"]
        model.text = "hinge"
        model.isOn = true
        XCTAssertEqual(shown.read, ["StaticText = two", "StaticText = three", "TextField \"name\" = hinge", "StaticText = is on"])
        XCTAssertTrue(try shown.element(0) === before[1])
        XCTAssertTrue(try shown.element(2) === before[2])
        XCTAssertTrue(try shown.element(3) === before[3])
        // One whose view is gone says nothing.
        XCTAssertNil(before[0].accessibilityValue())
        XCTAssertEqual(before[0].accessibilityFrame(), .zero)
        XCTAssertFalse(before[0].accessibilityPerformPress())
    }

    /// Where an element is on the screen, scrolled content included, and
    /// what it is in.
    func testFramesAndParents() throws {
        let text = show(Text("ab"))
        XCTAssertEqual(try text.element().accessibilityFrame(), NSRect(x: 290, y: 340, width: 20, height: 20))
        XCTAssertTrue(try text.element().accessibilityParent() as AnyObject? === text.hosting)

        let shown = show(ScrollView {
            VStack(spacing: 0) { ForEach(0..<10, id: \.self) { Text("row\($0)").frame(width: 100, height: 60) } }
        }.frame(width: 100, height: 300))
        let area = try shown.element()
        XCTAssertEqual(area.accessibilityRole(), .scrollArea)
        XCTAssertEqual(area.accessibilityFrame(), NSRect(x: 250, y: 200, width: 100, height: 300))
        let rows = try XCTUnwrap(area.accessibilityChildren() as? [NSAccessibilityElement])
        XCTAssertEqual(rows.map { $0.accessibilityValue() as? String }, (0..<10).map { "row\($0)" })
        XCTAssertTrue(rows[3].accessibilityParent() as AnyObject? === area)
        XCTAssertEqual(rows[1].accessibilityFrame(), NSRect(x: 280, y: 400, width: 40, height: 20))
        let scroll = try XCTUnwrap(shown.hosting.subviews.first { $0 is NSScrollView } as? NSScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 60))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertEqual(rows[1].accessibilityFrame(), NSRect(x: 280, y: 460, width: 40, height: 20))
    }

    func testFocus() throws {
        let shown = show(VStack { TextField("a", text: .constant("")); TextField("b", text: .constant("")) })
        let fields = shown.hosting.subviews.compactMap { $0 as? NSTextField }
        XCTAssertTrue(shown.window.makeFirstResponder(fields[1]))
        XCTAssertFalse(try shown.element(0).isAccessibilityFocused())
        XCTAssertTrue(try shown.element(1).isAccessibilityFocused())
    }

    func testWhatIsSetIsAnswered() throws {
        let shown = show(Text("one"))
        try shown.element().setAccessibilityLabel("first")
        XCTAssertEqual(shown.read, ["StaticText \"first\" = one"])
        let other = NSAccessibilityElement()
        shown.hosting.setAccessibilityChildren([other])
        XCTAssertTrue(shown.children.first as AnyObject? === other)
        shown.hosting.setAccessibilityChildren(nil)
        XCTAssertEqual(shown.read, ["StaticText \"first\" = one"])
    }

    /// Mac code that knows an element only as an object sends it the methods
    /// by name, and every text of a long list is found once.
    func testReadingByName() {
        func texts(_ element: Any) -> [String] {
            guard let element = element as? NSObject else { return [] }
            func value(_ name: String) -> Any? {
                let method = NSSelectorFromString(name)
                return element.responds(to: method) ? element.perform(method)?.takeUnretainedValue() : nil
            }
            let isText = value("accessibilityRole") as? String == NSAccessibility.Role.staticText.rawValue
            let own = isText ? value("accessibilityValue") as? String : nil
            return (own.map { [$0] } ?? []) + ((value("accessibilityChildren") as? [Any]) ?? []).flatMap(texts)
        }
        let titles = (0..<300).map { "message \($0)" }
        let shown = show(ScrollView {
            Color.clear.frame(height: 900).accessibilityRepresentation {
                VStack { ForEach(titles, id: \.self) { Text($0).lineLimit(1) } }
            }
            Text("last")
        })
        XCTAssertEqual(texts(shown.hosting), titles + ["last"])
    }
}
