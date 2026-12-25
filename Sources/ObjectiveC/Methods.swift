import ShimSupport
import Synchronization

// The functions of the Objective-C runtime that find a method of a class and
// replace its implementation, as far as dispatch by name can answer them.
// See DESIGN.md section 6.7.
//
// A method here is a registration: what `objc-lower` registers for an app's
// Objective-C-exposed members, and what a shim class registers by hand. A
// framework method that is only a Swift method of the shim has none, and
// `class_getInstanceMethod` answers nil for it, which is Apple's answer for
// a class without the method, and the true one: the shim calls such a method
// as Swift calls any, so no replacement could reach it.
//
// Replacing an implementation is not implemented. A replacement would be
// called for a selector sent through the registry and not where Swift calls
// the method, which is every call a shim class makes of its own methods, so
// code that replaces a framework method would run on as if it had; and an
// implementation made from a block arrives as `Any`, with nothing to say
// what arguments to call it with.

/// An opaque type that represents a method in a class definition.
public typealias Method = OpaquePointer

/// A pointer to the start of a method implementation.
public typealias IMP = OpaquePointer

private struct MethodKey: Hashable {
    /// The class that registered the method.
    var cls: ObjectIdentifier
    var selector: Selector
    var isClassMethod: Bool
}

/// The methods handed out, by what they stand for: a method is the same
/// one each time it is asked for, whichever class of its line is asked.
private let methods = Mutex([MethodKey: UInt]())

private func method(_ cls: AnyClass, _ selector: Selector, isClassMethod: Bool) -> Method? {
    guard let owner = _objcRegisteringClass(cls, selector, ofClassMethod: isClassMethod) else { return nil }
    let key = MethodKey(cls: ObjectIdentifier(owner), selector: selector, isClassMethod: isClassMethod)
    let address = methods.withLock { known in
        if let address = known[key] { return address }
        // An address of its own, which nothing else has; methods are never unloaded.
        let address = UInt(bitPattern: UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))
        known[key] = address
        return address
    }
    return Method(bitPattern: address)
}

/// Returns a specified instance method for a given class: the method of
/// `cls` or its nearest superclass that implements `name`, or nil when none
/// of them does.
public func class_getInstanceMethod(_ cls: AnyClass?, _ name: Selector) -> Method? {
    cls.flatMap { method($0, name, isClassMethod: false) }
}

/// Returns a pointer to the data structure describing a given class method
/// for a given class, or nil when neither the class nor its superclasses
/// have it.
public func class_getClassMethod(_ cls: AnyClass?, _ name: Selector) -> Method? {
    cls.flatMap { method($0, name, isClassMethod: true) }
}

/// Sets the implementation of a method, and returns the previous one.
@discardableResult
public func method_setImplementation(_ m: Method, _ imp: IMP) -> IMP {
    unimplemented()
}

/// Creates a pointer to a function that calls the specified block when the
/// method is called.
public func imp_implementationWithBlock(_ block: Any) -> IMP {
    unimplemented()
}
