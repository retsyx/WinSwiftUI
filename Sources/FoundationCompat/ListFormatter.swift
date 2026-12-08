// `ListFormatter`, which Windows Foundation lacks. It joins items with the
// locale's own list pattern ("A, B, and C" in American English), which comes
// from ICU through Foundation's `ListFormatStyle`, as Apple's does.

import Foundation

/// Joins a list of items into one string, in the way of a locale.
open class ListFormatter: Formatter {
    /// The formatter of each item. Without one, an item is its description.
    open var itemFormatter: Formatter?

    /// The locale whose list pattern joins the items.
    open var locale: Locale! = .autoupdatingCurrent

    public override init() {
        super.init()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// The strings joined with the current locale's list pattern.
    open class func localizedString(byJoining strings: [String]) -> String {
        join(strings, locale: .autoupdatingCurrent)
    }

    /// The items, each formatted by `itemFormatter` or described, joined with
    /// the locale's list pattern; nil when the item formatter cannot format one.
    open func string(from items: [Any]) -> String? {
        var strings: [String] = []
        for item in items {
            if let itemFormatter {
                guard let string = itemFormatter.string(for: item) else { return nil }
                strings.append(string)
            } else {
                strings.append(String(describing: item))
            }
        }
        return Self.join(strings, locale: locale ?? .autoupdatingCurrent)
    }

    /// A list of items joined, or nil when `obj` is not an array.
    open override func string(for obj: Any) -> String? {
        guard let items = obj as? [Any] else { return nil }
        return string(from: items)
    }

    open override func copy(with zone: NSZone? = nil) -> Any {
        let copy = ListFormatter()
        copy.itemFormatter = itemFormatter
        copy.locale = locale
        return copy
    }

    private static func join(_ strings: [String], locale: Locale) -> String {
        strings.formatted(.list(type: .and, width: .standard).locale(locale))
    }
}
