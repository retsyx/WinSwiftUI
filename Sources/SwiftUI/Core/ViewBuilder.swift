/// The result builder that turns the statements of a closure into one view.
@resultBuilder
public struct ViewBuilder {
    public static func buildExpression<Content: View>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock() -> EmptyView {
        EmptyView()
    }

    public static func buildBlock<Content: View>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<each Content: View>(
        _ content: repeat each Content
    ) -> TupleView<(repeat each Content)> {
        TupleView(_pack: repeat each content)
    }

    public static func buildIf<Content: View>(_ content: Content?) -> Content? {
        content
    }

    public static func buildEither<TrueContent: View, FalseContent: View>(
        first: TrueContent
    ) -> _ConditionalContent<TrueContent, FalseContent> {
        _ConditionalContent(_storage: .trueContent(first))
    }

    public static func buildEither<TrueContent: View, FalseContent: View>(
        second: FalseContent
    ) -> _ConditionalContent<TrueContent, FalseContent> {
        _ConditionalContent(_storage: .falseContent(second))
    }

    public static func buildLimitedAvailability<Content: View>(_ content: Content) -> AnyView {
        AnyView(content)
    }
}

/// A view made of the views in a tuple, in order.
public struct TupleView<T> {
    public typealias Body = Never
    public var value: T

    /// Lists the children of a tuple built by `ViewBuilder`. Nil for a tuple
    /// passed to the public initializer, which is enumerated by reflection.
    internal let _enumerate: ((T) -> [any View])?

    public init(_ value: T) {
        self.value = value
        self._enumerate = nil
    }

    internal init<each Content: View>(_pack content: repeat each Content) where T == (repeat each Content) {
        self.value = (repeat each content)
        self._enumerate = { tuple in
            var children: [any View] = []
            repeat children.append(each tuple)
            return children
        }
    }

    /// The tuple's views, in order, for the runtime to turn into child nodes.
    internal var _children: [any View] {
        if let _enumerate { return _enumerate(value) }
        if let single = value as? any View { return [single] }
        return Mirror(reflecting: value).children.compactMap { $0.value as? any View }
    }
}
extension TupleView: View, _PrimitiveView {}

/// One of two views, chosen by an `if`/`else` or `switch` in a builder.
public struct _ConditionalContent<TrueContent, FalseContent> {
    public typealias Body = Never

    internal enum Storage {
        case trueContent(TrueContent)
        case falseContent(FalseContent)
    }
    internal let _storage: Storage
}
extension _ConditionalContent: View, _PrimitiveView where TrueContent: View, FalseContent: View {}

extension Optional: View, _PrimitiveView where Wrapped: View {
    public typealias Body = Never
}

/// A view that makes one view for each element of a collection, keeping each
/// one's identity by an ID.
public struct ForEach<Data, ID, Content> where Data: RandomAccessCollection, ID: Hashable {
    public typealias Body = Never

    /// The collection of data the views are made from.
    public var data: Data

    /// Makes the view for one element.
    public var content: (Data.Element) -> Content

    internal let _id: (Data.Element) -> ID
}

extension ForEach: View, _PrimitiveView where Content: View {}

extension ForEach where ID == Data.Element.ID, Content: View, Data.Element: Identifiable {
    /// Makes views from identifiable data.
    public init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) {
        self.data = data
        self.content = content
        self._id = { $0.id }
    }
}

extension ForEach where Content: View {
    /// Makes views from data identified by a key path.
    public init(_ data: Data, id: KeyPath<Data.Element, ID>, @ViewBuilder content: @escaping (Data.Element) -> Content) {
        self.data = data
        self.content = content
        self._id = { $0[keyPath: id] }
    }
}

extension ForEach where Data == Range<Int>, ID == Int, Content: View {
    /// Makes views over a constant range of integers.
    public init(_ data: Range<Int>, @ViewBuilder content: @escaping (Int) -> Content) {
        self.data = data
        self.content = content
        self._id = { $0 }
    }
}
