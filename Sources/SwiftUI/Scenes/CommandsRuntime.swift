import Foundation
import Observation
import WSUAppKit
import WSUPlatform

// A window's commands, and the menu bar built from them.
//
// macOS has one menu bar, which SwiftUI fills from the commands of the scene
// in front. Windows has a menu bar per window, so each window of a scene gets
// a bar built from that scene's commands, kept current with the window's own
// focused values. A settings window has none (SceneRuntime.swift).
//
// Commands are evaluated as views are. Each window has a host of its own for
// its commands (`_WindowCommands.host`): a `_ViewHost` with no root element,
// whose nodes are never laid out or committed. A `Commands` value with a body
// has a node that links its property wrappers to storage that outlives the
// value and evaluates the body under observation tracking, as a view's node
// does, and evaluates it again when anything it read changes. The content of
// a `CommandGroup` or a `CommandMenu` is a view tree built into nodes under
// the menu-content flag, as a `Menu`'s content is, and the menu builder reads
// the items from those nodes.
//
// The host's environment is the window's, so `openWindow` in a command opens
// from that window. Its focused values are the window content's: the root
// node publishes, as scene values, what the content's host has gathered, and
// the commands that read focused values are evaluated again whenever the
// content's values change.
//
// The items of every menu of the bar are built after each update of the
// commands' host, so that their enabled states and shortcuts are current
// when a key is pressed, and again when the menu is about to open, from the
// nodes as they are then. The bar itself is set again only when the menus it
// shows change. StandardMenus.swift says what the menus are.

// MARK: - Commands as nodes

/// Commands as a view, so that a host's nodes can hold them.
internal struct _CommandsView<Content: Commands>: View, _PrimitiveView {
    typealias Body = Never
    var content: Content

    /// The commands' own node if they are primitive, and a node that
    /// evaluates `body` otherwise. Asked of the type, so that an optional is
    /// not unwrapped on the way.
    @MainActor func _makeNode() -> _ViewNode {
        if let primitive = Content.self as? any _PrimitiveCommands.Type {
            return primitive._makeCommandsNode()
        }
        return _CommandsBodyNode<Content>()
    }
}

/// `commands` as a view, its type opened.
@MainActor
internal func _commandsView(_ commands: any Commands) -> any View {
    _makeCommandsView(commands)
}

@MainActor
private func _makeCommandsView<C: Commands>(_ commands: C) -> any View {
    _CommandsView(content: commands)
}

/// The properties that read the focused values.
internal protocol _FocusedValuesReader {}
extension FocusedValue: _FocusedValuesReader {}
extension FocusedBinding: _FocusedValuesReader {}
extension FocusedObject: _FocusedValuesReader {}

/// Whether `value` has a property that reads the focused values, directly or
/// inside a dynamic property of its own.
private func _readsFocusedValues(_ value: Any) -> Bool {
    for child in Mirror(reflecting: value).children {
        if child.value is any _FocusedValuesReader { return true }
        if child.value is any DynamicProperty, _readsFocusedValues(child.value) { return true }
    }
    return false
}

/// `_CommandsBodyNode` seen without its type.
@MainActor
internal protocol _CommandsBodyNodeProtocol: _ViewNode {
    /// Whether the commands read focused values.
    var readsFocusedValues: Bool { get }
}

/// The node of commands with a `body`. As for a view with a body, the
/// property wrappers keep their storage here, and the body is evaluated
/// under observation tracking: a change to what it read evaluates it again.
@MainActor
internal final class _CommandsBodyNode<C: Commands>: _ForwardingNode, _CommandsBodyNodeProtocol {
    private var commands: C?
    /// Storage for the property wrappers, in declaration order.
    private var slots: [Any?] = []
    private(set) var readsFocusedValues = false
    private var hasEvaluated = false

    override func update(_ view: any View) {
        commands = (view as? _CommandsView<C>)?.content
        evaluate()
    }

    override func refresh() {
        evaluate()
    }

    private func evaluate() {
        guard let commands else { return }
        if !hasEvaluated {
            // The type's properties are the same for every value.
            hasEvaluated = true
            readsFocusedValues = _readsFocusedValues(commands)
        }
        _linkProperties(of: commands, to: self, slots: &slots)
        let body = withObservationTracking {
            commands.body
        } onChange: { [weak self] in
            self?.invalidate()
        }
        child = reconcile(child, with: _CommandsView(content: body), environment: environment)
    }

    override var debugName: String { "\(C.self)" }
}

/// The node of several commands built with `CommandsBuilder`.
@MainActor
internal final class _TupleCommandsNode<T>: _ViewNode {
    private var nodes: [_ViewNode] = []

    override var children: [_ViewNode] { nodes }

    override func update(_ view: any View) {
        guard let tuple = (view as? _CommandsView<_TupleCommands<T>>)?.content else { return }
        let elements = tuple._children
        var updated: [_ViewNode] = []
        for (index, element) in elements.enumerated() {
            let existing = index < nodes.count ? nodes[index] : nil
            updated.append(reconcile(existing, with: _commandsView(element), environment: environment))
        }
        for extra in nodes.dropFirst(elements.count) { extra.unmount() }
        nodes = updated
    }

    override var debugName: String { "TupleCommands" }
}

extension _TupleCommands {
    @MainActor static func _makeCommandsNode() -> _ViewNode { _TupleCommandsNode<T>() }
}

/// The node of commands written under an `if` without an `else`.
@MainActor
internal final class _OptionalCommandsNode<Wrapped: Commands>: _ForwardingNode {
    override func update(_ view: any View) {
        guard let optional = view as? _CommandsView<Wrapped?> else { return }
        if let wrapped = optional.content {
            child = reconcile(child, with: _CommandsView(content: wrapped), environment: environment)
        } else if let existing = child {
            existing.unmount()
            child = nil
        }
    }

    override var debugName: String { "OptionalCommands" }
}

extension Optional where Wrapped: Commands {
    @MainActor static func _makeCommandsNode() -> _ViewNode { _OptionalCommandsNode<Wrapped>() }
}

/// The node of commands written under an `if` with an `else`. The two
/// branches are different commands even when they have one type.
@MainActor
internal final class _ConditionalCommandsNode<TrueContent: Commands, FalseContent: Commands>: _ForwardingNode {
    private var showsTrueContent: Bool?

    override func update(_ view: any View) {
        guard let conditional = view as? _CommandsView<_ConditionalContent<TrueContent, FalseContent>> else { return }
        let content: any View
        let isTrue: Bool
        switch conditional.content._storage {
        case .trueContent(let commands):
            content = _CommandsView(content: commands)
            isTrue = true
        case .falseContent(let commands):
            content = _CommandsView(content: commands)
            isTrue = false
        }
        if showsTrueContent != isTrue, let existing = child {
            existing.unmount()
            child = nil
        }
        showsTrueContent = isTrue
        child = reconcile(child, with: content, environment: environment)
    }

    override var debugName: String { "ConditionalCommands" }
}

extension _ConditionalContent where TrueContent: Commands, FalseContent: Commands {
    @MainActor static func _makeCommandsNode() -> _ViewNode {
        _ConditionalCommandsNode<TrueContent, FalseContent>()
    }
}

/// The node of `EmptyCommands`.
@MainActor
internal final class _EmptyCommandsNode: _ViewNode {
    override var debugName: String { "EmptyCommands" }
}

extension EmptyCommands {
    @MainActor static func _makeCommandsNode() -> _ViewNode { _EmptyCommandsNode() }
}

/// Where a `CommandGroup` puts its content, relative to its standard group.
internal enum _CommandGroupRelation {
    case before, after, replacing
}

/// `_CommandGroupNode` seen without its content's type.
@MainActor
internal protocol _CommandGroupSource: _ViewNode {
    var relation: _CommandGroupRelation { get }
    var placement: CommandGroupPlacement { get }
    /// The node of the group's content, read as a menu's content is.
    var content: _ViewNode? { get }
}

/// `_CommandMenuNode` seen without its content's type.
@MainActor
internal protocol _CommandMenuSource: _ViewNode {
    var title: String { get }
    /// The node of the menu's content, read as a menu's content is.
    var content: _ViewNode? { get }
}

/// The node of a `CommandGroup`: its content's nodes, built as a menu's
/// content is, for the menu bar to read.
@MainActor
internal final class _CommandGroupNode<Content: View>: _ViewNode, _CommandGroupSource {
    private(set) var relation = _CommandGroupRelation.after
    private(set) var placement = CommandGroupPlacement.newItem
    private(set) var content: _ViewNode?

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let group = (view as? _CommandsView<CommandGroup<Content>>)?.content else { return }
        switch group._relation {
        case .before: relation = .before
        case .after: relation = .after
        case .replacing: relation = .replacing
        }
        placement = group._placement
        var contentEnvironment = environment
        contentEnvironment._isMenuContent = true
        content = reconcile(content, with: group._content, environment: contentEnvironment)
    }

    override var debugName: String { "CommandGroup(\(relation), \(placement._name))" }
}

extension CommandGroup {
    @MainActor static func _makeCommandsNode() -> _ViewNode { _CommandGroupNode<Content>() }
}

/// The node of a `CommandMenu`: its content's nodes, built as a menu's
/// content is, for the menu bar to read.
@MainActor
internal final class _CommandMenuNode<Content: View>: _ViewNode, _CommandMenuSource {
    private(set) var title = ""
    private(set) var content: _ViewNode?

    override var children: [_ViewNode] { content.map { [$0] } ?? [] }

    override func update(_ view: any View) {
        guard let menu = (view as? _CommandsView<CommandMenu<Content>>)?.content else { return }
        title = menu._name._plainString
        var contentEnvironment = environment
        contentEnvironment._isMenuContent = true
        content = reconcile(content, with: menu._content, environment: contentEnvironment)
    }

    override var debugName: String { "CommandMenu(\(title))" }
}

extension CommandMenu {
    @MainActor static func _makeCommandsNode() -> _ViewNode { _CommandMenuNode<Content>() }
}

// MARK: - The root

/// The root of a window's commands: every `commands` modifier of the scene,
/// in the order the modifiers were applied, and where the window's focused
/// values come from.
internal struct _CommandsRoot: View, _PrimitiveView {
    typealias Body = Never
    var commands: [any Commands]
    /// The focused values of the window's content.
    var focusedValues: @MainActor () -> FocusedValues

    @MainActor func _makeNode() -> _ViewNode { _CommandsRootNode() }
}

/// The node of `_CommandsRoot`. It is the publisher of the host's focused
/// values: as a scene value, it publishes whatever the window's content has
/// gathered, so that `@FocusedValue` in a command reads what the content
/// published with `focusedValue` and `focusedSceneValue`. It has no layout:
/// commands take no space.
@MainActor
internal final class _CommandsRootNode: _ViewNode, _FocusedValuePublisher {
    private var nodes: [_ViewNode] = []
    private var source: (@MainActor () -> FocusedValues)?
    private(set) var isPublishing = false

    var publishesForScene: Bool { true }

    func publish(into values: inout FocusedValues) {
        guard let source else { return }
        let content = source()
        for (key, value) in content._values { values._values[key] = value }
        for (key, object) in content._objects { values._objects[key] = object }
    }

    override var children: [_ViewNode] { nodes }

    override func appendItems(to items: inout [any _LayoutItem]) {}

    override func update(_ view: any View) {
        guard let root = view as? _CommandsRoot else { return }
        source = root.focusedValues
        if !isPublishing {
            // Registered before the commands are evaluated, so that their
            // first evaluation reads the window's values.
            isPublishing = true
            host?.dataFlow.register(publisher: self)
        }
        host?.dataFlow.publisherDidChange()
        var updated: [_ViewNode] = []
        for (index, commands) in root.commands.enumerated() {
            let existing = index < nodes.count ? nodes[index] : nil
            updated.append(reconcile(existing, with: _commandsView(commands), environment: environment))
        }
        for extra in nodes.dropFirst(root.commands.count) { extra.unmount() }
        nodes = updated
    }

    override func willUnmount() {
        isPublishing = false
        host?.dataFlow.unregister(publisher: self)
    }

    override var debugName: String { "Commands" }
}

// MARK: - Commands before there is a window

/// A scene's commands as the app launches, evaluated with no window and shown
/// nowhere: Windows has no menu bar without one. On a Mac commands are
/// evaluated by then, and an app may use that, to learn how to open a window
/// before it has any (`openWindow`).
@MainActor
internal final class _LaunchCommands {
    private let host: _ViewHost
    private var isClosed = false

    init(_ commands: [any Commands], runtime: _AppRuntime) {
        let platform = Platform.current
        host = _ViewHost(services: platform)
        host.scheduleUpdate = { [weak self] in
            platform.post {
                guard let self, !self.isClosed else { return }
                self.host.update()
            }
        }
        var environment = EnvironmentValues()
        let opener = _RuntimeWindowOpener(runtime: runtime, origin: nil)
        environment.openWindow = OpenWindowAction(_opener: opener)
        environment.dismissWindow = DismissWindowAction(_opener: opener)
        host.environment = environment
        host.setRoot(_CommandsRoot(commands: commands, focusedValues: { FocusedValues() }))
        host.update()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        host.setRoot(_CommandsRoot(commands: [], focusedValues: { FocusedValues() }))
        host.update()
    }
}

// MARK: - A window's commands and menu bar

/// The commands of one window, evaluated in a host of their own, and the
/// menu bar built from them.
@MainActor
internal final class _WindowCommands {
    /// The host of the commands' nodes.
    let host: _ViewHost
    /// The window's menu bar. Its items are the menus shown; each is a
    /// submenu kept from one build to the next.
    let bar: any PlatformMenu
    private let platform: any PlatformServices
    private let context: _MenuBarContext
    /// The menus of the bar, by key, whether shown or not.
    private var menus: [String: any PlatformMenu] = [:]
    /// The titles and menus the bar shows now.
    private var shown: [(title: String, menu: ObjectIdentifier)] = []
    private var isClosed = false

    /// Evaluates `commands` with `environment`, reading the focused values
    /// of `content`, and builds the bar.
    init(commands: [any Commands], environment: EnvironmentValues, content: _ViewHost, context: _MenuBarContext) {
        let platform = Platform.current
        self.platform = platform
        self.context = context
        host = _ViewHost(services: platform)
        bar = platform.makeMenu(title: "")
        host.scheduleUpdate = { [weak self] in self?.scheduleUpdate() }
        host.didUpdate = { [weak self] in self?.rebuildMenus() }
        host.environment = environment
        host.setRoot(_CommandsRoot(commands: commands, focusedValues: { [weak content] in
            content?.focusedValues ?? FocusedValues()
        }))
        host.update()
    }

    /// The host asks for a pass: it runs on the main queue, as a hosting
    /// view's does.
    private func scheduleUpdate() {
        platform.post { [weak self] in
            guard let self, !self.isClosed else { return }
            self.host.update()
        }
    }

    /// The window's content gathered new focused values. The commands' host
    /// gathers them again, and every command that reads focused values is
    /// evaluated again: a value that cannot be compared may have changed.
    func contentFocusedValuesDidChange() {
        guard !isClosed else { return }
        host.dataFlow.publisherDidChange()
        host.dataFlow.updateFocusedValues()
        host.root.walk { node in
            if let commands = node as? any _CommandsBodyNodeProtocol, commands.readsFocusedValues {
                commands.invalidate()
            }
        }
    }

    /// A menu of the bar is about to open: pending changes to the commands
    /// are evaluated, and the menus built again from the nodes as they are
    /// now and from the application's state (its windows, its responders).
    private func menuWillOpen() {
        guard !isClosed else { return }
        host.update()
    }

    /// Builds every menu's items, and sets the bar's items if the menus it
    /// shows changed.
    private func rebuildMenus() {
        guard !isClosed else { return }
        let collected = _CollectedCommands(root: host.root)
        var entries: [(title: String, menu: any PlatformMenu)] = []
        for (position, spec) in _menuBarLayout(collected).enumerated() {
            let menu = self.menu(for: spec.key, title: spec.title)
            // Each menu has tags of its own range, so that no two items of
            // the bar share one, and a menu rebuilt with the same items keeps
            // its tags.
            let firstTag = UInt64(position + 1) << 20 + 1
            _MenuBuilder.fill(menu, platform: platform, firstTag: firstTag) { builder in
                spec.build(&builder, collected, context)
            }
            if !menu.items.isEmpty { entries.append((spec.title, menu)) }
        }
        let now = entries.map { (title: $0.title, menu: ObjectIdentifier($0.menu)) }
        guard !now.elementsEqual(shown, by: { $0.title == $1.title && $0.menu == $1.menu }) else { return }
        shown = now
        bar.items = entries.enumerated().map { index, entry in
            MenuItem(title: entry.title, tag: UInt64(index + 1), submenu: entry.menu)
        }
    }

    /// The menu kept under `key`, made the first time it is asked for.
    /// The platform menu for a menu of the bar, made with its title. A
    /// platform menu is given its title when it is made (a native menu
    /// cannot always be renamed), so a menu whose title changes is a new one.
    private func menu(for key: String, title: String) -> any PlatformMenu {
        if let menu = menus[key], menu.title == title { return menu }
        let menu = platform.makeMenu(title: title)
        menu.willOpen = { [weak self] in self?.menuWillOpen() }
        menus[key] = menu
        return menu
    }

    /// Lets go of the commands, as the window closes: their nodes are
    /// unmounted, which ends their subscriptions, and the menus do nothing
    /// more.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        host.scheduleUpdate = nil
        host.didUpdate = nil
        host.setRoot(EmptyView())
        for menu in menus.values {
            menu.willOpen = nil
            menu.chosen = nil
            menu.items = []
        }
        bar.items = []
    }
}
