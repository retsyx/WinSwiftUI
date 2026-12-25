import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// `onKeyPress` in a hosting view, for keys the platform sends and for events
// an app sends to the window (Runtime/KeyPresses.swift).

/// The presses the actions saw, and what was done besides.
private final class PressLog {
    var entries: [String] = []
    var presses: [KeyPress] = []

    func take() -> [String] {
        defer { entries = [] }
        return entries
    }
}

/// A focused field with an action at it and one around it.
private struct Search: View {
    let log: PressLog
    var handles = true
    @State private var text = "abc"
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack {
            TextField("Search", text: $text)
                .onSubmit { log.entries.append("submit") }
                .onKeyPress(.downArrow) {
                    log.entries.append("down")
                    return handles ? .handled : .ignored
                }
                .focused($isFocused)
            Text("beside").onKeyPress { _ in
                log.entries.append("beside")
                return .handled
            }
        }
        .onKeyPress(phases: .all) { press in
            log.entries.append("around")
            log.presses.append(press)
            return .ignored
        }
        .onExitCommand { log.entries.append("exit") }
        .onAppear { isFocused = true }
    }
}

/// A focused toggle, which is a control with no AppKit view.
private struct Switch: View {
    let log: PressLog
    var focuses = true
    var takesSpace = true
    @State private var isOn = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Toggle(isOn ? "on" : "off", isOn: $isOn)
            .focused($isFocused)
            .onKeyPress(.space, phases: .down) { _ in
                log.entries.append("space")
                return takesSpace ? .handled : .ignored
            }
            .onKeyPress(.escape) {
                log.entries.append("escape")
                return .handled
            }
            .onExitCommand { log.entries.append("exit") }
            .onAppear { isFocused = focuses }
    }
}

@MainActor
final class KeyPressTests: XCTestCase {
    private var platform: HeadlessPlatform!

    override func setUp() async throws {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
    }

    private func show(_ view: some View) -> (window: NSWindow, headless: HeadlessWindow, host: _ViewHost) {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 400, height: 300),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: AnyView(view.font(.system(size: 10))))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            platform.simulateLoopTurn()
        }
        return (window, window._platformWindow as! HeadlessWindow, hosting._core.host)
    }

    private func event(_ characters: String, keyCode: UInt16 = 0, type: NSEvent.EventType = .keyDown,
                       modifiers: NSEvent.ModifierFlags = [], isARepeat: Bool = false, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: isARepeat, keyCode: keyCode)!
    }

    func testAKeyInATextFieldIsHandledBeforeTheField() throws {
        let log = PressLog()
        let shown = show(Search(log: log))
        XCTAssertTrue(shown.window.firstResponder is NSTextView, "the field is being edited")
        XCTAssertTrue(shown.headless.userPressesKey(VirtualKey.down))
        // The key's release goes to the action around the field, which asks for it.
        XCTAssertEqual(log.take(), ["down", "around"])
        XCTAssertEqual(log.presses.map(\.phase.rawValue), [KeyPress.Phases.up.rawValue])
        // An event the app sends to the window itself.
        shown.window.sendEvent(event("\u{F701}", keyCode: 125, in: shown.window))
        XCTAssertEqual(log.take(), ["down"])
    }

    /// What no action takes goes on to the field as if there were none.
    func testAKeyThatIsIgnoredGoesOn() throws {
        let log = PressLog()
        let shown = show(Search(log: log, handles: false))
        shown.window.sendEvent(event("\u{F701}", keyCode: 125, in: shown.window))
        XCTAssertEqual(log.take(), ["down", "around"])
        shown.window.sendEvent(event("\r", keyCode: 36, in: shown.window))
        XCTAssertEqual(log.take(), ["around", "submit"])
        shown.window.sendEvent(event("\u{1B}", keyCode: 53, in: shown.window))
        XCTAssertEqual(log.take(), ["around", "exit"])

        shown.headless.userTypes("x")
        XCTAssertEqual(log.take(), ["around", "around"])
        let field = shown.headless.rootElement.subtree.compactMap { $0 as? HeadlessField }.first
        XCTAssertEqual(field?.text.contains("x"), true, field?.text ?? "no field")
    }

    func testWhatAPressSays() {
        let log = PressLog()
        let shown = show(Search(log: log))
        shown.window.sendEvent(event("A", modifiers: [.shift, .capsLock], in: shown.window))
        shown.window.sendEvent(event("a", modifiers: [.command, .option, .control], isARepeat: true, in: shown.window))
        shown.window.sendEvent(event("\u{7F}", keyCode: 51, type: .keyUp, in: shown.window))
        shown.window.sendEvent(event("\u{F700}", keyCode: 126, modifiers: [.numericPad, .function], in: shown.window))
        shown.window.sendEvent(event("", in: shown.window))
        XCTAssertEqual(log.presses.map(\.debugDescription), [
            #"KeyPress(phase: down, key: "a", characters: "A", modifiers: 3)"#,
            #"KeyPress(phase: repeat, key: "a", characters: "a", modifiers: 28)"#,
            "KeyPress(phase: up, key: \(KeyEquivalent.delete.character.debugDescription), "
                + "characters: \("\u{7F}".debugDescription), modifiers: 0)",
            "KeyPress(phase: down, key: \(KeyEquivalent.upArrow.character.debugDescription), "
                + "characters: \("\u{F700}".debugDescription), modifiers: 32)",
        ])
    }

    func testTheKeysAndPhasesAskedFor() {
        struct Keys: View {
            let log: PressLog
            @FocusState private var isFocused: Bool
            func action(_ name: String) -> (KeyPress) -> KeyPress.Result {
                { press in
                    log.entries.append("\(name) \(press.characters) \(press.phase.debugDescription)")
                    return .ignored
                }
            }
            var body: some View {
                Toggle("t", isOn: .constant(true))
                    .focused($isFocused)
                    .onKeyPress(keys: ["a", .return], action: action("keys"))
                    .onKeyPress(characters: .decimalDigits, phases: .up, action: action("digits"))
                    .onKeyPress("b", phases: .all, action: action("b"))
                    .onKeyPress(phases: .repeat, action: action("repeat"))
                    .onAppear { isFocused = true }
            }
        }
        let log = PressLog()
        let shown = show(Keys(log: log))
        for key in ["a", "b", "1", "\r"] {
            shown.window.sendEvent(event(key, in: shown.window))
            shown.window.sendEvent(event(key, isARepeat: true, in: shown.window))
            shown.window.sendEvent(event(key, type: .keyUp, in: shown.window))
        }
        XCTAssertEqual(log.take(), [
            "keys a [down]", "keys a [repeat]", "repeat a [repeat]",
            "b b [down]", "b b [repeat]", "repeat b [repeat]", "b b [up]",
            "repeat 1 [repeat]", "digits 1 [up]",
            "keys \r [down]", "keys \r [repeat]", "repeat \r [repeat]",
        ])
    }

    func testAFocusedControlOfSwiftUIs() {
        let log = PressLog()
        let shown = show(Switch(log: log))
        XCTAssertNotNil(shown.headless.focusedElement)
        shown.headless.userPressesKey(VirtualKey.space, characters: " ")
        XCTAssertEqual(log.take(), ["space"])
        XCTAssertEqual(shown.host.layoutTexts, ["off"], "the toggle did not have the key")
        // Escape is a key before it is a command.
        shown.headless.userPressesKey(VirtualKey.escape, characters: "\u{1B}")
        XCTAssertEqual(log.take(), ["escape"])
    }

    func testAnIgnoredKeyReachesTheControl() {
        let log = PressLog()
        let shown = show(Switch(log: log, takesSpace: false))
        shown.headless.userPressesKey(VirtualKey.space, characters: " ")
        XCTAssertEqual(log.take(), ["space"])
        shown.host.update()
        XCTAssertEqual(shown.host.layoutTexts, ["on"])
    }

    func testNothingRunsWithoutFocus() {
        let log = PressLog()
        let shown = show(Switch(log: log, focuses: false))
        shown.headless.userPressesKey(VirtualKey.space, characters: " ")
        shown.window.sendEvent(event(" ", keyCode: 49, in: shown.window))
        XCTAssertEqual(log.take(), [])
    }

    func testAFocusedControlInAPopover() {
        struct Presenter: View {
            let log: PressLog
            @State private var isShown = true
            var body: some View {
                Text("Anchor")
                    .popover(isPresented: $isShown) { Switch(log: log) }
                    .onKeyPress { _ in
                        log.entries.append("under")
                        return .handled
                    }
            }
        }
        let log = PressLog()
        let shown = show(Presenter(log: log))
        XCTAssertEqual(shown.headless.popovers.count, 1)
        shown.headless.userPressesKey(VirtualKey.space, characters: " ")
        XCTAssertEqual(log.take(), ["space"])
    }

    /// A button's keyboard shortcut, and a menu's, come before the actions.
    func testShortcutsComeFirst() {
        struct Shortcuts: View {
            let log: PressLog
            var body: some View {
                Search(log: log)
                Button("Go") { log.entries.append("button") }.keyboardShortcut("g")
            }
        }
        let log = PressLog()
        let shown = show(Shortcuts(log: log))
        shown.headless.userPressesKey(VirtualKey.letter("g"), characters: "g", modifiers: .control)
        XCTAssertEqual(log.take(), ["button", "around"], "the button has the press, and the action its release")

        let menu = NSMenu(title: "File"), item = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        item.submenu = menu
        menu.autoenablesItems = false
        menu.addItem(withTitle: "Save", action: nil, keyEquivalent: "s")
        let main = NSMenu(title: "Main")
        main.addItem(item)
        NSApplication.shared.mainMenu = main
        defer { NSApplication.shared.mainMenu = nil }
        log.presses = []
        shown.headless.userPressesKey(VirtualKey.letter("s"), characters: "s", modifiers: .control)
        XCTAssertEqual(log.presses.map(\.phase.rawValue), [KeyPress.Phases.up.rawValue])
        shown.headless.userPressesKey(VirtualKey.letter("d"), characters: "d", modifiers: .control)
        XCTAssertEqual(log.presses.count, 3)
    }
}
