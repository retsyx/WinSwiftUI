import WSUAppKit
import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// The grouped form style (Runtime/GroupedForm.swift), against the headless
// platform: "scrolling, grouped rows" whose rows "have leading aligned labels
// and trailing aligned controls within visually grouped sections".
//
// With a 10-point font a character is 10 points wide and a line 20 high.
// Hosts are 400 by 300. The form insets its sections by 20, and each row of
// a box by 7 above and below and 10 at either side.

@MainActor
private struct Shown {
    let host: _ViewHost
    let root: HeadlessElement

    /// The frames of every node of a class, in tree order.
    func frames<T>(of type: T.Type) -> [CGRect] {
        var frames: [CGRect] = []
        host.root.walk { if $0 is T { frames.append($0.frame) } }
        return frames
    }

    /// Every platform control under the root, in tree order.
    var controls: [HeadlessControl] { root.subtree.compactMap { $0 as? HeadlessControl } }

    /// The frame of the text node showing `string`.
    func frame(ofText string: String) -> CGRect? {
        var found: CGRect?
        host.root.walk { if let text = $0 as? _TextNode, text.string == string { found = text.frame } }
        return found
    }

    /// The shape elements anywhere under the root, in tree order.
    var shapes: [HeadlessShapeElement] {
        var found: [HeadlessShapeElement] = []
        func visit(_ element: HeadlessElement) {
            if let shape = element as? HeadlessShapeElement { found.append(shape) }
            element.children.forEach(visit)
        }
        visit(root)
        return found
    }
}

@MainActor
private func show<V: View>(_ view: V) -> Shown {
    let platform = HeadlessPlatform()
    platform.characterWidthFactor = 1
    platform.lineHeightFactor = 2
    // The form's background is a system colour, which the platform in use knows.
    Platform.install(platform)
    let host = _ViewHost(services: platform)
    var environment = EnvironmentValues()
    environment.font = .system(size: 10)
    host.environment = environment
    let root = platform.makeContainer() as! HeadlessElement
    host.rootElement = root
    host.size = CGSize(width: 400, height: 300)
    host.setRoot(view)
    host.update()
    return Shown(host: host, root: root)
}

@MainActor
final class GroupedFormTests: XCTestCase {
    func testAGroupedFormScrollsAndStartsAtTheTop() throws {
        let shown = show(Form {
            Section("Head") { LabeledContent("Key") { Text("v") } }
        }
        .formStyle(.grouped))
        XCTAssertEqual(shown.frames(of: (any _ScrollableNode).self), [CGRect(x: 0, y: 0, width: 400, height: 300)],
                       "the form is a scroll view that fills what it is offered")
        let head = try XCTUnwrap(shown.frame(ofText: "Head"))
        XCTAssertEqual(head.origin, CGPoint(x: 20, y: 20), "the first section's header is at the top, inset")
        let box = try XCTUnwrap(shown.frames(of: _GroupedFormBoxNode.self).first)
        XCTAssertEqual(box.minY, head.maxY + 6, "the box is under the header")
        XCTAssertEqual(box.minX, 20)
        XCTAssertEqual(box.width, 360, "the box is as wide as the form, inset")
    }

    /// The form has the system's background behind everything in it, so that
    /// a picture of it alone shows one.
    func testTheFormHasTheWindowsBackground() throws {
        let shown = show(Form { Section { Text("row") } }.formStyle(.grouped))
        shown.root.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let bitmap = try XCTUnwrap(shown.root.renderImage(scale: 1)?.pixels)
        let corners = [(0, 0), (399, 0), (0, 299), (399, 299)].map { bitmap.pixel(x: $0.0, y: $0.1) }
        let expected = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)!
        for corner in corners {
            XCTAssertEqual(corner.alpha, 255)
            XCTAssertEqual(CGFloat(corner.red) / 255, expected.redComponent, accuracy: 0.01)
        }
    }

    /// The background is the system's in the form's own appearance, whatever
    /// the application's is: a colour of AppKit's follows the environment.
    func testADarkFormHasTheDarkBackground() throws {
        let shown = show(Form { Section { Text("row") } }.formStyle(.grouped).environment(\.colorScheme, .dark))
        shown.root.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let corner = try XCTUnwrap(shown.root.renderImage(scale: 1)?.pixels).pixel(x: 0, y: 0)
        var expected: CGFloat = 1
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            expected = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)!.redComponent
        }
        XCTAssertLessThan(expected, 0.5)
        XCTAssertEqual(CGFloat(corner.red) / 255, expected, accuracy: 0.01)
    }

    /// The label of a disclosure group and each view of its content are rows
    /// as far apart as the form's own.
    func testADisclosureGroupsRowsAreAsFarApartAsTheForms() throws {
        let shown = show(Form {
            Section {
                DisclosureGroup("More", isExpanded: .constant(true)) {
                    Text("one")
                    Text("two")
                }
            }
        }
        .formStyle(.grouped))
        let more = try XCTUnwrap(shown.frame(ofText: "More"))
        let one = try XCTUnwrap(shown.frame(ofText: "one")), two = try XCTUnwrap(shown.frame(ofText: "two"))
        XCTAssertEqual(one.minY - more.maxY, 14)
        XCTAssertEqual(two.minY - one.maxY, 14)
        XCTAssertEqual(try XCTUnwrap(shown.frames(of: _GroupedFormBoxNode.self).first).height, 7 + 3 * 20 + 2 * 14 + 7)
    }

    func testARowPutsItsLabelAtTheLeadingEdgeAndItsControlAtTheTrailingEdge() throws {
        let shown = show(Form {
            Section {
                LabeledContent("Key") { Text("v") }
                Toggle("Flag", isOn: .constant(true))
                Picker("Pick", selection: .constant(1)) {
                    Text("One").tag(1)
                    Text("Two").tag(2)
                }
            }
        }
        .formStyle(.grouped))
        let box = try XCTUnwrap(shown.frames(of: _GroupedFormBoxNode.self).first)
        let leading = box.minX + 10, trailing = box.maxX - 10
        // The labelled content.
        let key = try XCTUnwrap(shown.frame(ofText: "Key"))
        XCTAssertEqual(key.origin, CGPoint(x: leading, y: box.minY + 7))
        XCTAssertEqual(try XCTUnwrap(shown.frame(ofText: "v")).maxX, trailing)
        // The toggle: its label first, its switch at the end.
        let controls = shown.frames(of: _ControlLeafNode.self)
        XCTAssertEqual(controls.count, 2)
        XCTAssertEqual(shown.controls.map(\.controlKind), [.toggle, .picker])
        XCTAssertEqual(shown.controls.first?.value, 1)
        XCTAssertEqual(try XCTUnwrap(shown.frame(ofText: "Flag")).minX, leading)
        XCTAssertEqual(controls[0].maxX, trailing)
        // The picker: likewise.
        XCTAssertEqual(try XCTUnwrap(shown.frame(ofText: "Pick")).minX, leading)
        XCTAssertEqual(controls[1].maxX, trailing)
        // Rows one under another, each 7 below the one above's bottom plus 7.
        let second = max(controls[0].height, 20)
        XCTAssertEqual(controls[0].midY, box.minY + 34 + 7 + second / 2)
        let third = max(controls[1].height, 20)
        XCTAssertEqual(box.height, 34 + (second + 14) + (third + 14), "the box holds its rows and their insets")
    }

    /// A button that is a row by itself is at the trailing edge, where the
    /// form has its controls, also in a disclosure group. One among other
    /// views is where they put it, and one in the plain style is its label.
    func testAButtonThatIsARowIsAtTheTrailingEdge() throws {
        let shown = show(Form {
            Section {
                Button("Alone") {}.disabled(true)
                HStack {
                    Button("Among") {}
                    Text("x")
                }
                Button("Plain") {}.buttonStyle(.plain)
                DisclosureGroup("More", isExpanded: .constant(true)) { Button("Inside") {} }
            }
        }
        .formStyle(.grouped))
        let box = try XCTUnwrap(shown.frames(of: _GroupedFormBoxNode.self).first)
        var buttons: [String: CGRect] = [:]
        shown.host.root.walk { if let button = $0 as? _ButtonNode<Text> { buttons[_textTitle(of: button)] = button.layoutBounds } }
        XCTAssertEqual(buttons["Alone"]?.maxX, box.maxX - 10)
        XCTAssertEqual(buttons["Inside"]?.maxX, box.maxX - 10)
        XCTAssertEqual(buttons["Among"]?.minX, box.minX + 10)
        XCTAssertEqual(buttons["Plain"]?.minX, box.minX + 10)
        XCTAssertEqual(try XCTUnwrap(shown.frame(ofText: "More")).minX, box.minX + 10 + 11.5)
    }

    /// In a grouped form a drop-down is as wide as the option it shows
    /// needs, and changes with it; elsewhere it is as wide as its widest.
    func testADropDownIsAsWideAsTheOptionItShows() throws {
        final class Chosen { var binding: Binding<Int>? }
        struct Choice: View {
            @State private var choice = 1
            let chosen: Chosen
            var body: some View {
                chosen.binding = $choice
                return Picker("Pick", selection: $choice) {
                    Text("One").tag(1)
                    Text("Seventeen").tag(2)
                }
            }
        }
        let chosen = Chosen()
        let shown = show(Form { Section { Choice(chosen: chosen) } }.formStyle(.grouped))
        // The headless drop-down has 44 points beside its text, at 14 a character.
        let one = try XCTUnwrap(shown.frames(of: _ControlLeafNode.self).first)
        XCTAssertEqual(one.width, 44 + 3 * 14)
        chosen.binding?.wrappedValue = 2
        shown.host.update()
        let seventeen = try XCTUnwrap(shown.frames(of: _ControlLeafNode.self).first)
        XCTAssertEqual(seventeen.width, 44 + 9 * 14)
        XCTAssertEqual(seventeen.maxX, one.maxX, "it ends where it ended")
        XCTAssertEqual(shown.controls.first?.items, ["One", "Seventeen"])

        let plain = show(Choice(chosen: chosen))
        XCTAssertEqual(try XCTUnwrap(plain.frames(of: _ControlLeafNode.self).first).width, 44 + 9 * 14)
    }

    /// A toggle of the automatic style is a switch anywhere in a grouped
    /// form. One given a style has that style.
    func testAnAutomaticToggleIsASwitch() {
        let shown = show(Form {
            Toggle("Outside a section", isOn: .constant(true))
            Section {
                Toggle("None", isOn: .constant(true))
                Toggle("Automatic", isOn: .constant(true)).toggleStyle(.automatic)
                Toggle("Check box", isOn: .constant(true)).toggleStyle(.checkbox)
                Toggle("Button", isOn: .constant(true)).toggleStyle(.button)
                VStack { Toggle("Inside a row", isOn: .constant(false)) }
            }
        }
        .formStyle(.grouped))
        XCTAssertEqual(shown.controls.map(\.controlKind), [.toggle, .toggle, .toggle, .checkBox, .toggleButton, .toggle])
        XCTAssertEqual(shown.controls.map(\.value), [1, 1, 1, 1, 1, 0])
    }

    func testTheBoxIsFilledOutlinedAndRuledBetweenRows() throws {
        let shown = show(Form {
            Section {
                LabeledContent("A") { Text("1") }
                LabeledContent("B") { Text("2") }
                LabeledContent("C") { Text("3") }
            }
        }
        .formStyle(.grouped))
        let box = try XCTUnwrap(shown.shapes.dropFirst().first, "after the form's background")
        XCTAssertEqual(box.frame.size, CGSize(width: 360, height: 102), "three rows, each 20 and 14 of insets")
        // The outline, then a line between each two rows, inset as the rows are.
        let moves = box.path.elements.compactMap { element -> CGPoint? in
            if case .move(let point) = element { return point }
            return nil
        }
        XCTAssertEqual(moves.count, 3, "the outline and two separators")
        XCTAssertEqual(Array(moves.dropFirst()), [CGPoint(x: 10, y: 34), CGPoint(x: 10, y: 68)])
        XCTAssertTrue(box.path.elements.contains(.line(to: CGPoint(x: 350, y: 34))))
        XCTAssertEqual(box.fill, .color(PlatformColor(red: 0, green: 0, blue: 0, alpha: 0.05)),
                       "a faint fill of the label colour")
        XCTAssertEqual(box.stroke, .color(_resolveColor(of: SeparatorShapeStyle(), in: EnvironmentValues(), level: 0)))
    }

    func testEachSectionIsABoxOfItsOwnWithItsFooterUnderIt() throws {
        let shown = show(Form {
            Section("First") { Text("a") }
            Section { Text("b") } footer: { Text("Note") }
        }
        .formStyle(.grouped))
        let boxes = shown.frames(of: _GroupedFormBoxNode.self)
        XCTAssertEqual(boxes.count, 2)
        XCTAssertEqual(boxes[1].minY, boxes[0].maxY + 18, "sections are 18 apart")
        let note = try XCTUnwrap(shown.frame(ofText: "Note"))
        XCTAssertEqual(note.minY, boxes[1].maxY + 6, "the footer is under its box")
        XCTAssertEqual(note.minX, boxes[1].minX)
    }

    func testOtherFormStylesStackTheirRowsAsBefore() {
        for form in [AnyView(Form { Section("S") { Toggle("Flag", isOn: .constant(true)) } }),
                     AnyView(Form { Section("S") { Toggle("Flag", isOn: .constant(true)) } }.formStyle(.columns))] {
            let shown = show(form)
            XCTAssertTrue(shown.frames(of: _GroupedFormBoxNode.self).isEmpty, "no boxes")
            XCTAssertTrue(shown.frames(of: (any _ScrollableNode).self).isEmpty, "no scrolling")
            // The check box before its label, as outside a form.
            let box = shown.frames(of: _ControlLeafNode.self)
            XCTAssertEqual(box.count, 1)
            XCTAssertEqual(shown.controls.map(\.controlKind), [.checkBox])
            XCTAssertLessThan(box[0].maxX, shown.frame(ofText: "Flag")?.minX ?? 0)
        }
    }
}
