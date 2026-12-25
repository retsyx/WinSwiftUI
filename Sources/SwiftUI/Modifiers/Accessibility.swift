import Foundation

/// Characteristics of a view that accessibility clients are told about.
public struct AccessibilityTraits: SetAlgebra, Sendable {
    internal var _bits: UInt64

    internal init(_bits: UInt64) { self._bits = _bits }

    public init() { _bits = 0 }

    public static let isButton = AccessibilityTraits(_bits: 1 << 0)
    public static let isHeader = AccessibilityTraits(_bits: 1 << 1)
    public static let isSelected = AccessibilityTraits(_bits: 1 << 2)
    public static let isLink = AccessibilityTraits(_bits: 1 << 3)
    public static let isSearchField = AccessibilityTraits(_bits: 1 << 4)
    public static let isImage = AccessibilityTraits(_bits: 1 << 5)
    public static let playsSound = AccessibilityTraits(_bits: 1 << 6)
    public static let isKeyboardKey = AccessibilityTraits(_bits: 1 << 7)
    public static let isStaticText = AccessibilityTraits(_bits: 1 << 8)
    public static let isSummaryElement = AccessibilityTraits(_bits: 1 << 9)
    public static let updatesFrequently = AccessibilityTraits(_bits: 1 << 10)
    public static let startsMediaSession = AccessibilityTraits(_bits: 1 << 11)
    public static let allowsDirectInteraction = AccessibilityTraits(_bits: 1 << 12)
    public static let causesPageTurn = AccessibilityTraits(_bits: 1 << 13)
    public static let isModal = AccessibilityTraits(_bits: 1 << 14)
    public static let isToggle = AccessibilityTraits(_bits: 1 << 15)
    public static let isTabBar = AccessibilityTraits(_bits: 1 << 16)

    public func contains(_ member: AccessibilityTraits) -> Bool {
        _bits & member._bits == member._bits
    }

    public func union(_ other: AccessibilityTraits) -> AccessibilityTraits {
        AccessibilityTraits(_bits: _bits | other._bits)
    }

    public func intersection(_ other: AccessibilityTraits) -> AccessibilityTraits {
        AccessibilityTraits(_bits: _bits & other._bits)
    }

    public func symmetricDifference(_ other: AccessibilityTraits) -> AccessibilityTraits {
        AccessibilityTraits(_bits: _bits ^ other._bits)
    }

    public mutating func formUnion(_ other: AccessibilityTraits) { _bits |= other._bits }
    public mutating func formIntersection(_ other: AccessibilityTraits) { _bits &= other._bits }
    public mutating func formSymmetricDifference(_ other: AccessibilityTraits) { _bits ^= other._bits }

    @discardableResult
    public mutating func insert(
        _ newMember: AccessibilityTraits
    ) -> (inserted: Bool, memberAfterInsert: AccessibilityTraits) {
        let existing = intersection(newMember)
        if existing == newMember { return (false, existing) }
        formUnion(newMember)
        return (true, newMember)
    }

    @discardableResult
    public mutating func remove(_ member: AccessibilityTraits) -> AccessibilityTraits? {
        let existing = intersection(member)
        _bits &= ~member._bits
        return existing.isEmpty ? nil : existing
    }

    @discardableResult
    public mutating func update(with newMember: AccessibilityTraits) -> AccessibilityTraits? {
        let existing = intersection(newMember)
        formUnion(newMember)
        return existing.isEmpty ? nil : existing
    }
}

/// How a view's children appear in the accessibility element made for it.
public struct AccessibilityChildBehavior: Hashable, Sendable {
    internal let _raw: Int

    /// The children are hidden; the element stands alone.
    public static let ignore = AccessibilityChildBehavior(_raw: 0)
    /// The children remain elements inside a container element.
    public static let contain = AccessibilityChildBehavior(_raw: 1)
    /// The children's properties are merged into one element.
    public static let combine = AccessibilityChildBehavior(_raw: 2)
}

/// The kind of an accessibility action.
public struct AccessibilityActionKind: Equatable, Sendable {
    internal enum Kind: Equatable, Sendable {
        case `default`, escape, magicTap, delete, showMenu
        case named(Text)
    }
    internal let _kind: Kind

    public static let `default` = AccessibilityActionKind(_kind: .default)
    public static let escape = AccessibilityActionKind(_kind: .escape)
    public static let magicTap = AccessibilityActionKind(_kind: .magicTap)
    public static let delete = AccessibilityActionKind(_kind: .delete)
    public static let showMenu = AccessibilityActionKind(_kind: .showMenu)

    internal init(_kind: Kind) { self._kind = _kind }

    public init(named name: Text) { _kind = .named(name) }
}

/// A modifier that attaches accessibility properties to a view. Every
/// accessibility modifier returns the view wrapped in one of these.
public struct AccessibilityAttachmentModifier {
    public typealias Body = Never

    internal enum Property {
        case label(Text)
        case value(Text)
        case hint(Text)
        case identifier(String)
        case hidden(Bool)
        case addTraits(AccessibilityTraits)
        case removeTraits(AccessibilityTraits)
        case element(children: AccessibilityChildBehavior)
        case action(AccessibilityActionKind, () -> Void)
        case sortPriority(Double)
    }

    internal let _property: Property
}
extension AccessibilityAttachmentModifier: ViewModifier, _PrimitiveModifier {}

nonisolated extension View {
    private func accessibility(_ property: AccessibilityAttachmentModifier.Property)
    -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        modifier(AccessibilityAttachmentModifier(_property: property))
    }

    /// Sets the label accessibility clients read for the view.
    public func accessibilityLabel(_ label: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.label(label))
    }

    /// Sets the label accessibility clients read for the view.
    public func accessibilityLabel(_ labelKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.label(Text(labelKey)))
    }

    /// Sets the label accessibility clients read for the view.
    @_disfavoredOverload
    public func accessibilityLabel<S: StringProtocol>(_ label: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.label(Text(label)))
    }

    /// Describes the view's current value to accessibility clients.
    public func accessibilityValue(_ valueDescription: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.value(valueDescription))
    }

    /// Describes the view's current value to accessibility clients.
    public func accessibilityValue(_ valueKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.value(Text(valueKey)))
    }

    /// Describes the view's current value to accessibility clients.
    @_disfavoredOverload
    public func accessibilityValue<S: StringProtocol>(_ value: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.value(Text(value)))
    }

    /// Tells accessibility clients what activating the view does.
    public func accessibilityHint(_ hint: Text) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.hint(hint))
    }

    /// Tells accessibility clients what activating the view does.
    public func accessibilityHint(_ hintKey: LocalizedStringKey) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.hint(Text(hintKey)))
    }

    /// Tells accessibility clients what activating the view does.
    @_disfavoredOverload
    public func accessibilityHint<S: StringProtocol>(_ hint: S) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.hint(Text(hint)))
    }

    /// Sets the identifier by which automation finds the view.
    public func accessibilityIdentifier(_ identifier: String) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.identifier(identifier))
    }

    /// Hides the view from accessibility clients.
    public func accessibilityHidden(_ hidden: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.hidden(hidden))
    }

    /// Adds accessibility traits to the view.
    public func accessibilityAddTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.addTraits(traits))
    }

    /// Removes accessibility traits from the view.
    public func accessibilityRemoveTraits(_ traits: AccessibilityTraits) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.removeTraits(traits))
    }

    /// Sets the order in which accessibility clients visit the view among its siblings.
    public func accessibilitySortPriority(_ sortPriority: Double) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.sortPriority(sortPriority))
    }

    /// Makes one accessibility element for the view, treating its children as given.
    public func accessibilityElement(children: AccessibilityChildBehavior = .ignore) -> some View {
        accessibility(.element(children: children))
    }

    /// Replaces what accessibility clients find in the view with what they
    /// would find in the views given, which are not drawn.
    public func accessibilityRepresentation<V: View>(@ViewBuilder representation: () -> V) -> some View {
        accessibilityHidden(true).modifier(_LayerModifier(
            position: .overlay, layer: _AccessibilityRepresentation(content: representation()), alignment: .topLeading))
    }

    /// Adds an accessibility action of a standard kind.
    public func accessibilityAction(
        _ actionKind: AccessibilityActionKind = .default, _ handler: @escaping () -> Void
    ) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.action(actionKind, handler))
    }

    /// Adds a named accessibility action.
    public func accessibilityAction(
        named name: Text, _ handler: @escaping () -> Void
    ) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.action(AccessibilityActionKind(named: name), handler))
    }

    /// Adds a named accessibility action.
    public func accessibilityAction(
        named nameKey: LocalizedStringKey, _ handler: @escaping () -> Void
    ) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.action(AccessibilityActionKind(named: Text(nameKey)), handler))
    }

    /// Adds a named accessibility action.
    @_disfavoredOverload
    public func accessibilityAction<S: StringProtocol>(
        named name: S, _ handler: @escaping () -> Void
    ) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        accessibility(.action(AccessibilityActionKind(named: Text(name)), handler))
    }
}
