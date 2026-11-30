import Foundation

/// Menus and menu items that a scene adds to the app's menu bar.
@MainActor @preconcurrency
public protocol Commands {
    /// The type of commands that `body` produces.
    associatedtype Body: Commands

    /// The contents of the command hierarchy.
    @CommandsBuilder @MainActor @preconcurrency var body: Self.Body { get }
}

extension Never: Commands {}

/// Commands the runtime realises directly, without evaluating `body`. Each
/// window's commands are built into nodes in a host of their own; see
/// CommandsRuntime.swift.
internal protocol _PrimitiveCommands {
    /// Makes the node that realises this kind of commands. The node is then
    /// given each value of the type, wrapped as a `_CommandsView`.
    @MainActor static func _makeCommandsNode() -> _ViewNode
}

extension _PrimitiveCommands {
    @MainActor static func _makeCommandsNode() -> _ViewNode {
        _unimplementedPrimitive(Self.self)
    }

    public nonisolated var body: Never {
        fatalError("WinSwiftUI: \(Self.self) is a primitive command and has no body")
    }
}

/// The result builder that turns the statements of a closure into commands.
@resultBuilder
public struct CommandsBuilder {
    public static func buildExpression<Content: Commands>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock() -> EmptyCommands {
        EmptyCommands()
    }

    public static func buildBlock<Content: Commands>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<each Content: Commands>(_ content: repeat each Content) -> some Commands {
        _TupleCommands(value: (repeat each content))
    }

    public static func buildIf<Content: Commands>(_ content: Content?) -> Content? {
        content
    }

    public static func buildEither<TrueContent: Commands, FalseContent: Commands>(
        first: TrueContent
    ) -> _ConditionalContent<TrueContent, FalseContent> {
        _ConditionalContent(_storage: .trueContent(first))
    }

    public static func buildEither<TrueContent: Commands, FalseContent: Commands>(
        second: FalseContent
    ) -> _ConditionalContent<TrueContent, FalseContent> {
        _ConditionalContent(_storage: .falseContent(second))
    }

    public static func buildLimitedAvailability<Content: Commands>(_ content: Content) -> some Commands {
        content
    }
}

extension _ConditionalContent: Commands, _PrimitiveCommands where TrueContent: Commands, FalseContent: Commands {}

extension _ConditionalContent where TrueContent: Commands, FalseContent: Commands {
    public nonisolated var body: Never {
        fatalError("WinSwiftUI: conditional commands are primitive and have no body")
    }
}

extension Optional: Commands, _PrimitiveCommands where Wrapped: Commands {}

extension Optional where Wrapped: Commands {
    public nonisolated var body: Never {
        fatalError("WinSwiftUI: optional commands are primitive and have no body")
    }
}

nonisolated internal struct _TupleCommands<T>: Commands, _PrimitiveCommands {
    typealias Body = Never
    var value: T

    /// The commands of the tuple, in order. An optional element stays the
    /// optional, nil or not, so that every element keeps its position.
    var _children: [any Commands] {
        Mirror(reflecting: value).children.compactMap { _commandsValue($0.value) }
    }
}

/// `value` as commands, taken by its dynamic type: a cast would unwrap an
/// optional, and lose a nil one.
private func _commandsValue(_ value: Any) -> (any Commands)? {
    guard let type = Swift.type(of: value) as? any Commands.Type else { return nil }
    func open<C: Commands>(_: C.Type) -> any Commands { value as! C }
    return open(type)
}

/// Commands that add nothing.
public struct EmptyCommands: Sendable {
    public typealias Body = Never
    public init() {}
}
extension EmptyCommands: Commands, _PrimitiveCommands {}

/// A standard group of menu items that commands can replace or add to.
public struct CommandGroupPlacement: Sendable {
    internal let _name: String

    /// The item that shows information about the app.
    public static let appInfo = CommandGroupPlacement(_name: "appInfo")
    /// The item that opens the app's settings.
    public static let appSettings = CommandGroupPlacement(_name: "appSettings")
    /// The system services submenu.
    public static let systemServices = CommandGroupPlacement(_name: "systemServices")
    /// The items that hide and show the app.
    public static let appVisibility = CommandGroupPlacement(_name: "appVisibility")
    /// The item that quits the app.
    public static let appTermination = CommandGroupPlacement(_name: "appTermination")
    /// The items that make new documents and windows.
    public static let newItem = CommandGroupPlacement(_name: "newItem")
    /// The items that save and revert documents.
    public static let saveItem = CommandGroupPlacement(_name: "saveItem")
    /// The items that import and export.
    public static let importExport = CommandGroupPlacement(_name: "importExport")
    /// The items that print.
    public static let printItem = CommandGroupPlacement(_name: "printItem")
    /// The undo and redo items.
    public static let undoRedo = CommandGroupPlacement(_name: "undoRedo")
    /// The cut, copy, paste and related items.
    public static let pasteboard = CommandGroupPlacement(_name: "pasteboard")
    /// The find, spelling and other text editing items.
    public static let textEditing = CommandGroupPlacement(_name: "textEditing")
    /// The items that format text.
    public static let textFormatting = CommandGroupPlacement(_name: "textFormatting")
    /// The items that show and customise the toolbar.
    public static let toolbar = CommandGroupPlacement(_name: "toolbar")
    /// The items that show and hide the sidebar.
    public static let sidebar = CommandGroupPlacement(_name: "sidebar")
    /// The items that minimise and zoom the window.
    public static let windowSize = CommandGroupPlacement(_name: "windowSize")
    /// The items that arrange windows.
    public static let windowArrangement = CommandGroupPlacement(_name: "windowArrangement")
    /// The list of the app's open windows.
    public static let windowList = CommandGroupPlacement(_name: "windowList")
    /// The list of the app's single, uniquely identified windows.
    public static let singleWindowList = CommandGroupPlacement(_name: "singleWindowList")
    /// The items of the Help menu.
    public static let help = CommandGroupPlacement(_name: "help")
}

/// Menu items placed before, after or instead of a standard group of items.
nonisolated public struct CommandGroup<Content: View>: Commands, _PrimitiveCommands {
    public typealias Body = Never

    internal enum Relation { case before, after, replacing }
    internal var _relation: Relation
    internal var _placement: CommandGroupPlacement
    internal var _content: Content

    public init(before group: CommandGroupPlacement, @ViewBuilder addition: () -> Content) {
        _relation = .before
        _placement = group
        _content = addition()
    }

    public init(after group: CommandGroupPlacement, @ViewBuilder addition: () -> Content) {
        _relation = .after
        _placement = group
        _content = addition()
    }

    public init(replacing group: CommandGroupPlacement, @ViewBuilder addition: () -> Content) {
        _relation = .replacing
        _placement = group
        _content = addition()
    }
}

/// A menu added to the menu bar, between the View and Window menus.
nonisolated public struct CommandMenu<Content: View>: Commands, _PrimitiveCommands {
    public typealias Body = Never
    internal var _name: Text
    internal var _content: Content

    public init(_ name: Text, @ViewBuilder content: () -> Content) {
        _name = name
        _content = content()
    }

    public init(_ nameKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(Text(nameKey), content: content)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ name: S, @ViewBuilder content: () -> Content) {
        self.init(Text(name), content: content)
    }
}
