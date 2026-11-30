// SCNTransaction: groups changes to a scene.
//
// This scene graph has no implicit animation and no separate presentation
// copy yet: a change to a node, material or camera takes effect when it is
// made. A transaction therefore only carries its properties and its
// completion block, which runs when the transaction is committed because no
// animation outlives it. A renderer that draws on another thread will also
// take its consistent view of the scene at `commit()` and `flush()`.

/// The transactions of one thread, innermost last.
private final class SceneTransactionStack {
    struct Transaction {
        var values: [String: Any] = [:]
        var completion: (() -> Void)?
    }

    /// Transactions opened by `begin()`.
    var explicit: [Transaction] = []
    /// The transaction that properties set outside `begin()` belong to. It is
    /// committed by `flush()`.
    var implicit: Transaction?

    static var current: SceneTransactionStack {
        let key = "WSUSceneKit.SCNTransaction"
        if let stack = Thread.current.threadDictionary[key] as? SceneTransactionStack { return stack }
        let stack = SceneTransactionStack()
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
            if Thread.isMainThread { DispatchQueue.main.async { SCNTransaction.flush() } }
        }
        change(&implicit!)
    }
}

/// Groups changes to a scene into one atomic update.
open class SCNTransaction: NSObject {
    private static let animationDurationKey = "animationDuration"
    private static let disableActionsKey = "disableActions"
    private static let renderLock = NSRecursiveLock()

    /// Opens a transaction nested in the current one.
    open class func begin() {
        SceneTransactionStack.current.explicit.append(SceneTransactionStack.Transaction())
    }

    /// Commits the innermost open transaction.
    open class func commit() {
        let stack = SceneTransactionStack.current
        guard let finished = stack.explicit.popLast() else { return }
        finished.completion?()
    }

    /// Commits the implicit transaction, if one is open, so that every change
    /// made so far on this thread is in effect.
    open class func flush() {
        let stack = SceneTransactionStack.current
        guard stack.explicit.isEmpty, let finished = stack.implicit else { return }
        stack.implicit = nil
        finished.completion?()
    }

    /// Takes the lock that guards scene state shared with a render thread.
    open class func lock() { renderLock.lock() }

    open class func unlock() { renderLock.unlock() }

    /// The duration, in seconds, of animations of the changes in the current
    /// transaction: a quarter of a second inside `begin()` and `commit()`
    /// unless set, and zero outside.
    open class var animationDuration: TimeInterval {
        get {
            let stack = SceneTransactionStack.current
            return stack.value(forKey: animationDurationKey) as? TimeInterval ?? (stack.explicit.isEmpty ? 0 : 0.25)
        }
        set { SceneTransactionStack.current.modify { $0.values[animationDurationKey] = newValue } }
    }

    /// Whether changes in the current transaction skip their implicit animations.
    open class var disableActions: Bool {
        get { SceneTransactionStack.current.value(forKey: disableActionsKey) as? Bool ?? false }
        set { SceneTransactionStack.current.modify { $0.values[disableActionsKey] = newValue } }
    }

    /// The block that runs once the current transaction's animations finish.
    open class var completionBlock: (() -> Void)? {
        get {
            let stack = SceneTransactionStack.current
            return stack.explicit.last.map(\.completion) ?? stack.implicit?.completion
        }
        set { SceneTransactionStack.current.modify { $0.completion = newValue } }
    }

    /// A value stored in the current transaction or one that encloses it.
    open class func value(forKey key: String) -> Any? {
        SceneTransactionStack.current.value(forKey: key)
    }

    /// Stores a value in the current transaction.
    open class func setValue(_ value: Any?, forKey key: String) {
        SceneTransactionStack.current.modify { $0.values[key] = value }
    }
}
