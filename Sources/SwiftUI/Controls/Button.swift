import Foundation

/// A control that performs an action when the user activates it.
nonisolated public struct Button<Label: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _role: ButtonRole?
    internal var _action: @MainActor () -> Void
    internal var _label: Label

    public init(action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        _role = nil
        _action = action
        _label = label()
    }

    public init(role: ButtonRole?, action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        _role = role
        _action = action
        _label = label()
    }
}

nonisolated extension Button where Label == Text {
    public init(_ titleKey: LocalizedStringKey, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { Text(title) }
    }

    public init(_ titleKey: LocalizedStringKey, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, role: ButtonRole?, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { Text(title) }
    }
}

nonisolated extension Button where Label == WSUSwiftUI.Label<Text, Image> {
    public init(_ titleKey: LocalizedStringKey, systemImage: String, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { WSUSwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage: String, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { WSUSwiftUI.Label(title, systemImage: systemImage) }
    }

    public init(
        _ titleKey: LocalizedStringKey, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void
    ) {
        self.init(role: role, action: action) { WSUSwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(
        _ title: S, systemImage: String, role: ButtonRole?, action: @escaping @MainActor () -> Void
    ) {
        self.init(role: role, action: action) { WSUSwiftUI.Label(title, systemImage: systemImage) }
    }
}

/// A control that switches between on and off.
nonisolated public struct Toggle<Label: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _isOn: Binding<Bool>
    internal var _label: Label

    public init(isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        _isOn = isOn
        _label = label()
    }
}

nonisolated extension Toggle where Label == Text {
    public init(_ titleKey: LocalizedStringKey, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { Text(title) }
    }
}

nonisolated extension Toggle where Label == WSUSwiftUI.Label<Text, Image> {
    public init(_ titleKey: LocalizedStringKey, systemImage: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { WSUSwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage: String, isOn: Binding<Bool>) {
        self.init(isOn: isOn) { WSUSwiftUI.Label(title, systemImage: systemImage) }
    }
}

/// A control for choosing a value from a bounded range.
nonisolated public struct Slider<Label: View, ValueLabel: View>: View, _PrimitiveView {
    public typealias Body = Never
    /// The value as a fraction of the way through the range.
    internal var _fraction: Binding<Double>
    /// The step as a fraction of the range, or nil for a continuous slider.
    internal var _step: Double?
    internal var _onEditingChanged: (Bool) -> Void
    internal var _label: Label
    internal var _minimumValueLabel: ValueLabel
    internal var _maximumValueLabel: ValueLabel

    internal init<V: BinaryFloatingPoint>(
        _value: Binding<V>, bounds: ClosedRange<V>, step: V.Stride?, onEditingChanged: @escaping (Bool) -> Void,
        label: Label, minimumValueLabel: ValueLabel, maximumValueLabel: ValueLabel
    ) where V.Stride: BinaryFloatingPoint {
        let lower = Double(bounds.lowerBound), span = Double(bounds.upperBound) - Double(bounds.lowerBound)
        _fraction = Binding(
            get: { span > 0 ? (Double(_value.wrappedValue) - lower) / span : 0 },
            set: { _value.wrappedValue = V(lower + min(max($0, 0), 1) * span) }
        )
        _step = step.flatMap { span > 0 ? Double($0) / span : nil }
        _onEditingChanged = onEditingChanged
        _label = label
        _minimumValueLabel = minimumValueLabel
        _maximumValueLabel = maximumValueLabel
    }
}

nonisolated extension Slider {
    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V> = 0...1,
        @ViewBuilder label: () -> Label,
        @ViewBuilder minimumValueLabel: () -> ValueLabel, @ViewBuilder maximumValueLabel: () -> ValueLabel,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: nil, onEditingChanged: onEditingChanged,
                  label: label(), minimumValueLabel: minimumValueLabel(), maximumValueLabel: maximumValueLabel())
    }

    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1,
        @ViewBuilder label: () -> Label,
        @ViewBuilder minimumValueLabel: () -> ValueLabel, @ViewBuilder maximumValueLabel: () -> ValueLabel,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: step, onEditingChanged: onEditingChanged,
                  label: label(), minimumValueLabel: minimumValueLabel(), maximumValueLabel: maximumValueLabel())
    }
}

nonisolated extension Slider where ValueLabel == EmptyView {
    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V> = 0...1,
        @ViewBuilder label: () -> Label, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: nil, onEditingChanged: onEditingChanged,
                  label: label(), minimumValueLabel: EmptyView(), maximumValueLabel: EmptyView())
    }

    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1,
        @ViewBuilder label: () -> Label, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: step, onEditingChanged: onEditingChanged,
                  label: label(), minimumValueLabel: EmptyView(), maximumValueLabel: EmptyView())
    }
}

nonisolated extension Slider where Label == EmptyView, ValueLabel == EmptyView {
    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V> = 0...1, onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: nil, onEditingChanged: onEditingChanged,
                  label: EmptyView(), minimumValueLabel: EmptyView(), maximumValueLabel: EmptyView())
    }

    public init<V: BinaryFloatingPoint>(
        value: Binding<V>, in bounds: ClosedRange<V>, step: V.Stride = 1,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) where V.Stride: BinaryFloatingPoint {
        self.init(_value: value, bounds: bounds, step: step, onEditingChanged: onEditingChanged,
                  label: EmptyView(), minimumValueLabel: EmptyView(), maximumValueLabel: EmptyView())
    }
}

/// A view that shows the progress of a task, or that a task is under way.
nonisolated public struct ProgressView<Label: View, CurrentValueLabel: View>: View, _PrimitiveView {
    public typealias Body = Never
    /// The fraction completed, or nil for an indeterminate indicator.
    internal var _fractionCompleted: Double?
    internal var _label: Label
    internal var _currentValueLabel: CurrentValueLabel

    internal init(fraction: Double?, label: Label, currentValueLabel: CurrentValueLabel) {
        _fractionCompleted = fraction
        _label = label
        _currentValueLabel = currentValueLabel
    }

    internal static func fraction<V: BinaryFloatingPoint>(_ value: V?, total: V) -> Double? {
        guard let value, total > 0 else { return nil }
        return min(max(Double(value) / Double(total), 0), 1)
    }
}

nonisolated extension ProgressView where CurrentValueLabel == EmptyView {
    /// An indeterminate progress view.
    public init() where Label == EmptyView {
        self.init(fraction: nil, label: EmptyView(), currentValueLabel: EmptyView())
    }

    public init(@ViewBuilder label: () -> Label) {
        self.init(fraction: nil, label: label(), currentValueLabel: EmptyView())
    }

    public init(_ titleKey: LocalizedStringKey) where Label == Text {
        self.init(fraction: nil, label: Text(titleKey), currentValueLabel: EmptyView())
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S) where Label == Text {
        self.init(fraction: nil, label: Text(title), currentValueLabel: EmptyView())
    }
}

nonisolated extension ProgressView {
    /// A progress view that shows how much of a total is complete.
    public init<V: BinaryFloatingPoint>(value: V?, total: V = 1.0) where Label == EmptyView, CurrentValueLabel == EmptyView {
        self.init(fraction: Self.fraction(value, total: total), label: EmptyView(), currentValueLabel: EmptyView())
    }

    public init<V: BinaryFloatingPoint>(
        value: V?, total: V = 1.0, @ViewBuilder label: () -> Label
    ) where CurrentValueLabel == EmptyView {
        self.init(fraction: Self.fraction(value, total: total), label: label(), currentValueLabel: EmptyView())
    }

    public init<V: BinaryFloatingPoint>(
        value: V?, total: V = 1.0, @ViewBuilder label: () -> Label,
        @ViewBuilder currentValueLabel: () -> CurrentValueLabel
    ) {
        self.init(fraction: Self.fraction(value, total: total), label: label(), currentValueLabel: currentValueLabel())
    }

    public init<V: BinaryFloatingPoint>(
        _ titleKey: LocalizedStringKey, value: V?, total: V = 1.0
    ) where Label == Text, CurrentValueLabel == EmptyView {
        self.init(fraction: Self.fraction(value, total: total), label: Text(titleKey), currentValueLabel: EmptyView())
    }

    @_disfavoredOverload
    public init<S: StringProtocol, V: BinaryFloatingPoint>(
        _ title: S, value: V?, total: V = 1.0
    ) where Label == Text, CurrentValueLabel == EmptyView {
        self.init(fraction: Self.fraction(value, total: total), label: Text(title), currentValueLabel: EmptyView())
    }
}
