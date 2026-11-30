import Foundation

/// A key for a value that views pass up the tree to their ancestors.
public protocol PreferenceKey {
    associatedtype Value

    /// The value when no view sets one.
    static var defaultValue: Value { get }

    /// Combines the value so far with the next view's value, in view order.
    static func reduce(value: inout Value, nextValue: () -> Value)
}

extension PreferenceKey where Value: ExpressibleByNilLiteral {
    public static var defaultValue: Value { nil }
}

internal struct _PreferenceWritingModifier<K: PreferenceKey>: _PrimitiveModifier {
    var value: K.Value
}

internal struct _PreferenceTransformModifier<K: PreferenceKey>: _PrimitiveModifier {
    var transform: (inout K.Value) -> Void
}

internal struct _PreferenceActionModifier<K: PreferenceKey>: _PrimitiveModifier where K.Value: Equatable {
    var action: (K.Value) -> Void
}

nonisolated extension View {
    /// Sets a preference value for the view's ancestors to read.
    public func preference<K: PreferenceKey>(key: K.Type = K.self, value: K.Value) -> some View {
        modifier(_PreferenceWritingModifier<K>(value: value))
    }

    /// Changes the preference value that the view's descendants produced.
    public func transformPreference<K: PreferenceKey>(
        _ key: K.Type = K.self, _ callback: @escaping (inout K.Value) -> Void
    ) -> some View {
        modifier(_PreferenceTransformModifier<K>(transform: callback))
    }

    /// Calls `action` when the preference value of the view's subtree changes.
    public func onPreferenceChange<K: PreferenceKey>(
        _ key: K.Type = K.self, perform action: @escaping (K.Value) -> Void
    ) -> some View where K.Value: Equatable {
        modifier(_PreferenceActionModifier<K>(action: action))
    }
}

/// A reference to a geometric value of a view, resolved by a `GeometryProxy`.
public struct Anchor<Value> {
    internal let _resolve: (GeometryProxy) -> Value

    /// A value in a view's coordinate space from which an anchor is made.
    public struct Source {
        internal let _resolve: (GeometryProxy) -> Value
    }
}

extension Anchor.Source where Value == CGRect {
    /// The bounds of the view.
    public static var bounds: Anchor<CGRect>.Source {
        Anchor<CGRect>.Source { CGRect(origin: .zero, size: $0.size) }
    }

    /// A rectangle in the view's coordinate space.
    public static func rect(_ r: CGRect) -> Anchor<CGRect>.Source {
        Anchor<CGRect>.Source { _ in r }
    }
}

extension Anchor.Source where Value == CGPoint {
    /// A point in the view's coordinate space.
    public static func point(_ p: CGPoint) -> Anchor<CGPoint>.Source {
        Anchor<CGPoint>.Source { _ in p }
    }

    /// A point given as fractions of the view's size.
    public static func unitPoint(_ p: UnitPoint) -> Anchor<CGPoint>.Source {
        Anchor<CGPoint>.Source { CGPoint(x: $0.size.width * p.x, y: $0.size.height * p.y) }
    }

    public static var topLeading: Anchor<CGPoint>.Source { unitPoint(.topLeading) }
    public static var top: Anchor<CGPoint>.Source { unitPoint(.top) }
    public static var topTrailing: Anchor<CGPoint>.Source { unitPoint(.topTrailing) }
    public static var leading: Anchor<CGPoint>.Source { unitPoint(.leading) }
    public static var center: Anchor<CGPoint>.Source { unitPoint(.center) }
    public static var trailing: Anchor<CGPoint>.Source { unitPoint(.trailing) }
    public static var bottomLeading: Anchor<CGPoint>.Source { unitPoint(.bottomLeading) }
    public static var bottom: Anchor<CGPoint>.Source { unitPoint(.bottom) }
    public static var bottomTrailing: Anchor<CGPoint>.Source { unitPoint(.bottomTrailing) }
}
