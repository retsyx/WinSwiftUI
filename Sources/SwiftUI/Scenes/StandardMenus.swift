import Foundation
import FoundationCompat
import WSUAppKit
import WSUPlatform

// The menus of a window's bar, as Windows arranges them, and the items the
// runtime puts in the standard groups.
//
// The bar is File, Edit, View, then the app's `CommandMenu`s in the order
// they are declared, then Window and Help. Each standard group has a home:
//
//   File    newItem, saveItem, importExport, printItem, (systemServices,
//           appVisibility), appSettings, appTermination
//   Edit    undoRedo, pasteboard, textEditing, textFormatting
//   View    toolbar, sidebar
//   Window  windowSize, windowArrangement, windowList, singleWindowList
//   Help    help, appInfo
//
// `CommandGroup(before:)`, `(after:)` and `(replacing:)` act on a group in
// its home. A group, with what is placed before and after it, is one section
// of its menu; sections are set apart by separators, and an empty section
// leaves none. A menu with no items is left out of the bar.
//
// `systemServices` and `appVisibility` have no home on Windows, which has no
// Services menu and no Hide. Their groups are put at the end of the File
// menu's own groups, before `appSettings`, and are empty unless an app places
// commands around them, so that nothing an app adds is lost.
//
// Where Apple's documentation is silent about how commands compose:
//
// - Commands placed before a group, and those placed after it, are each kept
//   in the order they are declared, the first declared nearest the start of
//   the menu. They join the group's section: no separator is put between
//   them and the group.
// - A group replaced twice shows the later replacement: a replacement
//   replaces the group's existing children, which the earlier one had become.
// - Commands placed before or after a group that is replaced stay around the
//   replacement, whichever was declared first.
// - Two `CommandMenu`s with one name are two menus.
// - The commands of every `commands` modifier of the scene count, in the
//   order the modifiers were applied, the innermost first.

/// The window a menu bar belongs to, for the actions of the standard items.
@MainActor
internal struct _MenuBarContext {
    weak var window: NSWindow?
    weak var runtime: _AppRuntime?
    /// The window's scene, by its index among the runtime's scenes.
    var sceneIndex: Int
    var sceneKind: _WindowSceneDescription.Kind
    /// Whether the app has a `Settings` scene.
    var hasSettings: Bool
}

/// A window's commands, gathered from their nodes in the order they are
/// declared.
@MainActor
internal struct _CollectedCommands {
    /// What the commands place at one standard group.
    struct Group {
        var before: [_ViewNode] = []
        /// The content that replaces the group's own, if any.
        var replacement: _ViewNode?
        var after: [_ViewNode] = []
    }

    private var groups: [String: Group] = [:]
    /// The app's menus, in order.
    private(set) var menus: [(title: String, content: _ViewNode?)] = []

    init(root: _ViewNode) {
        collect(root)
    }

    private mutating func collect(_ node: _ViewNode) {
        if let group = node as? any _CommandGroupSource {
            guard let content = group.content else { return }
            var entry = groups[group.placement._name] ?? Group()
            switch group.relation {
            case .before: entry.before.append(content)
            case .after: entry.after.append(content)
            case .replacing: entry.replacement = content
            }
            groups[group.placement._name] = entry
        } else if let menu = node as? any _CommandMenuSource {
            menus.append((menu.title, menu.content))
        } else {
            for child in node.children { collect(child) }
        }
    }

    func group(_ placement: CommandGroupPlacement) -> Group {
        groups[placement._name] ?? Group()
    }
}

/// One menu of the bar: where it is kept, its title, and how its items are built.
internal struct _MenuSpec {
    /// Identifies the menu from one build of the bar to the next.
    var key: String
    var title: String
    var build: @MainActor (inout _MenuBuilder, _CollectedCommands, _MenuBarContext) -> Void
}

/// The standard menus.
internal enum _StandardMenu {
    case file, edit, view, window, help

    var title: String {
        switch self {
        case .file: return "File"
        case .edit: return "Edit"
        case .view: return "View"
        case .window: return "Window"
        case .help: return "Help"
        }
    }

    /// The groups whose home the menu is, in order.
    var groups: [CommandGroupPlacement] {
        switch self {
        case .file:
            return [.newItem, .saveItem, .importExport, .printItem, .systemServices, .appVisibility, .appSettings,
                    .appTermination]
        case .edit: return [.undoRedo, .pasteboard, .textEditing, .textFormatting]
        case .view: return [.toolbar, .sidebar]
        case .window: return [.windowSize, .windowArrangement, .windowList, .singleWindowList]
        case .help: return [.help, .appInfo]
        }
    }

    var spec: _MenuSpec {
        let groups = groups
        return _MenuSpec(key: title, title: title) { builder, commands, context in
            for placement in groups {
                builder.separator()
                let group = commands.group(placement)
                for node in group.before { builder.add(node) }
                if let replacement = group.replacement {
                    builder.add(replacement)
                } else {
                    builder.addStandardItems(of: placement, context: context)
                }
                for node in group.after { builder.add(node) }
                builder.separator()
            }
        }
    }
}

/// The menus of a bar, in order, whether or not they have items.
@MainActor
internal func _menuBarLayout(_ commands: _CollectedCommands) -> [_MenuSpec] {
    var specs = [_StandardMenu.file.spec, _StandardMenu.edit.spec, _StandardMenu.view.spec]
    for (index, menu) in commands.menus.enumerated() {
        let content = menu.content
        specs.append(_MenuSpec(key: "CommandMenu \(index)", title: menu.title) { builder, _, _ in
            if let content { builder.add(content) }
        })
    }
    specs += [_StandardMenu.window.spec, _StandardMenu.help.spec]
    return specs
}

/// A command shortcut, as the platform's.
private func _standardShortcut(_ key: Character, modifiers: EventModifiers = .command) -> KeyShortcut? {
    _platformShortcut(KeyboardShortcut(KeyEquivalent(key), modifiers: modifiers))
}

/// The application's name, as an About item shows it.
private var _applicationName: String {
    let info = Bundle.main
    return info.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? info.object(forInfoDictionaryKey: "CFBundleName") as? String
        ?? ProcessInfo.processInfo.processName
}

extension _MenuBuilder {
    /// Adds the items the runtime puts in a standard group that no command
    /// replaces.
    mutating func addStandardItems(of placement: CommandGroupPlacement, context: _MenuBarContext) {
        switch placement._name {
        case CommandGroupPlacement.newItem._name:
            // Another window of the window's scene, for a scene of many windows.
            guard context.sceneKind == .windowGroup else { return }
            item(title: "New Window", isEnabled: true, shortcut: _standardShortcut("n")) {
                context.runtime?.openWindow(ofSceneAt: context.sceneIndex, value: nil)
            }
        case CommandGroupPlacement.saveItem._name:
            item(title: "Close", isEnabled: context.window?.styleMask.contains(.closable) ?? false,
                 shortcut: _standardShortcut("w")) {
                context.window?.performClose(nil)
            }
        case CommandGroupPlacement.appSettings._name:
            guard context.hasSettings else { return }
            item(title: "Settings\u{2026}", isEnabled: true, shortcut: _standardShortcut(",")) {
                context.runtime?.openSettings()
            }
        case CommandGroupPlacement.appTermination._name:
            item(title: "Exit", isEnabled: true) {
                NSApplication.shared.terminate(nil)
            }
        case CommandGroupPlacement.undoRedo._name:
            standardAction("Undo", "undo:", shortcut: _standardShortcut("z"))
            standardAction("Redo", "redo:", shortcut: _standardShortcut("y"))
        case CommandGroupPlacement.pasteboard._name:
            standardAction("Cut", "cut:", shortcut: _standardShortcut("x"))
            standardAction("Copy", "copy:", shortcut: _standardShortcut("c"))
            standardAction("Paste", "paste:", shortcut: _standardShortcut("v"))
            // Delete and Select All have no shortcut: the menu bar sees a key
            // before the focused control does, and Delete and Ctrl+A would be
            // taken from a text field that edits natively and is no
            // responder. Select All is always enabled, because every
            // responder answers `selectAll:` in this AppKit.
            standardAction("Delete", "delete:", shortcut: nil)
            standardAction("Select All", "selectAll:", shortcut: nil)
        case CommandGroupPlacement.windowSize._name:
            let style = context.window?.styleMask ?? []
            item(title: "Minimize", isEnabled: style.contains(.miniaturizable)) {
                context.window?.performMiniaturize(nil)
            }
            item(title: "Zoom", isEnabled: style.contains(.resizable)) {
                context.window?.performZoom(nil)
            }
        case CommandGroupPlacement.windowList._name:
            addWindowList(current: context.window)
        case CommandGroupPlacement.appInfo._name:
            item(title: "About \(_applicationName)", isEnabled: true) {
                NSApplication.shared.orderFrontStandardAboutPanel(nil)
            }
        default:
            break
        }
    }

    /// An item that sends one of AppKit's standard actions to the first
    /// responder. As AppKit validates a menu item with no target, it is
    /// enabled while something along the responder chain answers the action
    /// and its validation agrees (Copy needs a selection; Undo and Redo need
    /// something to undo or redo), and takes the title validation gives it
    /// ("Undo Typing").
    private mutating func standardAction(_ title: String, _ name: String, shortcut: KeyShortcut?) {
        let action = Selector(name)
        let validated = NSMenu._validateFirstResponderItem(title: title, action: action)
        item(title: validated.title, isEnabled: validated.isEnabled, shortcut: shortcut) {
            NSApplication.shared.sendAction(action, to: nil, from: nil)
        }
    }

    /// The application's windows that the Window menu lists, the current one
    /// checked; choosing one brings it forward. Panels, and windows excluded
    /// from the Windows menu or that cannot become main, are not listed.
    private mutating func addWindowList(current: NSWindow?) {
        for window in NSApplication.shared.windows {
            guard !window.isExcludedFromWindowsMenu, !(window is NSPanel),
                  window.isVisible || window.isMiniaturized,
                  window.styleMask.contains(.titled) || window.styleMask.contains(.resizable) else { continue }
            let title = window.title.isEmpty ? "Untitled" : window.title
            item(title: title, isEnabled: true, state: window === current ? .on : .off) { [weak window] in
                window?.makeKeyAndOrderFront(nil)
            }
        }
    }
}
