import Foundation
import Observation
import WSUCombine

/// A key for a value in the environment, with the value used when none is set.
public protocol EnvironmentKey {
    associatedtype Value
    static var defaultValue: Value { get }
}

/// The values that flow down the view tree: fonts, colours, styles, actions
/// and anything an app adds with its own keys.
public struct EnvironmentValues: CustomStringConvertible {
    internal var _values: [ObjectIdentifier: Any] = [:]
    /// Objects set with `environmentObject(_:)` or `environment(_:)`, by type.
    internal var _objects: [ObjectIdentifier: AnyObject] = [:]

    /// An environment in which every key has its default value.
    public init() {}

    /// The value for a key, or the key's default if none has been set.
    public subscript<K: EnvironmentKey>(key: K.Type) -> K.Value {
        get { _values[ObjectIdentifier(key)] as? K.Value ?? K.defaultValue }
        set { _values[ObjectIdentifier(key)] = newValue }
    }

    /// The observable object of a type, or nil if none has been set.
    public subscript<T: AnyObject & Observable>(objectType: T.Type) -> T? {
        get { _objects[ObjectIdentifier(objectType)] as? T }
        set { _objects[ObjectIdentifier(objectType)] = newValue }
    }

    public var description: String {
        "EnvironmentValues(\(_values.count) values, \(_objects.count) objects)"
    }
}

// MARK: - Reading the environment

/// Where an environment-reading property finds the environment of the view
/// that owns it. The runtime fills it in before evaluating the view's body.
internal final class _EnvironmentBox {
    var values: EnvironmentValues?
}

/// A property that reads a value from the environment of the view that owns it.
@propertyWrapper
public struct Environment<Value>: DynamicProperty {
    internal enum Content {
        case keyPath(KeyPath<EnvironmentValues, Value>)
        /// An observable object, by its type.
        case object(ObjectIdentifier, (EnvironmentValues) -> Value)
    }

    internal let _content: Content
    internal let _box = _EnvironmentBox()

    /// Reads the environment value at a key path.
    public init(_ keyPath: KeyPath<EnvironmentValues, Value>) {
        _content = .keyPath(keyPath)
    }

    /// The current value. Outside a view tree, the key's default.
    public var wrappedValue: Value {
        let values = _box.values ?? EnvironmentValues()
        switch _content {
        case .keyPath(let keyPath): return values[keyPath: keyPath]
        case .object(_, let read): return read(values)
        }
    }
}

extension Environment {
    /// Reads an observable object set with `environment(_:)`. Reading the
    /// property traps if no object of the type has been set.
    public init(_ objectType: Value.Type) where Value: AnyObject, Value: Observable {
        _content = .object(ObjectIdentifier(objectType)) { values in
            guard let object = values[objectType] else {
                fatalError("No Observable object of type \(objectType) found. A View.environment(_:) for \(objectType) may be missing as an ancestor of this view.")
            }
            return object
        }
    }

    /// Reads an observable object set with `environment(_:)`, or nil if none has been set.
    public init<T>(_ objectType: T.Type) where Value == T?, T: AnyObject, T: Observable {
        _content = .object(ObjectIdentifier(objectType)) { $0[objectType] }
    }
}

// MARK: - Writing the environment

/// Sets one environment value for a view and its descendants.
internal struct _EnvironmentKeyWritingModifier<Value>: _PrimitiveModifier {
    var keyPath: WritableKeyPath<EnvironmentValues, Value>
    var value: Value
}

/// Changes the environment of a view and its descendants.
internal struct _EnvironmentTransformModifier: _PrimitiveModifier {
    var transform: (inout EnvironmentValues) -> Void
}

nonisolated extension View {
    /// Sets an environment value for the view and its descendants.
    public func environment<V>(_ keyPath: WritableKeyPath<EnvironmentValues, V>, _ value: V) -> some View {
        modifier(_EnvironmentKeyWritingModifier(keyPath: keyPath, value: value))
    }

    /// Places an observable object in the environment of the view and its descendants.
    public func environment<T: AnyObject & Observable>(_ object: T?) -> some View {
        modifier(_EnvironmentTransformModifier { $0[T.self] = object })
    }

    /// Changes an environment value for the view and its descendants.
    public func transformEnvironment<V>(
        _ keyPath: WritableKeyPath<EnvironmentValues, V>, transform: @escaping (inout V) -> Void
    ) -> some View {
        modifier(_EnvironmentTransformModifier { transform(&$0[keyPath: keyPath]) })
    }

    /// Supplies an observable object to the view's descendants.
    public func environmentObject<T: ObservableObject>(_ object: T) -> some View {
        modifier(_EnvironmentTransformModifier { $0._objects[ObjectIdentifier(T.self)] = object })
    }
}

// MARK: - Standard values

extension EnvironmentValues {
    private enum FontKey: EnvironmentKey { static var defaultValue: Font? { nil } }
    private enum ColorSchemeKey: EnvironmentKey { static var defaultValue: ColorScheme { .light } }
    private enum IsEnabledKey: EnvironmentKey { static var defaultValue: Bool { true } }
    private enum ControlSizeKey: EnvironmentKey { static var defaultValue: ControlSize { .regular } }
    private enum LineLimitKey: EnvironmentKey { static var defaultValue: Int? { nil } }
    private enum TruncationModeKey: EnvironmentKey { static var defaultValue: Text.TruncationMode { .tail } }
    private enum MultilineTextAlignmentKey: EnvironmentKey { static var defaultValue: TextAlignment { .leading } }
    private enum LineSpacingKey: EnvironmentKey { static var defaultValue: CGFloat { 0 } }
    private enum MinimumScaleFactorKey: EnvironmentKey { static var defaultValue: CGFloat { 1 } }
    private enum AllowsTighteningKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum LayoutDirectionKey: EnvironmentKey { static var defaultValue: LayoutDirection { .leftToRight } }
    private enum LocaleKey: EnvironmentKey { static var defaultValue: Locale { .current } }
    private enum CalendarKey: EnvironmentKey { static var defaultValue: Calendar { .current } }
    private enum TimeZoneKey: EnvironmentKey { static var defaultValue: TimeZone { .current } }
    private enum DisplayScaleKey: EnvironmentKey { static var defaultValue: CGFloat { 1 } }
    private enum ReduceMotionKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum VoiceOverKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum SymbolRenderingModeKey: EnvironmentKey { static var defaultValue: SymbolRenderingMode? { nil } }
    private enum MenuIndicatorVisibilityKey: EnvironmentKey { static var defaultValue: Visibility { .automatic } }
    private enum KeyboardShortcutKey: EnvironmentKey { static var defaultValue: KeyboardShortcut? { nil } }
    private enum IsFocusedKey: EnvironmentKey { static var defaultValue: Bool { false } }
    private enum BackgroundStyleKey: EnvironmentKey { static var defaultValue: AnyShapeStyle? { nil } }

    /// The default font of text in the view.
    public var font: Font? {
        get { self[FontKey.self] }
        set { self[FontKey.self] = newValue }
    }

    /// Whether the view is shown in a light or dark appearance.
    public var colorScheme: ColorScheme {
        get { self[ColorSchemeKey.self] }
        set { self[ColorSchemeKey.self] = newValue }
    }

    /// Whether the view accepts user interaction.
    public var isEnabled: Bool {
        get { self[IsEnabledKey.self] }
        set { self[IsEnabledKey.self] = newValue }
    }

    /// The size of controls in the view.
    public var controlSize: ControlSize {
        get { self[ControlSizeKey.self] }
        set { self[ControlSizeKey.self] = newValue }
    }

    /// The largest number of lines text may take, or nil for no limit.
    public var lineLimit: Int? {
        get { self[LineLimitKey.self] }
        set { self[LineLimitKey.self] = newValue }
    }

    /// Where text that does not fit is cut.
    public var truncationMode: Text.TruncationMode {
        get { self[TruncationModeKey.self] }
        set { self[TruncationModeKey.self] = newValue }
    }

    /// How the lines of multi-line text are aligned.
    public var multilineTextAlignment: TextAlignment {
        get { self[MultilineTextAlignmentKey.self] }
        set { self[MultilineTextAlignmentKey.self] = newValue }
    }

    /// The distance between the bottom of one line of text and the top of the next.
    public var lineSpacing: CGFloat {
        get { self[LineSpacingKey.self] }
        set { self[LineSpacingKey.self] = newValue }
    }

    /// The smallest fraction of its size that text may shrink to in order to fit.
    public var minimumScaleFactor: CGFloat {
        get { self[MinimumScaleFactorKey.self] }
        set { self[MinimumScaleFactorKey.self] = newValue }
    }

    /// Whether the space between characters may shrink to fit text in a line.
    public var allowsTightening: Bool {
        get { self[AllowsTighteningKey.self] }
        set { self[AllowsTighteningKey.self] = newValue }
    }

    /// The direction in which text and layout flow.
    public var layoutDirection: LayoutDirection {
        get { self[LayoutDirectionKey.self] }
        set { self[LayoutDirectionKey.self] = newValue }
    }

    /// The locale views use to format their content.
    public var locale: Locale {
        get { self[LocaleKey.self] }
        set { self[LocaleKey.self] = newValue }
    }

    /// The calendar views use for dates.
    public var calendar: Calendar {
        get { self[CalendarKey.self] }
        set { self[CalendarKey.self] = newValue }
    }

    /// The time zone views use for dates.
    public var timeZone: TimeZone {
        get { self[TimeZoneKey.self] }
        set { self[TimeZoneKey.self] = newValue }
    }

    /// The number of device pixels per point.
    public var displayScale: CGFloat {
        get { self[DisplayScaleKey.self] }
        set { self[DisplayScaleKey.self] = newValue }
    }

    /// The size of one device pixel, in points.
    public var pixelLength: CGFloat { 1 / displayScale }

    /// Whether the user has asked the system to reduce motion.
    public internal(set) var accessibilityReduceMotion: Bool {
        get { self[ReduceMotionKey.self] }
        set { self[ReduceMotionKey.self] = newValue }
    }

    /// Whether a screen reader is in use: VoiceOver on a Mac, here Narrator
    /// or another that tells Windows that it runs.
    public internal(set) var accessibilityVoiceOverEnabled: Bool {
        get { self[VoiceOverKey.self] }
        set { self[VoiceOverKey.self] = newValue }
    }

    /// How symbol images are coloured, or nil for the symbol's own preference.
    public var symbolRenderingMode: SymbolRenderingMode? {
        get { self[SymbolRenderingModeKey.self] }
        set { self[SymbolRenderingModeKey.self] = newValue }
    }

    /// Whether menus show the indicator that marks them as menus.
    public var menuIndicatorVisibility: Visibility {
        get { self[MenuIndicatorVisibilityKey.self] }
        set { self[MenuIndicatorVisibilityKey.self] = newValue }
    }

    /// The keyboard shortcut that applies to buttons in the view.
    public internal(set) var keyboardShortcut: KeyboardShortcut? {
        get { self[KeyboardShortcutKey.self] }
        set { self[KeyboardShortcutKey.self] = newValue }
    }

    /// Whether the nearest focusable ancestor has focus.
    public internal(set) var isFocused: Bool {
        get { self[IsFocusedKey.self] }
        set { self[IsFocusedKey.self] = newValue }
    }

    /// The style `ShapeStyle.background` resolves to, or nil for the default.
    public var backgroundStyle: AnyShapeStyle? {
        get { self[BackgroundStyleKey.self] }
        set { self[BackgroundStyleKey.self] = newValue }
    }
}
