import Foundation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A SwiftUI `TextField` in a hosting view is a real `NSTextField` (the design
// "SwiftUI content seen from AppKit", section 4.5; Runtime/TextFieldViews.swift),
// on the headless platform.
//
// With the factors set below and a 10-point font, a character is 10 points
// wide and a line 20 high; a regular stock field is 32 high and as wide as it
// is offered. Windows have 400 by 300 points of content, which is the
// hosting view's own coordinate space (flipped, at the window's content
// origin).

/// A view's text, given to it through a binding the test also holds.
@MainActor
private final class FieldText {
    var value: String
    init(_ value: String) { self.value = value }
    var binding: Binding<String> { Binding(get: { self.value }, set: { self.value = $0 }) }
}

/// A field whose focus state the test reads and sets.
private struct FocusedField: View {
    @State private var text = "abc"
    @FocusState private var focused: Bool
    let focus: ControlCapture<Bool>
    let text2: ControlCapture<String>
    var body: some View {
        let state = $focused
        focus.binding = Binding(get: { state.wrappedValue }, set: { state.wrappedValue = $0 })
        text2.binding = $text
        return VStack {
            TextField("Name", text: $text).focused($focused)
            Button("Other") {}
        }
    }
}

/// A view an app's representable shows, which can be first responder.
private final class ResponderProbeView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private struct ResponderProbe: NSViewRepresentable {
    let capture: ControlCapture<NSView>
    func makeNSView(context: Context) -> ResponderProbeView {
        let view = ResponderProbeView(frame: .zero)
        capture.binding = .constant(view)
        return view
    }
    func updateNSView(_ nsView: ResponderProbeView, context: Context) {}
}

@MainActor
private func descendants(of view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants(of: $0) }
}

@MainActor
final class TextFieldAppKitTests: XCTestCase {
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

        /// The hosted element: SwiftUI's root container.
        var content: HeadlessElement { (hosting._platformElement as! HeadlessElement).children[0] }

        /// Every text field among the hosting view's descendants, in tree order.
        var textFields: [NSTextField] { descendants(of: hosting).compactMap { $0 as? NSTextField } }

        func textField(file: StaticString = #filePath, line: UInt = #line) throws -> NSTextField {
            let fields = textFields
            XCTAssertEqual(fields.count, 1, "text fields", file: file, line: line)
            return try XCTUnwrap(fields.first, file: file, line: line)
        }

        /// Every platform field in the window.
        var platformFields: [HeadlessField] { platformWindow.rootElement.subtree.compactMap { $0 as? HeadlessField } }

        /// A view's frame in the hosting view's coordinates.
        func frame(of view: NSView) -> NSRect { hosting.convert(view.bounds, from: view) }

        /// Sends a key-down through the application, as LAD's tests do.
        func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            NSApplication.shared.sendEvent(event)
        }

        func pressReturn(modifiers: NSEvent.ModifierFlags = []) { press("\r", keyCode: 36, modifiers: modifiers) }
        func pressEscape() { press("\u{1b}", keyCode: 53) }

        /// Sends a click through the application at a point of the hosting view.
        func click(at point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: hosting.convert(point, to: nil), modifierFlags: [],
                                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                NSApplication.shared.sendEvent(event)
            }
        }

        /// Replaces the field's text through its field editor, as LAD's tests do.
        func replaceText(in field: NSTextField, with text: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertTrue(window.makeFirstResponder(field), file: file, line: line)
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, file: file, line: line)
            editor.setSelectedRange(NSRange(location: 0, length: editor.string.utf16.count))
            editor.insertText(text, replacementRange: editor.selectedRange())
            XCTAssertEqual(editor.string, text, file: file, line: line)
        }
    }

    /// A shown key window whose content view hosts `view`, after one pass.
    private func show<V: View>(_ view: V, in window: NSWindow? = nil) -> Shown<some View> {
        let window = window ?? NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                                        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: view.font(.system(size: 10)))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        return Shown(window: window, hosting: hosting, platformWindow: window._platformWindow as! HeadlessWindow)
    }

    // MARK: The two modes

    func testAFieldInAHostingViewIsAnNSTextField() throws {
        let text = FieldText("Hello")
        let shown = show(TextField("Name", text: text.binding).frame(width: 200))
        let field = try shown.textField()
        XCTAssertTrue(field is _HostingTextField)
        XCTAssertTrue(field.isEditable)
        XCTAssertTrue(field.isEnabled)
        XCTAssertEqual(field.stringValue, "Hello")
        XCTAssertEqual(field.placeholderString, "Name", "the title is the placeholder")
        XCTAssertTrue(field.superview === shown.hosting)
        // Centred: (400 - 200) / 2 across, (300 - 32) / 2 down.
        XCTAssertEqual(field.frame, NSRect(x: 100, y: 134, width: 200, height: 32))
        XCTAssertNil(field.currentEditor())

        // Its element is among SwiftUI's, at the node's frame, and holds the
        // window's one platform field, which shows the text.
        let element = try XCTUnwrap(field._platformElement as? HeadlessElement)
        XCTAssertTrue(element.parent === shown.content)
        XCTAssertEqual(element.frame, CGRect(x: 100, y: 134, width: 200, height: 32))
        XCTAssertEqual(shown.platformFields.count, 1, "one field: no element of SwiftUI's own beside AppKit's")
        let platformField = try XCTUnwrap(shown.platformFields.first)
        XCTAssertTrue(platformField.parent === element)
        XCTAssertEqual(platformField.text, "Hello")
        XCTAssertEqual(platformField.placeholder, "Name")
        // AppKit's container around the field is silent to assistive technology.
        XCTAssertEqual(element.accessibility, PlatformAccessibility())

        // No stand-in: the field is a real view, and AppKit's hit test finds it.
        XCTAssertTrue(descendants(of: shown.hosting).filter { $0 is any _StandInView }.isEmpty)
        XCTAssertTrue(shown.window._hitView(at: shown.hosting.convert(NSPoint(x: 200, y: 150), to: nil)) === field)
    }

    func testAFieldWithNoOwnerViewKeepsItsPlatformField() throws {
        let text = FieldText("Hello")
        let shown = elementsShow(TextField("Name", text: text.binding).frame(width: 200), inWindow: true)
        let node = try XCTUnwrap(shown.host.layoutNodes(of: _TextFieldNode<Text>.self).first)
        XCTAssertFalse(node.showsAppKitView)
        XCTAssertNil(node.hostedView)
        let field = try XCTUnwrap(shown.root.children.first as? HeadlessField)
        XCTAssertEqual(field.text, "Hello")
        XCTAssertEqual(field.frame, CGRect(x: 100, y: 134, width: 200, height: 32), "the same frame in both modes")
        field.selection = NSRange(location: 5, length: 0)
        field.userTypes("!")
        XCTAssertEqual(text.value, "Hello!")
    }

    func testTheFieldTakesItsLookFromTheEnvironment() throws {
        let shown = show(VStack {
            TextField("Title", text: .constant(""), prompt: Text("Prompt"))
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color(red: 1, green: 0, blue: 0))
                .multilineTextAlignment(.center)
            TextField("Off", text: .constant("")).disabled(true).textFieldStyle(.roundedBorder)
            TextField("Small", text: .constant("")).controlSize(.small).multilineTextAlignment(.trailing)
        })
        let fields = shown.textFields
        XCTAssertEqual(fields.count, 3)
        XCTAssertEqual(fields[0].placeholderString, "Prompt", "the prompt is the placeholder")
        XCTAssertFalse(fields[0].isBezeled)
        XCTAssertFalse(fields[0].isBordered)
        XCTAssertFalse(fields[0].drawsBackground)
        XCTAssertEqual(fields[0].alignment, .center)
        XCTAssertEqual(fields[0].font, NSFont.systemFont(ofSize: 12, weight: .bold))
        XCTAssertEqual(fields[0].textColor?._platformColor, PlatformColor(red: 1, green: 0, blue: 0))
        XCTAssertTrue(fields[1].isBezeled)
        XCTAssertTrue(fields[1].drawsBackground)
        XCTAssertEqual(fields[1].bezelStyle, .roundedBezel)
        XCTAssertFalse(fields[1].isEnabled)
        XCTAssertFalse(fields[1].acceptsFirstResponder)
        XCTAssertEqual(fields[1].alignment, .natural)
        XCTAssertEqual(fields[1].font, NSFont.systemFont(ofSize: 10))
        XCTAssertEqual(fields[2].controlSize, .small)
        XCTAssertEqual(fields[2].alignment, .right)

        // The platform fields show the same as the element path's would.
        let platformFields = shown.platformFields
        XCTAssertEqual(platformFields.count, 3)
        XCTAssertTrue(platformFields[0].isPlain)
        XCTAssertEqual(platformFields[0].font, FontDescription(size: 12, weight: 700))
        XCTAssertEqual(platformFields[0].textColor, PlatformColor(red: 1, green: 0, blue: 0))
        XCTAssertEqual(platformFields[0].alignment, .center)
        XCTAssertFalse(platformFields[1].isPlain)
        XCTAssertFalse(platformFields[1].isEnabled)
        XCTAssertEqual(platformFields[1].font, FontDescription(size: 10))
        XCTAssertEqual(platformFields[2].controlSize, .small)
        XCTAssertEqual(platformFields[2].alignment, .trailing)
    }

    // MARK: Editing

    func testEditingThroughTheFieldEditorWritesTheBinding() throws {
        let text = FieldText("Hello")
        let shown = show(TextField("Name", text: text.binding).frame(width: 200))
        let field = try shown.textField()
        try shown.replaceText(in: field, with: "Renamed")
        XCTAssertEqual(text.value, "Renamed")
        XCTAssertEqual(field.stringValue, "Renamed")
        shown.layOut()
        XCTAssertEqual(field.stringValue, "Renamed")
        XCTAssertEqual(shown.platformFields.first?.text, "Renamed")
        XCTAssertTrue(shown.window.firstResponder === field.currentEditor(), "an update leaves the editing alone")

        // The user types into the platform's field.
        let platformField = try XCTUnwrap(shown.platformFields.first)
        platformField.selection = NSRange(location: 7, length: 0)
        platformField.userTypes("!")
        XCTAssertEqual(text.value, "Renamed!")
        shown.layOut()
        XCTAssertEqual(field.stringValue, "Renamed!")
    }

    func testTheAppsChangesReachTheFieldAndItsEditor() throws {
        let text = ControlCapture<String>(), focus = ControlCapture<Bool>()
        let shown = show(FocusedField(focus: focus, text2: text))
        let field = try shown.textField()
        XCTAssertEqual(field.stringValue, "abc")
        text.binding?.wrappedValue = "changed"
        shown.layOut()
        XCTAssertEqual(field.stringValue, "changed")
        XCTAssertTrue(shown.window.makeFirstResponder(field))
        text.binding?.wrappedValue = "while editing"
        shown.layOut()
        XCTAssertEqual(field.stringValue, "while editing")
        XCTAssertEqual(field.currentEditor()?.string, "while editing")
        XCTAssertEqual(shown.platformFields.first?.text, "while editing")
    }

    func testABindingThatRefusesAnEditBringsTheFieldBack() throws {
        let shown = show(TextField("Name", text: .constant("fixed")).frame(width: 200))
        let field = try shown.textField()
        try shown.replaceText(in: field, with: "other")
        shown.layOut()
        XCTAssertEqual(field.stringValue, "fixed")
        XCTAssertEqual(field.currentEditor()?.string, "fixed")
    }

    func testAFormattedFieldParsesAsItIsEditedAndReformatsWhenEditingEnds() throws {
        struct Number: View {
            @State var value = 5
            let capture: ControlCapture<Int>
            var body: some View {
                capture.binding = $value
                return TextField("N", value: $value, format: .number)
            }
        }
        let capture = ControlCapture<Int>()
        let shown = show(Number(capture: capture))
        let field = try shown.textField()
        XCTAssertEqual(field.stringValue, "5")
        try shown.replaceText(in: field, with: "0012")
        XCTAssertEqual(capture.binding?.wrappedValue, 12)
        XCTAssertTrue(shown.window.makeFirstResponder(nil))
        shown.layOut()
        XCTAssertEqual(field.stringValue, "12", "the value's own text once editing ends")
    }

    // MARK: Return and Escape

    func testReturnRunsOnSubmitEachTime() throws {
        let text = FieldText("query")
        let log = DataFlowLog()
        let shown = show(TextField("Search", text: text.binding).onSubmit {
            log.add("submit \(text.value) shift=\(NSApplication.shared.currentEvent?.modifierFlags.contains(.shift) == true)")
        })
        let field = try shown.textField()
        try shown.replaceText(in: field, with: "bracket")
        shown.pressReturn()
        XCTAssertEqual(log.take(), ["submit bracket shift=false"])
        shown.pressReturn(modifiers: .shift)
        shown.pressReturn()
        XCTAssertEqual(log.take(), ["submit bracket shift=true", "submit bracket shift=false"])
        XCTAssertTrue(shown.window.firstResponder === field.currentEditor(), "Return keeps the field focused")

        // The user's own Return, through the platform's field.
        try XCTUnwrap(shown.platformFields.first).userTypes("\n")
        XCTAssertEqual(log.take(), ["submit bracket shift=false"])
    }

    func testEscapeRunsTheNearestExitCommand() throws {
        let log = DataFlowLog()
        let shown = show(VStack {
            TextField("Inner", text: .constant("a")).onExitCommand { log.add("inner") }
            TextField("Outer", text: .constant("b"))
        }.onExitCommand { log.add("outer") })
        let fields = shown.textFields
        XCTAssertEqual(fields.count, 2)
        XCTAssertTrue(shown.window.makeFirstResponder(fields[0]))
        shown.pressEscape()
        XCTAssertEqual(log.take(), ["inner"], "only the field's own")
        XCTAssertTrue(shown.window.makeFirstResponder(fields[1]))
        shown.pressEscape()
        XCTAssertEqual(log.take(), ["outer"])

        // The user's own Escape, through the platform's field.
        try XCTUnwrap(shown.platformFields.first).userTypes("\u{1B}")
        XCTAssertEqual(log.take(), ["inner"])
    }

    func testEscapeWithNoExitCommandGoesUpTheResponderChain() throws {
        final class CatchingWindow: NSWindow {
            var cancels = 0
            override func cancelOperation(_ sender: Any?) { cancels += 1 }
        }
        let window = CatchingWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        let shown = show(TextField("Name", text: .constant("a")), in: window)
        let field = try shown.textField()
        XCTAssertTrue(shown.window.makeFirstResponder(field))
        shown.pressEscape()
        XCTAssertEqual(window.cancels, 1)
    }

    // MARK: Focus

    func testFocusStateMovesTheFirstResponder() throws {
        let focus = ControlCapture<Bool>(), text = ControlCapture<String>()
        let shown = show(FocusedField(focus: focus, text2: text))
        let field = try shown.textField()
        XCTAssertFalse(focus.binding?.wrappedValue ?? true)

        focus.binding?.wrappedValue = true
        shown.layOut()
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(shown.window.firstResponder === editor)
        XCTAssertTrue(editor.superview === field)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 3), "focus from code selects all")
        XCTAssertTrue(shown.platformWindow.focusedHeadlessElement === shown.platformFields.first)
        XCTAssertEqual(focus.binding?.wrappedValue, true)

        focus.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertTrue(shown.window.firstResponder === shown.window, "the window takes the role, as makeFirstResponder(nil)")
        XCTAssertNil(field.currentEditor())
        XCTAssertNil(shown.host.focusedNode)
    }

    func testTheFirstResponderMovesFocusState() throws {
        let focus = ControlCapture<Bool>(), text = ControlCapture<String>(), probe = ControlCapture<NSView>()
        let shown = show(VStack {
            FocusedField(focus: focus, text2: text)
            ResponderProbe(capture: probe).frame(width: 50, height: 20)
        })
        let field = try shown.textField()

        // The app's AppKit code moves the first responder.
        XCTAssertTrue(shown.window.makeFirstResponder(field))
        XCTAssertEqual(focus.binding?.wrappedValue, true)
        XCTAssertTrue(shown.host.focusedNode is _TextFieldNode<Text>)
        XCTAssertTrue(shown.window.makeFirstResponder(nil))
        XCTAssertEqual(focus.binding?.wrappedValue, false)
        XCTAssertNil(shown.host.focusedNode)

        // Into another AppKit view: the field's focus state goes, and setting
        // it again brings the first responder back.
        focus.binding?.wrappedValue = true
        shown.layOut()
        XCTAssertNotNil(field.currentEditor())
        let other = try XCTUnwrap(probe.binding?.wrappedValue)
        XCTAssertTrue(shown.window.makeFirstResponder(other))
        XCTAssertEqual(focus.binding?.wrappedValue, false)
        shown.layOut()
        focus.binding?.wrappedValue = true
        shown.layOut()
        XCTAssertTrue(shown.window.firstResponder === field.currentEditor())

        // The user focuses the platform's field: AppKit makes the field first
        // responder, and the focus state follows.
        XCTAssertTrue(shown.window.makeFirstResponder(nil))
        shown.layOut()
        XCTAssertEqual(focus.binding?.wrappedValue, false)
        XCTAssertTrue(try XCTUnwrap(shown.platformFields.first).focus())
        XCTAssertTrue(shown.window.firstResponder === field.currentEditor())
        XCTAssertEqual(focus.binding?.wrappedValue, true)
    }

    func testAClickSentThroughAppKitFocusesTheField() throws {
        let focus = ControlCapture<Bool>(), text = ControlCapture<String>()
        let shown = show(FocusedField(focus: focus, text2: text))
        let field = try shown.textField()
        let frame = shown.frame(of: field)
        shown.click(at: NSPoint(x: frame.midX, y: frame.midY))
        XCTAssertNotNil(field.currentEditor())
        XCTAssertEqual(focus.binding?.wrappedValue, true)
    }

    func testAFocusedFieldThatGoesTakesItsFocusWithIt() throws {
        struct Appearing: View {
            @State var shows = true
            @FocusState var focused: Bool
            let showing: ControlCapture<Bool>
            let focus: ControlCapture<Bool>
            var body: some View {
                showing.binding = $shows
                let state = $focused
                focus.binding = Binding(get: { state.wrappedValue }, set: { state.wrappedValue = $0 })
                return VStack {
                    if shows { TextField("Name", text: .constant("a")).focused($focused) }
                    Text("below")
                }
            }
        }
        let showing = ControlCapture<Bool>(), focus = ControlCapture<Bool>()
        let shown = show(Appearing(showing: showing, focus: focus))
        focus.binding?.wrappedValue = true
        shown.layOut()
        let field = try shown.textField()
        XCTAssertNotNil(field.currentEditor())
        showing.binding?.wrappedValue = false
        shown.layOut()
        XCTAssertNil(field.superview)
        XCTAssertTrue(shown.textFields.isEmpty)
        XCTAssertTrue(shown.window.firstResponder === shown.window)
        XCTAssertEqual(focus.binding?.wrappedValue, false)

        // A field that appears with focus asked for takes it, as LAD's
        // rename does from a task.
        showing.binding?.wrappedValue = true
        focus.binding?.wrappedValue = true
        shown.layOut()
        let again = try shown.textField()
        XCTAssertFalse(again === field)
        XCTAssertTrue(shown.window.firstResponder === again.currentEditor())
    }

    // MARK: Changing owner

    func testAChangeOfOwnerSwitchesModeKeepingTextSelectionAndFocus() throws {
        let host = _ViewHost(services: platform)
        var environment = EnvironmentValues()
        environment.font = .system(size: 10)
        host.environment = environment
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let owner = _PresentedContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = owner
        window.makeKeyAndOrderFront(nil)
        let root = platform.makeContainer() as! HeadlessElement
        owner._hostedElement = root
        host.rootElement = root
        host.size = CGSize(width: 400, height: 300)
        let focus = ControlCapture<Bool>(), text = ControlCapture<String>()
        host.setRoot(FocusedField(focus: focus, text2: text))
        host.update()

        // Element mode: the user types and selects.
        let first = try XCTUnwrap(root.subtree.compactMap { $0 as? HeadlessField }.first)
        first.selection = NSRange(location: 3, length: 0)
        first.userTypes("de")
        host.update()
        XCTAssertEqual(focus.binding?.wrappedValue, true)
        XCTAssertTrue(first.userSelects(NSRange(location: 1, length: 2)))

        // The owner arrives: an NSTextField with the text, the selection and the focus.
        host.ownerView = owner
        host.update()
        let field = try XCTUnwrap(owner.subviews.first as? NSTextField)
        XCTAssertEqual(field.stringValue, "abcde")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 1, length: 2))
        XCTAssertEqual(focus.binding?.wrappedValue, true)
        XCTAssertNil(first.parent, "the element mode's field has gone")
        XCTAssertEqual(root.subtree.compactMap { $0 as? HeadlessField }.count, 1)
        let node = try XCTUnwrap(host.layoutNodes(of: _TextFieldNode<Text>.self).first)
        XCTAssertEqual(field.frame, node.frame)
        XCTAssertEqual(field.frame.width, 400)

        // Typing in AppKit mode; then the owner goes.
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        editor.insertText("f", replacementRange: editor.selectedRange())
        XCTAssertEqual(text.binding?.wrappedValue, "abcdef")
        editor.setSelectedRange(NSRange(location: 2, length: 1))
        host.ownerView = nil
        host.update()
        XCTAssertNil(field.superview)
        XCTAssertEqual(focus.binding?.wrappedValue, true)
        let second = try XCTUnwrap(root.subtree.compactMap { $0 as? HeadlessField }.first)
        XCTAssertFalse(second === first)
        XCTAssertEqual(second.text, "abcdef")
        XCTAssertEqual(second.selection, NSRange(location: 2, length: 1))
        XCTAssertEqual(second.frame, node.frame)
        // A field committed for the first time is focused once it is in its window.
        _ = platform.runPostedWork()
        XCTAssertTrue(second.isFocused)
        XCTAssertEqual(focus.binding?.wrappedValue, true)
    }

    // MARK: Inside a scroll view

    func testAFieldInsideAScrolledScrollViewIsInItsDocumentView() throws {
        let text = FieldText("deep")
        let shown = show(ScrollView {
            VStack(spacing: 0) {
                Color.gray.frame(height: 400)
                TextField("Deep", text: text.binding)
                Color.gray.frame(height: 400)
            }
        }.frame(width: 200, height: 100))
        let field = try shown.textField()
        let scroll = try XCTUnwrap(field.enclosingScrollView)
        XCTAssertTrue(field.superview === scroll.documentView)
        XCTAssertEqual(field.frame, NSRect(x: 0, y: 400, width: 200, height: 32))
        // The scroll view is at (100, 100); scrolled 350 down, the field is at
        // 100 + 400 - 350 in the host, and its frame in the document is unchanged.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 350))
        scroll.reflectScrolledClipView(scroll.contentView)
        shown.layOut()
        XCTAssertEqual(field.frame, NSRect(x: 0, y: 400, width: 200, height: 32))
        XCTAssertEqual(shown.frame(of: field), NSRect(x: 100, y: 150, width: 200, height: 32))
        let element = try XCTUnwrap(field._platformElement as? HeadlessElement)
        XCTAssertEqual(element.convertToWindow(.zero), CGPoint(x: 100, y: 150), "the platform agrees")
        XCTAssertTrue(shown.window._hitView(at: shown.hosting.convert(NSPoint(x: 200, y: 160), to: nil)) === field)

        try shown.replaceText(in: field, with: "edited")
        XCTAssertEqual(text.value, "edited")
    }

    // MARK: What a search of the views finds

    func testALeafSearchFindsTheFieldOnce() throws {
        let shown = show(HStack(spacing: 0) {
            TextField("Name", text: .constant("row")).frame(width: 150)
            Button("OK") {}.buttonStyle(.plain)
        }.frame(width: 200))
        func leaves() -> [NSRect] {
            var frames: [NSRect] = []
            for leaf in descendants(of: shown.hosting) where leaf.subviews.isEmpty && !leaf.isHiddenOrHasHiddenAncestor {
                let frame = shown.frame(of: leaf)
                if !frames.contains(frame) { frames.append(frame) }
            }
            return frames
        }
        let field = try shown.textField()
        let button = try XCTUnwrap(descendants(of: shown.hosting).first { $0 is any _StandInView })
        // The field (150 wide) and the plain button ("OK", 20 by 20) side by
        // side, centred: the row is 170 wide from x 115, 32 high from y 134.
        XCTAssertEqual(shown.frame(of: field), NSRect(x: 115, y: 134, width: 150, height: 32))
        XCTAssertEqual(shown.frame(of: button), NSRect(x: 265, y: 140, width: 20, height: 20))
        XCTAssertEqual(leaves(), [shown.frame(of: field), shown.frame(of: button)])
        // While it is edited its field editor is the leaf, at the same frame.
        XCTAssertTrue(shown.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor())
        XCTAssertEqual(shown.frame(of: editor), shown.frame(of: field))
        XCTAssertEqual(leaves(), [shown.frame(of: field), shown.frame(of: button)])
    }

    func testAHiddenFieldIsAHiddenView() throws {
        let shown = show(VStack {
            TextField("Shown", text: .constant(""))
            TextField("Hidden", text: .constant("")).hidden()
        })
        let fields = shown.textFields
        XCTAssertEqual(fields.count, 2)
        XCTAssertFalse(fields[0].isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(fields[1].isHiddenOrHasHiddenAncestor)
    }

    // MARK: SecureField

    func testASecureFieldIsAnNSSecureTextField() throws {
        let text = FieldText("secret")
        let log = DataFlowLog()
        let shown = show(SecureField("Password", text: text.binding).onSubmit { log.add("submit \(text.value)") })
        let field = try shown.textField()
        XCTAssertTrue(field is NSSecureTextField)
        XCTAssertEqual(field.placeholderString, "Password")
        XCTAssertEqual(shown.platformFields.first?.controlKind, .secureField)
        try shown.replaceText(in: field, with: "hunter2")
        XCTAssertEqual(text.value, "hunter2")
        shown.pressReturn()
        XCTAssertEqual(log.take(), ["submit hunter2"])

        // In a host with no owner view, the platform's secure field.
        let elements = elementsShow(SecureField("Password", text: .constant("x")), inWindow: true)
        let element = try XCTUnwrap(elements.root.children.first as? HeadlessField)
        XCTAssertEqual(element.controlKind, .secureField)
        XCTAssertEqual(element.placeholder, "Password")
    }

    /// LAD's "New Folder" alert: the field of an alert's actions is shown in
    /// the alert, not in place, so it has no view in the hosting view.
    func testAFieldAmongAnAlertsActionsHasNoView() throws {
        let shown = show(Text("Parts").alert("New Folder", isPresented: .constant(false)) {
            TextField("Name", text: .constant("New Folder"))
            Button("Create") {}
        })
        XCTAssertTrue(shown.textFields.isEmpty)
        XCTAssertTrue(shown.platformFields.isEmpty)
        let node = try XCTUnwrap(shown.host.layoutNodes(of: _TextFieldNode<Text>.self).first)
        XCTAssertFalse(node.showsAppKitView)
    }

    func testAVerticalFieldStaysAnEditorElement() throws {
        let shown = show(TextField("Notes", text: .constant("one"), axis: .vertical))
        XCTAssertTrue(shown.textFields.isEmpty)
        XCTAssertEqual(shown.platformFields.map(\.controlKind), [.textEditor])
    }
}
