// Selector-based API of Foundation, on the dispatch-by-name runtime in
// WSUObjectiveC (DESIGN.md section 6.7).

/// The selector with the given Objective-C name.
public func NSSelectorFromString(_ aSelectorName: String) -> Selector {
    Selector(aSelectorName)
}

/// The Objective-C name of a selector.
public func NSStringFromSelector(_ aSelector: Selector) -> String {
    aSelector.description
}

/// Keeps the object a `perform` call returned alive until the thread's next
/// `perform`. On macOS that object is autoreleased; Windows has no
/// autorelease pool, so an unretained reference needs another owner.
private func unmanaged(_ result: Any?) -> Unmanaged<AnyObject>! {
    let storage = Thread.current.threadDictionary
    let key = "FoundationCompat.performResult"
    guard let result else {
        storage.removeObject(forKey: key)
        return nil
    }
    let object = result as AnyObject
    storage[key] = object
    return Unmanaged.passUnretained(object)
}

extension NSObjectProtocol {
    /// Whether the receiver has a method for the selector, or what its
    /// class's own `responds(to:)` says, if it declares one (DESIGN.md 6.7).
    public func responds(to aSelector: Selector!) -> Bool {
        guard let aSelector else { return false }
        return _objcResponds(self, to: aSelector)
    }

    /// The object that receives the messages the receiver has no method
    /// for: what its class's own `forwardingTarget(for:)` returns, if it
    /// declares one, and otherwise nil.
    public func forwardingTarget(for aSelector: Selector!) -> Any? {
        guard let aSelector else { return nil }
        return _objcForwardingTarget(self, aSelector)
    }

    /// Sends a message with no arguments and returns its result, if it is an object.
    @discardableResult
    public func perform(_ aSelector: Selector!) -> Unmanaged<AnyObject>! {
        unmanaged(_send(aSelector, []))
    }

    /// Sends a message with one argument.
    @discardableResult
    public func perform(_ aSelector: Selector!, with object: Any!) -> Unmanaged<AnyObject>! {
        unmanaged(_send(aSelector, [object]))
    }

    /// Sends a message with two arguments.
    @discardableResult
    public func perform(_ aSelector: Selector!, with object1: Any!, with object2: Any!) -> Unmanaged<AnyObject>! {
        unmanaged(_send(aSelector, [object1, object2]))
    }

    private func _send(_ selector: Selector, _ arguments: [Any?]) -> Any? {
        let result = _objcSend(self, selector, arguments)
        guard result.wasHandled else {
            // What the Objective-C runtime raises as an exception.
            fatalError("-[\(type(of: self)) \(selector)]: unrecognized selector sent to instance")
        }
        return result.value
    }
}

extension NSObject {
    /// Whether instances of the class have a method for the selector.
    public class func instancesRespond(to aSelector: Selector!) -> Bool {
        guard let aSelector else { return false }
        return _objcInstancesRespond(self, to: aSelector)
    }

    /// Sends a message with no arguments to the class, which runs the class
    /// method of that name, and returns its result, if it is an object.
    @discardableResult
    public class func perform(_ aSelector: Selector!) -> Unmanaged<AnyObject>! {
        unmanaged(_sendToClass(aSelector, []))
    }

    /// Sends a message with one argument to the class.
    @discardableResult
    public class func perform(_ aSelector: Selector!, with object: Any!) -> Unmanaged<AnyObject>! {
        unmanaged(_sendToClass(aSelector, [object]))
    }

    /// Sends a message with two arguments to the class.
    @discardableResult
    public class func perform(_ aSelector: Selector!, with object1: Any!, with object2: Any!) -> Unmanaged<AnyObject>! {
        unmanaged(_sendToClass(aSelector, [object1, object2]))
    }

    private class func _sendToClass(_ selector: Selector, _ arguments: [Any?]) -> Any? {
        let result = _objcSendClass(self, selector, arguments)
        guard result.wasHandled else {
            fatalError("+[\(self) \(selector)]: unrecognized selector sent to class")
        }
        return result.value
    }
}
