import Foundation
import WSUPlatform
import XCTest

@testable import WSUSwiftUI

// Menus and context menus, built from their content's nodes when they are
// about to open, against the headless platform.

private struct MenuHost: View {
    @State private var grid = false
    @State private var mode = 1
    @State private var title = "Copy"
    let log: DataFlowLog
    let titleCapture: ControlCapture<String>
    let modeCapture: ControlCapture<Int>
    let gridCapture: ControlCapture<Bool>

    var body: some View {
        titleCapture.binding = $title
        modeCapture.binding = $mode
        gridCapture.binding = $grid
        return Menu("Actions") {
            Button(title) { log.add("copy") }.keyboardShortcut("c")
            Button("Delete", role: .destructive) { log.add("delete") }.disabled(true)
            Divider()
            Toggle("Grid", isOn: $grid)
            Menu("More") {
                Button("Deep") { log.add("deep") }.help("Goes deep")
            }
            Picker("Mode", selection: $mode) {
                Text("One").tag(1)
                Text("Two").tag(2)
            }
            Section("Inline") {
                Picker("Size", selection: $mode) {
                    Text("S").tag(1)
                    Text("L").tag(2)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Text("Note")
        }
    }
}

/// The items of a menu as short strings: separators as "---", section
/// headers as "## " and their titles, disabled items with "(off)",
/// destructive ones with "(destructive)", checked ones with "(on)",
/// submenus with their items.
@MainActor
private func outline(_ menu: any PlatformMenu) -> [String] {
    menu.items.map { item in
        if item.isSectionHeader { return "## " + item.title }
        if item.isSeparator { return "---" }
        var text = item.title
        if !item.isEnabled { text += " (off)" }
        if item.isDestructive { text += " (destructive)" }
        if item.state == .on { text += " (on)" }
        if let submenu = item.submenu { text += " [" + outline(submenu).joined(separator: ", ") + "]" }
        return text
    }
}

@MainActor
private func tag(of title: String, in menu: any PlatformMenu) -> UInt64? {
    for item in menu.items {
        if item.title == title { return item.tag }
        if let submenu = item.submenu, let found = tag(of: title, in: submenu) { return found }
    }
    return nil
}

@MainActor
final class MenuTests: XCTestCase {
    private func showMenu() -> (ControlStage, DataFlowLog, ControlCapture<String>, ControlCapture<Int>, ControlCapture<Bool>) {
        let log = DataFlowLog(), title = ControlCapture<String>(), mode = ControlCapture<Int>()
        let grid = ControlCapture<Bool>()
        let stage = controlStage(MenuHost(log: log, titleCapture: title, modeCapture: mode, gridCapture: grid))
        return (stage, log, title, mode, grid)
    }

    func testAMenuIsAButtonThatDropsTheBuiltMenu() throws {
        let (stage, _, _, _, _) = showMenu()
        // Labelled as a button is: the label on top of a stock button.
        XCTAssertEqual(stage.root.children.map(\.kindName), ["control.button", "container"])
        XCTAssertEqual(stage.texts, ["Actions"], "the content is not drawn")
        let button = try stage.control(.button)
        let menu = try XCTUnwrap(button.menu as? HeadlessMenu)

        XCTAssertTrue(button.userPresses())
        XCTAssertTrue(menu.isOpen)
        XCTAssertEqual(outline(menu), [
            "Copy", "Delete (off) (destructive)", "---", "Grid", "More [Deep]", "Mode [One (on), Two]", "---",
            "## Inline", "S (on)", "L", "---", "Note (off)",
        ])
        XCTAssertEqual(menu.items[0].shortcut, KeyShortcut(virtualKey: 0x43, modifiers: [.control]))
        XCTAssertTrue(menu.items[3].isToggle, "a toggle is a checked item")
        let deep = try XCTUnwrap(menu.items[4].submenu?.items.first)
        XCTAssertEqual(deep.tooltip, "Goes deep")
    }

    func testChoosingAnItemRunsItsAction() throws {
        let (stage, log, _, mode, grid) = showMenu()
        let button = try stage.control(.button)
        let menu = try XCTUnwrap(button.menu as? HeadlessMenu)
        button.userPresses()
        XCTAssertTrue(menu.userChooses(tag: try XCTUnwrap(tag(of: "Copy", in: menu))))
        XCTAssertFalse(menu.isOpen)

        button.userPresses()
        menu.userChooses(tag: try XCTUnwrap(tag(of: "Deep", in: menu)))
        button.userPresses()
        menu.userChooses(tag: try XCTUnwrap(tag(of: "Grid", in: menu)))
        XCTAssertEqual(grid.binding?.wrappedValue, true)
        button.userPresses()
        menu.userChooses(tag: try XCTUnwrap(tag(of: "L", in: menu)))
        XCTAssertEqual(mode.binding?.wrappedValue, 2)
        button.userPresses()
        XCTAssertFalse(menu.userChooses(tag: try XCTUnwrap(tag(of: "Delete", in: menu))), "a disabled item cannot be chosen")
        menu.userDismisses()
        XCTAssertEqual(log.take(), ["copy", "deep"])

        stage.update()
        button.userPresses()
        XCTAssertEqual(outline(menu), [
            "Copy", "Delete (off) (destructive)", "---", "Grid (on)", "More [Deep]", "Mode [One, Two (on)]", "---",
            "## Inline", "S", "L (on)", "---", "Note (off)",
        ])
    }

    func testTheItemsAreRebuiltWhenTheMenuOpens() throws {
        let (stage, log, title, _, _) = showMenu()
        let button = try stage.control(.button)
        let menu = try XCTUnwrap(button.menu as? HeadlessMenu)
        title.binding?.wrappedValue = "Duplicate"
        stage.update()
        XCTAssertEqual(menu.items.first?.title, "Copy", "nothing is built until the menu opens")
        let more = try XCTUnwrap(menu.items[4].submenu)
        let modes = try XCTUnwrap(menu.items[5].submenu)
        menu.userOpens()
        XCTAssertEqual(menu.items.first?.title, "Duplicate")
        XCTAssertTrue(menu.items[4].submenu === more && menu.items[5].submenu === modes,
                      "the submenus are kept, a picker's too")
        menu.userChooses(tag: try XCTUnwrap(tag(of: "Duplicate", in: menu)))
        XCTAssertEqual(log.take(), ["copy"])
    }

    func testAMenusItemShortcutsAreTheMenus() throws {
        let (stage, log, _, _, _) = showMenu()
        XCTAssertFalse(stage.host.performKeyShortcut(KeyEvent(virtualKey: 0x43, modifiers: [.control])),
                       "the buttons of a menu are not on screen")
        XCTAssertEqual(log.take(), [])
    }

    func testAMenuWithAPrimaryActionPerformsItAndOpensOnASecondaryClick() throws {
        let log = DataFlowLog()
        let stage = controlStage(Menu {
            Button("Other") { log.add("other") }
        } label: {
            Text("Go")
        } primaryAction: {
            log.add("primary")
        })
        let button = try stage.control(.button)
        XCTAssertNil(button.menu)
        XCTAssertTrue(button.userPresses())
        XCTAssertEqual(log.take(), ["primary"])
        let menu = try XCTUnwrap(button.contextMenu as? HeadlessMenu)
        stage.window.userClick(at: stage.centre(of: button), button: .secondary)
        XCTAssertTrue(menu.isOpen)
        XCTAssertEqual(outline(menu), ["Other"])
    }

    func testAMenuStyleSetsTheButtonsLook() throws {
        let stage = controlStage(VStack {
            Menu("a") { Button("x") {} }.menuStyle(.borderlessButton)
            Menu("b") { Button("x") {} }
            Menu("c") { Button("x") {} }.menuStyle(.button).buttonStyle(.borderedProminent)
            Menu("d") { Button("x") {} }.disabled(true)
        })
        let buttons = stage.controls(.button)
        XCTAssertEqual(buttons.map(\.prominence), [.borderless, .standard, .prominent, .standard])
        XCTAssertEqual(buttons.map(\.isEnabled), [true, true, true, false])
    }

    /// In the plain button style a menu is its label and no more: as large
    /// as the label, and at half strength while disabled. It still drops.
    func testAPlainMenuIsItsLabel() throws {
        func menu(isOff: Bool) -> some View {
            Menu { Button("x") {} } label: { Text("abc") }.menuStyle(.button).buttonStyle(.plain).disabled(isOff)
        }
        let stage = controlStage(menu(isOff: false))
        let button = try stage.control(.button)
        XCTAssertEqual(button.frame, controlRect(185, 140, 30, 20))
        XCTAssertEqual(button.prominence, .borderless)
        XCTAssertNotNil(button.menu)
        XCTAssertEqual(try stage.text("abc").parent?.opacity, 1)
        let off = controlStage(menu(isOff: true))
        XCTAssertEqual(try off.control(.button).frame, controlRect(185, 140, 30, 20))
        XCTAssertEqual(try off.text("abc").parent?.opacity, 0.5)
        XCTAssertEqual(try off.text("abc").runs.first?.color, try stage.text("abc").runs.first?.color)
        // A borderless menu is a control with the control's height.
        let borderless = controlStage(Menu("abc") { Button("x") {} }.menuStyle(.borderlessButton))
        XCTAssertEqual(try borderless.control(.button).frame.height, 32)
    }

    // MARK: Context menus

    private struct Row: View {
        @State private var canUndo = false
        let capture: ControlCapture<Bool>
        let log: DataFlowLog
        var body: some View {
            capture.binding = $canUndo
            return Text("row").contextMenu {
                Button("Rename") { log.add("rename") }
                if canUndo { Button("Undo") { log.add("undo") } }
                Divider()
                Button("Remove") { log.add("remove") }
            }
        }
    }

    func testAContextMenuIsSetOnAContainerAroundTheContent() throws {
        let capture = ControlCapture<Bool>(), log = DataFlowLog()
        let stage = controlStage(Row(capture: capture, log: log))
        XCTAssertEqual(stage.root.children.map(\.kindName), ["container"])
        let container = stage.root.children[0]
        XCTAssertEqual(container.frame, controlRect(185, 140, 30, 20))
        XCTAssertEqual(stage.texts, ["row"])
        let menu = try XCTUnwrap(container.contextMenu as? HeadlessMenu)

        capture.binding?.wrappedValue = true
        stage.update()
        stage.window.userClick(at: CGPoint(x: 200, y: 150), button: .secondary)
        XCTAssertTrue(menu.isOpen)
        XCTAssertTrue(menu.popUpElement === container)
        XCTAssertEqual(outline(menu), ["Rename", "Undo", "---", "Remove"], "built from the state when it opens")
        menu.userChooses(tag: try XCTUnwrap(tag(of: "Undo", in: menu)))
        XCTAssertEqual(log.take(), ["undo"])

        capture.binding?.wrappedValue = false
        stage.update()
        stage.window.userClick(at: CGPoint(x: 200, y: 150), button: .secondary)
        XCTAssertEqual(outline(menu), ["Rename", "---", "Remove"])
        menu.userDismisses()
    }

    func testTheMenuBuilderReadsLabelsAndTextAlone() throws {
        let stage = controlStage(Text("x").contextMenu {
            Divider()
            Label("Labelled", systemImage: "star")
            Button { } label: { Label("Button", systemImage: "star") }
            Section { Text("Only text") }
            Divider()
        })
        let menu = try XCTUnwrap(stage.root.children.first?.contextMenu as? HeadlessMenu)
        menu.userOpens()
        // Separators at the ends and in a row are dropped.
        XCTAssertEqual(outline(menu), ["Labelled (off)", "Button", "---", "Only text (off)"])
    }

    // MARK: Sections and roles

    /// As LAD's agent settings menu is built: titled sections of inline
    /// pickers and buttons, and an untitled one of notes.
    private struct SectionedMenu: View {
        @State private var agent = "a"
        @State private var model = "m1"
        let showsEmpty: Bool
        let log: DataFlowLog

        var body: some View {
            Menu("Settings") {
                Section("Agent") {
                    Picker("Agent", selection: $agent) {
                        Text("Alpha").tag("a")
                        Text("Beta").tag("b")
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                Section("Model") {
                    Picker("Model", selection: $model) {
                        Text("Choose a model").tag("").disabled(true)
                        Text("M1").tag("m1")
                    }
                    .pickerStyle(.inline).labelsHidden()
                    Button("Custom model…") { log.add("custom") }
                }
                if showsEmpty { Section("Nothing") { EmptyView() } }
                Section {
                    Text("Loading models…").disabled(true)
                } header: {
                    Label("", systemImage: "star")
                }
                Section {
                    Button("Revoke", role: .destructive) { log.add("revoke") }
                } header: {
                    Label("Access", systemImage: "lock")
                }
            }
        }
    }

    func testATitledSectionIsASectionHeaderAndADestructiveButtonIsDestructive() throws {
        let log = DataFlowLog()
        let stage = controlStage(SectionedMenu(showsEmpty: true, log: log))
        let button = try stage.control(.button)
        let menu = try XCTUnwrap(button.menu as? HeadlessMenu)
        menu.userOpens()
        XCTAssertEqual(outline(menu), [
            "## Agent", "Alpha (on)", "Beta", "---",
            "## Model", "Choose a model (off)", "M1 (on)", "Custom model…", "---",
            "Loading models… (off)", "---",
            "## Access", "Revoke (destructive)",
        ], "a header leads its section; an empty section and a header with no text show nothing")
        XCTAssertTrue(menu.items[0].isSeparator, "a header is a separator with a title, as the platform's are")
        XCTAssertEqual(menu.items[0].tag, 0)

        menu.userChooses(tag: try XCTUnwrap(tag(of: "Revoke", in: menu)))
        XCTAssertEqual(log.take(), ["revoke"])
    }

    func testAContextMenusSectionsAndRolesAreBuiltAlike() throws {
        let stage = controlStage(Text("x").contextMenu {
            Button("Open") {}
            Section("Danger") {
                Button("Delete", role: .destructive) {}
                Button("Keep", role: .cancel) {}
            }
        })
        let menu = try XCTUnwrap(stage.root.children.first?.contextMenu as? HeadlessMenu)
        menu.userOpens()
        XCTAssertEqual(outline(menu), ["Open", "---", "## Danger", "Delete (destructive)", "Keep"])
    }
}
