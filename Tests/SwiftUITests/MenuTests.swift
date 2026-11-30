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

/// The items of a menu as short strings: separators as "---", disabled
/// items with "(off)", checked ones with "(on)", submenus with their items.
@MainActor
private func outline(_ menu: any PlatformMenu) -> [String] {
    menu.items.map { item in
        if item.isSeparator { return "---" }
        var text = item.title
        if !item.isEnabled { text += " (off)" }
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
            "Copy", "Delete (off)", "---", "Grid", "More [Deep]", "Mode [One (on), Two]", "---",
            "Inline (off)", "S (on)", "L", "---", "Note (off)",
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
            "Copy", "Delete (off)", "---", "Grid (on)", "More [Deep]", "Mode [One, Two (on)]", "---",
            "Inline (off)", "S", "L (on)", "---", "Note (off)",
        ])
    }

    func testTheItemsAreRebuiltWhenTheMenuOpens() throws {
        let (stage, log, title, _, _) = showMenu()
        let button = try stage.control(.button)
        let menu = try XCTUnwrap(button.menu as? HeadlessMenu)
        title.binding?.wrappedValue = "Duplicate"
        stage.update()
        XCTAssertEqual(menu.items.first?.title, "Copy", "nothing is built until the menu opens")
        menu.userOpens()
        XCTAssertEqual(menu.items.first?.title, "Duplicate")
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
}
