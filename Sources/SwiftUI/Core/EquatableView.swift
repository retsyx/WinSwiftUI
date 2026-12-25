/// A view that is updated only when its value changes: when a view around it
/// is evaluated again and makes a value equal to the one shown, nothing in it
/// is evaluated for that. What its content reads for itself (its state, the
/// models it observes, the environment) updates it as always.
public struct EquatableView<Content: Equatable & View> {
    public typealias Body = Never
    public var content: Content

    public nonisolated init(content: Content) { self.content = content }
}
extension EquatableView: View, _PrimitiveView {}

nonisolated extension View where Self: Equatable {
    /// Prevents the view from updating its child view when its new value is
    /// the same as its old value.
    public func equatable() -> EquatableView<Self> { EquatableView(content: self) }
}
