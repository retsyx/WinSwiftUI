import Foundation
import ShimSupport

// MARK: - Modifier storage

/// The anchor a popover is attached to.
public enum PopoverAttachmentAnchor {
    /// A rectangle of the view the popover is attached to.
    case rect(Anchor<CGRect>.Source)
    /// A point of the view the popover is attached to.
    case point(UnitPoint)
}

/// Presents content while an item exists. `isPresented` forms present a
/// `Bool`-derived item.
internal struct _PopoverModifier<Item, PopoverContent: View>: _PrimitiveModifier {
    var item: Binding<Item?>
    var attachmentAnchor: PopoverAttachmentAnchor
    var arrowEdge: Edge
    var content: (Item) -> PopoverContent
}

internal struct _SheetModifier<Item, SheetContent: View>: _PrimitiveModifier {
    var item: Binding<Item?>
    var onDismiss: (() -> Void)?
    var content: (Item) -> SheetContent
}

internal struct _AlertModifier<Actions: View, Message: View>: _PrimitiveModifier {
    var title: Text
    var isPresented: Binding<Bool>
    var actions: Actions
    var message: Message
}

internal struct _ContextMenuModifier<MenuItems: View>: _PrimitiveModifier {
    var menuItems: MenuItems
}

extension Binding where Value == Bool {
    /// A binding to an optional marker that is non-nil while this binding is true.
    internal var _presentedItem: Binding<Void?> {
        Binding<Void?>(get: { wrappedValue ? () : nil }, set: { wrappedValue = $0 != nil })
    }
}

// MARK: - Popover and sheet

nonisolated extension View {
    /// Presents a popover while a condition is true.
    public func popover<Content: View>(
        isPresented: Binding<Bool>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        arrowEdge: Edge = .top, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(_PopoverModifier(
            item: isPresented._presentedItem, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge,
            content: { _ in content() }))
    }

    /// Presents a popover for an item while the item is not nil.
    public func popover<Item: Identifiable, Content: View>(
        item: Binding<Item?>, attachmentAnchor: PopoverAttachmentAnchor = .rect(.bounds),
        arrowEdge: Edge = .top, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        modifier(_PopoverModifier(item: item, attachmentAnchor: attachmentAnchor, arrowEdge: arrowEdge, content: content))
    }

    /// Presents a sheet while a condition is true.
    public func sheet<Content: View>(
        isPresented: Binding<Bool>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        modifier(_SheetModifier(item: isPresented._presentedItem, onDismiss: onDismiss, content: { _ in content() }))
    }

    /// Presents a sheet for an item while the item is not nil.
    public func sheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        modifier(_SheetModifier(item: item, onDismiss: onDismiss, content: content))
    }

    /// Prevents the user from dismissing the presentation the view is in.
    public func interactiveDismissDisabled(_ isDisabled: Bool = true) -> some View {
        modifier(_InteractiveDismissModifier(isDisabled: isDisabled))
    }
}

internal struct _InteractiveDismissModifier: _PrimitiveModifier {
    var isDisabled: Bool
}

// MARK: - Alert

nonisolated extension View {
    /// Presents an alert with a title and actions while a condition is true.
    public func alert<A: View>(
        _ titleKey: LocalizedStringKey, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A
    ) -> some View {
        modifier(_AlertModifier(title: Text(titleKey), isPresented: isPresented, actions: actions(), message: EmptyView()))
    }

    /// Presents an alert with a title and actions while a condition is true.
    @_disfavoredOverload
    public func alert<S: StringProtocol, A: View>(
        _ title: S, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A
    ) -> some View {
        modifier(_AlertModifier(title: Text(title), isPresented: isPresented, actions: actions(), message: EmptyView()))
    }

    /// Presents an alert with a title and actions while a condition is true.
    public func alert<A: View>(_ title: Text, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A) -> some View {
        modifier(_AlertModifier(title: title, isPresented: isPresented, actions: actions(), message: EmptyView()))
    }

    /// Presents an alert with a title, actions and a message while a condition is true.
    public func alert<A: View, M: View>(
        _ titleKey: LocalizedStringKey, isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M
    ) -> some View {
        modifier(_AlertModifier(title: Text(titleKey), isPresented: isPresented, actions: actions(), message: message()))
    }

    /// Presents an alert with a title, actions and a message while a condition is true.
    @_disfavoredOverload
    public func alert<S: StringProtocol, A: View, M: View>(
        _ title: S, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M
    ) -> some View {
        modifier(_AlertModifier(title: Text(title), isPresented: isPresented, actions: actions(), message: message()))
    }

    /// Presents an alert with a title, actions and a message while a condition is true.
    public func alert<A: View, M: View>(
        _ title: Text, isPresented: Binding<Bool>, @ViewBuilder actions: () -> A, @ViewBuilder message: () -> M
    ) -> some View {
        modifier(_AlertModifier(title: title, isPresented: isPresented, actions: actions(), message: message()))
    }
}

// MARK: - Context menu

nonisolated extension View {
    /// Adds a context menu to the view.
    public func contextMenu<MenuItems: View>(@ViewBuilder menuItems: () -> MenuItems) -> some View {
        modifier(_ContextMenuModifier(menuItems: menuItems()))
    }
}

// MARK: - Dismissal

/// What the runtime knows about the presentation or window a view is in. The
/// runtime subclasses this; outside a presentation the action does nothing,
/// as on macOS.
internal class _DismissTarget {
    init() {}
    @MainActor func dismiss() {}
}

/// An action that dismisses the presentation or closes the window a view is in.
@MainActor @preconcurrency
public struct DismissAction {
    internal let _target: _DismissTarget

    nonisolated internal init(_target: _DismissTarget = _DismissTarget()) {
        self._target = _target
    }

    /// Dismisses the presentation, if the view is in one.
    public func callAsFunction() {
        _target.dismiss()
    }
}

extension EnvironmentValues {
    private enum DismissKey: EnvironmentKey {
        static var defaultValue: DismissAction { DismissAction() }
    }

    private enum IsPresentedKey: EnvironmentKey {
        static var defaultValue: Bool { false }
    }

    /// An action that dismisses the presentation the view is in.
    public internal(set) var dismiss: DismissAction {
        get { self[DismissKey.self] }
        set { self[DismissKey.self] = newValue }
    }

    /// Whether the view is in a presentation.
    public internal(set) var isPresented: Bool {
        get { self[IsPresentedKey.self] }
        set { self[IsPresentedKey.self] = newValue }
    }
}
