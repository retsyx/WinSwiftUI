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
