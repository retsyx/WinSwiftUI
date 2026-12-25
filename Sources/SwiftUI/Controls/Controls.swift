import Foundation

// MARK: - Label

/// A title and an icon, shown together in the manner of the label's context.
nonisolated public struct Label<Title: View, Icon: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _title: Title
    internal var _icon: Icon

    public init(@ViewBuilder title: () -> Title, @ViewBuilder icon: () -> Icon) {
        _title = title()
        _icon = icon()
    }
}

nonisolated extension Label where Title == Text, Icon == Image {
    public init(_ titleKey: LocalizedStringKey, image name: String) {
        self.init(title: { Text(titleKey) }, icon: { Image(name) })
    }

    public init(_ titleKey: LocalizedStringKey, systemImage name: String) {
        self.init(title: { Text(titleKey) }, icon: { Image(systemName: name) })
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, image name: String) {
        self.init(title: { Text(title) }, icon: { Image(name) })
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage name: String) {
        self.init(title: { Text(title) }, icon: { Image(systemName: name) })
    }
}

// MARK: - Picker

/// A control for choosing one of a set of options, each tagged with a value.
nonisolated public struct Picker<Label: View, SelectionValue: Hashable, Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _selection: Binding<SelectionValue>
    internal var _label: Label
    internal var _content: Content

    public init(
        selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label
    ) {
        _selection = selection
        _label = label()
        _content = content()
    }
}

nonisolated extension Picker where Label == Text {
    public init(_ titleKey: LocalizedStringKey, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content) {
        self.init(selection: selection, content: content) { Text(title) }
    }
}

nonisolated extension Picker where Label == WSUSwiftUI.Label<Text, Image> {
    public init(
        _ titleKey: LocalizedStringKey, systemImage: String, selection: Binding<SelectionValue>,
        @ViewBuilder content: () -> Content
    ) {
        self.init(selection: selection, content: content) { WSUSwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(
        _ title: S, systemImage: String, selection: Binding<SelectionValue>, @ViewBuilder content: () -> Content
    ) {
        self.init(selection: selection, content: content) { WSUSwiftUI.Label(title, systemImage: systemImage) }
    }
}

// MARK: - TextField

/// A control for editing a line of text, or a value shown as text.
nonisolated public struct TextField<Label: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _text: Binding<String>
    /// Called when editing ends, to replace the text with the value's canonical form.
    internal var _commitFormat: (() -> Void)?
    internal var _label: Label
    internal var _prompt: Text?
    internal var _axis: Axis?

    internal init(text: Binding<String>, label: Label, prompt: Text?, axis: Axis? = nil) {
        _text = text
        _label = label
        _prompt = prompt
        _axis = axis
    }

    /// A field that edits `value` as text: the text is parsed as it changes,
    /// and reformatted from the value when editing ends.
    internal init<F: ParseableFormatStyle>(
        value: Binding<F.FormatInput?>, format: F, label: Label, prompt: Text?
    ) where F.FormatOutput == String {
        let draft = _StateBox<String?>(nil)
        _text = Binding(
            get: { draft.value ?? value.wrappedValue.map { format.format($0) } ?? "" },
            set: { text in
                draft.value = text
                if text.isEmpty {
                    value.wrappedValue = nil
                } else if let parsed = try? format.parseStrategy.parse(text) {
                    value.wrappedValue = parsed
                }
            }
        )
        _commitFormat = { draft.value = nil }
        _label = label
        _prompt = prompt
        _axis = nil
    }
}

nonisolated extension TextField where Label == Text {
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

    public init(_ titleKey: LocalizedStringKey, text: Binding<String>, axis: Axis) {
        self.init(text: text, label: Text(titleKey), prompt: nil, axis: axis)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, text: Binding<String>, axis: Axis) {
        self.init(text: text, label: Text(title), prompt: nil, axis: axis)
    }

    public init<F: ParseableFormatStyle>(
        _ titleKey: LocalizedStringKey, value: Binding<F.FormatInput>, format: F, prompt: Text? = nil
    ) where F.FormatOutput == String {
        self.init(value: Binding<F.FormatInput?>(value), format: format, label: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload
    public init<S: StringProtocol, F: ParseableFormatStyle>(
        _ title: S, value: Binding<F.FormatInput>, format: F, prompt: Text? = nil
    ) where F.FormatOutput == String {
        self.init(value: Binding<F.FormatInput?>(value), format: format, label: Text(title), prompt: prompt)
    }

    public init<F: ParseableFormatStyle>(
        _ titleKey: LocalizedStringKey, value: Binding<F.FormatInput?>, format: F, prompt: Text? = nil
    ) where F.FormatOutput == String {
        self.init(value: value, format: format, label: Text(titleKey), prompt: prompt)
    }

    @_disfavoredOverload
    public init<S: StringProtocol, F: ParseableFormatStyle>(
        _ title: S, value: Binding<F.FormatInput?>, format: F, prompt: Text? = nil
    ) where F.FormatOutput == String {
        self.init(value: value, format: format, label: Text(title), prompt: prompt)
    }
}

nonisolated extension TextField {
    public init(text: Binding<String>, prompt: Text? = nil, @ViewBuilder label: () -> Label) {
        self.init(text: text, label: label(), prompt: prompt)
    }

    public init(text: Binding<String>, prompt: Text? = nil, axis: Axis, @ViewBuilder label: () -> Label) {
        self.init(text: text, label: label(), prompt: prompt, axis: axis)
    }
}

// MARK: - Menu

/// A control that shows a menu of actions when activated.
nonisolated public struct Menu<Label: View, Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _label: Label
    internal var _content: Content
    internal var _primaryAction: (() -> Void)?

    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        _label = label()
        _content = content()
        _primaryAction = nil
    }

    /// A menu whose label performs `primaryAction` when clicked and shows the
    /// menu on a secondary gesture.
    public init(
        @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label, primaryAction: @escaping () -> Void
    ) {
        _label = label()
        _content = content()
        _primaryAction = primaryAction
    }
}

nonisolated extension Menu where Label == Text {
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        self.init(content: content) { Text(title) }
    }

    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content, primaryAction: @escaping () -> Void) {
        self.init(content: content, label: { Text(titleKey) }, primaryAction: primaryAction)
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content, primaryAction: @escaping () -> Void) {
        self.init(content: content, label: { Text(title) }, primaryAction: primaryAction)
    }
}

nonisolated extension Menu where Label == WSUSwiftUI.Label<Text, Image> {
    public init(_ titleKey: LocalizedStringKey, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { WSUSwiftUI.Label(titleKey, systemImage: systemImage) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { WSUSwiftUI.Label(title, systemImage: systemImage) }
    }
}

// MARK: - Section, Form, LabeledContent

/// A group of content with an optional header and footer, shown as a section
/// of its container: a form, a menu or a picker.
public struct Section<Parent, Content, Footer> {
    public typealias Body = Never
    internal var _header: Parent
    internal var _content: Content
    internal var _footer: Footer
}

extension Section: View, _PrimitiveView where Parent: View, Content: View, Footer: View {}

extension Section where Parent: View, Content: View, Footer: View {
    public init(
        @ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent, @ViewBuilder footer: () -> Footer
    ) {
        _header = header()
        _content = content()
        _footer = footer()
    }
}

extension Section where Parent == EmptyView, Content: View, Footer: View {
    public init(@ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        _header = EmptyView()
        _content = content()
        _footer = footer()
    }
}

extension Section where Parent: View, Content: View, Footer == EmptyView {
    public init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Parent) {
        _header = header()
        _content = content()
        _footer = EmptyView()
    }
}

extension Section where Parent == EmptyView, Content: View, Footer == EmptyView {
    public init(@ViewBuilder content: () -> Content) {
        _header = EmptyView()
        _content = content()
        _footer = EmptyView()
    }
}

extension Section where Parent == Text, Content: View, Footer == EmptyView {
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        _header = Text(titleKey)
        _content = content()
        _footer = EmptyView()
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        _header = Text(title)
        _content = content()
        _footer = EmptyView()
    }
}

/// A container for controls that edit settings, laid out in the platform's
/// manner for forms.
nonisolated public struct Form<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _content: Content

    public init(@ViewBuilder content: () -> Content) {
        _content = content()
    }
}

/// A value shown next to the label that names it.
public struct LabeledContent<Label, Content> {
    public typealias Body = Never
    internal var _label: Label
    internal var _content: Content
}

extension LabeledContent: View, _PrimitiveView where Label: View, Content: View {}

extension LabeledContent where Label: View, Content: View {
    public init(@ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        _label = label()
        _content = content()
    }
}

extension LabeledContent where Label == Text, Content: View {
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        _label = Text(titleKey)
        _content = content()
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, @ViewBuilder content: () -> Content) {
        _label = Text(title)
        _content = content()
    }
}

extension LabeledContent where Label == Text, Content == Text {
    public init<S: StringProtocol>(_ titleKey: LocalizedStringKey, value: S) {
        _label = Text(titleKey)
        _content = Text(value)
    }

    @_disfavoredOverload
    public init<S1: StringProtocol, S2: StringProtocol>(_ title: S1, value: S2) {
        _label = Text(title)
        _content = Text(value)
    }

    public init<F: FormatStyle>(_ titleKey: LocalizedStringKey, value: F.FormatInput, format: F)
    where F.FormatInput: Equatable, F.FormatOutput == String {
        _label = Text(titleKey)
        _content = Text(value, format: format)
    }

    @_disfavoredOverload
    public init<S: StringProtocol, F: FormatStyle>(_ title: S, value: F.FormatInput, format: F)
    where F.FormatInput: Equatable, F.FormatOutput == String {
        _label = Text(title)
        _content = Text(value, format: format)
    }
}

// MARK: - DisclosureGroup

/// A view that shows or hides its content when the user toggles a disclosure control.
nonisolated public struct DisclosureGroup<Label: View, Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    /// The binding given to the initializer, or nil if the group keeps its own state.
    internal var _isExpanded: Binding<Bool>?
    internal var _content: () -> Content
    internal var _label: Label

    public init(@ViewBuilder content: @escaping () -> Content, @ViewBuilder label: () -> Label) {
        _isExpanded = nil
        _content = content
        _label = label()
    }

    public init(
        isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content, @ViewBuilder label: () -> Label
    ) {
        _isExpanded = isExpanded
        _content = content
        _label = label()
    }
}

nonisolated extension DisclosureGroup where Label == Text {
    public init(_ titleKey: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ label: S, @ViewBuilder content: @escaping () -> Content) {
        self.init(content: content) { Text(label) }
    }

    public init(
        _ titleKey: LocalizedStringKey, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(isExpanded: isExpanded, content: content) { Text(titleKey) }
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(
        _ label: S, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(isExpanded: isExpanded, content: content) { Text(label) }
    }
}

// MARK: - ContentUnavailableView

/// A view that explains that there is nothing to show.
nonisolated public struct ContentUnavailableView<Label: View, Description: View, Actions: View>: View, _PrimitiveView {
    public typealias Body = Never
    internal var _label: Label
    internal var _description: Description
    internal var _actions: Actions

    public init(
        @ViewBuilder label: () -> Label,
        @ViewBuilder description: () -> Description = { EmptyView() },
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        _label = label()
        _description = description()
        _actions = actions()
    }
}

nonisolated extension ContentUnavailableView where Label == WSUSwiftUI.Label<Text, Image>, Description == Text?, Actions == EmptyView {
    public init(_ title: LocalizedStringKey, image name: String, description: Text? = nil) {
        self.init(label: { WSUSwiftUI.Label(title, image: name) }, description: { description })
    }

    public init(_ title: LocalizedStringKey, systemImage name: String, description: Text? = nil) {
        self.init(label: { WSUSwiftUI.Label(title, systemImage: name) }, description: { description })
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, image name: String, description: Text? = nil) {
        self.init(label: { WSUSwiftUI.Label(title, image: name) }, description: { description })
    }

    @_disfavoredOverload
    public init<S: StringProtocol>(_ title: S, systemImage name: String, description: Text? = nil) {
        self.init(label: { WSUSwiftUI.Label(title, systemImage: name) }, description: { description })
    }
}

/// The parts of the `ContentUnavailableView` that says a search found nothing.
nonisolated public struct SearchUnavailableContent {
    /// What was searched for, or nil when it is not told.
    internal static func title(for query: String?) -> String {
        guard let query, !query.isEmpty else { return "No Results" }
        return "No Results for \u{201C}\(query)\u{201D}"
    }

    /// The magnifying glass, and that there are no results.
    nonisolated public struct Label: View {
        internal let _query: String?

        public var body: some View {
            WSUSwiftUI.Label {
                Text(verbatim: title(for: _query))
            } icon: {
                Image(systemName: "magnifyingglass")
            }
        }
    }

    /// What the user can do about it.
    nonisolated public struct Description: View {
        public var body: some View { Text(verbatim: "Check the spelling or try a new search.") }
    }

    /// There is nothing to press.
    nonisolated public struct Actions: View {
        public var body: some View { EmptyView() }
    }
}

nonisolated extension ContentUnavailableView
where Label == SearchUnavailableContent.Label, Description == SearchUnavailableContent.Description,
      Actions == SearchUnavailableContent.Actions {
    /// Says that a search found nothing. In a `searchable` view, which this
    /// layer does not have yet, SwiftUI names what was searched for as well.
    public static var search: ContentUnavailableView { search(text: "") }

    /// Says that a search for `text` found nothing.
    public static func search(text: String) -> ContentUnavailableView {
        ContentUnavailableView(label: { SearchUnavailableContent.Label(_query: text) },
                               description: { SearchUnavailableContent.Description() },
                               actions: { SearchUnavailableContent.Actions() })
    }
}
