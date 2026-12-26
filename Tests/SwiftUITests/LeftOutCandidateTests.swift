import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// What a `ViewThatFits` does not show: a candidate that is not the choice has
// nothing on screen, whatever was shown before, on the headless platform.
//
// A character is 10 points wide and a line 20 high.

@MainActor private let log = ElementLog()

private final class ProbeView: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 30, height: 20) }
}

private struct Probe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView(frame: .zero) }
    func updateNSView(_ nsView: ProbeView, context: Context) {}
}

/// A choice between a wide and a narrow form of the same controls, as wide
/// as it is given.
private struct Choices: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            candidate("a long title for a menu", isWide: true)
            candidate("menu", isWide: false)
        }
    }

    private func candidate(_ title: String, isWide: Bool) -> some View {
        HStack(spacing: 0) {
            Menu(title) { Button("item") {} }.menuStyle(.borderlessButton).fixedSize()
            Button(isWide ? "wide button" : "b") { log.add(title) }.keyboardShortcut("k")
            Text(isWide ? "wide text" : "t")
            Probe()
        }
        .onAppear { log.add("+\(title)") }
        .onDisappear { log.add("-\(title)") }
    }
}

@MainActor
final class LeftOutCandidateTests: XCTestCase {
    private let wide = "a long title for a menu", narrow = "menu"

    override func setUp() async throws {
        try await super.setUp()
        _ = log.take()
    }

    private func texts(_ root: HeadlessElement) -> [String] {
        root.subtree.compactMap { ($0 as? HeadlessTextElement)?.string }
    }

    /// The titles of the platform's controls and the texts drawn.
    private func names(_ root: HeadlessElement) -> Set<String> {
        Set(texts(root) + root.subtree.compactMap { ($0 as? HeadlessControl)?.title }.filter { !$0.isEmpty })
    }

    func testOnlyTheChoiceHasElementsAsTheWidthChanges() {
        let shown = elementsShow(Choices(), width: 600, height: 100, inWindow: true)
        let controls = { shown.elements.filter { $0 is HeadlessControl }.count }
        for (width, title, text) in [(600.0, wide, "wide text"), (200, narrow, "t"), (600, wide, "wide text"), (200, narrow, "t")] {
            shown.host.size = CGSize(width: width, height: 100)
            shown.host.update()
            let texts = texts(shown.root)
            XCTAssertTrue(texts.contains(text), "\(width): \(texts)")
            XCTAssertEqual(texts.filter { $0 == "t" || $0 == "wide text" }, [text])
            XCTAssertEqual(controls(), 2, "a menu and a button: \(shown.summary)")
            // What assistive technology finds is what the elements say.
            let labels = shown.elements.compactMap { $0.accessibility.label }
            XCTAssertFalse(labels.contains(title == wide ? narrow : wide), "\(labels)")
            // The keyboard shortcut is the button's that is shown.
            _ = log.take()
            let key = KeyEvent(virtualKey: VirtualKey.letter("k"), modifiers: .control)
            XCTAssertTrue(shown.host.performKeyShortcut(key))
            XCTAssertEqual(log.take(), [title])
        }
    }

    func testOnlyTheChoiceAppears() {
        let shown = elementsShow(Choices(), width: 600, height: 100)
        XCTAssertEqual(log.take(), ["+\(wide)"])
        shown.host.size.width = 200
        shown.host.update()
        XCTAssertEqual(Set(log.take()), ["-\(wide)", "+\(narrow)"])
        shown.host.size.width = 210
        shown.host.update()
        XCTAssertEqual(log.take(), [])
        shown.host.setRoot(EmptyView())
        shown.host.update()
        XCTAssertEqual(log.take(), ["-\(narrow)"], "the one that was not shown does not disappear")
    }

    func testOnlyTheChoiceHasStandInsAndViews() throws {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 600, height: 100), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosting = NSHostingView(rootView: Choices().font(.system(size: 10)))
        hosting.sizingOptions = []
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        let root = try XCTUnwrap(window._platformWindow as? HeadlessWindow).rootElement
        for (width, title, text) in [(600.0, wide, "wide text"), (200, narrow, "t"), (600, wide, "wide text"), (200, narrow, "t")] {
            window.setContentSize(NSSize(width: width, height: 100))
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(texts(root).filter { $0 == "t" || $0 == "wide text" }, [text])
            let standIns = hosting.subviews.compactMap { $0 as? any _StandInView }
            XCTAssertEqual(standIns.count, 2, "a menu and a button")
            XCTAssertEqual(standIns.filter { _textTitle(of: $0.control).hasPrefix(title) }.count, 1)
            let probes = hosting.subviews.compactMap { $0 as? ProbeView }
            XCTAssertEqual(probes.count, 1)
            let probe = try XCTUnwrap(probes.first)
            XCTAssertTrue(probe.window === window && probe.frame.size == NSSize(width: 30, height: 20))
            // AppKit's hit testing finds the shown controls and nothing else.
            let bounds = standIns.map(\.frame).reduce(probe.frame) { $0.union($1) }
            for x in stride(from: 2.0, to: width, by: 5) {
                let point = NSPoint(x: x, y: bounds.midY)
                let found = window._hitView(at: hosting.convert(point, to: nil))
                if !bounds.contains(point) { XCTAssertTrue(found === hosting, "\(x): \(String(describing: found))") }
            }
        }
    }

    /// Modifiers on a candidate go with it, those that show nothing among
    /// them, and a group's views are candidates each.
    func testModifiersAndGroupsOfCandidates() {
        let view = ViewThatFits(in: .horizontal) {
            Text("0123456789").background(Color.red).opacity(0.5)
            Group {
                Text("012345").onAppear { log.add("six") }
                Text("0123").onAppear { log.add("four") }
            }
            .padding(5)
            if true { Text("0").onAppear { log.add("one") } }
        }
        let shown = elementsShow(view, width: 200, height: 40)
        for (width, text) in [(200, "0123456789"), (75, "012345"), (55, "0123"), (20, "0"), (75, "012345"), (200, "0123456789")] {
            shown.host.size.width = CGFloat(width)
            shown.host.update()
            XCTAssertEqual(texts(shown.root), [text])
            XCTAssertEqual(shown.elements.filter { $0 is HeadlessShapeElement }.count, width == 200 ? 1 : 0, "\(shown.summary)")
        }
        XCTAssertEqual(log.take(), ["six", "four", "one", "six"])
    }

    func testAChoiceInsideAChoice() {
        let view = ViewThatFits(in: .horizontal) {
            ViewThatFits(in: .horizontal) {
                Text("0123456789")
                Text("012345")
            }
            .frame(minWidth: 50)
            ViewThatFits(in: .horizontal) {
                Text("0123")
                Text("01")
            }
        }
        let shown = elementsShow(view, width: 200, height: 40)
        for (width, text) in [(200, "0123456789"), (45, "0123"), (25, "01"), (200, "0123456789"), (25, "01")] {
            shown.host.size.width = CGFloat(width)
            shown.host.update()
            XCTAssertEqual(texts(shown.root), [text], "\(width)")
        }
    }

    /// What a candidate says to its ancestors, and what it presents, count
    /// only while it is shown.
    func testOnlyTheChoiceIsHeardAbove() {
        struct Name: PreferenceKey {
            static let defaultValue: [String] = []
            static func reduce(value: inout [String], nextValue: () -> [String]) { value += nextValue() }
        }
        let presented = Binding.constant(true)
        let view = ViewThatFits(in: .horizontal) {
            Text("0123456789").preference(key: Name.self, value: ["wide"]).sheet(isPresented: presented) { Text("wide sheet") }
            Text("01").preference(key: Name.self, value: ["narrow"]).sheet(isPresented: presented) { Text("narrow sheet") }
        }
        .onPreferenceChange(Name.self) { names in MainActor.assumeIsolated { log.add(names.joined(separator: " ")) } }
        let shown = elementsShow(view, width: 200, height: 40, inWindow: true)
        shown.platform.runPostedWork()
        XCTAssertEqual(log.take(), ["wide"])
        XCTAssertEqual(shown.host.presentedHosts.map(\.layoutTexts), [["wide sheet"]])
        shown.host.size.width = 50
        shown.host.update()
        shown.platform.runPostedWork()
        XCTAssertEqual(log.take(), ["narrow"])
        XCTAssertEqual(shown.host.presentedHosts.map(\.layoutTexts), [["narrow sheet"]])
    }

    /// Focus does not stay in a candidate that is no longer shown.
    func testFocusLeavesWithTheChoice() throws {
        struct Fields: View {
            @FocusState var isFocused: Bool

            var body: some View {
                let _ = log.add("focused \(isFocused)")
                ViewThatFits(in: .horizontal) {
                    TextField("wide", text: .constant("")).frame(width: 100).focused($isFocused)
                    Text("0")
                }
            }
        }
        let shown = elementsShow(Fields(), width: 200, height: 40, inWindow: true)
        let field = try XCTUnwrap(shown.host.layoutNodes(of: _FocusedNode<Bool>.self).first)
        XCTAssertTrue(shown.host.requestFocus(field))
        shown.host.update()
        XCTAssertEqual(log.take().last, "focused true")
        shown.host.size.width = 50
        shown.host.update()
        shown.platform.runPostedWork()
        shown.host.update()
        XCTAssertNil(shown.host.focusedNode)
        XCTAssertNil(shown.window?.focusedElement)
        XCTAssertEqual(log.take().last, "focused false")
        XCTAssertFalse(shown.host.requestFocus(field), "not while it is left out")
    }
}
