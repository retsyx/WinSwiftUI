// SCNTransaction: groups changes to a scene.
//
// What is changed between `begin()` and `commit()` reaches renderers at the
// outermost commit (SceneState.swift). Without animations there is nothing
// more to a transaction than that, its properties and its completion block,
// which runs when the transaction is committed because no animation outlives
// it. Changes made outside a transaction take effect as they are made, where
// Apple's wait in an implicit one for the run loop's next turn, for `flush()`
// or for a commit on any thread.

/// The transactions of one thread, innermost last.
private final class SceneTransactionStack {
    struct Transaction {
        var values: [String: Any] = [:]
        var completion: (() -> Void)?
    }

    /// Transactions opened by `begin()`.
    var explicit: [Transaction] = []
    /// The objects the open transactions have changed.
    var changed: [any SceneObject] = []
    var changedIdentifiers: Set<ObjectIdentifier> = []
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
    /// How many threads have a transaction open. Guarded by the lock.
    private static var threadsInTransaction = 0

    /// Opens a transaction nested in the current one.
    open class func begin() {
        let stack = SceneTransactionStack.current
        if stack.explicit.isEmpty {
            renderLock.lock()
            threadsInTransaction += 1
            renderLock.unlock()
        }
        stack.explicit.append(SceneTransactionStack.Transaction())
    }

    /// Commits the innermost open transaction. The outermost one's commit is
    /// what shows the changes of all of them.
    open class func commit() {
        let stack = SceneTransactionStack.current
        guard let finished = stack.explicit.popLast() else { return }
        if stack.explicit.isEmpty {
            let changed = stack.changed
            stack.changed = []
            stack.changedIdentifiers = []
            renderLock.lock()
            threadsInTransaction -= 1
            for object in changed { object._transactionEnded() }
            renderLock.unlock()
        }
        finished.completion?()
    }

    /// Whether renderers must go on seeing an object as it is now, because
    /// this thread is about to change it in a transaction for the first
    /// time. The caller holds the lock.
    static func _keepsShownValues(of object: any SceneObject) -> Bool {
        guard threadsInTransaction > 0 else { return false }
        let stack = SceneTransactionStack.current
        guard !stack.explicit.isEmpty, stack.changedIdentifiers.insert(ObjectIdentifier(object)).inserted else { return false }
        stack.changed.append(object)
        return true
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
