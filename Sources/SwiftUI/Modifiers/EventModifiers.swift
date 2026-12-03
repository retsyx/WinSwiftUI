import Foundation

// MARK: - Modifier storage

internal struct _AppearanceActionModifier: _PrimitiveModifier {
    var appear: (() -> Void)?
    var disappear: (() -> Void)?
}

/// Runs an asynchronous task for as long as the view is shown, restarting it
/// when `id` changes.
internal struct _TaskModifier<ID: Equatable>: _PrimitiveModifier {
    var id: ID
    var priority: TaskPriority
    var action: @Sendable () async -> Void
}

internal struct _ValueActionModifier<Value: Equatable>: _PrimitiveModifier {
    var value: Value
    var initial: Bool
    var action: (_ oldValue: Value, _ newValue: Value) -> Void
}

/// Runs an action with each value a publisher emits while the view is shown.
internal struct _ReceiveModifier<P: Publisher>: _PrimitiveModifier where P.Failure == Never {
    var publisher: P
    var action: (P.Output) -> Void
}

internal struct _HoverModifier: _PrimitiveModifier {
    var action: (Bool) -> Void
}

internal struct _SubmitModifier: _PrimitiveModifier {
    var triggers: SubmitTriggers
    var action: () -> Void
}

/// Handles one of the standard commands sent up the responder chain.
internal struct _CommandModifier: _PrimitiveModifier {
    enum Command { case exit, delete }
    var command: Command
    var action: (() -> Void)?
}

internal struct _GeometryActionModifier<Value: Equatable>: _PrimitiveModifier {
    var transform: @Sendable (GeometryProxy) -> Value
    var action: (_ oldValue: Value, _ newValue: Value) -> Void
}

internal struct _OpenURLModifier: _PrimitiveModifier {
    var action: (URL) -> ()
}

internal struct _ExternalEventsModifier: _PrimitiveModifier {
    var preferring: Set<String>
    var allowing: Set<String>
}

internal struct _TransactionModifier: _PrimitiveModifier {
    var transform: (inout Transaction) -> Void
}

internal struct _AnimationModifier<Value: Equatable>: _PrimitiveModifier {
    var animation: Animation?
    var value: Value
}

/// The kinds of view whose submission an `onSubmit` action handles.
public struct SubmitTriggers: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }

    /// Text fields, secure fields and text editors.
    public static let text = SubmitTriggers(rawValue: 1 << 0)
    /// Search fields.
    public static let search = SubmitTriggers(rawValue: 1 << 1)
}

// MARK: - Lifecycle

nonisolated extension View {
    /// Runs an action when the view appears.
    public func onAppear(perform action: (() -> Void)? = nil) -> some View {
        modifier(_AppearanceActionModifier(appear: action, disappear: nil))
    }

    /// Runs an action when the view disappears.
    public func onDisappear(perform action: (() -> Void)? = nil) -> some View {
        modifier(_AppearanceActionModifier(appear: nil, disappear: action))
    }

    /// Runs an asynchronous task when the view appears, and cancels it when
    /// the view disappears.
    public func task(
        priority: TaskPriority = .userInitiated,
        @_inheritActorContext _ action: @escaping @Sendable () async -> Void
    ) -> some View {
        modifier(_TaskModifier(id: 0, priority: priority, action: action))
    }

    /// Runs an asynchronous task when the view appears and again whenever
    /// `value` changes, cancelling the task already running.
    public func task<T: Equatable>(
        id value: T, priority: TaskPriority = .userInitiated,
        @_inheritActorContext _ action: @escaping @Sendable () async -> Void
    ) -> some View {
        modifier(_TaskModifier(id: value, priority: priority, action: action))
    }
}

// MARK: - Publishers

nonisolated extension View {
    /// Adds an action to perform when this view detects data emitted by the
    /// given publisher.
    public func onReceive<P: Publisher>(_ publisher: P, perform action: @escaping (P.Output) -> Void) -> some View
        where P.Failure == Never {
        modifier(_ReceiveModifier(publisher: publisher, action: action))
    }
}

// MARK: - Changes

nonisolated extension View {
    /// Runs an action with the old and new values when a value changes.
    public func onChange<V: Equatable>(
        of value: V, initial: Bool = false, _ action: @escaping (_ oldValue: V, _ newValue: V) -> Void
    ) -> some View {
        modifier(_ValueActionModifier(value: value, initial: initial, action: action))
    }

    /// Runs an action when a value changes.
    public func onChange<V: Equatable>(
        of value: V, initial: Bool = false, _ action: @escaping () -> Void
    ) -> some View {
        modifier(_ValueActionModifier(value: value, initial: initial, action: { _, _ in action() }))
    }

    /// Runs an action with the new value when a value changes.
    @available(*, deprecated, message: "Use `onChange` with a two or zero parameter action closure instead.")
    public func onChange<V: Equatable>(of value: V, perform action: @escaping (_ newValue: V) -> Void) -> some View {
        modifier(_ValueActionModifier(value: value, initial: false, action: { _, newValue in action(newValue) }))
    }

    /// Runs an action with the new value when a value computed from the
    /// view's geometry changes.
    public func onGeometryChange<T: Equatable>(
        for type: T.Type, of transform: @escaping @Sendable (GeometryProxy) -> T,
        action: @escaping (_ newValue: T) -> Void
    ) -> some View {
        modifier(_GeometryActionModifier(transform: transform, action: { _, newValue in action(newValue) }))
    }

    /// Runs an action with the old and new values when a value computed from
    /// the view's geometry changes.
    public func onGeometryChange<T: Equatable>(
        for type: T.Type, of transform: @escaping @Sendable (GeometryProxy) -> T,
        action: @escaping (_ oldValue: T, _ newValue: T) -> Void
    ) -> some View {
        modifier(_GeometryActionModifier(transform: transform, action: action))
    }

    /// Changes the transaction of the view's updates.
    public func transaction(_ transform: @escaping (inout Transaction) -> Void) -> some View {
        modifier(_TransactionModifier(transform: transform))
    }

    /// Animates the view's changes whenever `value` changes.
    public func animation<V: Equatable>(_ animation: Animation?, value: V) -> some View {
        modifier(_AnimationModifier(animation: animation, value: value))
    }
}

// MARK: - Input

nonisolated extension View {
    /// Runs an action when the pointer enters or leaves the view.
    public func onHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(_HoverModifier(action: action))
    }

    /// Runs an action when the user submits a field in the view.
    public func onSubmit(of triggers: SubmitTriggers = .text, _ action: @escaping () -> Void) -> some View {
        modifier(_SubmitModifier(triggers: triggers, action: action))
    }

    /// Runs an action for the exit command, such as pressing Escape.
    public func onExitCommand(perform action: (() -> Void)?) -> some View {
        modifier(_CommandModifier(command: .exit, action: action))
    }

    /// Runs an action for the delete command.
    public func onDeleteCommand(perform action: (() -> Void)?) -> some View {
        modifier(_CommandModifier(command: .delete, action: action))
    }

    /// Runs an action when the app is asked to open a URL.
    public func onOpenURL(perform action: @escaping (URL) -> ()) -> some View {
        modifier(_OpenURLModifier(action: action))
    }

    /// Says which external events, such as opened URLs, the view's scene
    /// prefers and which it accepts.
    public func handlesExternalEvents(preferring: Set<String>, allowing: Set<String>) -> some View {
        modifier(_ExternalEventsModifier(preferring: preferring, allowing: allowing))
    }
}

// MARK: - Keyboard shortcuts

/// A key that, with modifiers, makes a keyboard shortcut.
public struct KeyEquivalent: Hashable, Sendable {
    public var character: Character

    public init(_ character: Character) {
        self.character = character
    }

    public static let upArrow = KeyEquivalent("\u{F700}")
    public static let downArrow = KeyEquivalent("\u{F701}")
    public static let leftArrow = KeyEquivalent("\u{F702}")
    public static let rightArrow = KeyEquivalent("\u{F703}")
    public static let escape = KeyEquivalent("\u{1B}")
    public static let delete = KeyEquivalent("\u{08}")
    public static let deleteForward = KeyEquivalent("\u{F728}")
    public static let home = KeyEquivalent("\u{F729}")
    public static let end = KeyEquivalent("\u{F72B}")
    public static let pageUp = KeyEquivalent("\u{F72C}")
    public static let pageDown = KeyEquivalent("\u{F72D}")
    public static let clear = KeyEquivalent("\u{F739}")
    public static let tab = KeyEquivalent("\t")
    public static let space = KeyEquivalent(" ")
    public static let `return` = KeyEquivalent("\r")
}

extension KeyEquivalent: ExpressibleByExtendedGraphemeClusterLiteral {
    public init(extendedGraphemeClusterLiteral: Character) {
        self.init(extendedGraphemeClusterLiteral)
    }
}

/// The modifier keys held with a key or a pointer event.
public struct EventModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let capsLock = EventModifiers(rawValue: 1 << 0)
    public static let shift = EventModifiers(rawValue: 1 << 1)
    public static let control = EventModifiers(rawValue: 1 << 2)
    public static let option = EventModifiers(rawValue: 1 << 3)
    public static let command = EventModifiers(rawValue: 1 << 4)
    public static let numericPad = EventModifiers(rawValue: 1 << 5)
    public static let all: EventModifiers = [.capsLock, .shift, .control, .option, .command, .numericPad]
}

/// A key and modifiers that trigger a control from the keyboard.
public struct KeyboardShortcut: Hashable, Sendable {
    /// How a shortcut adapts to the keyboard layout and layout direction.
    public struct Localization: Hashable, Sendable {
        internal let _raw: Int

        /// Remapped for the keyboard layout and mirrored for right-to-left.
        public static let automatic = Localization(_raw: 0)
        /// Remapped for the keyboard layout but not mirrored.
        public static let withoutMirroring = Localization(_raw: 1)
        /// Used exactly as written.
        public static let custom = Localization(_raw: 2)
    }

    public var key: KeyEquivalent
    public var modifiers: EventModifiers
    public var localization: Localization

    /// The shortcut of the default button: Return.
    public static let defaultAction = KeyboardShortcut(.return, modifiers: [])

    /// The shortcut of the cancel button: Escape.
    public static let cancelAction = KeyboardShortcut(.escape, modifiers: [])

    public init(_ key: KeyEquivalent, modifiers: EventModifiers = .command) {
        self.init(key, modifiers: modifiers, localization: .automatic)
    }

    public init(_ key: KeyEquivalent, modifiers: EventModifiers = .command, localization: Localization) {
        self.key = key
        self.modifiers = modifiers
        self.localization = localization
    }
}

nonisolated extension View {
    /// Gives controls in the view a keyboard shortcut.
    public func keyboardShortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        environment(\.keyboardShortcut, KeyboardShortcut(key, modifiers: modifiers))
    }

    /// Gives controls in the view a keyboard shortcut.
    public func keyboardShortcut(_ shortcut: KeyboardShortcut) -> some View {
        environment(\.keyboardShortcut, shortcut)
    }

    /// Gives controls in the view a keyboard shortcut, or none if nil.
    public func keyboardShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        environment(\.keyboardShortcut, shortcut)
    }

    /// Gives controls in the view a keyboard shortcut with explicit localization.
    public func keyboardShortcut(
        _ key: KeyEquivalent, modifiers: EventModifiers = .command, localization: KeyboardShortcut.Localization
    ) -> some View {
        environment(\.keyboardShortcut, KeyboardShortcut(key, modifiers: modifiers, localization: localization))
    }
}
