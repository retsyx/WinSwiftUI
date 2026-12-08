import Synchronization

// The parts of message dispatch that a class takes over by overriding
// NSObject's `responds(to:)` and `forwardingTarget(for:)`, and the sending of
// a protocol's optional requirements. See DESIGN.md section 6.7.
//
// Windows Foundation's NSObject declares neither method, and the shim cannot
// add them: a member that an extension declares cannot be overridden. So
// `objc-lower` removes `override` from an app class's declaration of either,
// leaving an ordinary method, and registers it under its Objective-C
// selector. The runtime looks for those registrations wherever Objective-C
// sends `respondsToSelector:` or `forwardingTargetForSelector:` itself.

/// The selector an override of `responds(to:)` is registered under.
public let _objcRespondsToSelector: Selector = "respondsToSelector:"

/// The selector an override of `forwardingTarget(for:)` is registered under.
public let _objcForwardingTargetSelector: Selector = "forwardingTargetForSelector:"

/// What the receiver's own `responds(to:)` answers, or nil when its class
/// does not override it.
func _objcRespondsOverride(_ object: AnyObject, _ selector: Selector) -> Bool? {
    guard let imp = _objcLookup(type(of: object), _objcRespondsToSelector) else { return nil }
    return imp(object, _ObjCArguments([selector])) as? Bool ?? false
}

/// What the receiver's own `forwardingTarget(for:)` returns, or nil when
/// its class does not override it.
public func _objcForwardingTarget(_ object: AnyObject, _ selector: Selector) -> Any? {
    guard let imp = _objcLookup(type(of: object), _objcForwardingTargetSelector) else { return nil }
    return imp(object, _ObjCArguments([selector]))
}

/// The object a message that `object` has no implementation for goes to,
/// or nil. A target that is the receiver itself forwards nothing, as in
/// Objective-C, where returning `self` means "no fast forwarding".
func _objcForwardingObject(_ object: AnyObject, _ selector: Selector) -> AnyObject? {
    guard let target = _objcForwardingTarget(object, selector) else { return nil }
    let targetObject = target as AnyObject
    return targetObject === object ? nil : targetObject
}

/// What `super.responds(to:)` and `super.forwardingTarget(for:)` reach in an
/// app class whose superclass's are NSObject's: an override that `objc-lower`
/// made an ordinary method has no superclass method to call, so the tool
/// writes `_ObjCRootObject(self)` in place of `super`.
public struct _ObjCRootObject {
    private let object: AnyObject

    public init(_ object: AnyObject) {
        self.object = object
    }

    /// NSObject's answer: whether the object's class has an implementation.
    public func responds(to aSelector: Selector!) -> Bool {
        guard let aSelector else { return false }
        return _objcHasMethod(object, aSelector)
    }

    /// NSObject's answer: no target.
    public func forwardingTarget(for aSelector: Selector!) -> Any? {
        nil
    }
}

// MARK: Optional requirements

// Objective-C sends an optional requirement only to an object that responds
// to it, and decides that before the call: `x.m?(a)` evaluates `a` only when
// `x` has the method, and a message the receiver has no method for can still
// reach the object it forwards to. Here a protocol requirement that Apple
// declares optional has a default implementation instead (DESIGN.md 6.7), so
// the runtime chooses the object first, from its registrations, and the call
// is then an ordinary Swift call on that object:
//
//     x?.windowShouldClose?(w)  ->  _objcOptional(x, "windowShouldClose:")?.windowShouldClose(w)
//
// `objc-lower` registers every method with which an app class implements an
// optional requirement of a framework protocol, so the runtime knows those.
// It knows that a class has no others only when the tool saw the whole
// class: the tool says so with `_objcRegisterKnownClass` for a class of the
// app that hangs from NSObject. For an object whose every class up to the
// root is known, no registration means no method. For any other object (a
// framework class, an app class below one, a generic or local class) the
// runtime cannot tell a method it was not told about from one that is
// absent, so the message goes to the object, and the shim's default
// implementation, which does what the framework does when the method is
// absent, answers in place of nil.

private let knownClasses = Mutex(Set<ObjectIdentifier>())

/// Records that every method with which `cls` itself, as opposed to its
/// superclasses, implements an optional requirement is registered.
public func _objcRegisterKnownClass(_ cls: AnyClass) {
    knownClasses.withLock { _ = $0.insert(ObjectIdentifier(cls)) }
}

/// Whether the registrations of `cls` and its superclasses list all their
/// methods that implement optional requirements. The root class above
/// `cls`, NSObject, has none.
func _objcKnowsEveryMethod(of cls: AnyClass) -> Bool {
    knownClasses.withLock { known in
        var current: AnyClass = cls
        while true {
            guard known.contains(ObjectIdentifier(current)) else { return false }
            guard let superclass = _getSuperclass(current), _getSuperclass(superclass) != nil else { return true }
            current = superclass
        }
    }
}

/// The object that receives `selector` when an app calls the optional
/// requirement on `receiver` (`receiver?.requirement?(...)`), or nil when
/// Objective-C would not send it: no receiver, a receiver whose
/// `responds(to:)` says no, or one known to have no such method and no
/// object to forward it to.
public func _objcOptional<Receiver>(_ receiver: Receiver?, _ selector: Selector) -> Receiver? {
    messageTarget(receiver, selector, asksReceiver: true, absenceIsKnown: true)
}

/// The object that receives a delegate message `selector` that a framework
/// class sends to `receiver`: the receiver, or the object it forwards the
/// message to, or nil when its `responds(to:)` says no. The framework does
/// what it does for an absent method when this is nil. A receiver whose
/// method the runtime does not know of is sent the message, which reaches
/// either its method or the protocol's default.
public func _objcMessageTarget<Receiver>(_ receiver: Receiver?, _ selector: Selector) -> Receiver? {
    messageTarget(receiver, selector, asksReceiver: true, absenceIsKnown: false)
}

private func messageTarget<Receiver>(
    _ receiver: Receiver?, _ selector: Selector, asksReceiver: Bool, absenceIsKnown: Bool
) -> Receiver? {
    guard let receiver else { return nil }
    let object = receiver as AnyObject
    if asksReceiver, _objcRespondsOverride(object, selector) == false { return nil }
    if _objcHasMethod(object, selector) { return receiver }
    // A forwarded message is sent on without asking the target, as
    // `objc_msgSend` sends it.
    if let target = _objcForwardingObject(object, selector), let typed = target as? Receiver {
        return messageTarget(typed, selector, asksReceiver: false, absenceIsKnown: absenceIsKnown)
    }
    return absenceIsKnown && _objcKnowsEveryMethod(of: type(of: object)) ? nil : receiver
}
