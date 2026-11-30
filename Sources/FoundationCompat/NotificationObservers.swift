// Selector-based notification observers.
//
// Windows Foundation has only the block-based `addObserver(forName:...)`.
// A selector-based registration is kept here as one of those, holding the
// observer weakly as Apple's notification center does. Foundation's own
// `removeObserver` knows nothing of these registrations, so the standard
// overlay pins both `removeObserver` forms to the `_wsu` functions below,
// which remove them and then call Foundation.
//
// A shim module that removes an observer on an app's behalf must call the
// `_wsu` functions too: the pins exist only inside app modules.

/// One selector-based registration and the Foundation token that implements it.
private struct SelectorRegistration {
    weak var observer: AnyObject?
    var name: NSNotification.Name?
    weak var object: AnyObject?
    /// A registration for one object must not outlive it and start matching every sender.
    var hasObject: Bool
    var token: NSObjectProtocol
}

private final class SelectorRegistry: @unchecked Sendable {
    static let shared = SelectorRegistry()

    private let lock = NSLock()
    private var registrations: [ObjectIdentifier: [SelectorRegistration]] = [:]

    func add(_ registration: SelectorRegistration, to center: NotificationCenter) {
        let stale: [NSObjectProtocol] = lock.withLock {
            var list = registrations[ObjectIdentifier(center), default: []]
            let dead = list.filter { $0.observer == nil || ($0.hasObject && $0.object == nil) }
            list.removeAll { $0.observer == nil || ($0.hasObject && $0.object == nil) }
            list.append(registration)
            registrations[ObjectIdentifier(center)] = list
            return dead.map(\.token)
        }
        stale.forEach(center.removeObserver)
    }

    /// Takes out the registrations of `observer` that match, and returns their tokens.
    func remove(
        _ observer: AnyObject, name: NSNotification.Name?, object: AnyObject?, from center: NotificationCenter
    ) -> [NSObjectProtocol] {
        lock.withLock {
            guard var list = registrations[ObjectIdentifier(center)] else { return [] }
            var removed: [NSObjectProtocol] = []
            list.removeAll { registration in
                guard registration.observer === observer || registration.observer == nil else { return false }
                if registration.observer != nil {
                    if let name, registration.name != name { return false }
                    if let object, registration.object !== object { return false }
                }
                removed.append(registration.token)
                return true
            }
            registrations[ObjectIdentifier(center)] = list.isEmpty ? nil : list
            return removed
        }
    }
}

extension NotificationCenter {
    /// Registers `observer` to receive `aSelector` when a matching
    /// notification is posted. A selector that takes an argument gets the
    /// `Notification`. The observer is not retained.
    public func addObserver(
        _ observer: Any, selector aSelector: Selector, name aName: NSNotification.Name?, object anObject: Any?
    ) {
        let target = observer as AnyObject
        let sender = anObject.map { $0 as AnyObject }
        let takesNotification = aSelector._argumentCount > 0
        let token = addObserver(forName: aName, object: anObject, queue: nil) { [weak target] notification in
            guard let target else { return }
            let result = _objcSend(target, aSelector, takesNotification ? [notification] : [])
            guard result.wasHandled else {
                fatalError("-[\(type(of: target)) \(aSelector)]: unrecognized selector sent to instance")
            }
        }
        SelectorRegistry.shared.add(
            SelectorRegistration(observer: target, name: aName, object: sender, hasObject: sender != nil, token: token),
            to: self)
    }

    /// `removeObserver(_:)` for both kinds of registration. Not Apple API: the
    /// standard overlay forwards the app's `removeObserver(_:)` here.
    public func _wsuRemoveObserver(_ observer: Any) {
        let tokens = SelectorRegistry.shared.remove(observer as AnyObject, name: nil, object: nil, from: self)
        tokens.forEach(removeObserver)
        removeObserver(observer)
    }

    /// `removeObserver(_:name:object:)` for both kinds of registration. Not
    /// Apple API: the standard overlay forwards the app's call here.
    public func _wsuRemoveObserver(_ observer: Any, name aName: NSNotification.Name?, object anObject: Any?) {
        let tokens = SelectorRegistry.shared.remove(
            observer as AnyObject, name: aName, object: anObject.map { $0 as AnyObject }, from: self)
        tokens.forEach(removeObserver)
        removeObserver(observer, name: aName, object: anObject)
    }
}
