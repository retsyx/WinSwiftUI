import Foundation

/// Whether two values are the same, as far as the runtime can tell: by `==`
/// where the type is `Equatable`, and otherwise field by field for
/// structures, tuples and optionals. A closure, an object that is not
/// `Equatable`, an enumeration that is not, or anything else the runtime
/// cannot see into is never the same, so that an answer of true can be
/// relied on.
internal func _isSameValue(_ a: Any, _ b: Any) -> Bool {
    guard ObjectIdentifier(type(of: a)) == ObjectIdentifier(type(of: b)) else { return false }
    if let a = a as? any Equatable { return a._isEqual(to: b) }
    let left = Mirror(reflecting: a), right = Mirror(reflecting: b)
    switch left.displayStyle {
    case .struct?, .tuple?, .optional?:
        guard left.children.count == right.children.count else { return false }
        return zip(left.children, right.children).allSatisfy { _isSameValue($0.value, $1.value) }
    default:
        return false
    }
}

extension Equatable {
    fileprivate func _isEqual(to other: Any) -> Bool {
        guard let other = other as? Self else { return false }
        return self == other
    }
}

/// Whether two values that a view reads (from the environment, or through a
/// binding) are the same, as far as the runtime can tell. As `_isSameValue`,
/// but that a value is also the same as a copy of itself: an object is
/// compared by identity, since what changes inside it is announced by the
/// object, and a closure is the same while it is the one closure value.
/// Arrays and dictionaries are compared by their elements.
internal func _isSameEnvironmentValue(_ a: Any, _ b: Any) -> Bool {
    guard ObjectIdentifier(type(of: a)) == ObjectIdentifier(type(of: b)) else { return false }
    func isSameInMemory<T>(_ a: T) -> Bool {
        guard let b = b as? T else { return false }
        return _isSameInMemory(a, b)
    }
    if _openExistential(a, do: isSameInMemory) { return true }
    if let a = a as? any Equatable { return a._isEqual(to: b) }
    let left = Mirror(reflecting: a), right = Mirror(reflecting: b)
    switch left.displayStyle {
    case .struct?, .tuple?, .optional?, .collection?:
        guard left.children.count == right.children.count else { return false }
        return zip(left.children, right.children).allSatisfy { _isSameEnvironmentValue($0.value, $1.value) }
    case .dictionary?:
        guard let a = a as? [AnyHashable: Any], let b = b as? [AnyHashable: Any], a.count == b.count else { return false }
        return a.allSatisfy { key, value in b[key].map { _isSameEnvironmentValue(value, $0) } ?? false }
    default:
        return false
    }
}

/// Whether two values are the same bytes, and so the same value: the same
/// references and the same plain data. Two equal values may differ here (in
/// where their storage is, or in padding).
internal func _isSameInMemory<T>(_ a: T, _ b: T) -> Bool {
    withUnsafeBytes(of: a) { left in withUnsafeBytes(of: b) { right in left.elementsEqual(right) } }
}
