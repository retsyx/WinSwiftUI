import Foundation

// Label, Section, Form, LabeledContent, DisclosureGroup and
// ContentUnavailableView. The runtime shows each by building it from views
// it already has: stacks, text, images, frames. How these look on macOS
// (spacing, fonts, the arrangement of a form) is the platform's style and is
// not documented; each choice below is an assumption that keeps the
// documented structure (which parts are shown, in what order, and when).

/// The node of a view shown by building other views from it. It has no
/// layout of its own: the built view's items join the enclosing container.
@MainActor
internal final class _ComposedNode: _ForwardingNode {
    private let name: String
    private let compose: (any View, EnvironmentValues) -> (any View)?

    init(name: String, compose: @escaping (any View, EnvironmentValues) -> (any View)?) {
        self.name = name
        self.compose = compose
    }

    override func update(_ view: any View) {
        guard let built = compose(view, environment) else { return }
        child = reconcile(child, with: built, environment: environment)
    }

    override var debugName: String { name }
}

extension EnvironmentValues {
    private enum LabelAxisKey: EnvironmentKey { static var defaultValue: Axis { .horizontal } }

    /// How labels arrange their icon and title: side by side, or the icon
    /// above the title, as a `ContentUnavailableView` shows its label.
    internal var _labelAxis: Axis {
        get { self[LabelAxisKey.self] }
        set { self[LabelAxisKey.self] = newValue }
    }
}

// MARK: - Label

/// A label is its icon then its title, in a stack with the default spacing:
/// side by side and centred, or the icon above the title.
extension Label {
    @MainActor func _makeNode() -> _ViewNode {
        _ComposedNode(name: "Label") { view, environment in
            guard let label = view as? Label<Title, Icon> else { return nil }
            if environment._labelAxis == .vertical {
                return VStack { label._icon; label._title }
            }
            return HStack { label._icon; label._title }
        }
    }
}

// MARK: - Section and Form

/// A section is its header, its content and its footer, which join the
/// enclosing container as a group's members do. In a plain stack that is
/// what SwiftUI shows; inside a plain form the header is not given a style
/// of its own yet. In a menu the header is the section's header item
/// (`Runtime/MenuBuilder.swift`). In a grouped form a section is a box of
/// rows (`Runtime/GroupedForm.swift`); one inside a row is a plain section.
extension Section where Parent: View, Content: View, Footer: View {
    @MainActor func _makeNode() -> _ViewNode {
        let boundaries = _FormRowBoundaries()
        return _ComposedNode(name: "Section") { view, environment in
            guard let section = view as? Section<Parent, Content, Footer> else { return nil }
            if environment._isMenuContent {
                return Group { _MenuSectionHeader(header: section._header); section._content; section._footer }
            }
            if environment._isInGroupedForm, !environment._isGroupedFormRow {
                return _groupedFormSection(header: section._header, content: section._content,
                                           footer: section._footer, boundaries: boundaries)
            }
            return Group { section._header; section._content; section._footer }
        }
    }
}

/// A grouped form is a scrolling column of boxed sections
/// (`Runtime/GroupedForm.swift`). Any other form stacks its rows,
/// leading-aligned, with the default spacing: a simplification of macOS's
/// default form style, the columns style, which puts labels in a
/// trailing-aligned column beside the controls.
extension Form {
    @MainActor func _makeNode() -> _ViewNode {
        _ComposedNode(name: "Form") { view, environment in
            guard let form = view as? Form<Content> else { return nil }
            if environment._formStyle is GroupedFormStyle { return _groupedForm(form._content) }
            return VStack(alignment: .leading) { form._content }
        }
    }
}

/// Labelled content is its label and then its content, side by side, with
/// their first text baselines aligned; in a grouped form's row, the label at
/// the leading edge and the content at the trailing edge.
extension LabeledContent where Label: View, Content: View {
    @MainActor func _makeNode() -> _ViewNode {
        _ComposedNode(name: "LabeledContent") { view, environment in
            guard let labeled = view as? LabeledContent<Label, Content> else { return nil }
            let isRow = environment._isGroupedFormRow
            return HStack(alignment: .firstTextBaseline) {
                labeled._label
                if isRow { Spacer(minLength: 0) }
                labeled._content
            }
        }
    }
}

// MARK: - DisclosureGroup

/// The node of a `DisclosureGroup`: a disclosure indicator beside the label
/// and, when expanded, the content below the two. The content is made only
/// while the group is expanded.
///
/// The group is expanded when its binding says so, or, without a binding,
/// when its own state does; that state starts collapsed, as in SwiftUI, and
/// lasts as long as the node.
///
/// The indicator is a borderless stock button around the chevron, as large
/// as the place the chevron has before the label, so that a click, Space or Enter toggles the group, as the
/// Mac's disclosure button does. The label does not toggle it.
@MainActor
internal final class _DisclosureGroupNode<Label: View, Content: View>: _ForwardingNode {
    private var group: DisclosureGroup<Label, Content>?
    private var ownExpansion = false

    // The group stands for itself in its container's drawing order, so that
    // the commit step meets it and gives its indicator a stand-in.
    override var isStructural: Bool { false }

    var isExpanded: Bool { group?._isExpanded?.wrappedValue ?? ownExpansion }

    override func update(_ view: any View) {
        group = view as? DisclosureGroup<Label, Content>
        compose()
    }

    override func refresh() {
        compose()
    }

    /// Expands or collapses the group: through its binding if it has one,
    /// and otherwise in its own state. Takes effect in the host's next pass.
    func setExpanded(_ expanded: Bool) {
        if let binding = group?._isExpanded {
            binding.wrappedValue = expanded
        } else {
            ownExpansion = expanded
        }
        invalidate()
    }

    private func compose() {
        guard let group else { return }
        let toggle: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.setExpanded(!self.isExpanded)
        }
        // Both the binding and the content's closure may read a model.
        let isRow = environment._isGroupedFormRow
        let built: any View = observing {
            let expanded = isExpanded
            let label = HStack(spacing: 0) {
                _SystemButton(prominence: .borderless, labelStyle: .standard, action: toggle,
                              label: Self.indicator(expanded: expanded))
                HStack { group._label }
            }
            .padding(.trailing, Self.trailingInset)
            if isRow {
                // In a grouped form the label and each view of the content
                // are rows.
                return _GroupedFormRows(content: Group {
                    label
                    if expanded { group._content() }
                })
            }
            return VStack(alignment: .leading, spacing: 0) {
                label
                if expanded { VStack(alignment: .leading) { group._content() } }
            }
        }
        child = reconcile(child, with: built, environment: environment)
    }

    // How macOS lays a group out: the indicator takes 11.5 points before the
    // label, its chevron centred 3 points from the leading edge; the label's
    // row ends 4 points short of the trailing edge; and the content starts
    // below the indicator, at the group's leading edge, not below the label.
    private static var indicatorWidth: CGFloat { 11.5 }
    private static var chevronCenter: CGFloat { 3 }
    private static var trailingInset: CGFloat { 4 }

    private static func indicator(expanded: Bool) -> some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .frame(width: 2 * chevronCenter)
            .frame(width: indicatorWidth, height: 13, alignment: .leading)
    }

    override var debugName: String { "DisclosureGroup" }
}

extension DisclosureGroup {
    @MainActor func _makeNode() -> _ViewNode { _DisclosureGroupNode<Label, Content>() }
}

/// A disclosure group's AppKit stand-in covers its indicator, the image
/// before the label, which a Mac shows as a disclosure button. The label and
/// the content are not the group's: controls in them have their own. See
/// Runtime/StandIns.swift.
extension _DisclosureGroupNode: _ControlStandInNode {
    var standInFrame: CGRect? {
        child.flatMap { _controlPart(of: $0) { $0 is _ImageNode } }?.frame
    }
}

// MARK: - ContentUnavailableView

/// A content-unavailable view fills the space it is offered and centres a
/// column of its label (icon above title, in a title font, with a large
/// symbol), its description (secondary, centred) and its actions.
extension ContentUnavailableView {
    @MainActor func _makeNode() -> _ViewNode {
        _ComposedNode(name: "ContentUnavailableView") { view, _ in
            guard let unavailable = view as? ContentUnavailableView<Label, Description, Actions> else { return nil }
            return VStack {
                unavailable._label
                    .font(.title2)
                    .imageScale(.large)
                    .environment(\._labelAxis, .vertical)
                unavailable._description
                    .font(.callout)
                    .foregroundStyle(HierarchicalShapeStyle.secondary)
                    .multilineTextAlignment(.center)
                unavailable._actions
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
