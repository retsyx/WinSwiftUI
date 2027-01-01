import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// What assistive technology reads in place of a view, and whether any does.
//
// A character is 10 points wide and a line 20 high (`elementsShow`).

/// What assistive technology finds under an element, in order: each element
/// that says something, but none that is hidden or inside one that is.
@MainActor
private func described(_ element: HeadlessElement) -> [String] {
    let accessibility = element.accessibility
    if accessibility.isHidden || element.isHidden { return [] }
    var own: [String] = []
    if let label = accessibility.label { own.append("\(accessibility.role) \(label)") }
    return own + element.children.flatMap(described)
}

private struct Rows: View, Equatable {
    var titles: [String]

    var body: some View {
        Color.clear.accessibilityRepresentation {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(titles, id: \.self) { Text($0).lineLimit(1) }
            }
        }
    }
}

@MainActor
final class AccessibilityRepresentationTests: XCTestCase {
    func testTheRepresentedTextsAreReadAndNotDrawn() throws {
        let shown = elementsShow(Rows(titles: ["one", "two"]).frame(width: 100, height: 60))
        XCTAssertEqual(described(shown.root), ["text one", "text two"])
        XCTAssertNil(shown.first(HeadlessTextElement.self), "no text is drawn")
        // They are in a transparent container over the view, where they would be drawn.
        let first = try XCTUnwrap(shown.elements.first { $0.accessibility.label == "one" })
        let container = try XCTUnwrap(first.parent)
        XCTAssertEqual(container.opacity, 0)
        XCTAssertFalse(container.isHitTestable)
        XCTAssertFalse(container.isHidden)
        XCTAssertEqual(container.frame, elementRect(150, 120, 100, 60))
        XCTAssertEqual(container.children.map(\.frame), [elementRect(0, 0, 30, 20), elementRect(0, 25, 30, 20)])
    }

    func testTheViewItselfIsHidden() {
        let shown = elementsShow(VStack {
            HStack { Text("drawn"); Text("too") }.accessibilityRepresentation { Text("read") }
            Text("beside")
        })
        XCTAssertEqual(described(shown.root), ["text read", "text beside"])
        XCTAssertNotNil(shown.text("drawn"))
    }

    /// It takes no part in layout, whatever its size.
    func testItLeavesTheLayoutAlone() {
        let host = elementsShow(HStack(spacing: 0) {
            Text("ab").accessibilityRepresentation { Color.clear.frame(width: 300, height: 300) }
            Text("cd")
        }).host
        XCTAssertEqual(host.layoutFrame(ofText: "ab"), elementRect(180, 140, 20, 20))
        XCTAssertEqual(host.layoutFrame(ofText: "cd"), elementRect(200, 140, 20, 20))
    }

    func testAControlStandsInForACustomOne() throws {
        final class Flag { var isOn = false }
        let flag = Flag()
        let binding = Binding(get: { flag.isOn }, set: { flag.isOn = $0 })
        let shown = elementsShow(Color.red.frame(width: 50, height: 20)
            .accessibilityRepresentation { Toggle("Loud", isOn: binding) }, inWindow: true)
        let control = try XCTUnwrap(shown.first(HeadlessControl.self))
        XCTAssertEqual(control.accessibility.label, "Loud")
        // A click goes through it to what is drawn.
        XCTAssertFalse(shown.window?.element(at: CGPoint(x: 200, y: 150)) === control)
        // `focused(_:)` finds no control in it.
        XCTAssertNil(_firstFocusableControl(at: shown.host.root))
    }

    func testChangesReachIt() {
        let shown = elementsShow(Rows(titles: ["one"]))
        shown.show(Rows(titles: ["one", "two"]))
        XCTAssertEqual(described(shown.root), ["text one", "text two"])

        // A change of its own, which nothing above it brings.
        struct Counter: View {
            let capture: ControlCapture<Int>
            @State private var count = 0
            var body: some View {
                capture.binding = $count
                return Text("x").accessibilityLabel("count \(count)")
            }
        }
        let capture = ControlCapture<Int>()
        let counting = elementsShow(Color.clear.accessibilityRepresentation { Counter(capture: capture) })
        XCTAssertEqual(described(counting.root), ["text count 0"])
        capture.binding?.wrappedValue = 1
        counting.host.update()
        XCTAssertEqual(described(counting.root), ["text count 1"])
    }

    /// What represents a view is not looked at again for a pass that changes
    /// something else, or moves the view: there may be thousands.
    func testAPassThatChangesNothingInItLeavesItAlone() throws {
        struct Page: View {
            var top: CGFloat
            var height: CGFloat = 50
            var body: some View {
                VStack(spacing: 0) {
                    Color.clear.frame(height: top)
                    Rows(titles: ["one", "two"]).equatable().frame(height: height)
                    Spacer(minLength: 0)
                }
            }
        }
        let shown = elementsShow(Page(top: 10))
        let element = try XCTUnwrap(shown.elements.first { $0.accessibility.label == "one" })
        let container = try XCTUnwrap(element.parent)
        XCTAssertEqual(container.frame.minY, 10)
        let node = shown.host.layoutNodes(of: (any _AnyAccessibilityRepresentationNode).self)[0]
        let before = node.children[0].layoutBounds
        shown.show(Page(top: 40))
        XCTAssertEqual(container.frame.minY, 40, "the container moved")
        XCTAssertTrue(element.parent === container)
        XCTAssertEqual(node.children[0].layoutBounds, before, "and nothing in it was placed")
        XCTAssertEqual(element.frame, elementRect(0, 0, 30, 20))
        shown.show(Page(top: 40, height: 80))
        XCTAssertNotEqual(node.children[0].layoutBounds, before)
        XCTAssertEqual(element.frame, elementRect(0, 0, 30, 20))
    }

    /// The label is the whole of a long text; its frame is worked out from
    /// the beginning.
    func testALongText() throws {
        let long = String(repeating: "word ", count: 4000)
        let shown = elementsShow(Rows(titles: [long]))
        let element = try XCTUnwrap(shown.elements.first { $0.accessibility.label != nil })
        XCTAssertEqual(element.accessibility.label, long)
        XCTAssertEqual(element.frame.height, 20)
        XCTAssertLessThanOrEqual(element.frame.width, 400)
    }

    // MARK: Screen readers

    func testViewsKnowWhetherAScreenReaderRuns() {
        struct Reader: View {
            @Environment(\.accessibilityVoiceOverEnabled) private var isEnabled
            var body: some View { Text(isEnabled ? "read aloud" : "silent") }
        }
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        Platform.install(HeadlessPlatform())
        var isRunning = false
        let look = _ScreenReader.look
        _ScreenReader.look = { isRunning }
        defer {
            _ScreenReader.look = look
            _ScreenReader.refresh()
        }
        _ScreenReader.refresh()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: Reader())
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        XCTAssertEqual(hosting._core.host.layoutTexts, ["silent"])
        XCTAssertFalse(NSWorkspace.shared.isVoiceOverEnabled)

        isRunning = true
        _ScreenReader.refresh()
        XCTAssertTrue(hosting.needsLayout)
        hosting.layoutSubtreeIfNeeded()
        XCTAssertEqual(hosting._core.host.layoutTexts, ["read aloud"])
        XCTAssertTrue(NSWorkspace.shared.isVoiceOverEnabled)
        window.close()
    }

    func testTheHeadlessPlatformHasNoScreenReader() {
        Platform.install(HeadlessPlatform())
        XCTAssertFalse(_ScreenReader.look())
        // Windows can be asked; what it says is this machine's.
        _ = _ScreenReader.lookInWindows()
    }
}
