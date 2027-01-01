import Foundation
import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Buttons and their styles, `disabled`, and keyboard shortcuts, against the
// headless platform. See ControlTestSupport.swift for the arithmetic.

private struct PressedLabelStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 0) {
            configuration.label
            Text(configuration.isPressed ? "dn" : "up")
        }
    }
}

private struct CapturingStyle: PrimitiveButtonStyle {
    let capture: ControlBox<PrimitiveButtonStyleConfiguration?>
    func makeBody(configuration: Configuration) -> some View {
        capture.value = configuration
        return configuration.label
    }
}

@MainActor
final class ButtonTests: XCTestCase {
    // MARK: Styles the system draws

    func testASystemButtonIsAStockControlWithItsLabelOnTop() throws {
        let count = ControlBox(0)
        let stage = controlStage(Button("OK") { count.value += 1 })
        // The label is 20 by 20; the control adds its padding, 24 across,
        // and is its minimum height, 32: 44 by 32, centred.
        XCTAssertEqual(stage.root.children.map(\.kindName), ["control.button", "container"])
        let button = try stage.control(.button)
        XCTAssertEqual(button.frame, controlRect(178, 134, 44, 32))
        XCTAssertEqual(button.title, "", "the control has no title of its own")
        let label = stage.root.children[1]
        XCTAssertFalse(label.isHitTestable, "the label lets the pointer through to the control")
        XCTAssertEqual(label.frame, controlRect(190, 140, 20, 20))
        XCTAssertEqual(stage.texts, ["OK"])
        XCTAssertEqual(try stage.text("OK").runs.first?.color, controlLabelColor(alpha: 0.85))

        // Clicking the label reaches the control behind it.
        XCTAssertTrue(stage.window.hitTest(CGPoint(x: 200, y: 150)) === button)
        stage.window.userClick(at: CGPoint(x: 200, y: 150))
        XCTAssertEqual(count.value, 1)
        XCTAssertTrue(button.userPresses())
        XCTAssertEqual(count.value, 2)
    }

    func testTheButtonIsItsLabelPlusThePaddingAndNeverLessThanTheMinimum() throws {
        let stage = controlStage(VStack(spacing: 0) {
            Button("Wide label") {}.controlSize(.small)
            Button {} label: { Color.red.frame(width: 10, height: 50) }
        })
        let buttons = stage.controls(.button)
        // Small: padding 16 across, minimum height 24; ten characters are 100 wide.
        XCTAssertEqual(buttons[0].frame.size, CGSize(width: 116, height: 24))
        XCTAssertEqual(buttons[0].controlSize, .small)
        // A label taller than the minimum sets the height.
        XCTAssertEqual(buttons[1].frame.size, CGSize(width: 34, height: 50))
    }

    /// As on macOS, a borderless or link button has no bezel: it is exactly
    /// its label, with no padding and no minimum height. A borderless menu
    /// keeps the control's.
    func testABorderlessOrLinkButtonIsItsLabel() throws {
        let stage = controlStage(VStack(spacing: 0) {
            Button {} label: { Color.red.frame(width: 60, height: 30) }.buttonStyle(.borderless)
            Button {} label: { Color.red.frame(width: 10, height: 12) }.buttonStyle(.borderless)
            Button("Learn") {}.buttonStyle(.link)
            Button {} label: { Color.red.frame(width: 10, height: 12) }.buttonStyle(.bordered)
        })
        let buttons = stage.controls(.button)
        XCTAssertEqual(buttons[0].frame.size, CGSize(width: 60, height: 30))
        XCTAssertEqual(buttons[1].frame.size, CGSize(width: 10, height: 12))
        // Five characters are 50 wide, one line 20 high.
        XCTAssertEqual(buttons[2].frame.size, CGSize(width: 50, height: 20))
        XCTAssertEqual(buttons[3].frame.size, CGSize(width: 34, height: 32), "a bordered button keeps its padding")

        let menu = controlStage(Menu { Button("x") {} } label: { Color.red.frame(width: 10, height: 12) }
            .menuStyle(.borderlessButton))
        XCTAssertEqual(try menu.control(.button).frame.height, 32)
    }

    func testEachSystemStyleHasItsProminence() throws {
        let stage = controlStage(VStack(spacing: 0) {
            Button("a") {}
            Button("b") {}.buttonStyle(.bordered)
            Button("c") {}.buttonStyle(.borderedProminent)
            Button("d") {}.buttonStyle(.borderless)
            Button("e") {}.buttonStyle(.link)
            Button("f", role: .destructive) {}
            Button("g") {}.keyboardShortcut(.defaultAction)
        })
        XCTAssertEqual(stage.controls(.button).map(\.prominence),
                       [.standard, .standard, .prominent, .borderless, .borderless, .destructive, .prominent])
        let white = PlatformColor(red: 1, green: 1, blue: 1)
        XCTAssertEqual(try stage.text("c").runs.first?.color, white, "a prominent button's title is white")
        XCTAssertEqual(try stage.text("g").runs.first?.color, white)
        XCTAssertEqual(try stage.text("e").runs.first?.color, stage.platform.appearance.accent, "a link is the accent colour")
        XCTAssertEqual(try stage.text("f").runs.first?.color, PlatformColor(red: 1, green: 59 / 255, blue: 48 / 255))
    }

    func testAButtonStyleSetAroundTheButtonApplies() throws {
        let stage = controlStage(VStack {
            HStack { Button("in") {} }
        }.buttonStyle(.borderedProminent))
        XCTAssertEqual(try stage.control(.button).prominence, .prominent)
    }

    func testADisabledButtonDoesNothing() throws {
        let count = ControlBox(0)
        let stage = controlStage(Button("A") { count.value += 1 }.keyboardShortcut("a").disabled(true))
        let button = try stage.control(.button)
        XCTAssertFalse(button.isEnabled)
        XCTAssertFalse(button.userPresses())
        XCTAssertFalse(stage.host.performKeyShortcut(KeyEvent(virtualKey: 0x41, modifiers: [.control])))
        XCTAssertEqual(count.value, 0)
        // The label is not part of the control the platform dims: it is
        // drawn at the tertiary level.
        XCTAssertEqual(try stage.text("A").runs.first?.color, controlLabelColor(alpha: 0.26))
    }

    private struct Switchable: View {
        @State private var isDisabled = false
        let capture: ControlCapture<Bool>
        let count: ControlBox<Int>
        var body: some View {
            capture.binding = $isDisabled
            return Button("A") { count.value += 1 }.disabled(isDisabled)
        }
    }

    func testDisablingAndEnablingAButtonReachesItsControl() throws {
        let capture = ControlCapture<Bool>(), count = ControlBox(0)
        let stage = controlStage(Switchable(capture: capture, count: count))
        let button = try stage.control(.button)
        capture.binding?.wrappedValue = true
        stage.update()
        XCTAssertFalse(button.isEnabled)
        capture.binding?.wrappedValue = false
        stage.update()
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(button.userPresses())
        XCTAssertEqual(count.value, 1)
    }

    // MARK: Styles the app draws

    func testAPlainButtonIsItsLabelInAContainerThatTracksThePress() throws {
        let count = ControlBox(0)
        let stage = controlStage(Button("Go") { count.value += 1 }.buttonStyle(.plain))
        XCTAssertTrue(stage.controls(.button).isEmpty)
        let container = try XCTUnwrap(stage.root.children.first)
        XCTAssertEqual(stage.root.children.map(\.kindName), ["container"])
        XCTAssertEqual(container.frame, controlRect(190, 140, 20, 20))
        XCTAssertNotNil(container.input.pointerDown)
        stage.window.userClick(at: CGPoint(x: 200, y: 150))
        XCTAssertEqual(count.value, 1)

        // A press that ends outside does nothing.
        stage.window.userPointerDown(at: CGPoint(x: 200, y: 150))
        stage.window.userPointerUp(at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(count.value, 1)
    }

    func testADisabledPlainButtonTakesNoClicks() throws {
        let count = ControlBox(0)
        let stage = controlStage(Button("Go") { count.value += 1 }.buttonStyle(.plain).disabled(true))
        XCTAssertEqual(stage.root.children.first?.isEnabled, false)
        stage.window.userClick(at: CGPoint(x: 200, y: 150))
        XCTAssertEqual(count.value, 0)
    }

    /// The plain style decorates its label with nothing but an effect for
    /// its state: while disabled the label is drawn at half strength,
    /// whatever its colours are.
    func testADisabledPlainButtonIsDrawnAtHalfStrength() throws {
        struct Switched: View {
            @State private var isOff = false
            let capture: ControlCapture<Bool>
            var body: some View {
                capture.binding = $isOff
                return Button {} label: { Text("Go").foregroundStyle(Color.red) }.buttonStyle(.plain).disabled(isOff)
            }
        }
        let capture = ControlCapture<Bool>()
        let stage = controlStage(Switched(capture: capture))
        XCTAssertEqual(stage.root.children.first?.opacity, 1)
        let colour = try stage.text("Go").runs.first?.color
        capture.binding?.wrappedValue = true
        stage.update()
        XCTAssertEqual(stage.root.children.first?.opacity, 0.5)
        XCTAssertEqual(try stage.text("Go").runs.first?.color, colour, "the label keeps its colour")
        capture.binding?.wrappedValue = false
        stage.update()
        XCTAssertEqual(stage.root.children.first?.opacity, 1)
    }

    /// A button style of the app's sees `isEnabled` and decides for itself.
    func testADisabledButtonOfAnAppsStyleIsDrawnAsItIs() throws {
        struct Bare: ButtonStyle {
            func makeBody(configuration: Configuration) -> some View { configuration.label }
        }
        let stage = controlStage(Button("Go") {}.buttonStyle(Bare()).disabled(true))
        XCTAssertEqual(stage.root.children.first?.opacity, 1)
    }

    func testAButtonStyleSeesThePressThroughThePointer() throws {
        let count = ControlBox(0)
        let stage = controlStage(Button("Go") { count.value += 1 }.buttonStyle(PressedLabelStyle()))
        XCTAssertEqual(stage.texts, ["Go", "up"])
        // The label and the pressed text, 20 by 40, centred.
        let container = try XCTUnwrap(stage.root.children.first)
        XCTAssertEqual(container.frame, controlRect(190, 130, 20, 40))
        let inside = CGPoint(x: 200, y: 140), outside = CGPoint(x: 10, y: 10)

        stage.window.userPointerDown(at: inside)
        stage.update()
        XCTAssertEqual(stage.texts, ["Go", "dn"], "pressed while the pointer is down inside")
        stage.window.userPointerMove(to: outside)
        stage.update()
        XCTAssertEqual(stage.texts, ["Go", "up"], "not pressed while the pointer is outside")
        stage.window.userPointerMove(to: inside)
        stage.update()
        XCTAssertEqual(stage.texts, ["Go", "dn"])
        stage.window.userPointerUp(at: inside)
        stage.update()
        XCTAssertEqual(stage.texts, ["Go", "up"])
        XCTAssertEqual(count.value, 1, "the action runs on release inside")

        stage.window.userPointerDown(at: inside)
        stage.window.userPointerUp(at: outside)
        stage.update()
        XCTAssertEqual(stage.texts, ["Go", "up"])
        XCTAssertEqual(count.value, 1, "nothing on release outside")
    }

    func testAPrimitiveStyleTriggersTheAction() throws {
        let count = ControlBox(0), capture = ControlBox<PrimitiveButtonStyleConfiguration?>(nil)
        let stage = controlStage(Button("Go", role: .cancel) { count.value += 1 }.buttonStyle(CapturingStyle(capture: capture)))
        let configuration = try XCTUnwrap(capture.value)
        XCTAssertEqual(configuration.role, .cancel)
        configuration.trigger()
        XCTAssertEqual(count.value, 1)
        // The body is in a container that carries whether it is enabled.
        XCTAssertEqual(stage.root.children.map(\.kindName), ["container"])
        XCTAssertEqual(stage.texts, ["Go"])
    }

    func testAPrimitiveStyleOfADisabledButtonTriggersNothing() throws {
        let count = ControlBox(0), capture = ControlBox<PrimitiveButtonStyleConfiguration?>(nil)
        let stage = controlStage(Button("Go") { count.value += 1 }.buttonStyle(CapturingStyle(capture: capture)).disabled(true))
        try XCTUnwrap(capture.value).trigger()
        XCTAssertEqual(count.value, 0)
        XCTAssertEqual(stage.root.children.first?.isEnabled, false)
    }

    // MARK: Keyboard shortcuts

    func testShortcutsRunTheirButtons() {
        let log = DataFlowLog()
        let stage = controlStage(VStack {
            Button("Save") { log.add("save") }.keyboardShortcut("s")
            Button("Close all") { log.add("close") }.keyboardShortcut("w", modifiers: [.command, .shift])
            Button("Help") { log.add("help") }.keyboardShortcut("?")
            Button("Mark") { log.add("mark") }.keyboardShortcut("k", modifiers: .option)
            Button("OK") { log.add("ok") }.keyboardShortcut(.defaultAction)
            Button("Cancel") { log.add("cancel") }.keyboardShortcut(.cancelAction)
            Button("Off") { log.add("off") }.keyboardShortcut("d").disabled(true)
            Button("Plain") { log.add("plain") }.keyboardShortcut("p").buttonStyle(.plain)
        })
        let host = stage.host
        func press(_ key: UInt32, _ modifiers: Modifiers, characters: String = "") -> Bool {
            host.performKeyShortcut(KeyEvent(virtualKey: key, characters: characters, charactersIgnoringModifiers: characters,
                                             modifiers: modifiers))
        }
        // Command is Control.
        XCTAssertTrue(press(0x53, [.control]))
        XCTAssertFalse(press(0x53, [.control, .shift]), "the modifiers must be exactly the shortcut's")
        XCTAssertFalse(press(0x53, []))
        XCTAssertTrue(press(0x57, [.control, .shift]))
        // "?" is Shift and "/" on a US keyboard, or whatever key types it.
        XCTAssertTrue(press(0xBF, [.control, .shift]))
        XCTAssertTrue(press(0, [.control, .shift], characters: "?"))
        // Option is Alt.
        XCTAssertTrue(press(0x4B, [.alt]))
        XCTAssertTrue(press(VirtualKey.enter, []))
        XCTAssertTrue(press(VirtualKey.escape, [.capsLock]), "Caps Lock does not count")
        XCTAssertFalse(press(0x44, [.control]), "a disabled button's shortcut does nothing")
        XCTAssertTrue(press(0x50, [.control]), "an app-drawn button has its shortcut too")
        XCTAssertEqual(log.take(), ["save", "close", "help", "help", "mark", "ok", "cancel", "plain"])
    }

    func testShortcutsAsTheMenusShowThem() {
        XCTAssertEqual(_platformShortcut(KeyboardShortcut("s")), KeyShortcut(virtualKey: 0x53, modifiers: [.control]))
        XCTAssertEqual(_platformShortcut(KeyboardShortcut("S", modifiers: [.command, .option])),
                       KeyShortcut(virtualKey: 0x53, modifiers: [.control, .alt, .shift]))
        XCTAssertEqual(_platformShortcut(KeyboardShortcut("1", modifiers: .control)),
                       KeyShortcut(virtualKey: 0x31, modifiers: [.control]))
        XCTAssertEqual(_platformShortcut(KeyboardShortcut(.upArrow, modifiers: [])),
                       KeyShortcut(virtualKey: 0x26, modifiers: []))
        XCTAssertEqual(_platformShortcut(.defaultAction), KeyShortcut(virtualKey: 0x0D, modifiers: []))
    }

    // MARK: Commits

    func testACommitWithNothingChangedPushesNothing() throws {
        let stage = controlStage(VStack {
            Button("A") {}.buttonStyle(.borderedProminent)
            Toggle("B", isOn: .constant(true))
            TextField("C", text: .constant("text"))
        })
        let button = try stage.control(.button)
        let toggle = try stage.control(.checkBox)
        let field = try XCTUnwrap(stage.fields.first)
        // Values no node would push: if a commit pushed anything again, it
        // would overwrite them.
        button.prominence = .borderless
        button.controlSize = .mini
        toggle.value = 0.5
        field.text = "untouched"
        field.placeholder = "untouched"
        field.isPlain = true
        stage.update()
        XCTAssertEqual(button.prominence, .borderless)
        XCTAssertEqual(button.controlSize, .mini)
        XCTAssertEqual(toggle.value, 0.5)
        XCTAssertEqual(field.text, "untouched")
        XCTAssertEqual(field.placeholder, "untouched")
        XCTAssertTrue(field.isPlain)
    }

    // MARK: Hover over a button

    func testAHoverViewInFrontOfAButtonLetsItsClicksThrough() throws {
        let log = DataFlowLog()
        // The button, 44 by 32, centred under a hover view 200 by 100.
        let stage = controlStage(ZStack {
            Button("Go") { log.add("go") }
            Color.clear.frame(width: 200, height: 100).onHover { log.add("hover \($0)") }
        })
        let button = try stage.control(.button)
        let hover = try XCTUnwrap(stage.root.children.last)
        XCTAssertTrue(hover.tracksPointer)
        XCTAssertFalse(hover.takesPresses, "a hover view takes no presses")
        XCTAssertTrue(stage.window.hitTest(stage.centre(of: button)) === button)

        stage.window.userPointerMove(to: stage.centre(of: button))
        XCTAssertEqual(log.take(), ["hover true"])
        stage.window.userClick(at: stage.centre(of: button))
        XCTAssertEqual(log.take(), ["go"], "the click reaches the button behind the hover view")
        stage.window.userPointerMove(to: CGPoint(x: 5, y: 5))
        XCTAssertEqual(log.take(), ["hover false"])
    }

    func testAButtonWithHoverIsClickedAndHovered() throws {
        let log = DataFlowLog()
        let stage = controlStage(Button("Go") { log.add("go") }.onHover { log.add("hover \($0)") })
        let button = try stage.control(.button)
        stage.window.userPointerMove(to: stage.centre(of: button))
        stage.window.userClick(at: stage.centre(of: button))
        XCTAssertEqual(log.take(), ["hover true", "go"])
    }
}
