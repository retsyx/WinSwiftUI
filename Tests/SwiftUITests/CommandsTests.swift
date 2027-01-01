import Foundation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// Each window's menu bar, built from its scene's commands, on the headless
// platform. The apps are declared here as SceneRuntimeTests declares its own.

private struct SelectionKey: FocusedValueKey {
    typealias Value = String
}

extension FocusedValues {
    fileprivate var commandsTestSelection: String? {
        get { self[SelectionKey.self] }
        set { self[SelectionKey.self] = newValue }
    }
}

private final class CommandsModel: ObservableObject {
    @Published var recent: [String] = []
    @Published var showsTools = false
    var log: [String] = []

    func take() -> [String] {
        defer { log = [] }
        return log
    }
}

/// An object a document window publishes for its scene.
private final class Flag: ObservableObject {
    @Published var isOn = false
}

/// The selection state and the flag of each document window, by the
/// window's name.
private final class Selections {
    var bindings: [String: Binding<String?>] = [:]
    var flags: [String: Flag] = [:]

    func set(_ selection: String?, in window: String) {
        bindings[window]?.wrappedValue = selection
    }
}

private var model = CommandsModel()
private let selections = Selections()

/// A document window: it publishes its selection and its flag for the scene.
private struct DocumentView: View {
    @Binding var name: String?
    @State private var selection: String?
    @StateObject private var flag = Flag()

    var body: some View {
        selections.bindings[name ?? "untitled"] = $selection
        selections.flags[name ?? "untitled"] = flag
        return Text(name ?? "untitled")
            .focusedSceneValue(\.commandsTestSelection, selection)
            .focusedSceneObject(flag)
    }
}

private struct DocumentCommands: Commands {
    @ObservedObject var model: CommandsModel
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.commandsTestSelection) private var selection: String?
    @FocusedObject private var flag: Flag?

    var body: some Commands {
        CommandMenu("Items") {
            Button("Use Selection") { model.log.append("use \(selection ?? "nil")") }
                .keyboardShortcut("u")
                .disabled(selection == nil)
            Button("Open Inspector") { openWindow(id: "inspector") }
            Menu("Recent") {
                ForEach(model.recent, id: \.self) { name in
                    Button(name) { model.log.append("open \(name)") }
                }
            }
            Divider()
            Toggle("Flag", isOn: Binding(get: { flag?.isOn ?? false }, set: { flag?.isOn = $0 }))
                .disabled(flag == nil)
        }
        if model.showsTools {
            CommandMenu("Tools") { Button("Hammer") {} }
        }
        if model.showsTools {
            EmptyCommands()
        } else {
            CommandGroup(before: .help) { Button("Tips") {} }
        }
    }
}

private struct DocumentsApp: App {
    var body: some Scene {
        WindowGroup("Documents", id: "document", for: String.self) { $name in
            DocumentView(name: $name)
        }
        .commands { DocumentCommands(model: model) }
        Window("Inspector", id: "inspector") { Text("inspector") }
        Settings { Text("settings") }
    }
}

/// A recent list in a submenu, and a submenu of a submenu after it.
private struct LibraryCommands: Commands {
    @ObservedObject var model: CommandsModel

    var body: some Commands {
        CommandMenu("Library") {
            Menu("Open Recent") {
                ForEach(model.recent, id: \.self) { name in
                    Button(name) { model.log.append("open \(name)") }
                }
                Divider()
                Button("Clear Menu") { model.recent = [] }
            }
            Menu("More") {
                Menu("Deeper") { Button("Deep") { model.log.append("deep") } }
            }
        }
    }
}

private struct LibraryApp: App {
    var body: some Scene {
        WindowGroup("Library") { Text("library") }
            .commands { LibraryCommands(model: model) }
    }
}

private struct PlainApp: App {
    var body: some Scene {
        WindowGroup { Text("plain") }
    }
}

private struct GroupsCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .saveItem) { Button("Save") {} }
        CommandGroup(before: .saveItem) { Button("Before Save") {} }
        CommandGroup(after: .saveItem) { Button("After Save") {} }
        CommandGroup(after: .newItem) { Button("After New 1") {} }
        CommandGroup(after: .newItem) { Button("After New 2") {} }
        CommandGroup(replacing: .help) { Button("First Help") {} }
        CommandGroup(replacing: .help) { Button("Second Help") {} }
        CommandMenu("Tools") { Button("Run") {} }
        CommandGroup(after: .appVisibility) { Button("Hide Nothing") {} }
        CommandGroup(replacing: .toolbar) { Button("Show Toolbar") {} }
        CommandMenu("More") { Button("Again") {} }
        CommandGroup(replacing: .undoRedo) {}
    }
}

private struct GroupsApp: App {
    var body: some Scene {
        WindowGroup("Groups") { Text("groups") }
            .commands { GroupsCommands() }
            .commands {
                CommandGroup(replacing: .appTermination) { Button("Quit Now") {} }
                EmptyCommands()
            }
    }
}

/// The focus state of the focus app's window.
private final class FocusCapture {
    var binding: FocusState<Int?>.Binding?
}

private let focusCapture = FocusCapture()

/// Two views that each publish a value while they have focus.
private struct FocusContent: View {
    @FocusState private var focused: Int?

    var body: some View {
        focusCapture.binding = $focused
        return VStack {
            Text("one").focused($focused, equals: 1).focusedValue(\.commandsTestSelection, "one")
            Text("two").focused($focused, equals: 2).focusedValue(\.commandsTestSelection, "two")
        }
    }
}

private struct FocusCommands: Commands {
    @FocusedValue(\.commandsTestSelection) private var selection: String?

    var body: some Commands {
        CommandMenu("Focus") {
            Button("Selected: \(selection ?? "none")") {}
        }
    }
}

private struct FocusApp: App {
    var body: some Scene {
        WindowGroup("Focus") { FocusContent() }
            .commands { FocusCommands() }
    }
}

/// The items of a menu as short strings: separators as "---", disabled items
/// with "(off)", checked ones with "(on)", submenus with their items.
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

/// The item titled `title` in the menu or its submenus.
@MainActor
private func item(_ title: String, in menu: any PlatformMenu) -> MenuItem? {
    for entry in menu.items {
        if entry.title == title, !entry.isSeparator { return entry }
        if let submenu = entry.submenu, let found = item(title, in: submenu) { return found }
    }
    return nil
}

@MainActor
final class CommandsTests: XCTestCase {
    private func install() -> HeadlessPlatform {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        model = CommandsModel()
        selections.bindings = [:]
        return platform
    }

    /// The app's runtime, launched as `main()` launches it but without
    /// entering the loop, with its windows settled.
    private func launch<A: App>(_ app: A, _ platform: HeadlessPlatform) -> _AppRuntime {
        let runtime = _AppRuntime(app)
        runtime.start()
        platform.launch(delegate: NSApplication.shared._platformDelegate)
        NSApplication.shared.finishLaunching()
        settle(runtime, platform)
        return runtime
    }

    /// Runs the display pass of every window and the work posted meanwhile,
    /// such as the commands' updates, as the loop would.
    private func settle(_ runtime: _AppRuntime, _ platform: HeadlessPlatform) {
        for _ in 0..<3 {
            for window in runtime.windows { window.window.contentView?.layoutSubtreeIfNeeded() }
            platform.runPostedWork()
        }
    }

    private func bar(of window: _SceneWindow) throws -> HeadlessMenu {
        let bar = try XCTUnwrap(window.window._menuBar as? HeadlessMenu)
        XCTAssertTrue((window.window._platformWindow as? HeadlessWindow)?.menuBar === bar,
                      "the bar is the platform window's")
        return bar
    }

    private func menu(_ title: String, of window: _SceneWindow) throws -> HeadlessMenu {
        let bar = try bar(of: window)
        let found = bar.items.first { $0.title == title }?.submenu as? HeadlessMenu
        return try XCTUnwrap(found, "no menu \(title) in \(bar.describe())")
    }

    private func tag(_ title: String, in menu: any PlatformMenu) throws -> UInt64 {
        try XCTUnwrap(item(title, in: menu), "no item \(title)").tag
    }

    private func headlessWindow(_ window: _SceneWindow) throws -> HeadlessWindow {
        try XCTUnwrap(window.window._platformWindow as? HeadlessWindow)
    }

    private var processName: String { ProcessInfo.processInfo.processName }

    // MARK: The standard menus

    func testAnAppWithNoCommandsHasTheStandardMenus() throws {
        let platform = install()
        let runtime = launch(PlainApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        let bar = try bar(of: window)
        XCTAssertEqual(bar.items.map(\.title), ["File", "Edit", "Window", "Help"], "the View menu is empty and left out")
        XCTAssertEqual(outline(try menu("File", of: window)), ["New Window", "---", "Close", "---", "Exit"],
                       "no Settings item without a Settings scene")
        XCTAssertEqual(outline(try menu("Edit", of: window)), [
            "Undo (off)", "Redo (off)", "---", "Cut (off)", "Copy (off)", "Paste (off)", "Delete (off)", "Select All",
        ])
        XCTAssertEqual(outline(try menu("Window", of: window)), ["Minimize", "Zoom", "---", "\(processName) (on)"])
        XCTAssertEqual(outline(try menu("Help", of: window)), ["About \(processName)"])

        let file = try menu("File", of: window)
        XCTAssertEqual(item("New Window", in: file)?.shortcut, KeyShortcut(virtualKey: 0x4E, modifiers: [.control]))
        XCTAssertEqual(item("Close", in: file)?.shortcut, KeyShortcut(virtualKey: 0x57, modifiers: [.control]))
        let edit = try menu("Edit", of: window)
        XCTAssertEqual(item("Copy", in: edit)?.shortcut, KeyShortcut(virtualKey: 0x43, modifiers: [.control]))
        XCTAssertEqual(item("Redo", in: edit)?.shortcut, KeyShortcut(virtualKey: 0x59, modifiers: [.control]))
        // No two items of the bar share a tag.
        var tags: [UInt64] = []
        func collect(_ menu: any PlatformMenu) {
            for item in menu.items where !item.isSeparator {
                tags.append(item.tag)
                if let submenu = item.submenu { collect(submenu) }
            }
        }
        for entry in bar.items { if let submenu = entry.submenu { collect(submenu) } }
        XCTAssertEqual(Set(tags).count, tags.count)
    }

    func testCommandGroupsReplaceAndJoinTheStandardGroups() throws {
        let platform = install()
        let runtime = launch(GroupsApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        let bar = try bar(of: window)
        XCTAssertEqual(bar.items.map(\.title), ["File", "Edit", "View", "Tools", "More", "Window", "Help"],
                       "the app's menus come between View and Window, in order")
        XCTAssertEqual(outline(try menu("File", of: window)), [
            "New Window", "After New 1", "After New 2", "---",
            "Before Save", "Save", "After Save", "---",
            "Hide Nothing", "---",
            "Quit Now",
        ])
        XCTAssertEqual(outline(try menu("Edit", of: window)).first, "Cut (off)",
                       "a group replaced with nothing leaves nothing, and no separator")
        XCTAssertEqual(outline(try menu("View", of: window)), ["Show Toolbar"])
        XCTAssertEqual(outline(try menu("Tools", of: window)), ["Run"])
        XCTAssertEqual(outline(try menu("Help", of: window)), ["Second Help", "---", "About \(processName)"],
                       "a group replaced twice shows the later replacement")
    }

    func testTheDefaultItemsAct() throws {
        let platform = install()
        let runtime = launch(DocumentsApp(), platform)
        let first = try XCTUnwrap(runtime.windows.first)
        XCTAssertEqual(outline(try menu("File", of: first)), [
            "New Window", "---", "Close", "---", "Settings\u{2026}", "---", "Exit",
        ])
        let file = try menu("File", of: first)
        XCTAssertEqual(item("Settings\u{2026}", in: file)?.shortcut, KeyShortcut(virtualKey: 0xBC, modifiers: [.control]))

        // New Window opens another window of the scene.
        XCTAssertTrue(file.userChooses(tag: try tag("New Window", in: file)))
        XCTAssertEqual(runtime.windows.count, 2)
        settle(runtime, platform)
        let second = runtime.windows[1]
        XCTAssertTrue(NSApplication.shared.keyWindow === second.window)

        // The window list: the app's windows, this one checked; choosing
        // another brings it forward.
        let windowMenu = try menu("Window", of: second)
        windowMenu.userOpens()
        XCTAssertEqual(outline(windowMenu), ["Minimize", "Zoom", "---", "Documents", "Documents (on)"])
        let firstItem = try XCTUnwrap(windowMenu.items.first { $0.title == "Documents" && $0.state == .off })
        XCTAssertTrue(windowMenu.userChooses(tag: firstItem.tag))
        XCTAssertTrue(NSApplication.shared.keyWindow === first.window)

        // Minimize and Zoom act on the window.
        let secondWindow = try headlessWindow(second)
        let secondWindowMenu = try menu("Window", of: second)
        secondWindowMenu.userChooses(tag: try tag("Zoom", in: secondWindowMenu))
        XCTAssertTrue(secondWindow.isMaximized)
        secondWindowMenu.userChooses(tag: try tag("Minimize", in: secondWindowMenu))
        XCTAssertTrue(secondWindow.isMinimized)

        // Close closes the window it is in.
        let secondFile = try menu("File", of: second)
        XCTAssertTrue(secondFile.userChooses(tag: try tag("Close", in: secondFile)))
        XCTAssertEqual(runtime.windows.count, 1)
        XCTAssertTrue(runtime.windows.first === first)

        // Settings… opens the settings window, which has no menu bar.
        file.userChooses(tag: try tag("Settings\u{2026}", in: file))
        XCTAssertEqual(runtime.windows.count, 2)
        let settings = runtime.windows[1]
        XCTAssertEqual(settings.window.title, "Settings")
        XCTAssertNil(settings.commands, "a settings window has no commands of its own")
        XCTAssertNil(settings.window._menuBar)
        XCTAssertNil(try headlessWindow(settings).menuBar, "nor does its platform window show a bar")

        // Exit asks the application to terminate.
        XCTAssertFalse(platform.isTerminated)
        file.userChooses(tag: try tag("Exit", in: file))
        XCTAssertTrue(platform.isTerminated)
    }

    // MARK: An app's commands

    func testCustomCommandsFollowTheWindowsFocusedValuesAndTheirModel() throws {
        let platform = install()
        let runtime = launch(DocumentsApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        let bar = try bar(of: window)
        XCTAssertEqual(bar.items.map(\.title), ["File", "Edit", "Items", "Window", "Help"])
        let items = try menu("Items", of: window)
        XCTAssertEqual(outline(items), ["Use Selection (off)", "Open Inspector", "Recent []", "---", "Flag"])
        XCTAssertEqual(item("Use Selection", in: items)?.shortcut, KeyShortcut(virtualKey: 0x55, modifiers: [.control]))
        XCTAssertFalse(bar.userChooses(tag: try tag("Use Selection", in: items)), "a disabled item cannot be chosen")

        // The item follows the focused value the window's content publishes.
        selections.set("a", in: "untitled")
        settle(runtime, platform)
        XCTAssertEqual(outline(items), ["Use Selection", "Open Inspector", "Recent []", "---", "Flag"])
        XCTAssertTrue(bar.userChooses(tag: try tag("Use Selection", in: items)))
        XCTAssertEqual(model.take(), ["use a"])

        // A submenu filled by `ForEach` follows the observed model.
        model.recent = ["one", "two"]
        settle(runtime, platform)
        XCTAssertEqual(outline(items), ["Use Selection", "Open Inspector", "Recent [one, two]", "---", "Flag"])
        XCTAssertTrue(bar.userChooses(tag: try tag("two", in: items)))
        XCTAssertEqual(model.take(), ["open two"])

        // A toggle bound to the focused object sets it, and shows a change
        // the window makes to it.
        let flag = try XCTUnwrap(selections.flags["untitled"])
        XCTAssertTrue(bar.userChooses(tag: try tag("Flag", in: items)))
        XCTAssertTrue(flag.isOn)
        settle(runtime, platform)
        XCTAssertEqual(outline(items).last, "Flag (on)")
        flag.isOn = false
        settle(runtime, platform)
        XCTAssertEqual(outline(items).last, "Flag", "the commands observe the focused object")

        // Optional and conditional commands: a menu comes and goes, and so
        // does an item of the Help menu.
        XCTAssertEqual(outline(try menu("Help", of: window)), ["Tips", "---", "About \(processName)"])
        model.showsTools = true
        settle(runtime, platform)
        XCTAssertEqual(bar.items.map(\.title), ["File", "Edit", "Items", "Tools", "Window", "Help"])
        XCTAssertEqual(outline(try menu("Help", of: window)), ["About \(processName)"])
        model.showsTools = false
        settle(runtime, platform)
        XCTAssertEqual(bar.items.map(\.title), ["File", "Edit", "Items", "Window", "Help"])
        XCTAssertEqual(outline(try menu("Help", of: window)), ["Tips", "---", "About \(processName)"])

        // `openWindow` from a command opens a window.
        XCTAssertTrue(bar.userChooses(tag: try tag("Open Inspector", in: items)))
        XCTAssertEqual(runtime.windows.count, 2)
        XCTAssertEqual(runtime.windows[1].window.title, "Inspector")
        let inspectorFile = try menu("File", of: runtime.windows[1])
        XCTAssertEqual(outline(inspectorFile).first, "Close", "a window scene opens no new windows")
    }

    func testAMenuBuiltAgainKeepsItsSubmenusWhileTheyAreOpen() throws {
        let platform = install()
        model.recent = ["one", "two"]
        let runtime = launch(LibraryApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        let bar = try bar(of: window)
        let library = try menu("Library", of: window)
        func submenu(_ title: String, in menu: any PlatformMenu) throws -> HeadlessMenu {
            try XCTUnwrap(item(title, in: menu)?.submenu as? HeadlessMenu, "no submenu \(title)")
        }
        let recent = try submenu("Open Recent", in: library)
        let more = try submenu("More", in: library)
        let deeper = try submenu("Deeper", in: more)

        // Opening the menu builds it again; the user then opens the submenu.
        library.userOpens()
        recent.userOpens()
        XCTAssertTrue(try submenu("Open Recent", in: library) === recent, "opening the menu keeps its submenus")

        // The commands are evaluated again while the submenu is open, with an
        // item added to the list: the submenus are the same menus, given their
        // new items, though the tags after the list have moved.
        model.recent = ["three", "one", "two"]
        settle(runtime, platform)
        XCTAssertTrue(try submenu("Open Recent", in: library) === recent)
        XCTAssertTrue(try submenu("More", in: library) === more)
        XCTAssertTrue(try submenu("Deeper", in: more) === deeper)
        XCTAssertEqual(outline(recent), ["three", "one", "two", "---", "Clear Menu"])
        XCTAssertTrue(recent.isOpen)

        // Choosing in them runs the actions built last.
        XCTAssertTrue(bar.userChooses(tag: try tag("one", in: library)))
        XCTAssertEqual(model.take(), ["open one"])
        XCTAssertTrue(bar.userChooses(tag: try tag("Deep", in: library)))
        XCTAssertEqual(model.take(), ["deep"])
    }

    func testEachWindowsBarFollowsItsOwnWindowsFocusedValue() throws {
        let platform = install()
        let runtime = launch(DocumentsApp(), platform)
        runtime.open(id: "document", value: "second")
        settle(runtime, platform)
        XCTAssertEqual(runtime.windows.count, 2)
        let first = runtime.windows[0], second = runtime.windows[1]
        XCTAssertFalse(try bar(of: first) === bar(of: second), "each window has a bar of its own")

        selections.set("b", in: "second")
        settle(runtime, platform)
        XCTAssertEqual(outline(try menu("Items", of: first)).first, "Use Selection (off)")
        XCTAssertEqual(outline(try menu("Items", of: second)).first, "Use Selection")

        let items = try menu("Items", of: second)
        items.userChooses(tag: try tag("Use Selection", in: items))
        XCTAssertEqual(model.take(), ["use b"], "the command reads its own window's value")

        selections.set("a", in: "untitled")
        selections.set(nil, in: "second")
        settle(runtime, platform)
        XCTAssertEqual(outline(try menu("Items", of: first)).first, "Use Selection")
        XCTAssertEqual(outline(try menu("Items", of: second)).first, "Use Selection (off)")
    }

    func testCommandsReadTheValuesOfTheFocusedView() throws {
        let platform = install()
        let runtime = launch(FocusApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        let focus = try menu("Focus", of: window)
        XCTAssertEqual(outline(focus), ["Selected: none"])
        let binding = try XCTUnwrap(focusCapture.binding)

        binding.wrappedValue = 1
        settle(runtime, platform)
        XCTAssertEqual(outline(focus), ["Selected: one"])
        binding.wrappedValue = 2
        settle(runtime, platform)
        XCTAssertEqual(outline(focus), ["Selected: two"])
        binding.wrappedValue = nil
        settle(runtime, platform)
        XCTAssertEqual(outline(focus), ["Selected: none"])
    }

    func testAShortcutPerformsAnEnabledItemThroughTheWindowsKeys() throws {
        let platform = install()
        let runtime = launch(DocumentsApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        let keys = try headlessWindow(window)
        XCTAssertFalse(keys.userPressesKey(0x55, characters: "u", modifiers: [.control]), "the item is disabled")
        XCTAssertEqual(model.take(), [])

        selections.set("a", in: "untitled")
        settle(runtime, platform)
        XCTAssertTrue(keys.userPressesKey(0x55, characters: "u", modifiers: [.control]))
        XCTAssertEqual(model.take(), ["use a"])

        // Without Control it is no shortcut.
        XCTAssertFalse(keys.userPressesKey(0x55, characters: "u", modifiers: []))
        XCTAssertEqual(model.take(), [])
    }

    func testClosingAWindowReleasesItsCommandsHost() throws {
        let platform = install()
        let runtime = launch(DocumentsApp(), platform)
        let window = try XCTUnwrap(runtime.windows.first)
        weak let commands = window.commands
        weak let host = window.commands?.host
        XCTAssertNotNil(host)
        let bar = try bar(of: window)
        let platformWindow = try headlessWindow(window)

        window.window.close()
        platform.runPostedWork()
        XCTAssertNil(commands)
        XCTAssertNil(host)
        XCTAssertNil(window.window._menuBar)
        XCTAssertTrue(bar.items.isEmpty)
        XCTAssertFalse(platformWindow.menuBar === bar)

        // The model no longer reaches the commands of the closed window.
        model.recent = ["late"]
        platform.runPostedWork()
    }
}
