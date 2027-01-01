// What the app has set and what renderers show.
//
// A change made while a transaction is open reaches renderers when the
// outermost transaction of its thread is committed, all of it at once: until
// then a frame drawn on another thread, a hit test and a projection see the
// scene as it was before. A change made outside a transaction takes effect at
// once.
//
// Every object of a scene therefore keeps its values in one struct. The first
// change a transaction makes to an object puts a copy of the values aside,
// which is what renderers read until the commit drops it. An object that no
// open transaction has changed has one set of values.
//
// Values are written, and a renderer reads them, under SCNTransaction's lock.

/// The values of one object of a scene.
struct SceneValues<Values> {
    /// The values as the app has set them.
    fileprivate(set) var current: Values
    /// The values before the transactions still open changed them.
    fileprivate var before: Values?
    /// How many open transactions have changed the object.
    fileprivate var changers = 0

    init(_ values: Values) { current = values }

    /// The values renderers show. The caller holds SCNTransaction's lock.
    var shown: Values {
        _read {
            if before != nil { yield before! } else { yield current }
        }
    }

    /// The values renderers show, or the ones the app has set.
    subscript(asShown asShown: Bool) -> Values {
        _read {
            if asShown, before != nil { yield before! } else { yield current }
        }
    }
}

/// An object whose values a transaction can hold back.
protocol SceneObject: AnyObject {
    associatedtype Values
    var _state: SceneValues<Values> { get set }
}

extension SceneObject {
    /// Changes the values, for renderers when the transaction open on this
    /// thread is committed, or at once when there is none.
    func _change(_ body: (inout Values) -> Void) {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        if SCNTransaction._keepsShownValues(of: self) {
            if _state.changers == 0 { _state.before = _state.current }
            _state.changers += 1
        }
        body(&_state.current)
    }

    /// A transaction that changed the object is committed. The caller holds
    /// SCNTransaction's lock. Values that another thread's open transaction
    /// has changed too stay held back until that one is committed.
    func _transactionEnded() {
        _state.changers -= 1
        if _state.changers == 0 { _state.before = nil }
    }
}
