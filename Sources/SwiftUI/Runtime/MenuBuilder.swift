import Foundation
import WSUPlatform

// Menus. One builder turns a view tree into the platform's menu items and a
// table of the items' actions by tag; `Menu` and `contextMenu` show what it
// builds, and the scene layer builds each window's menu bar with it as well
// (Scenes/CommandsRuntime.swift), so it knows nothing of where its menu is
// shown.
//
// A menu's content is built as nodes, like any other view, under the
// menu-content flag (`EnvironmentValues._isMenuContent`), so that `ForEach`,
// conditionals, state and the environment work in it as anywhere else. The
// nodes are never laid out and never committed: the node that holds them
// leaves them out of its layout items and its drawing children. Controls
// under the flag make no elements; the builder reads them:
//
// - `Button` is an item, with its shortcut, enabled as the button is, and
//   drawn as destructive for the destructive role;
// - `Toggle` is a checked item;
// - `Picker` is its options as checked items: in a submenu titled by its
//   label for the menu style (macOS's default in a menu), and in line,
//   after its label as a disabled item unless labels are hidden, for the
//   others (put it in a `Section` to set it apart);
// - `Menu` is a submenu;
// - `Divider` is a separator; `Section` has a separator on each side, and
//   its header, if it has text, is a section header after the first one;
// - `Label`, or any label, gives an item its title (its text) and image;
// - `Text` alone is a disabled item;
// - `help` gives the items inside it their tooltip;
// - anything else is looked through for these, and shows nothing itself.
//
// Separators at the ends of a menu, repeated ones and those right after a
// section header are dropped, and so is a section header with no items
// under it. Apple does not say how a titled section is set apart on macOS;
// a separator before its header is this runtime's choice, as NSMenu's
// documentation shows sections apart.

/// A node the menu builder turns into items itself.
@MainActor
internal protocol _MenuItemSource: _ViewNode {
    func appendMenuItems(to builder: inout _MenuBuilder)
}

/// A node that can give a menu item its image. Nothing conforms yet: the
/// image node gains its platform image in package 3.10A.
@MainActor
internal protocol _MenuImageSource: _ViewNode {
    func menuImage(on platform: any PlatformServices) -> (any PlatformImage)?
}

/// A node that holds content it does not show, besides what it shows: the
/// builder looks only at what it shows.
@MainActor
internal protocol _ContextMenuHolder: _ViewNode {
    var shownContent: _ViewNode? { get }
}

/// Marks `Section`, which the builder sets apart with separators.
internal protocol _MenuSectionMarker {}
extension Section: _MenuSectionMarker where Parent: View, Content: View, Footer: View {}

/// Marks `Label`, which alone in a menu is a disabled item with an image.
internal protocol _MenuLabelMarker {}
extension Label: _MenuLabelMarker {}

/// The actions of one built menu and its submenus, by tag.
@MainActor
internal final class _MenuActions {
    private var actions: [UInt64: @MainActor () -> Void] = [:]
    private var lastTag: UInt64

    /// Actions whose tags are given from `firstTag` on.
    init(firstTag: UInt64 = 1) {
        lastTag = firstTag - 1
    }

    func nextTag() -> UInt64 {
        lastTag += 1
        return lastTag
    }

    func set(_ action: @escaping @MainActor () -> Void, for tag: UInt64) {
        actions[tag] = action
    }

    func perform(_ tag: UInt64) {
        actions[tag]?()
    }
}

/// Builds menu items from nodes. Tags are given in the order the items are
/// met, from 1, so a menu rebuilt from the same structure keeps its tags.
///
/// A menu built again keeps its submenus: the n-th submenu built is the
/// platform menu of the menu's n-th submenu before, given its new items, so
/// that a submenu the user has open stays the one on screen and its items
/// can still be chosen. A new platform menu would replace it, as the
/// bridge replaces a menu's items when the submenus they show change.
@MainActor
internal struct _MenuBuilder {
    let platform: any PlatformServices
    private let actions: _MenuActions
    private var entries: [MenuItem] = []
    /// The help text of the nearest `help` around the items being built.
    private var tooltip: String?
    /// The submenus of the menu being built, as it was, in order, and how
    /// many of them have been used again.
    private let keptSubmenus: [any PlatformMenu]
    private var submenusBuilt = 0

    private init(platform: any PlatformServices, actions: _MenuActions, rebuilding menu: (any PlatformMenu)?) {
        self.platform = platform
        self.actions = actions
        keptSubmenus = menu?.items.compactMap { $0.isSeparator ? nil : $0.submenu } ?? []
    }

    /// Replaces `menu`'s items with those built from the views at and under
    /// `node`, and makes choosing one run its action.
    static func fill(_ menu: any PlatformMenu, from node: _ViewNode, platform: any PlatformServices) {
        fill(menu, platform: platform, firstTag: 1) { $0.add(node) }
    }

    /// Replaces `menu`'s items with those `build` adds, tagged in order from
    /// `firstTag`, and makes choosing one run its action. A menu of the menu
    /// bar is built this way: from several content nodes and items of the
    /// runtime's own, with a range of tags of its own, so that no two items
    /// of one bar share a tag.
    static func fill(_ menu: any PlatformMenu, platform: any PlatformServices, firstTag: UInt64,
                     build: (inout _MenuBuilder) -> Void) {
        let actions = _MenuActions(firstTag: firstTag)
        var builder = _MenuBuilder(platform: platform, actions: actions, rebuilding: menu)
        build(&builder)
        menu.items = builder.items
        menu.chosen = { tag in actions.perform(tag) }
    }

    /// The items built so far, without separators at the ends, in a row or
    /// right after a section header, and without section headers that have
    /// no items under them.
    var items: [MenuItem] {
        var result: [MenuItem] = []
        for entry in entries {
            if entry.isSeparator {
                // A header followed by a separator or another header heads nothing.
                if result.last?.isSectionHeader == true { result.removeLast() }
                if !entry.isSectionHeader, result.last?.isSeparator ?? true { continue }
            }
            result.append(entry)
        }
        while result.last?.isSeparator == true { result.removeLast() }
        return result
    }

    /// Adds the items of the views at and under `node`.
    mutating func add(_ node: _ViewNode) {
        if let source = node as? any _MenuItemSource {
            source.appendMenuItems(to: &self)
        } else if let holder = node as? any _ContextMenuHolder {
            if let shown = holder.shownContent { add(shown) }
        } else if node is _DividerNode {
            separator()
        } else if let text = node as? _TextNode {
            item(title: text.string, isEnabled: false)
        } else if let help = node as? _HelpNode {
            let outer = tooltip
            tooltip = help.helpText._plainString
            addChildren(of: help)
            tooltip = outer
        } else if node.viewType is any _MenuSectionMarker.Type {
            separator()
            addChildren(of: node)
            separator()
        } else if node.viewType is any _MenuLabelMarker.Type {
            let label = labelParts(of: node)
            item(title: label.title, image: label.image, isEnabled: false)
        } else {
            addChildren(of: node)
        }
    }

    private mutating func addChildren(of node: _ViewNode) {
        for child in node.children where !child.isLeftOut { add(child) }
    }

    mutating func separator() {
        entries.append(.separator)
    }

    /// Adds a section header: a title over the items that follow, which
    /// cannot be chosen. An empty title adds nothing.
    mutating func sectionHeader(_ title: String) {
        guard !title.isEmpty else { return }
        entries.append(.sectionHeader(title))
    }

    /// Adds an item. One with an action runs it when chosen.
    mutating func item(title: String, image: (any PlatformImage)? = nil, isEnabled: Bool, state: MenuItemState = .off,
                       isToggle: Bool = false, shortcut: KeyShortcut? = nil, isDestructive: Bool = false,
                       action: (@MainActor () -> Void)? = nil) {
        let tag = actions.nextTag()
        if let action { actions.set(action, for: tag) }
        entries.append(MenuItem(title: title, tag: tag, isEnabled: isEnabled, state: state, isToggle: isToggle,
                                shortcut: shortcut, image: image, tooltip: tooltip, isDestructive: isDestructive))
    }

    /// Adds an item that opens a submenu of the items `build` adds.
    mutating func submenu(title: String, image: (any PlatformImage)?, isEnabled: Bool,
                          build: (inout _MenuBuilder) -> Void) {
        let tag = actions.nextTag()
        let kept = submenusBuilt < keptSubmenus.count ? keptSubmenus[submenusBuilt] : nil
        submenusBuilt += 1
        var inner = _MenuBuilder(platform: platform, actions: actions, rebuilding: kept)
        build(&inner)
        let menu = kept ?? platform.makeMenu(title: title)
        if menu.title != title { menu.title = title }
        menu.items = inner.items
        let actions = actions
        menu.chosen = { tag in actions.perform(tag) }
        entries.append(MenuItem(title: title, tag: tag, isEnabled: isEnabled, image: image, submenu: menu,
                                tooltip: tooltip))
    }

    /// The title and image a label gives an item: its text, and its first
    /// image that has a platform image.
    func labelParts(of node: _ViewNode?) -> (title: String, image: (any PlatformImage)?) {
        var parts: [String] = []
        var image: (any PlatformImage)?
        let platform = platform
        node?.walkShown { node in
            if let text = node as? _TextNode {
                parts.append(text.string)
            } else if image == nil, let source = node as? any _MenuImageSource {
                image = source.menuImage(on: platform)
            }
        }
        return (parts.joined(separator: " "), image)
    }
}

// MARK: - Controls as items

extension _ButtonNode: _MenuItemSource {
    /// A button is an item with its label's title and image and its
    /// shortcut; one of the destructive role is drawn as destructive, as a
    /// SwiftUI menu shows it. The cancel role changes nothing in a menu.
    func appendMenuItems(to builder: inout _MenuBuilder) {
        let label = builder.labelParts(of: child)
        builder.item(title: label.title, image: label.image, isEnabled: isEnabled,
                     shortcut: environment.keyboardShortcut.flatMap(_platformShortcut),
                     isDestructive: role == .destructive,
                     action: { [weak self] in self?.perform() })
    }
}

/// A section's header inside a menu: the builder makes it a section header
/// titled by its text. The header's views are built here, as the rest of
/// the menu's are, and never shown.
internal struct _MenuSectionHeader: View, _PrimitiveView {
    typealias Body = Never
    var header: any View

    @MainActor func _makeNode() -> _ViewNode { _MenuSectionHeaderNode() }
}

@MainActor
internal final class _MenuSectionHeaderNode: _ForwardingNode, _MenuItemSource {
    override func update(_ view: any View) {
        guard let header = view as? _MenuSectionHeader else { return }
        child = reconcile(child, with: header.header, environment: environment)
    }

    func appendMenuItems(to builder: inout _MenuBuilder) {
        builder.sectionHeader(builder.labelParts(of: child).title)
    }

    override var debugName: String { "MenuSectionHeader" }
}

extension _ToggleNode: _MenuItemSource {
    func appendMenuItems(to builder: inout _MenuBuilder) {
        guard let toggle else { return }
        let label = builder.labelParts(of: child)
        let isOn = toggle._isOn
        builder.item(title: label.title, image: label.image, isEnabled: environment.isEnabled,
                     state: isOn.wrappedValue ? .on : .off, isToggle: true,
                     action: { isOn.wrappedValue.toggle() })
    }
}

extension _PickerNode: _MenuItemSource {
    func appendMenuItems(to builder: inout _MenuBuilder) {
        let label = builder.labelParts(of: display)
        let isEnabled = environment.isEnabled
        let options = currentOptions()
        let selected = selectedIndex(among: options)
        func addOptions(_ builder: inout _MenuBuilder) {
            for (index, option) in options.enumerated() {
                builder.item(title: option.title, isEnabled: isEnabled && option.isEnabled,
                             state: index == selected ? .on : .off, isToggle: true,
                             action: { [weak self] in self?.select(option) })
            }
        }
        if kind == .menu {
            builder.submenu(title: label.title, image: label.image, isEnabled: isEnabled) { addOptions(&$0) }
            return
        }
        if !environment._labelsHidden && !label.title.isEmpty {
            builder.item(title: label.title, image: label.image, isEnabled: false)
        }
        addOptions(&builder)
    }
}

extension _MenuNode: _MenuItemSource {
    func appendMenuItems(to builder: inout _MenuBuilder) {
        let label = builder.labelParts(of: display)
        let content = content
        builder.submenu(title: label.title, image: label.image, isEnabled: environment.isEnabled) { inner in
            if let content { inner.add(content) }
        }
    }
}

// MARK: - A menu and its content

/// A platform menu whose items are built from content nodes each time it is
/// about to open, from the state then current.
@MainActor
internal final class _MenuController {
    /// The node of the menu's content.
    weak var content: _ViewNode?
    private(set) var menu: (any PlatformMenu)?
    private var platform: (any PlatformServices)?

    /// The menu, made the first time it is asked for, with its items built.
    func menu(on platform: any PlatformServices) -> any PlatformMenu {
        if let menu { return menu }
        let made = platform.makeMenu(title: "")
        made.willOpen = { [weak self] in self?.rebuild() }
        self.platform = platform
        menu = made
        rebuild()
        return made
    }

    /// Builds the items again from the content.
    func rebuild() {
        guard let menu, let platform, let content, content.isMounted else { return }
        _MenuBuilder.fill(menu, from: content, platform: platform)
    }
}

// MARK: - Menu

/// How a menu's button looks for the menu style in the environment. The
/// button menu style follows the button style: a style the app draws itself
/// cannot draw the stock button a menu needs, which is shown borderless, and
/// in the plain style as its label alone.
@MainActor
private func _menuLook(_ environment: EnvironmentValues)
    -> (prominence: ControlProminence, label: _SystemButtonLabelStyle, isPlain: Bool) {
    switch environment._menuStyle {
    case is BorderlessButtonMenuStyle:
        return (.borderless, .standard, false)
    case is ButtonMenuStyle:
        let style = environment._buttonStyle
        if style == nil || style is DefaultButtonStyle || style is BorderedButtonStyle { return (.standard, .standard, false) }
        if style is BorderedProminentButtonStyle { return (.prominent, .prominent, false) }
        if style is LinkButtonStyle { return (.borderless, .link, false) }
        return (.borderless, .standard, style is PlainButtonStyle)
    default:
        return (.standard, .standard, false)
    }
}

/// The node of a `Menu`: a stock button, labelled as a button is, that
/// drops the menu built from the content. With a primary action the button
/// performs it when pressed, and the menu opens on a secondary click: the
/// platform has no split button. Inside another menu it is a submenu, and
/// only its label is kept for the builder.
@MainActor
internal final class _MenuNode<Label: View, Content: View>: _ViewNode {
    private(set) var display: _ViewNode?
    private(set) var content: _ViewNode?
    let controller = _MenuController()
    private(set) var isMenuItem = false

    override var children: [_ViewNode] { [display, content].compactMap { $0 } }
    override var drawingChildren: [_ViewNode] { display.map { [$0] } ?? [] }

    override func appendItems(to items: inout [any _LayoutItem]) {
        display?.appendItems(to: &items)
    }

    override var hasLayoutOfItsOwn: Bool { false }

    override func update(_ view: any View) {
        guard let menu = view as? Menu<Label, Content> else { return }
        isMenuItem = environment._isMenuContent
        var contentEnvironment = environment
        contentEnvironment._isMenuContent = true
        content = reconcile(content, with: menu._content, environment: contentEnvironment)
        controller.content = content
        if isMenuItem {
            display = reconcile(display, with: menu._label, environment: environment)
            return
        }
        let look = _menuLook(environment)
        var action: (@MainActor () -> Void)?
        if let primary = menu._primaryAction { action = { primary() } }
        let button = _SystemButton(prominence: look.prominence, labelStyle: look.label, action: action,
                                   menu: controller, menuIsSecondary: action != nil, isPlain: look.isPlain, label: menu._label)
        display = reconcile(display, with: button, environment: environment)
    }

    override var debugName: String { "Menu" }
}

extension Menu {
    @MainActor func _makeNode() -> _ViewNode { _MenuNode<Label, Content>() }
}

// MARK: - Context menu

/// The node of `contextMenu(menuItems:)`: a container around the content
/// whose context menu is built from the menu items when it is about to open.
@MainActor
internal final class _ContextMenuNode<MenuItems: View>: _WrapperNode, _EffectElementNode, _ContextMenuHolder {
    private(set) var menuContent: _ViewNode?
    let controller = _MenuController()
    private var pushedMenu: ObjectIdentifier?

    var shownContent: _ViewNode? { content }

    override var children: [_ViewNode] { [content, menuContent].compactMap { $0 } }
    override var drawingChildren: [_ViewNode] { content.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let modified = view as? any _AnyModifiedContent,
              let modifier = modified._anyModifier as? _ContextMenuModifier<MenuItems> else { return }
        content = reconcile(content, with: modified._anyContent, environment: environment)
        var menuEnvironment = environment
        menuEnvironment._isMenuContent = true
        menuContent = reconcile(menuContent, with: modifier.menuItems, environment: menuEnvironment)
        controller.content = menuContent
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard let platform = _controlPlatform else { return }
        let menu = controller.menu(on: platform)
        guard pushedMenu != ObjectIdentifier(menu) else { return }
        element.contextMenu = menu
        pushedMenu = ObjectIdentifier(menu)
    }

    override var debugName: String { "ContextMenu" }
}

extension _ContextMenuModifier {
    @MainActor func _makeNode() -> _ViewNode { _ContextMenuNode<MenuItems>() }
}
