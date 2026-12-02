import Foundation
import WSUAppKit
import WSUObjectiveC
import WSUPlatform

// A SwiftUI `TextField` seen from AppKit (Docs/design/swiftui-seen-from-appkit.md,
// section 4.5).
//
// On every macOS release a `TextField` in a hosting view is an `NSTextField`
// (SwiftUI-Introspect declares it for 10.15 to 27). Mac code and tests find
// it among the hosting view's descendants, make it first responder, edit it
// through its field editor (`currentEditor()`, an `NSTextView`), and send
// Return and Escape to it. So while a host has an owner view, a text field's
// node shows an `NSTextField` of its own (`_HostingTextField`, or for a
// `SecureField` an `NSSecureTextField`), hosted as a representable's view is:
// a subview of its AppKit container, its element placed by the commit step
// at the node's place in the drawing order. A host with no owner view (a
// test's, or what one presents) keeps the platform field of its own, as
// before. One `measure` serves both, and a change of owner switches between
// them, keeping the text, the selection and the focus.
//
// What maps to what:
//
// - the binding is `stringValue`: the app's changes are pushed to the field,
//   and the user's edits, which reach the field from its field editor
//   (`textDidChange(_:)`), are written through the binding; a formatted
//   field takes its value's canonical text when editing ends;
// - `@FocusState` and `focused(_:)` are the window's first responder, both
//   ways: focus given to the field makes it first responder (its field
//   editor takes the role), and the first responder entering or leaving it,
//   whoever moved it, moves the host's focus
//   (`NSView._firstResponderDidChange`);
// - `onSubmit` is the field's action, which AppKit sends on Return;
// - `onExitCommand` is `cancelOperation(_:)`, which the field editor sends
//   for Escape up the responder chain to the field;
// - the prompt, or failing that the title, is `placeholderString`;
// - `textFieldStyle(.plain)` is a field with no bezel, border or
//   background; the other styles are bezeled;
// - `multilineTextAlignment` is `alignment`, `disabled` is `isEnabled`, the
//   control size is `controlSize`, and the font and colour are those a
//   `Text` would be drawn in there, as for the platform's field.
//
// The field has no stand-in (Runtime/StandIns.swift): it is a real view, and
// it is one leaf to a search of the hosting view's descendants (while it is
// edited, the leaf is its field editor, at the same frame). To assistive
// technology it is one element, the platform field AppKit shows it with:
// AppKit's container element around it stays silent.

/// What a text field's AppKit view tells the node that shows it.
@MainActor
internal protocol _TextFieldViewOwner: AnyObject {
    /// The user changed the text: the field holds `text` now.
    func fieldTextDidChange(_ text: String)
    /// The field's editing session ended: Return, or the field lost focus.
    func fieldDidEndEditing()
    /// The window's first responder entered (true) or left the field.
    func fieldFocusDidChange(_ hasFocus: Bool)
    /// The field sent its action: the user pressed Return.
    func fieldDidSubmit()
    /// The action of the nearest `onExitCommand` around the field, if any.
    var fieldExitAction: (() -> Void)? { get }
}

/// What the two kinds of a text field's AppKit view share.
@MainActor
internal final class _TextFieldLink {
    weak var owner: (any _TextFieldViewOwner)?
    /// The target of the field's action. A control holds its target weakly,
    /// so the link keeps it.
    let target = _TextFieldActionTarget()
    /// Whether the content takes hits: false under `allowsHitTesting(false)`.
    var takesHits = true
    /// Whether the owner was last told that the field has focus.
    private var reportedFocus = false

    init(owner: any _TextFieldViewOwner) {
        self.owner = owner
        target.link = self
    }

    /// Makes `field` send its action to the target.
    func configure(_ field: NSTextField) {
        field.target = target
        field.action = _TextFieldActionTarget.submit
    }

    /// Whether `field` is its window's first responder, itself or through
    /// its field editor.
    static func hasKeyboardFocus(_ field: NSTextField) -> Bool {
        guard let window = field.window else { return false }
        return window.firstResponder === field || field.currentEditor() != nil
    }

    /// The first responder moved to or from `field` or its field editor:
    /// the owner is told when the field gained or lost it.
    func firstResponderDidChange(in field: NSTextField) {
        let focused = Self.hasKeyboardFocus(field)
        guard focused != reportedFocus else { return }
        reportedFocus = focused
        owner?.fieldFocusDidChange(focused)
    }
}

/// Receives a text field's action and passes it to the field's node.
@MainActor
internal final class _TextFieldActionTarget {
    weak var link: _TextFieldLink?

    /// The action, registered with the selector runtime the first time it
    /// is asked for, so that AppKit's `sendAction(_:to:)` reaches it.
    static let submit: Selector = {
        _objcRegisterMethod(_TextFieldActionTarget.self, "_submitTextField:") { target, _ in
            target.link?.owner?.fieldDidSubmit()
        }
        return Selector("_submitTextField:")
    }()
}

/// A text field's AppKit view, either kind.
@MainActor
internal protocol _HostingTextFieldView: NSTextField {
    var link: _TextFieldLink { get }
}

/// The `NSTextField` a SwiftUI `TextField` is shown as in a host that has an
/// owner view.
@MainActor
internal final class _HostingTextField: NSTextField, _HostingTextFieldView {
    let link: _TextFieldLink

    init(owner: any _TextFieldViewOwner) {
        link = _TextFieldLink(owner: owner)
        super.init(frame: .zero)
        link.configure(self)
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI text field's NSTextField cannot be decoded from an archive")
    }

    override func _firstResponderDidChange() { link.firstResponderDidChange(in: self) }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        link.owner?.fieldTextDidChange(stringValue)
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        link.owner?.fieldDidEndEditing()
    }

    /// Escape, from the field editor: the nearest `onExitCommand` around the
    /// field runs; with none, the command goes on up the responder chain.
    override func cancelOperation(_ sender: Any?) {
        if let action = link.owner?.fieldExitAction { action() } else { super.cancelOperation(sender) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        link.takesHits ? super.hitTest(point) : nil
    }
}

/// The `NSSecureTextField` a SwiftUI `SecureField` is shown as in a host that
/// has an owner view. The same as `_HostingTextField` in all but its class.
@MainActor
internal final class _HostingSecureTextField: NSSecureTextField, _HostingTextFieldView {
    let link: _TextFieldLink

    init(owner: any _TextFieldViewOwner) {
        link = _TextFieldLink(owner: owner)
        super.init(frame: .zero)
        link.configure(self)
    }

    /// Made by SwiftUI only, never decoded from an archive.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("WinSwiftUI: a SwiftUI secure field's NSSecureTextField cannot be decoded from an archive")
    }

    override func _firstResponderDidChange() { link.firstResponderDidChange(in: self) }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        link.owner?.fieldTextDidChange(stringValue)
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        link.owner?.fieldDidEndEditing()
    }

    override func cancelOperation(_ sender: Any?) {
        if let action = link.owner?.fieldExitAction { action() } else { super.cancelOperation(sender) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        link.takesHits ? super.hitTest(point) : nil
    }
}

// MARK: - What the field is given

/// What a text field's node pushes to its AppKit view.
internal struct _TextFieldLook: Equatable {
    var text = ""
    var placeholder = ""
    var font = FontDescription(size: 13)
    var color = PlatformColor.black
    var alignment = WSUPlatform.TextAlignment.leading
    var isPlain = false
    var isRoundedBezel = false
    var isEnabled = true
    var size: WSUPlatform.ControlSize = .regular
}

extension _TextFieldLook {
    /// Pushes to `field` what differs from what it shows, or from what was
    /// last pushed (`previous`) for what the field cannot be compared on.
    @MainActor
    func push(to field: NSTextField, previous: _TextFieldLook?) {
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        if previous?.font != font || field.font == nil { field.font = _nsFont(font) }
        if previous?.color != color || field.textColor == nil {
            field.textColor = NSColor(srgbRed: CGFloat(color.red), green: CGFloat(color.green),
                                      blue: CGFloat(color.blue), alpha: CGFloat(color.alpha))
        }
        let alignment: NSTextAlignment
        switch self.alignment {
        case .leading: alignment = .natural
        case .center: alignment = .center
        case .trailing: alignment = .right
        }
        if field.alignment != alignment { field.alignment = alignment }
        // A plain field has no bezel, border or background; the others are
        // bezeled, as AppKit's fields are by default.
        if field.isBezeled == isPlain { field.isBezeled = !isPlain }
        if field.isBordered { field.isBordered = false }
        if field.drawsBackground == isPlain { field.drawsBackground = !isPlain }
        let bezel: NSTextField.BezelStyle = isRoundedBezel ? .roundedBezel : .squareBezel
        if field.bezelStyle != bezel { field.bezelStyle = bezel }
        if field.isEnabled != isEnabled { field.isEnabled = isEnabled }
        let controlSize: NSControl.ControlSize
        switch size {
        case .mini: controlSize = .mini
        case .small: controlSize = .small
        case .regular: controlSize = .regular
        case .large: controlSize = .large
        }
        if field.controlSize != controlSize { field.controlSize = controlSize }
    }
}

/// The AppKit font for a font as the platform describes it: the system
/// font, its fixed-width form or its form with fixed-width digits, at the
/// size and nearest weight. AppKit's fonts here have no italic, rounded or
/// serif form and cannot be looked up by family yet (`NSFont(name:size:)`),
/// so such a font is shown as the system font of its size and weight.
@MainActor
internal func _nsFont(_ font: FontDescription) -> NSFont {
    let weights: [(Int, NSFont.Weight)] = [
        (100, .ultraLight), (200, .thin), (300, .light), (400, .regular), (500, .medium), (600, .semibold),
        (700, .bold), (800, .heavy), (900, .black),
    ]
    let weight = weights.min { abs($0.0 - font.weight) < abs($1.0 - font.weight) }?.1 ?? .regular
    let size = CGFloat(font.size)
    if font.family == nil, font.design == .monospaced { return .monospacedSystemFont(ofSize: size, weight: weight) }
    if font.family == nil, font.hasMonospacedDigits { return .monospacedDigitSystemFont(ofSize: size, weight: weight) }
    return .systemFont(ofSize: size, weight: weight)
}
