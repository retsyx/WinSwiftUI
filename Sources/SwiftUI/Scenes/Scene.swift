import Foundation
import ShimSupport

// MARK: - App and Scene

/// The structure and behaviour of an app: its scenes.
@MainActor @preconcurrency
public protocol App {
    /// The type of scene that `body` produces.
    associatedtype Body: Scene

    /// The app's scenes.
    @SceneBuilder @MainActor @preconcurrency var body: Self.Body { get }

    /// Makes the app. The system calls this once, at launch.
    @MainActor @preconcurrency init()
}

extension App {
    /// Starts the app: makes it, builds its scenes and runs the event loop.
    @MainActor @preconcurrency
    public static func main() {
        unimplemented()
    }
}

/// A part of an app's user interface with a life cycle the system manages,
/// such as a group of windows.
@MainActor @preconcurrency
public protocol Scene {
    /// The type of scene that `body` produces.
    associatedtype Body: Scene

    /// The content and behaviour of the scene.
    @SceneBuilder @MainActor @preconcurrency var body: Self.Body { get }
}

extension Never: Scene {}

/// A scene the runtime realises directly, without evaluating `body`.
internal protocol _PrimitiveScene {
    /// Brings the app's windows and menus in line with this scene value.
    @MainActor func _update(_ host: _SceneHost)
}

extension _PrimitiveScene {
    @MainActor func _update(_ host: _SceneHost) {
        _unimplementedPrimitive(Self.self)
    }

    public nonisolated var body: Never {
        fatalError("WinSwiftUI: \(Self.self) is a primitive scene and has no body")
    }
}

/// What the runtime keeps for one primitive scene of the running app. This
/// phase declares only the type.
@MainActor
internal final class _SceneHost {
    init() {}
}

/// The result builder that turns the statements of a closure into one scene.
@resultBuilder
public struct SceneBuilder {
    public static func buildExpression<Content: Scene>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<Content: Scene>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<each Content: Scene>(_ content: repeat each Content) -> some Scene {
        _TupleScene(value: (repeat each content))
    }

    public static func buildOptional<Content: Scene>(_ scene: Content?) -> some Scene {
        _OptionalScene(scene: scene)
    }

    public static func buildLimitedAvailability<Content: Scene>(_ scene: Content) -> some Scene {
        scene
    }
}

nonisolated internal struct _TupleScene<T>: Scene, _PrimitiveScene {
    typealias Body = Never
    var value: T

    /// The scenes of the tuple, in order.
    var _children: [any Scene] {
        Mirror(reflecting: value).children.compactMap { $0.value as? any Scene }
    }
}

nonisolated internal struct _OptionalScene<Content: Scene>: Scene, _PrimitiveScene {
    typealias Body = Never
    var scene: Content?
}

/// A scene modified by one of the scene modifiers, which only stores the
/// modifier's arguments.
nonisolated internal struct _ModifiedScene<Content: Scene, Modifier>: Scene, _PrimitiveScene {
    typealias Body = Never
    var content: Content
    var modifier: Modifier
}

// MARK: - Window scenes

/// The view a `WindowGroup` shows for a presented value.
nonisolated public struct PresentedWindowContent<Data, Content>: View, _PrimitiveView
where Data: Codable, Data: Hashable, Content: View {
    public typealias Body = Never
    /// Makes the window's view from a binding to the window's value, which is
    /// nil for a window opened without one.
    internal var _content: (Binding<Data?>) -> Content
}

/// A scene that presents a group of identically structured windows.
nonisolated public struct WindowGroup<Content: View>: Scene, _PrimitiveScene {
    public typealias Body = Never
    internal var _title: Text?
    internal var _id: String?
    internal var _content: Content

    internal init(title: Text?, id: String?, content: Content) {
        _title = title
        _id = id
        _content = content
    }

    public init(id: String, @ViewBuilder content: () -> Content) {
        self.init(title: nil, id: id, content: content())
    }

    public init(_ title: Text, id: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, id: id, content: content())
    }

    public init(_ titleKey: LocalizedStringKey, id: String, @ViewBuilder content: () -> Content) {
        self.init(title: Text(titleKey), id: id, content: content())
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, id: String, @ViewBuilder content: () -> Content) {
        self.init(title: Text(title), id: id, content: content())
    }

    public init(@ViewBuilder content: () -> Content) {
        self.init(title: nil, id: nil, content: content())
    }

    public init(_ title: Text, @ViewBuilder content: () -> Content) {
        self.init(title: title, id: nil, content: content())
    }

    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(title: Text(titleKey), id: nil, content: content())
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(title: Text(title), id: nil, content: content())
    }
}

extension WindowGroup {
    /// A group whose windows each present a value of a type.
    public init<D, C>(
        id: String, for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: nil, id: id, content: PresentedWindowContent(_content: content))
    }

    public init<D, C>(
        _ title: Text, id: String, for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: title, id: id, content: PresentedWindowContent(_content: content))
    }

    public init<D, C>(
        _ titleKey: LocalizedStringKey, id: String, for type: D.Type,
        @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: Text(titleKey), id: id, content: PresentedWindowContent(_content: content))
    }

    @_disfavoredOverload
    public init<S: StringProtocol, D, C>(
        _ title: S, id: String, for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: Text(title), id: id, content: PresentedWindowContent(_content: content))
    }

    public init<D, C>(
        for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: nil, id: nil, content: PresentedWindowContent(_content: content))
    }

    public init<D, C>(
        _ title: Text, for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: title, id: nil, content: PresentedWindowContent(_content: content))
    }

    public init<D, C>(
        _ titleKey: LocalizedStringKey, for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: Text(titleKey), id: nil, content: PresentedWindowContent(_content: content))
    }

    @_disfavoredOverload
    public init<S: StringProtocol, D, C>(
        _ title: S, for type: D.Type, @ViewBuilder content: @escaping (Binding<D?>) -> C
    ) where Content == PresentedWindowContent<D, C>, D: Codable, D: Hashable, C: View {
        self.init(title: Text(title), id: nil, content: PresentedWindowContent(_content: content))
    }
}

/// A scene that presents one window, which can be opened by its ID.
nonisolated public struct Window<Content: View>: Scene, _PrimitiveScene {
    public typealias Body = Never
    internal var _title: Text
    internal var _id: String
    internal var _content: Content

    public init(_ title: Text, id: String, @ViewBuilder content: () -> Content) {
        _title = title
        _id = id
        _content = content()
    }

    public init(_ titleKey: LocalizedStringKey, id: String, @ViewBuilder content: () -> Content) {
        self.init(Text(titleKey), id: id, content: content)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, id: String, @ViewBuilder content: () -> Content) {
        self.init(Text(title), id: id, content: content)
    }
}

/// A scene that presents the app's settings window.
nonisolated public struct Settings<Content: View>: Scene, _PrimitiveScene {
    public typealias Body = Never
    internal var _content: Content

    public init(@ViewBuilder content: () -> Content) {
        _content = content()
    }
}

// MARK: - Window styles

/// The appearance and behaviour of a window. Only the built-in styles exist.
public protocol WindowStyle {}

/// The default window style.
public struct DefaultWindowStyle: WindowStyle { public init() {} }
/// A window with a title bar.
public struct TitleBarWindowStyle: WindowStyle { public init() {} }
/// A window whose title bar is hidden, so that its content reaches the top edge.
public struct HiddenTitleBarWindowStyle: WindowStyle { public init() {} }

extension WindowStyle where Self == DefaultWindowStyle {
    public static var automatic: DefaultWindowStyle { DefaultWindowStyle() }
}
extension WindowStyle where Self == TitleBarWindowStyle {
    public static var titleBar: TitleBarWindowStyle { TitleBarWindowStyle() }
}
extension WindowStyle where Self == HiddenTitleBarWindowStyle {
    public static var hiddenTitleBar: HiddenTitleBarWindowStyle { HiddenTitleBarWindowStyle() }
}

/// How the user may resize the windows of a scene.
public struct WindowResizability: Sendable {
    internal let _raw: Int

    public static let automatic = WindowResizability(_raw: 0)
    /// Limited by the minimum and maximum sizes of the window's content.
    public static let contentSize = WindowResizability(_raw: 1)
    /// Limited by the minimum size of the window's content only.
    public static let contentMinSize = WindowResizability(_raw: 2)
}

// MARK: - Scene modifiers

internal struct _DefaultSizeSceneModifier {
    var size: CGSize
}

internal struct _DefaultPositionSceneModifier {
    var position: UnitPoint
}

internal struct _WindowStyleSceneModifier<Style: WindowStyle> {
    var style: Style
}

internal struct _WindowResizabilitySceneModifier {
    var resizability: WindowResizability
}

internal struct _CommandsSceneModifier<Content: Commands> {
    var commands: Content
}

internal struct _ExternalEventsSceneModifier {
    var matching: Set<String>
}

internal struct _KeyboardShortcutSceneModifier {
    var shortcut: KeyboardShortcut?
}

nonisolated extension Scene {
    /// Sets the size of the scene's windows when they first open.
    public func defaultSize(_ size: CGSize) -> some Scene {
        _ModifiedScene(content: self, modifier: _DefaultSizeSceneModifier(size: size))
    }

    /// Sets the size of the scene's windows when they first open.
    public func defaultSize(width: CGFloat, height: CGFloat) -> some Scene {
        _ModifiedScene(content: self, modifier: _DefaultSizeSceneModifier(size: CGSize(width: width, height: height)))
    }

    /// Sets where on the screen the scene's windows first open.
    public func defaultPosition(_ position: UnitPoint) -> some Scene {
        _ModifiedScene(content: self, modifier: _DefaultPositionSceneModifier(position: position))
    }

    /// Sets the style of the scene's windows.
    public func windowStyle<S: WindowStyle>(_ style: S) -> some Scene {
        _ModifiedScene(content: self, modifier: _WindowStyleSceneModifier(style: style))
    }

    /// Sets how the user may resize the scene's windows.
    public func windowResizability(_ resizability: WindowResizability) -> some Scene {
        _ModifiedScene(content: self, modifier: _WindowResizabilitySceneModifier(resizability: resizability))
    }

    /// Adds commands to the scene: menus and menu items in the menu bar.
    public func commands<Content: Commands>(@CommandsBuilder content: () -> Content) -> some Scene {
        _ModifiedScene(content: self, modifier: _CommandsSceneModifier(commands: content()))
    }

    /// Says which external events, such as opened URLs, open a window of the scene.
    public func handlesExternalEvents(matching conditions: Set<String>) -> some Scene {
        _ModifiedScene(content: self, modifier: _ExternalEventsSceneModifier(matching: conditions))
    }

    /// Sets the keyboard shortcut that opens a window of the scene.
    public func keyboardShortcut(_ shortcut: KeyboardShortcut?) -> some Scene {
        _ModifiedScene(content: self, modifier: _KeyboardShortcutSceneModifier(shortcut: shortcut))
    }
}

// MARK: - Opening windows

/// What the runtime knows about the app's window scenes. The runtime
/// subclasses this for the running app.
internal class _WindowOpener {
    init() {}
    @MainActor func open(id: String?, value: (any Codable & Hashable)?) { unimplemented() }
    @MainActor func dismiss(id: String?, value: (any Codable & Hashable)?) { unimplemented() }
}

/// An action that opens a window of one of the app's scenes.
public struct OpenWindowAction {
    internal let _opener: _WindowOpener

    internal init(_opener: _WindowOpener = _WindowOpener()) {
        self._opener = _opener
    }

    /// Opens a window of the scene that presents values of `value`'s type.
    @MainActor @preconcurrency
    public func callAsFunction<D: Codable & Hashable>(value: D) {
        _opener.open(id: nil, value: value)
    }

    /// Opens a window of the scene with the given ID.
    @MainActor @preconcurrency
    public func callAsFunction(id: String) {
        _opener.open(id: id, value: nil)
    }

    /// Opens a window of the scene with the given ID, presenting a value.
    @MainActor @preconcurrency
    public func callAsFunction<D: Codable & Hashable>(id: String, value: D) {
        _opener.open(id: id, value: value)
    }
}

/// An action that closes a window of one of the app's scenes.
public struct DismissWindowAction {
    internal let _opener: _WindowOpener

    internal init(_opener: _WindowOpener = _WindowOpener()) {
        self._opener = _opener
    }

    /// Closes the window the action was read in.
    @MainActor @preconcurrency
    public func callAsFunction() {
        _opener.dismiss(id: nil, value: nil)
    }

    /// Closes the window of the scene with the given ID.
    @MainActor @preconcurrency
    public func callAsFunction(id: String) {
        _opener.dismiss(id: id, value: nil)
    }

    /// Closes the window presenting a value.
    @MainActor @preconcurrency
    public func callAsFunction<D: Codable & Hashable>(value: D) {
        _opener.dismiss(id: nil, value: value)
    }

    /// Closes the window of the scene with the given ID that presents a value.
    @MainActor @preconcurrency
    public func callAsFunction<D: Codable & Hashable>(id: String, value: D) {
        _opener.dismiss(id: id, value: value)
    }
}

extension EnvironmentValues {
    private enum OpenWindowKey: EnvironmentKey {
        static var defaultValue: OpenWindowAction { OpenWindowAction() }
    }

    private enum DismissWindowKey: EnvironmentKey {
        static var defaultValue: DismissWindowAction { DismissWindowAction() }
    }

    /// An action that opens a window of one of the app's scenes.
    public internal(set) var openWindow: OpenWindowAction {
        get { self[OpenWindowKey.self] }
        set { self[OpenWindowKey.self] = newValue }
    }

    /// An action that closes a window of one of the app's scenes.
    public internal(set) var dismissWindow: DismissWindowAction {
        get { self[DismissWindowKey.self] }
        set { self[DismissWindowKey.self] = newValue }
    }
}
