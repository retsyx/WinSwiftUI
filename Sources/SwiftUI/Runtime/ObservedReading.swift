import Observation
import Synchronization

/// What one place in a node reads of observable models, each time the node
/// is updated: a body, a `ForEach`'s elements, a binding's value.
///
/// An observation lasts until something it read changes, and Observation has
/// no public call that ends one sooner. A node updated again and again while
/// its model stays the same would leave one behind in the model each time,
/// and the first change would call them all. So each observation here reads
/// a mark of its own as well, and once the next one is in place the mark is
/// said to change, which ends it, without `onChange` being called.
///
/// An observation also has what is read by those made inside it, their marks
/// included, and would end with them: `updateNSView` may lay out a hosting
/// view, whose bodies are then evaluated again and again by themselves. So
/// one made inside another is kept until the next that is, which is when the
/// outer one is being replaced too. A place has two observations at most.
@MainActor
internal final class _ObservedReading {
    /// The last observation made on its own, and the last inside another.
    private var single: _ObservationMark?
    private var nested: _ObservationMark?

    private static var depth = 0
    /// What is to end once the outermost reading under way is in place. By
    /// then those around it have been replaced too, and lose nothing.
    private static var replaced: [_ObservationMark] = []

    /// Nothing else has read the mark of an observation made on its own.
    deinit { single?.end() }

    /// Reads, and has `onChange` called, on the thread of the change, when
    /// what was read is about to change; not for what was read before that.
    func read<Value>(_ body: () -> Value, onChange: @escaping @Sendable () -> Void) -> Value {
        let mark = _ObservationMark()
        Self.depth += 1
        let value = withObservationTracking {
            mark.read()
            return body()
        } onChange: { [weak mark] in
            if mark?.isOver != true { onChange() }
        }
        Self.depth -= 1
        if let single { Self.replaced.append(single) }
        if Self.depth > 0 {
            if let nested { Self.replaced.append(nested) }
            (single, nested) = (nil, mark)
        } else {
            single = mark
            let replaced = Self.replaced
            Self.replaced = []
            for mark in replaced { mark.isOver = true }
            for mark in replaced { mark.end() }
        }
        return value
    }
}

/// The part of an observation that ends it.
private final class _ObservationMark: Observable, Sendable {
    private let registrar = ObservationRegistrar()
    private let over = Atomic(false)

    /// Whether the observation was replaced, so that what it is told is of
    /// no interest: the one in its place is told as well.
    var isOver: Bool {
        get { over.load(ordering: .acquiring) }
        set { over.store(newValue, ordering: .releasing) }
    }

    private var value: Bool { true }

    func read() { registrar.access(self, keyPath: \.value) }

    func end() {
        isOver = true
        registrar.willSet(self, keyPath: \.value)
    }
}
