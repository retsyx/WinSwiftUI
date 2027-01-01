import Synchronization

// Dispatch by name: the part of the Objective-C runtime that macOS Swift code
// relies on without saying so. A class registers an implementation for a
// selector; sending a selector to an object looks the implementation up along
// the object's superclass chain and calls it.
//
// Names beginning with `_objc` are the contract between this module, the
// lowering tool's generated code, and the other shim modules. They are public
// because generated code in app modules calls them, not because apps should.

/// The arguments of a selector send, in declaration order.
///
/// The subscript is generic so that generated code can write `o.method(a[0])`
/// and let the compiler pick the parameter's type.
public struct _ObjCArguments {
    public var values: [Any?]

    @inlinable
    public init(_ values: [Any?] = []) {
        self.values = values
    }

    public subscript<Argument>(index: Int) -> Argument {
        let value: Any? = index < values.count ? values[index] : nil
        // `nil as? Argument` succeeds when Argument is itself optional, which
        // is how a missing or nil sender reaches an optional parameter.
        if let typed = value as? Argument { return typed }
        let found = value.map { String(describing: type(of: $0)) } ?? "nil"
        fatalError("selector argument \(index) is \(found) but the method expects \(Argument.self)")
    }
}

/// An implementation as the runtime stores it: receiver and arguments in,
/// boxed result out. A method returning `Void` yields `nil`.
public typealias _ObjCIMP = (AnyObject, _ObjCArguments) -> Any?

/// A class-method implementation. Its receiver is the class itself, which on
/// Windows is not an object, so it has its own type.
public typealias _ObjCClassIMP = (AnyClass, _ObjCArguments) -> Any?

/// The outcome of sending a selector.
public enum _ObjCSendResult {
    /// No class in the receiver's chain implements the selector.
    case notHandled
    /// The method ran. The payload is its result, `nil` for `Void` or a nil optional.
    case handled(Any?)

    public var wasHandled: Bool {
        if case .handled = self { return true }
        return false
    }

    public var value: Any? {
        if case .handled(let value) = self { return value }
        return nil
    }
}

private struct RuntimeState {
    /// Implementations by the class that declares them.
    var instanceMethods: [ObjectIdentifier: [Selector: _ObjCIMP]] = [:]
    var classMethods: [ObjectIdentifier: [Selector: _ObjCClassIMP]] = [:]
    /// Resolved lookups by receiver class. `.some(nil)` records a miss.
    var instanceCache: [ObjectIdentifier: [Selector: _ObjCIMP?]] = [:]
    var classCache: [ObjectIdentifier: [Selector: _ObjCClassIMP?]] = [:]
}

private let runtime = Mutex(RuntimeState())

// MARK: Registration

/// Registers a raw implementation for instances of `cls` and its subclasses.
public func _objcRegisterIMP(_ cls: AnyClass, _ selector: Selector, _ imp: @escaping _ObjCIMP) {
    runtime.withLock { state in
        state.instanceMethods[ObjectIdentifier(cls), default: [:]][selector] = imp
        state.instanceCache.removeAll(keepingCapacity: true)
    }
}

/// Registers a raw implementation for the class object itself (`class func`).
public func _objcRegisterClassIMP(_ cls: AnyClass, _ selector: Selector, _ imp: @escaping _ObjCClassIMP) {
    runtime.withLock { state in
        state.classMethods[ObjectIdentifier(cls), default: [:]][selector] = imp
        state.classCache.removeAll(keepingCapacity: true)
    }
}

/// Registers an instance method. This is the form generated code uses:
///
///     _objcRegisterMethod(Controller.self, "clicked:") { o, a in o.clicked(a[0]) }
///
/// The closure is typed `@MainActor` so that it compiles whether or not the
/// method it calls is main-actor isolated. The runtime calls it on whatever
/// thread the selector is sent from, exactly as `objc_msgSend` would: actor
/// isolation is a compile-time property and a selector send never checked it.
public func _objcRegisterMethod<Receiver: AnyObject, Result>(
    _ cls: Receiver.Type,
    _ selector: String,
    _ body: @escaping @MainActor (Receiver, _ObjCArguments) -> Result
) {
    let call = unsafeBitCast(body, to: ((Receiver, _ObjCArguments) -> Result).self)
    _objcRegisterIMP(cls, Selector(selector)) { receiver, arguments in
        _objcBox(call(unsafeDowncast(receiver, to: Receiver.self), arguments))
    }
}

/// Registers a class method (`@objc static func` or `@objc class func`).
public func _objcRegisterClassMethod<Receiver: AnyObject, Result>(
    _ cls: Receiver.Type,
    _ selector: String,
    _ body: @escaping @MainActor (Receiver.Type, _ObjCArguments) -> Result
) {
    let call = unsafeBitCast(body, to: ((Receiver.Type, _ObjCArguments) -> Result).self)
    _objcRegisterClassIMP(cls, Selector(selector)) { receiver, arguments in
        _objcBox(call(receiver as! Receiver.Type, arguments))
    }
}

/// Boxes a method result. `Void` and a nil optional both become `nil`.
@usableFromInline
internal func _objcBox<Result>(_ value: Result) -> Any? {
    if Result.self == Void.self { return nil }
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .optional {
        return mirror.children.first?.value
    }
    return value
}

// MARK: Lookup

/// The implementation `cls` or its nearest superclass registered for `selector`.
public func _objcLookup(_ cls: AnyClass, _ selector: Selector) -> _ObjCIMP? {
    runtime.withLock { state in
        let key = ObjectIdentifier(cls)
        if let cached = state.instanceCache[key]?[selector] { return cached }
        var found: _ObjCIMP?
        var current: AnyClass? = cls
        while let candidate = current {
            if let imp = state.instanceMethods[ObjectIdentifier(candidate)]?[selector] {
                found = imp
                break
            }
            current = _getSuperclass(candidate)
        }
        state.instanceCache[key, default: [:]][selector] = .some(found)
        return found
    }
}

/// A class whose class methods are registered when one is first looked for
/// and not found, as an Objective-C class can add a method when it is first
/// sent (`+resolveClassMethod:`). A framework's classes adopt it so that a
/// class method sent by name, before anything else of the framework has run,
/// finds its registration.
public protocol _ObjCResolvesClassMethods: AnyObject {
    /// Registers the class's class methods, if `selector` may be one of
    /// them. Returns whether the lookup should be tried again.
    static func _objcResolveClassMethod(_ selector: Selector) -> Bool
}

/// The class-method implementation `cls` or its nearest superclass
/// registered. When there is none, the first class in that line that
/// resolves class methods (`_ObjCResolvesClassMethods`) may register it.
public func _objcLookupClassMethod(_ cls: AnyClass, _ selector: Selector) -> _ObjCClassIMP? {
    if let found = _objcRegisteredClassMethod(cls, selector) { return found }
    if _objcRegisterModules(of: cls), let found = _objcRegisteredClassMethod(cls, selector) { return found }
    var current: AnyClass? = cls
    while let candidate = current {
        if let resolver = candidate as? any _ObjCResolvesClassMethods.Type {
            return resolver._objcResolveClassMethod(selector) ? _objcRegisteredClassMethod(cls, selector) : nil
        }
        current = _getSuperclass(candidate)
    }
    return nil
}

private func _objcRegisteredClassMethod(_ cls: AnyClass, _ selector: Selector) -> _ObjCClassIMP? {
    runtime.withLock { state in
        let key = ObjectIdentifier(cls)
        if let cached = state.classCache[key]?[selector] { return cached }
        var found: _ObjCClassIMP?
        var current: AnyClass? = cls
        while let candidate = current {
            if let imp = state.classMethods[ObjectIdentifier(candidate)]?[selector] {
                found = imp
                break
            }
            current = _getSuperclass(candidate)
        }
        state.classCache[key, default: [:]][selector] = .some(found)
        return found
    }
}

/// The class whose registration a lookup of `selector` on `cls` finds: `cls`
/// or its nearest superclass that registered an instance method, or a class
/// method, under it. A class in that line that resolves class methods has
/// registered them by then.
func _objcRegisteringClass(_ cls: AnyClass, _ selector: Selector, ofClassMethod: Bool) -> AnyClass? {
    if ofClassMethod, _objcLookupClassMethod(cls, selector) == nil { return nil }
    return runtime.withLock { state in
        var current: AnyClass? = cls
        while let candidate = current {
            let key = ObjectIdentifier(candidate)
            let isRegistered = ofClassMethod ? state.classMethods[key]?[selector] != nil
                : state.instanceMethods[key]?[selector] != nil
            if isRegistered { return candidate }
            current = _getSuperclass(candidate)
        }
        return nil
    }
}

/// Whether `object` responds to `selector`, as `respondsToSelector:` answers:
/// its class's own `responds(to:)` when it overrides it (Forwarding.swift),
/// otherwise whether it has an implementation.
public func _objcResponds(_ object: AnyObject, to selector: Selector) -> Bool {
    if let answer = _objcRespondsOverride(object, selector) { return answer }
    return _objcHasMethod(object, selector)
}

/// Whether `object`'s class or a superclass has an implementation for
/// `selector`: what `NSObject`'s own `respondsToSelector:` answers.
public func _objcHasMethod(_ object: AnyObject, _ selector: Selector) -> Bool {
    _objcLookup(type(of: object), selector) != nil
}

/// Whether instances of `cls` have an implementation for `selector`, also
/// before any instance was made.
public func _objcInstancesRespond(_ cls: AnyClass, to selector: Selector) -> Bool {
    _objcLookup(cls, selector) != nil || _objcRegisterModules(of: cls) && _objcLookup(cls, selector) != nil
}

// MARK: Sending

/// Sends `selector` to `object`. A message the object has no implementation
/// for goes where its `forwardingTarget(for:)` says, as `objc_msgSend` sends
/// it. Does nothing and reports `.notHandled` when no object in that line has
/// an implementation; callers that require delivery check the result.
@discardableResult
public func _objcSend(
    _ object: AnyObject,
    _ selector: Selector,
    _ arguments: [Any?] = []
) -> _ObjCSendResult {
    if let imp = _objcLookup(type(of: object), selector) {
        return .handled(imp(object, _ObjCArguments(arguments)))
    }
    guard let target = _objcForwardingObject(object, selector) else { return .notHandled }
    return _objcSend(target, selector, arguments)
}

/// Sends `selector` to a class object.
@discardableResult
public func _objcSendClass(
    _ cls: AnyClass,
    _ selector: Selector,
    _ arguments: [Any?] = []
) -> _ObjCSendResult {
    guard let imp = _objcLookupClassMethod(cls, selector) else { return .notHandled }
    return .handled(imp(cls, _ObjCArguments(arguments)))
}
