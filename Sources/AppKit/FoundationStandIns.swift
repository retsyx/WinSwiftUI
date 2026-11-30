// Stand-ins for Foundation API that AppKit's declarations mention and that
// neither Windows Foundation nor the FoundationCompat spine has.
//
// These belong to Foundation on macOS, so their home is FoundationCompat (work
// package 1.5A), not this module. They are here only so that WSUAppKit builds
// against the spine on its own. LAD names none of them, so a temporary
// duplicate cannot make its code ambiguous; code in another shim module that
// names one would be, which is why they have to go at integration.
//
// AT INTEGRATION: delete this file. Package 1.5A's worktree declares all of it
// in FoundationCompat (KeyValueObserving.swift and UndoManager.swift, seen
// there while this package was in progress), under the same names:
//
// 1. Key-value observing. Its `observe`, `willChangeValue(for:)` and
//    `didChangeValue(for:)` are on every `NSObject`. Nothing else in AppKit
//    has to change: `NSWindow` already announces `isVisible` with
//    `willChangeValue(for:)` and `didChangeValue(for:)`, and once the
//    stand-ins are gone those calls reach the real ones.
// 2. `UndoManager`.

import ShimSupport

// MARK: Key-value observing (1.5A has the real one)

/// The values a key-value observation reports.
public struct NSKeyValueObservingOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let new = NSKeyValueObservingOptions(rawValue: 0x01)
    public static let old = NSKeyValueObservingOptions(rawValue: 0x02)
    public static let initial = NSKeyValueObservingOptions(rawValue: 0x04)
    public static let prior = NSKeyValueObservingOptions(rawValue: 0x08)
}

/// The kind of change a key-value observation reports.
public enum NSKeyValueChange: UInt, Sendable {
    case setting = 1
    case insertion = 2
    case removal = 3
    case replacement = 4
}

/// One change delivered to a key-path observation's handler.
public struct NSKeyValueObservedChange<Value> {
    public typealias Kind = NSKeyValueChange
    public let kind: Kind
    public let newValue: Value?
    public let oldValue: Value?
    public let indexes: IndexSet?
    public let isPrior: Bool
}

extension _NSWindowDelegateSlot where Self: NSWindow {
    /// Observes a property for changes.
    ///
    /// On macOS this is Foundation's key-value observing, which every
    /// `NSObject` has. It is declared here, on the one class LAD observes,
    /// until FoundationCompat's version is merged.
    public func observe<Value>(
        _ keyPath: KeyPath<Self, Value>,
        options: NSKeyValueObservingOptions = [],
        changeHandler: @escaping (Self, NSKeyValueObservedChange<Value>) -> Void
    ) -> NSKeyValueObservation {
        unimplemented()
    }

    /// Announces that the property at `keyPath` is about to change. With no
    /// way to register an observation yet, there is nobody to tell.
    public func willChangeValue<Value>(for keyPath: KeyPath<Self, Value>) {}

    /// Announces that the property at `keyPath` has changed.
    public func didChangeValue<Value>(for keyPath: KeyPath<Self, Value>) {}
}

// MARK: UndoManager (1.5A has the real one)

/// Records and replays undo and redo operations.
open class UndoManager: NSObject {
    public override init() { super.init() }

    open var canUndo: Bool { unimplemented() }
    open var canRedo: Bool { unimplemented() }
    open func undo() { unimplemented() }
    open func redo() { unimplemented() }
    open func removeAllActions() { unimplemented() }
}
