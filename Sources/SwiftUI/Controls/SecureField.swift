import Foundation

// MARK: - SecureField

/// A control into which the user securely enters private text: what is typed
/// is not shown.
nonisolated public struct SecureField<Label: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _text: Binding<String>
    internal var _label: Label
    internal var _prompt: Text?

    internal init(text: Binding<String>, label: Label, prompt: Text?) {
        _text = text
        _label = label
        _prompt = prompt
    }
}

nonisolated extension SecureField where Label == Text {
    public init(_ titleKey: LocalizedStringKey, text: Binding<String>) {
        self.init(text: text, label: Text(titleKey), prompt: nil)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, text: Binding<String>) {
        self.init(text: text, label: Text(title), prompt: nil)
    }

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, prompt: Text?) {
        self.init(text: text, label: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, text: Binding<String>, prompt: Text?) {
        self.init(text: text, label: Text(title), prompt: prompt)
    }
}

nonisolated extension SecureField {
    public init(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> Label) {
        self.init(text: text, label: label(), prompt: prompt)
    }
}
