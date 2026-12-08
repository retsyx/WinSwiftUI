// CATransaction: groups changes to layers.
//
// There are no implicit animations in this layer yet: a change to a layer
// property takes effect when it is made, and is shown, without animating, when
// the AppKit shim next commits layer changes, at the end of the run loop's
// turn. Core Animation would animate most changes made outside a transaction
// that disables actions; here `setDisableActions(_:)` and
// `setAnimationDuration(_:)` are kept and read back but change nothing on
// screen. A transaction therefore only carries its properties and its
// completion block, which runs when the transaction is committed because no
// animation outlives it.

/// The transactions of one thread, innermost last.
private final class TransactionStack {
    struct Transaction {
        var values: [String: Any] = [:]
        var completion: (() -> Void)?
    }

    /// Transactions opened by `begin()`.
    var explicit: [Transaction] = []
    /// The transaction that properties set outside `begin()` belong to. It is
    /// committed by `flush()`.
    var implicit: Transaction?

    static var current: TransactionStack {
        let key = "WSUQuartzCore.CATransaction"
        if let stack = Thread.current.threadDictionary[key] as? TransactionStack { return stack }
        let stack = TransactionStack()
        Thread.current.threadDictionary[key] = stack
        return stack
    }

    func value(forKey key: String) -> Any? {
        for transaction in explicit.reversed() {
            if let value = transaction.values[key] { return value }
        }
        return implicit?.values[key]
    }

    /// Changes the innermost transaction, opening the implicit one if no
    /// explicit transaction is open.
    func modify(_ change: (inout Transaction) -> Void) {
        if !explicit.isEmpty {
            change(&explicit[explicit.count - 1])
            return
        }
        if implicit == nil {
            implicit = Transaction()
            // The main thread commits its implicit transaction on the next
            // turn of its run loop. Other threads must call flush().
            if Thread.isMainThread { DispatchQueue.main.async { CATransaction.flush() } }
        }
        change(&implicit!)
    }
}

/// Groups changes to layers into one atomic update.
open class CATransaction: NSObject {
    private static let animationDurationKey = "animationDuration"
    private static let disableActionsKey = "disableActions"
    private static let renderLock = NSRecursiveLock()

    /// Opens a transaction nested in the current one.
    open class func begin() {
        TransactionStack.current.explicit.append(TransactionStack.Transaction())
    }

    /// Commits the innermost open transaction.
    open class func commit() {
        let stack = TransactionStack.current
        guard let finished = stack.explicit.popLast() else { return }
        finished.completion?()
    }

    /// Commits the implicit transaction, if one is open.
    open class func flush() {
        let stack = TransactionStack.current
        guard stack.explicit.isEmpty, let finished = stack.implicit else { return }
        stack.implicit = nil
        finished.completion?()
    }

    /// Takes the lock that guards layer state shared with a render thread.
    open class func lock() { renderLock.lock() }

    open class func unlock() { renderLock.unlock() }

    /// The duration, in seconds, of animations added in the current transaction.
    open class func animationDuration() -> TimeInterval {
        TransactionStack.current.value(forKey: animationDurationKey) as? TimeInterval ?? 0.25
    }

    open class func setAnimationDuration(_ dur: TimeInterval) {
        TransactionStack.current.modify { $0.values[animationDurationKey] = dur }
    }

    /// Whether property changes in the current transaction skip their actions.
    open class func disableActions() -> Bool {
        TransactionStack.current.value(forKey: disableActionsKey) as? Bool ?? false
    }

    open class func setDisableActions(_ flag: Bool) {
        TransactionStack.current.modify { $0.values[disableActionsKey] = flag }
    }

    /// The block that runs once the current transaction's animations finish.
    open class func completionBlock() -> (() -> Void)? {
        let stack = TransactionStack.current
        return stack.explicit.last.map(\.completion) ?? stack.implicit?.completion
    }

    open class func setCompletionBlock(_ block: (() -> Void)?) {
        TransactionStack.current.modify { $0.completion = block }
    }

    /// A value stored in the current transaction or one that encloses it.
    open class func value(forKey key: String) -> Any? {
        TransactionStack.current.value(forKey: key)
    }

    /// Stores a value in the current transaction.
    open class func setValue(_ anObject: Any?, forKey key: String) {
        TransactionStack.current.modify { $0.values[key] = anObject }
    }
}
