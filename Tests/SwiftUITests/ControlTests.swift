import Foundation
import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Toggles, text fields, sliders, progress views, pickers and focus, against
// the headless platform, driven as the user drives them. See
// ControlTestSupport.swift for the arithmetic.

private struct ToggleHost<Style: ToggleStyle>: View {
    @State private var isOn = false
    let capture: ControlCapture<Bool>
    let style: Style
    var body: some View {
        capture.binding = $isOn
        return Toggle("Grid", isOn: $isOn).toggleStyle(style)
    }
}

private struct FieldHost: View {
    @State private var text = "start"
    let capture: ControlCapture<String>
    let submits: DataFlowLog
    var body: some View {
        capture.binding = $text
        return TextField("Name", text: $text).onSubmit { submits.add("submit \(text)") }
    }
}

private enum Field: Hashable {
    case name, email
}

private struct FocusForm: View {
    @FocusState private var focus: Field?
    @State private var name = ""
    @State private var email = ""
    @State private var showsEmail = true
    let capture: ControlCapture<Field?>
    let shows: ControlCapture<Bool>
    var body: some View {
        let state = $focus
        capture.binding = Binding(get: { state.wrappedValue }, set: { state.wrappedValue = $0 })
        shows.binding = $showsEmail
        return VStack {
            TextField("Name", text: $name).focused($focus, equals: .name)
            if showsEmail { TextField("Email", text: $email).focused($focus, equals: .email) }
        }
    }
}

private struct PickerHost<Style: PickerStyle>: View {
    @State private var mode = 1
    let capture: ControlCapture<Int>
    let style: Style
    var body: some View {
        capture.binding = $mode
        return Picker("Mode", selection: $mode) {
            Text("One").tag(1)
            Text("Two").tag(2)
            Text("Three").tag(3)
        }
        .pickerStyle(style)
    }
}

/// Options from a `ForEach` with no tags: each takes its element's identifier.
private struct ImplicitTagPicker: View {
    @State private var flavour = "Chocolate"
    let capture: ControlCapture<String>
    var body: some View {
        capture.binding = $flavour
        return Picker("Flavour", selection: $flavour) {
            ForEach(["Vanilla", "Chocolate", "Pistachio"], id: \.self) { Text($0) }
            // An explicit tag inside an element wins over the identifier.
            ForEach([7], id: \.self) { _ in Text("Seven").tag("Mint") }
        }
    }
}

private struct DynamicOptions: View {
    @State private var names = ["a", "b"]
    @State private var pick = "a"
    let capture: ControlCapture<[String]>
    var body: some View {
        capture.binding = $names
        return Picker("P", selection: $pick) {
            ForEach(names, id: \.self) { Text($0).tag($0) }
        }
    }
}

private struct OwnOptions: View {
    @State private var extra = false
    let capture: ControlCapture<Bool>
    var body: some View {
        capture.binding = $extra
        return Group {
            Text("x").tag(1)
            if extra { Text("y").tag(2) }
        }
    }
}

@MainActor
final class ControlTests: XCTestCase {
    // MARK: Toggle

    func testACheckBoxAndItsBindingStayInStepWithoutEcho() throws {
        let capture = ControlCapture<Bool>()
        let stage = controlStage(ToggleHost(capture: capture, style: .automatic))
        // The check box, 20 by 32, then 6 points, then its label, 40 by 20.
        let box = try stage.control(.checkBox)
        XCTAssertEqual(box.frame, controlRect(167, 134, 20, 32))
        XCTAssertEqual(box.title, "")
        XCTAssertEqual(stage.frameInWindow(try stage.text("Grid")), controlRect(193, 140, 40, 20))
        XCTAssertEqual(box.value, 0)

        XCTAssertTrue(box.userPresses())
        XCTAssertEqual(capture.binding?.wrappedValue, true, "the user's change is written through the binding")
        // A value no node would push: the change is not echoed back.
        box.value = 0.5
        stage.update()
        XCTAssertEqual(box.value, 0.5)

        capture.binding?.wrappedValue = false
        stage.update()
        XCTAssertEqual(box.value, 0, "the control follows the binding")
    }

    func testClickingTheLabelToggles() throws {
        let capture = ControlCapture<Bool>()
        let stage = controlStage(ToggleHost(capture: capture, style: .checkbox))
        stage.window.userClick(at: stage.centre(of: try stage.text("Grid")))
        XCTAssertEqual(capture.binding?.wrappedValue, true)
        stage.update()
        XCTAssertEqual(try stage.control(.checkBox).value, 1)
    }

    func testASwitchHasItsLabelFirst() throws {
        let capture = ControlCapture<Bool>()
        let stage = controlStage(ToggleHost(capture: capture, style: .switch))
        // The label, 40, then 6, then the switch, 40 by 32: 86 wide.
        XCTAssertEqual(stage.frameInWindow(try stage.text("Grid")), controlRect(157, 140, 40, 20))
        let toggle = try stage.control(.toggle)
        XCTAssertEqual(toggle.frame, controlRect(203, 134, 40, 32))
        XCTAssertTrue(toggle.userPresses())
        XCTAssertEqual(capture.binding?.wrappedValue, true)
    }

    /// The switch or check box of a label of several lines is beside the
    /// first of them, as it is beside a label of one.
    func testAToggleIsBesideTheFirstLineOfItsLabel() throws {
        let long = String(repeating: "a", count: 50)
        for kind in [ControlKind.checkBox, .toggle] {
            func middles(_ label: String) throws -> (line: CGFloat, control: CGFloat, height: CGFloat) {
                let toggle = Toggle(label, isOn: .constant(true))
                let stage = controlStage(kind == .checkBox ? AnyView(toggle.toggleStyle(.checkbox)) : AnyView(toggle.toggleStyle(.switch)))
                let text = stage.frameInWindow(try stage.text(label))
                return (text.minY + 10, stage.frameInWindow(try stage.control(kind)).midY, text.height)
            }
            let one = try middles("a"), several = try middles(long)
            XCTAssertEqual(one.height, 20)
            XCTAssertEqual(one.control, one.line)
            XCTAssertEqual(several.height, 40)
            XCTAssertEqual(several.control, several.line)
        }
    }

    func testAButtonStyleToggleIsAToggleButton() throws {
        let capture = ControlCapture<Bool>()
        let stage = controlStage(ToggleHost(capture: capture, style: .button))
        XCTAssertTrue(stage.controls(.button).isEmpty)
        let button = try stage.control(.toggleButton)
        XCTAssertEqual(button.value, 0)
        XCTAssertEqual(button.prominence, .standard)
        // The label is drawn on top, and names the control.
        XCTAssertEqual(try stage.text("Grid").runs.first?.color, controlLabelColor(alpha: 0.85))
        XCTAssertEqual(button.accessibility.label, "Grid")

        XCTAssertTrue(button.userPresses())
        XCTAssertEqual(capture.binding?.wrappedValue, true, "the user's flip is written through the binding")
        XCTAssertEqual(button.value, 1)
        stage.update()
        XCTAssertEqual(button.value, 1)
        XCTAssertEqual(try stage.text("Grid").runs.first?.color, .white, "white on the pressed button")

        // The app turns it off: the control follows.
        capture.binding?.wrappedValue = false
        stage.update()
        XCTAssertEqual(button.value, 0)
        XCTAssertTrue(try stage.control(.toggleButton) === button, "the same control")

        // Space flips it too.
        XCTAssertTrue(button.focus())
        stage.window.userPressesKey(0x20, characters: " ")
        XCTAssertEqual(capture.binding?.wrappedValue, true)
    }

    func testAToggleButtonWhoseBindingRefusesComesBack() throws {
        let stage = controlStage(Toggle("Fixed", isOn: Binding(get: { false }, set: { _ in })).toggleStyle(.button))
        let button = try stage.control(.toggleButton)
        XCTAssertTrue(button.userPresses())
        XCTAssertEqual(button.value, 1)
        stage.update()
        XCTAssertEqual(button.value, 0)
    }

    func testAToggleWhoseBindingRefusesComesBack() throws {
        let stage = controlStage(Toggle("Fixed", isOn: Binding(get: { false }, set: { _ in })))
        let box = try stage.control(.checkBox)
        XCTAssertTrue(box.userPresses())
        XCTAssertEqual(box.value, 1)
        stage.update()
        XCTAssertEqual(box.value, 0)
    }

    func testHiddenLabelsAreNotShown() {
        let stage = controlStage(Toggle("Grid", isOn: .constant(true)).labelsHidden())
        XCTAssertEqual(stage.texts, [])
        XCTAssertEqual(stage.controls(.checkBox).first?.value, 1)
    }

    // MARK: TextField

    func testAFieldAndItsBindingStayInStepWithoutEcho() throws {
        let capture = ControlCapture<String>(), submits = DataFlowLog()
        let stage = controlStage(FieldHost(capture: capture, submits: submits))
        let field = try XCTUnwrap(stage.fields.first)
        XCTAssertEqual(field.frame, controlRect(0, 134, 400, 32))
        XCTAssertEqual(field.placeholder, "Name", "the title is the placeholder")
        XCTAssertEqual(field.text, "start")
        XCTAssertEqual(field.title, "")

        capture.binding?.wrappedValue = "set by the app"
        stage.update()
        XCTAssertEqual(field.text, "set by the app")

        field.text = ""
        field.userTypes("ab")
        XCTAssertEqual(capture.binding?.wrappedValue, "ab")
        field.text = "untouched"
        stage.update()
        XCTAssertEqual(field.text, "untouched", "the user's text is not pushed back")

        field.text = "ab"
        field.selection = NSRange(location: 2, length: 0)
        field.userTypes("\n")
        XCTAssertEqual(submits.take(), ["submit ab"], "onSubmit runs on Enter")
    }

    func testAFieldTakesItsLookFromTheEnvironment() throws {
        let stage = controlStage(VStack {
            TextField("Title", text: .constant(""), prompt: Text("Prompt"))
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color(red: 1, green: 0, blue: 0))
                .multilineTextAlignment(.center)
            TextField("Off", text: .constant("")).disabled(true)
        })
        let fields = stage.fields
        XCTAssertEqual(fields[0].placeholder, "Prompt", "the prompt is the placeholder")
        XCTAssertTrue(fields[0].isPlain)
        XCTAssertEqual(fields[0].font, FontDescription(size: 12, weight: 700))
        XCTAssertEqual(fields[0].textColor, PlatformColor(red: 1, green: 0, blue: 0))
        XCTAssertEqual(fields[0].alignment, .center)
        XCTAssertFalse(fields[1].isPlain)
        XCTAssertFalse(fields[1].isEnabled)
        XCTAssertEqual(fields[1].font, FontDescription(size: 10))
    }

    func testAFormattedFieldShowsTheValueAgainWhenEditingEnds() throws {
        struct Number: View {
            @State private var value = 5
            let capture: ControlCapture<Int>
            var body: some View {
                capture.binding = $value
                return TextField("N", value: $value, format: .number)
            }
        }
        let capture = ControlCapture<Int>()
        let stage = controlStage(Number(capture: capture))
        let field = try XCTUnwrap(stage.fields.first)
        XCTAssertEqual(field.text, "5")
        field.selection = NSRange(location: 1, length: 0)
        field.userTypes("\u{8}12")
        XCTAssertEqual(capture.binding?.wrappedValue, 12)
        stage.update()
        XCTAssertEqual(field.text, "12")
        field.userTypes("\n")
        stage.update()
        XCTAssertEqual(field.text, "12")
    }

    // MARK: Focus

    func testFocusStateMovesTheFieldsFocusAndFollowsIt() throws {
        let capture = ControlCapture<Field?>(), shows = ControlCapture<Bool>()
        let stage = controlStage(FocusForm(capture: capture, shows: shows))
        let fields = stage.fields
        XCTAssertEqual(fields.count, 2)
        XCTAssertNil(stage.window.focusedHeadlessElement)

        // The app moves focus.
        capture.binding?.wrappedValue = .name
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === fields[0])
        capture.binding?.wrappedValue = .email
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === fields[1])

        // The user moves focus.
        fields[0].userTypes("a")
        XCTAssertEqual(capture.binding?.wrappedValue, .name)
        stage.update()
        fields[0].userTypes("\t")
        XCTAssertTrue(stage.window.focusedHeadlessElement === fields[1])
        XCTAssertEqual(capture.binding?.wrappedValue, .email)
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === fields[1], "the state agreeing moves nothing")

        // The app clears focus: the host's focus goes, and so does the
        // platform's, as `makeFirstResponder(nil)` leaves a window.
        var reports: [Bool] = []
        let reportFocus = fields[1].input.focusChanged
        fields[1].input.focusChanged = { reports.append($0); reportFocus?($0) }
        capture.binding?.wrappedValue = nil
        stage.update()
        XCTAssertNil(stage.host.focusedNode)
        XCTAssertNil(stage.window.focusedHeadlessElement)
        XCTAssertEqual(reports, [false])
        XCTAssertNil(capture.binding?.wrappedValue)

        // Focus can be given again afterwards.
        capture.binding?.wrappedValue = .name
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === fields[0])
    }

    func testClearingFocusLeavesFocusTheUserMovedOutOfTheTree() throws {
        let capture = ControlCapture<Field?>(), shows = ControlCapture<Bool>()
        let stage = controlStage(FocusForm(capture: capture, shows: shows))
        let fields = stage.fields
        // A field of the window's own, outside the tree, made by this test.
        let outside = stage.platform.makeField(.textField) as! HeadlessField
        outside.frame = controlRect(0, 0, 100, 32)
        stage.root.insertChild(outside, at: nil)

        capture.binding?.wrappedValue = .name
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === fields[0])
        // The user moves focus out of the tree: the state follows, and the
        // host's clearing of its own focus leaves the outside field focused.
        XCTAssertTrue(outside.focus())
        XCTAssertNil(capture.binding?.wrappedValue)
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === outside)
        capture.binding?.wrappedValue = nil
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === outside, "focus outside the tree is not cleared")
    }

    func testAFocusedFieldThatDisappearsTakesThePlatformsFocusWithIt() throws {
        let capture = ControlCapture<Field?>(), shows = ControlCapture<Bool>()
        let stage = controlStage(FocusForm(capture: capture, shows: shows))
        capture.binding?.wrappedValue = .email
        stage.update()
        XCTAssertTrue(stage.window.focusedHeadlessElement === stage.fields[1])
        shows.binding?.wrappedValue = false
        stage.update()
        XCTAssertNil(capture.binding?.wrappedValue)
        XCTAssertNil(stage.window.focusedHeadlessElement)
        XCTAssertEqual(stage.fields.count, 1)
    }

    func testAFieldThatAppearsWithFocusTakesItOnceItIsInTheWindow() throws {
        let capture = ControlCapture<Field?>(), shows = ControlCapture<Bool>()
        let stage = controlStage(FocusForm(capture: capture, shows: shows))
        shows.binding?.wrappedValue = false
        stage.update()
        XCTAssertEqual(stage.fields.count, 1)

        shows.binding?.wrappedValue = true
        capture.binding?.wrappedValue = .email
        stage.update()
        stage.platform.runPostedWork()
        XCTAssertTrue(stage.window.focusedHeadlessElement === stage.fields[1])
        XCTAssertEqual(capture.binding?.wrappedValue, .email)
    }

    // MARK: Slider and ProgressView

    func testASliderAndItsBinding() throws {
        struct Volume: View {
            @State private var value = 5.0
            let capture: ControlCapture<Double>
            let log: DataFlowLog
            var body: some View {
                capture.binding = $value
                return Slider(value: $value, in: 0...10, step: 1, onEditingChanged: { log.add("editing \($0)") })
            }
        }
        let capture = ControlCapture<Double>(), log = DataFlowLog()
        let stage = controlStage(Volume(capture: capture, log: log))
        let slider = try stage.control(.slider)
        XCTAssertEqual(slider.frame, controlRect(0, 134, 400, 32))
        XCTAssertEqual(slider.minimum, 0)
        XCTAssertEqual(slider.maximum, 1)
        XCTAssertEqual(slider.step, 0.1, accuracy: 1e-12)
        XCTAssertEqual(slider.value, 0.5, accuracy: 1e-12)

        XCTAssertTrue(slider.userSetsValue(0.3))
        XCTAssertEqual(capture.binding?.wrappedValue ?? 0, 3, accuracy: 1e-9)
        XCTAssertEqual(log.take(), ["editing true", "editing false"])
        slider.value = 0.77
        stage.update()
        XCTAssertEqual(slider.value, 0.77, "the user's value is not pushed back")
        capture.binding?.wrappedValue = 8
        stage.update()
        XCTAssertEqual(slider.value, 0.8, accuracy: 1e-12)
    }

    func testASliderHasItsLabelBeforeIt() throws {
        let stage = controlStage(Slider(value: .constant(0.5)) { Text("Vol") })
        XCTAssertEqual(stage.frameInWindow(try stage.text("Vol")), controlRect(0, 140, 30, 20))
        XCTAssertEqual(try stage.control(.slider).frame, controlRect(36, 134, 364, 32))
    }

    func testAProgressViewWithoutAValueSpinsAndWithOneIsABar() throws {
        let stage = controlStage(VStack(spacing: 0) {
            ProgressView().controlSize(.mini)
            ProgressView(value: 0.25)
        })
        let views = stage.controls(.progress)
        XCTAssertEqual(views.count, 2)
        XCTAssertTrue(views[0].isIndeterminate)
        XCTAssertTrue(views[0].isCircular)
        XCTAssertEqual(views[0].controlSize, .mini)
        XCTAssertEqual(views[0].frame.size, CGSize(width: 20, height: 20))
        XCTAssertFalse(views[1].isIndeterminate)
        XCTAssertFalse(views[1].isCircular)
        XCTAssertEqual(views[1].value, 0.25)
        XCTAssertEqual(views[1].frame.size, CGSize(width: 400, height: 4))
    }

    func testAProgressViewsLabelIsBelowTheSpinner() throws {
        let stage = controlStage(ProgressView("Loading"))
        // The spinner, 32 by 32, then 6, then the label, 70 by 20: 70 by 58.
        XCTAssertEqual(try stage.control(.progress).frame, controlRect(184, 121, 32, 32))
        XCTAssertEqual(stage.frameInWindow(try stage.text("Loading")), controlRect(165, 159, 70, 20))
    }

    // MARK: Picker

    func testAMenuPickerIsADropDown() throws {
        let capture = ControlCapture<Int>()
        let stage = controlStage(PickerHost(capture: capture, style: .menu))
        let picker = try stage.control(.picker)
        XCTAssertEqual(picker.items, ["One", "Two", "Three"])
        XCTAssertEqual(picker.value, 0)
        // The label, 40, then 6, then the drop-down: 24 + 5 × 14 + 20 = 114.
        XCTAssertEqual(stage.frameInWindow(try stage.text("Mode")), controlRect(120, 140, 40, 20))
        XCTAssertEqual(picker.frame, controlRect(166, 134, 114, 32))
        XCTAssertEqual(stage.texts, ["Mode"], "the options are not drawn")

        XCTAssertTrue(picker.userSelects(index: 2))
        XCTAssertEqual(capture.binding?.wrappedValue, 3)
        picker.value = 7
        stage.update()
        XCTAssertEqual(picker.value, 7, "no echo")
        capture.binding?.wrappedValue = 2
        stage.update()
        XCTAssertEqual(picker.value, 1)
    }

    func testAForEachTagsItsElementsWithTheirIdentifiers() throws {
        let capture = ControlCapture<String>()
        let stage = controlStage(ImplicitTagPicker(capture: capture))
        let picker = try stage.control(.picker)
        XCTAssertEqual(picker.items, ["Vanilla", "Chocolate", "Pistachio", "Seven"])
        XCTAssertEqual(picker.value, 1, "the selection matches the identifier")
        XCTAssertTrue(picker.userSelects(index: 2))
        XCTAssertEqual(capture.binding?.wrappedValue, "Pistachio")
        XCTAssertTrue(picker.userSelects(index: 3))
        XCTAssertEqual(capture.binding?.wrappedValue, "Mint", "the explicit tag")
    }

    func testTheDefaultPickerIsADropDownAndASegmentedOneIsSegmented() throws {
        let capture = ControlCapture<Int>()
        let automatic = controlStage(PickerHost(capture: capture, style: .automatic))
        XCTAssertEqual(automatic.controls(.picker).count, 1)
        let segmented = controlStage(PickerHost(capture: capture, style: .segmented).labelsHidden())
        let control = try segmented.control(.segmented)
        XCTAssertEqual(control.items, ["One", "Two", "Three"])
        XCTAssertEqual(segmented.texts, [])
        XCTAssertTrue(control.userSelects(index: 1))
        XCTAssertEqual(capture.binding?.wrappedValue, 2)
    }

    func testAnInlinePickerIsAColumnOfRadioButtons() throws {
        let capture = ControlCapture<Int>()
        let stage = controlStage(PickerHost(capture: capture, style: .inline))
        XCTAssertTrue(stage.controls(.checkBox).isEmpty)
        var radios = stage.controls(.radioButton)
        XCTAssertEqual(radios.map(\.value), [1, 0, 0])
        XCTAssertEqual(stage.texts, ["Mode", "One", "Two", "Three"])
        XCTAssertEqual(radios.map(\.accessibility.label), ["One", "Two", "Three"], "each named by its option")
        XCTAssertTrue(try stage.text("Two").accessibility.isHidden)

        XCTAssertTrue(radios[1].userPresses())
        XCTAssertEqual(capture.binding?.wrappedValue, 2)
        stage.update()
        radios = stage.controls(.radioButton)
        XCTAssertEqual(radios.map(\.value), [0, 1, 0], "the pass turns the others off")

        // Pressing the selected option again changes nothing.
        XCTAssertTrue(radios[1].userPresses())
        stage.update()
        XCTAssertEqual(radios.map(\.value), [0, 1, 0])

        // Clicking an option's title selects it.
        stage.window.userClick(at: stage.centre(of: try stage.text("Three")))
        XCTAssertEqual(capture.binding?.wrappedValue, 3)
        stage.update()
        XCTAssertEqual(radios.map(\.value), [0, 0, 1])
    }

    func testARadioGroupWhoseSelectionRefusesTurnsTheButtonOffAgain() throws {
        let stage = controlStage(Picker("P", selection: .constant(1)) {
            Text("On").tag(1)
            Text("Off").tag(2)
        }.pickerStyle(.radioGroup))
        let radios = stage.controls(.radioButton)
        XCTAssertTrue(radios[1].userPresses())
        XCTAssertEqual(radios.map(\.value), [1, 1])
        stage.update()
        XCTAssertEqual(radios.map(\.value), [1, 0])
    }

    func testADisabledOptionOfADropDownOrSegmentedPickerCannotBeChosen() throws {
        let capture = ControlCapture<Int>()
        struct Host: View {
            @State var mode = 1
            @State var allowsThree = false
            let capture: ControlCapture<Int>
            let allows: ControlCapture<Bool>
            var body: some View {
                capture.binding = $mode
                allows.binding = $allowsThree
                return VStack {
                    Picker("Mode", selection: $mode) {
                        Text("One").tag(1)
                        Text("Two").tag(2).disabled(true)
                        Text("Three").tag(3).disabled(!allowsThree)
                    }
                    Picker("Mode", selection: $mode) {
                        Text("One").tag(1)
                        Text("Two").tag(2).disabled(true)
                        Text("Three").tag(3).disabled(!allowsThree)
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        let allows = ControlCapture<Bool>()
        let stage = controlStage(Host(capture: capture, allows: allows))
        let picker = try stage.control(.picker), segmented = try stage.control(.segmented)
        XCTAssertEqual(picker.items, ["One", "Two", "Three"], "a disabled option is still shown")
        XCTAssertEqual(picker.disabledItems, [1, 2])
        XCTAssertEqual(segmented.disabledItems, [1, 2])
        XCTAssertFalse(picker.userSelects(index: 1))
        XCTAssertFalse(segmented.userSelects(index: 2))
        XCTAssertEqual(capture.binding?.wrappedValue, 1)

        // The option becomes enabled with the state around it.
        allows.binding?.wrappedValue = true
        stage.update()
        XCTAssertEqual(picker.disabledItems, [1])
        XCTAssertTrue(picker.userSelects(index: 2))
        XCTAssertEqual(capture.binding?.wrappedValue, 3)

        // The app may still select a disabled option.
        capture.binding?.wrappedValue = 2
        stage.update()
        XCTAssertEqual(picker.value, 1)
        XCTAssertEqual(segmented.value, 1)
    }

    func testPickerOptionsChangeWithTheStateAroundThem() throws {
        let capture = ControlCapture<[String]>()
        let stage = controlStage(DynamicOptions(capture: capture))
        let picker = try stage.control(.picker)
        XCTAssertEqual(picker.items, ["a", "b"])
        capture.binding?.wrappedValue = ["c", "a", "b"]
        stage.update()
        XCTAssertEqual(picker.items, ["c", "a", "b"])
        XCTAssertEqual(picker.value, 1, "the selection's index among the new options")
    }

    func testPickerOptionsChangeWithStateInsideTheContent() throws {
        let capture = ControlCapture<Bool>()
        let stage = controlStage(Picker("P", selection: .constant(2)) { OwnOptions(capture: capture) })
        let picker = try stage.control(.picker)
        XCTAssertEqual(picker.items, ["x"])
        XCTAssertEqual(picker.value, -1, "no option holds the selection")
        capture.binding?.wrappedValue = true
        stage.update()
        XCTAssertEqual(picker.items, ["x", "y"])
        XCTAssertEqual(picker.value, 1)
    }

    func testADisabledOptionOfAnInlinePickerCannotBeChosen() throws {
        let stage = controlStage(Picker("P", selection: .constant(1)) {
            Text("On").tag(1)
            Text("Off").tag(2).disabled(true)
        }.pickerStyle(.radioGroup))
        let radios = stage.controls(.radioButton)
        XCTAssertEqual(radios.map(\.isEnabled), [true, false])
        XCTAssertFalse(radios[1].userPresses())
    }
}
