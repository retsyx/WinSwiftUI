import Foundation
import ShimSupport

/// Sets a control style for a view and its descendants. One generic modifier
/// serves every kind of style.
internal struct _StyleWritingModifier<Style>: _PrimitiveModifier {
    var style: Style
}

/// What a built-in style's `makeBody` returns: the runtime draws the control
/// natively, in the manner `style` names.
nonisolated internal struct _BuiltInStyleBody<Style, Configuration>: View, _PrimitiveView {
    typealias Body = Never
    var style: Style
    var configuration: Configuration
}

// MARK: - Button styles

/// What a button is for, which affects how it is shown.
public struct ButtonRole: Equatable, Sendable {
    internal let _raw: Int

    /// A button that deletes or otherwise destroys data.
    public static let destructive = ButtonRole(_raw: 0)
    /// A button that cancels the current operation.
    public static let cancel = ButtonRole(_raw: 1)
}

/// The label, role and pressed state of a button being styled.
public struct ButtonStyleConfiguration {
    /// The button's label, as a style sees it.
    public struct Label {
        public typealias Body = Never
        internal let _content: any View
    }

    public let role: ButtonRole?
    public let label: Label
    public let isPressed: Bool
}
extension ButtonStyleConfiguration.Label: View, _PrimitiveView {}

/// The label and role of a button being styled, and its action.
public struct PrimitiveButtonStyleConfiguration {
    /// The button's label, as a style sees it.
    public struct Label {
        public typealias Body = Never
        internal let _content: any View
    }

    public let role: ButtonRole?
    public let label: Label
    internal let _action: @MainActor () -> Void

    /// Performs the button's action.
    @MainActor public func trigger() { _action() }
}
extension PrimitiveButtonStyleConfiguration.Label: View, _PrimitiveView {}

/// A style that changes a button's appearance and keeps its standard interaction.
@MainActor @preconcurrency
public protocol ButtonStyle {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = ButtonStyleConfiguration
}

/// A style that defines both a button's appearance and its interaction.
@MainActor @preconcurrency
public protocol PrimitiveButtonStyle {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = PrimitiveButtonStyleConfiguration
}

/// The default button style for the button's context.
nonisolated public struct DefaultButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A button with no decoration around its label.
nonisolated public struct PlainButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A button with no border.
nonisolated public struct BorderlessButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A button with the standard border.
nonisolated public struct BorderedButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A button with a prominent, tinted border.
nonisolated public struct BorderedProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A button that looks like a link.
nonisolated public struct LinkButtonStyle: PrimitiveButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

nonisolated extension PrimitiveButtonStyle where Self == DefaultButtonStyle {
    public static var automatic: DefaultButtonStyle { DefaultButtonStyle() }
}

nonisolated extension PrimitiveButtonStyle where Self == PlainButtonStyle {
    public static var plain: PlainButtonStyle { PlainButtonStyle() }
}

nonisolated extension PrimitiveButtonStyle where Self == BorderlessButtonStyle {
    public static var borderless: BorderlessButtonStyle { BorderlessButtonStyle() }
}

nonisolated extension PrimitiveButtonStyle where Self == BorderedButtonStyle {
    public static var bordered: BorderedButtonStyle { BorderedButtonStyle() }
}

nonisolated extension PrimitiveButtonStyle where Self == BorderedProminentButtonStyle {
    public static var borderedProminent: BorderedProminentButtonStyle { BorderedProminentButtonStyle() }
}

nonisolated extension PrimitiveButtonStyle where Self == LinkButtonStyle {
    public static var link: LinkButtonStyle { LinkButtonStyle() }
}

nonisolated extension View {
    /// Sets the style of buttons in the view.
    public func buttonStyle<S: PrimitiveButtonStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }

    /// Sets the style of buttons in the view.
    public func buttonStyle<S: ButtonStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }
}

// MARK: - Picker styles

/// A style for pickers. Only the built-in styles exist.
public protocol PickerStyle {}

/// The default picker style for the picker's context.
public struct DefaultPickerStyle: PickerStyle { public init() {} }
/// A picker shown as a pop-up menu.
public struct MenuPickerStyle: PickerStyle { public init() {} }
/// A picker whose options are shown in line with the content around it.
public struct InlinePickerStyle: PickerStyle { public init() {} }
/// A picker shown as a segmented control.
public struct SegmentedPickerStyle: PickerStyle { public init() {} }
/// A picker shown as a group of radio buttons.
public struct RadioGroupPickerStyle: PickerStyle { public init() {} }
/// A picker shown as a row of compact options.
public struct PalettePickerStyle: PickerStyle { public init() {} }

extension PickerStyle where Self == DefaultPickerStyle {
    public static var automatic: DefaultPickerStyle { DefaultPickerStyle() }
}
extension PickerStyle where Self == MenuPickerStyle {
    public static var menu: MenuPickerStyle { MenuPickerStyle() }
}
extension PickerStyle where Self == InlinePickerStyle {
    public static var inline: InlinePickerStyle { InlinePickerStyle() }
}
extension PickerStyle where Self == SegmentedPickerStyle {
    public static var segmented: SegmentedPickerStyle { SegmentedPickerStyle() }
}
extension PickerStyle where Self == RadioGroupPickerStyle {
    public static var radioGroup: RadioGroupPickerStyle { RadioGroupPickerStyle() }
}
extension PickerStyle where Self == PalettePickerStyle {
    public static var palette: PalettePickerStyle { PalettePickerStyle() }
}

nonisolated extension View {
    /// Sets the style of pickers in the view.
    public func pickerStyle<S: PickerStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }
}

// MARK: - Text field styles

/// A style for text fields. Only the built-in styles exist.
public protocol TextFieldStyle {}

/// The default text field style for the field's context.
public struct DefaultTextFieldStyle: TextFieldStyle { public init() {} }
/// A text field with no decoration.
public struct PlainTextFieldStyle: TextFieldStyle { public init() {} }
/// A text field with a rounded border.
public struct RoundedBorderTextFieldStyle: TextFieldStyle { public init() {} }
/// A text field with a square border.
public struct SquareBorderTextFieldStyle: TextFieldStyle { public init() {} }

extension TextFieldStyle where Self == DefaultTextFieldStyle {
    public static var automatic: DefaultTextFieldStyle { DefaultTextFieldStyle() }
}
extension TextFieldStyle where Self == PlainTextFieldStyle {
    public static var plain: PlainTextFieldStyle { PlainTextFieldStyle() }
}
extension TextFieldStyle where Self == RoundedBorderTextFieldStyle {
    public static var roundedBorder: RoundedBorderTextFieldStyle { RoundedBorderTextFieldStyle() }
}
extension TextFieldStyle where Self == SquareBorderTextFieldStyle {
    public static var squareBorder: SquareBorderTextFieldStyle { SquareBorderTextFieldStyle() }
}

nonisolated extension View {
    /// Sets the style of text fields in the view.
    public func textFieldStyle<S: TextFieldStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }
}

// MARK: - Menu styles

/// The label and content of a menu being styled.
public struct MenuStyleConfiguration {
    /// The menu's label, as a style sees it.
    public struct Label {
        public typealias Body = Never
        internal let _content: any View
    }

    /// The menu's items, as a style sees them.
    public struct Content {
        public typealias Body = Never
        internal let _content: any View
    }
}
extension MenuStyleConfiguration.Label: View, _PrimitiveView {}
extension MenuStyleConfiguration.Content: View, _PrimitiveView {}

/// A style for menus.
@MainActor @preconcurrency
public protocol MenuStyle {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = MenuStyleConfiguration
}

/// The default menu style for the menu's context.
nonisolated public struct DefaultMenuStyle: MenuStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A menu shown as a borderless button.
nonisolated public struct BorderlessButtonMenuStyle: MenuStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A menu shown as a button, styled by the button style in effect.
nonisolated public struct ButtonMenuStyle: MenuStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

nonisolated extension MenuStyle where Self == DefaultMenuStyle {
    public static var automatic: DefaultMenuStyle { DefaultMenuStyle() }
}
nonisolated extension MenuStyle where Self == BorderlessButtonMenuStyle {
    public static var borderlessButton: BorderlessButtonMenuStyle { BorderlessButtonMenuStyle() }
}
nonisolated extension MenuStyle where Self == ButtonMenuStyle {
    public static var button: ButtonMenuStyle { ButtonMenuStyle() }
}

nonisolated extension View {
    /// Sets the style of menus in the view.
    public func menuStyle<S: MenuStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }

    /// Shows or hides the indicator that marks a control as a menu.
    public func menuIndicator(_ visibility: Visibility) -> some View {
        environment(\.menuIndicatorVisibility, visibility)
    }
}

// MARK: - Form styles

/// The content of a form being styled.
public struct FormStyleConfiguration {
    /// The form's content, as a style sees it.
    public struct Content {
        public typealias Body = Never
        internal let _content: any View
    }

    public let content: Content
}
extension FormStyleConfiguration.Content: View, _PrimitiveView {}

/// A style for forms.
@MainActor @preconcurrency
public protocol FormStyle {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = FormStyleConfiguration
}

/// The default form style for the form's context.
nonisolated public struct AutomaticFormStyle: FormStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A form whose sections are visually grouped boxes.
nonisolated public struct GroupedFormStyle: FormStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A form with labels in one column and controls in another.
nonisolated public struct ColumnsFormStyle: FormStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

nonisolated extension FormStyle where Self == AutomaticFormStyle {
    public static var automatic: AutomaticFormStyle { AutomaticFormStyle() }
}
nonisolated extension FormStyle where Self == GroupedFormStyle {
    public static var grouped: GroupedFormStyle { GroupedFormStyle() }
}
nonisolated extension FormStyle where Self == ColumnsFormStyle {
    public static var columns: ColumnsFormStyle { ColumnsFormStyle() }
}

nonisolated extension View {
    /// Sets the style of forms in the view.
    public func formStyle<S: FormStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }
}

// MARK: - Toggle styles

/// The label and state of a toggle being styled.
public struct ToggleStyleConfiguration {
    /// The toggle's label, as a style sees it.
    public struct Label {
        public typealias Body = Never
        internal let _content: any View
    }

    public let label: Label
    @Binding public var isOn: Bool
    /// Whether the toggle stands for several values that differ.
    public var isMixed: Bool
}
extension ToggleStyleConfiguration.Label: View, _PrimitiveView {}

/// A style for toggles.
@MainActor @preconcurrency
public protocol ToggleStyle {
    associatedtype Body: View
    @ViewBuilder @MainActor @preconcurrency func makeBody(configuration: Self.Configuration) -> Self.Body
    typealias Configuration = ToggleStyleConfiguration
}

/// The default toggle style for the toggle's context.
nonisolated public struct DefaultToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A toggle shown as a switch.
nonisolated public struct SwitchToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A toggle shown as a checkbox.
nonisolated public struct CheckboxToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

/// A toggle shown as a button that stays pressed while on.
nonisolated public struct ButtonToggleStyle: ToggleStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        _BuiltInStyleBody(style: self, configuration: configuration)
    }
}

nonisolated extension ToggleStyle where Self == DefaultToggleStyle {
    public static var automatic: DefaultToggleStyle { DefaultToggleStyle() }
}
nonisolated extension ToggleStyle where Self == SwitchToggleStyle {
    public static var `switch`: SwitchToggleStyle { SwitchToggleStyle() }
}
nonisolated extension ToggleStyle where Self == CheckboxToggleStyle {
    public static var checkbox: CheckboxToggleStyle { CheckboxToggleStyle() }
}
nonisolated extension ToggleStyle where Self == ButtonToggleStyle {
    public static var button: ButtonToggleStyle { ButtonToggleStyle() }
}

nonisolated extension View {
    /// Sets the style of toggles in the view.
    public func toggleStyle<S: ToggleStyle>(_ style: S) -> some View {
        modifier(_StyleWritingModifier(style: style))
    }
}
