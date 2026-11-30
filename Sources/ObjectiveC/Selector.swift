/// A method name in Objective-C form, such as `clicked:` or
/// `tableView:didSelectRowAt:`.
///
/// On Apple platforms a selector is a uniqued pointer owned by the Objective-C
/// runtime. Windows has no such runtime, so here a selector is its name, and
/// two selectors are equal when their names are. See DESIGN.md section 6.7.
public struct Selector: Hashable, Sendable, ExpressibleByStringLiteral,
    CustomStringConvertible, CustomDebugStringConvertible
{
    @usableFromInline
    internal let _name: String

    /// Creates a selector from its Objective-C name.
    @inlinable
    public init(_ name: String) {
        _name = name
    }

    @inlinable
    public init(stringLiteral value: String) {
        _name = value
    }

    public var description: String { _name }

    public var debugDescription: String { _name }

    /// The number of arguments a method with this name takes: its colon count.
    public var _argumentCount: Int {
        _name.utf8.reduce(0) { $1 == UInt8(ascii: ":") ? $0 + 1 : $0 }
    }
}
