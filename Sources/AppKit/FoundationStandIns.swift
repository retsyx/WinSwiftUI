// Stand-ins for Foundation API that AppKit's declarations mention and that
// neither Windows Foundation nor the FoundationCompat spine has yet.
//
// These types belong to Foundation on macOS, so their home is FoundationCompat
// (work package 1.5A), not this module. They are declared here only so that
// WSUAppKit builds on its own. When FoundationCompat declares them, delete this
// file: AppKit re-exports FoundationCompat and will pick up the real ones.
// LAD names none of them, so a temporary duplicate cannot make its code
// ambiguous.

import ShimSupport

/// Records and replays undo and redo operations.
open class UndoManager: NSObject {
    public override init() { super.init() }

    open var canUndo: Bool { unimplemented() }
    open var canRedo: Bool { unimplemented() }
    open func undo() { unimplemented() }
    open func redo() { unimplemented() }
    open func removeAllActions() { unimplemented() }
}

/// The values a key-value observation reports.
public struct NSKeyValueObservingOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let new = NSKeyValueObservingOptions(rawValue: 1 << 0)
    public static let old = NSKeyValueObservingOptions(rawValue: 1 << 1)
    public static let initial = NSKeyValueObservingOptions(rawValue: 1 << 2)
    public static let prior = NSKeyValueObservingOptions(rawValue: 1 << 3)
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

    public init(kind: Kind, newValue: Value?, oldValue: Value?, indexes: IndexSet?, isPrior: Bool) {
        self.kind = kind
        self.newValue = newValue
        self.oldValue = oldValue
        self.indexes = indexes
        self.isPrior = isPrior
    }
}
