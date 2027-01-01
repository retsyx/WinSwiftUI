import Foundation
import Observation
import WSUAppKit
import WSUPlatform

// Stock controls: toggles, sliders, progress views, text fields and pickers,
// and the pieces that buttons and menus share with them.
//
// A control is shown by the platform's own control where Windows has one.
// Its label is SwiftUI content, laid out and drawn by the runtime beside the
// control (or, for a button, on top of it), so a control's element never
// carries a title of its own.
//
// Bindings and controls stay in step in both directions without echo. A
// value the app sets is pushed to the control when the node is updated. A
// value the user sets is written through the binding; the node notes that
// the control already shows it, so the update that follows pushes nothing
// back, and asks for a pass so that a binding which did not take the value
// brings the control back to what it holds.

// MARK: - Environment

extension EnvironmentValues {
    private enum MenuContentKey: EnvironmentKey { static var defaultValue: Bool { false } }

    /// Whether the view is part of the content of a menu, a context menu or a
    /// picker. Controls there are items, not controls: they make no elements,
    /// and the menu builder reads them (see `Runtime/MenuBuilder.swift`).
    internal var _isMenuContent: Bool {
        get { self[MenuContentKey.self] }
        set { self[MenuContentKey.self] = newValue }
    }
}

/// The space between a control and its own label, as in a check box and its
/// title. macOS does not document it; this is close to AppKit's.
internal let _controlLabelSpacing: CGFloat = 6

extension ControlSize {
    /// The platform's size for controls of this size. The platform has no
    /// extra-large size; large stands in for it.
    internal var _platformSize: WSUPlatform.ControlSize {
        switch self {
        case .mini: return .mini
        case .small: return .small
        case .regular: return .regular
        case .large, .extraLarge: return .large
        }
    }
}

// MARK: - Measuring stock controls

/// What a control is given that changes the size it measures at.
internal struct _ControlLook: Equatable {
    var title = ""
    var size: WSUPlatform.ControlSize = .regular
    var prominence: ControlProminence = .standard
    var items: [String] = []
    var progress: _ProgressLook?
    /// For a field: the font of its text.
    var font: FontDescription?

    @MainActor
    func apply(to control: any PlatformControl) {
        control.title = title
        control.image = nil
        control.controlSize = size
        control.prominence = prominence
        control.items = items
        control.setProgressStyle(isIndeterminate: progress?.isIndeterminate ?? false,
                                 isCircular: progress?.isCircular ?? false)
        if let font, let field = control as? any PlatformField {
            field.setFont(font, color: .black)
        }
    }
}

/// How a progress control is drawn.
internal struct _ProgressLook: Equatable {
    var isIndeterminate: Bool
    var isCircular: Bool
}

/// A control's range and step.
internal struct _ControlRange: Equatable {
    var minimum: Double
    var maximum: Double
    /// Zero for a continuous control.
    var step: Double
}

/// Measures stock controls through the platform, before a node has an
/// element: layout runs before the commit step makes elements. One control
/// of each kind is kept per platform, outside any tree, and given the look
/// to measure before each measurement.
@MainActor
internal final class _ControlMeasurer {
    private struct Entry {
        weak var platform: AnyObject?
        let measurer: _ControlMeasurer
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]
    private var controls: [ControlKind: any PlatformControl] = [:]

    private init() {}

    private static func measurer(for platform: any PlatformServices) -> _ControlMeasurer {
        let key = ObjectIdentifier(platform)
        if let entry = entries[key], entry.platform === platform { return entry.measurer }
        // A platform that has gone may have left its address to this one.
        entries = entries.filter { $0.value.platform != nil }
        let measurer = _ControlMeasurer()
        entries[key] = Entry(platform: platform, measurer: measurer)
        return measurer
    }

    private func control(_ kind: ControlKind, on platform: any PlatformServices) -> any PlatformControl {
        if let control = controls[kind] { return control }
        let made: any PlatformControl = _isFieldKind(kind) ? platform.makeField(kind) : platform.makeControl(kind)
        controls[kind] = made
        return made
    }

    /// The size a control of `kind` with `look` takes for a proposal.
    static func size(of kind: ControlKind, look: _ControlLook, proposal: ProposedViewSize,
                     platform: any PlatformServices) -> CGSize {
        let control = measurer(for: platform).control(kind, on: platform)
        look.apply(to: control)
        var result = control.measure(CGSize(width: proposal.width ?? .infinity, height: proposal.height ?? .infinity))
        // Sliders, fields and linear progress views take all the width they
        // are offered, and an editor all the height, as SwiftUI's do: offered
        // an infinite length, they take it. A platform reports only its
        // control's ideal length there (nil and infinity are one to it), and
        // a stack that thought one of them no more flexible than a label
        // beside it would size it first, from part of the row.
        if proposal.width == .infinity, _stretchesAcross(kind, look: look) { result.width = .infinity }
        if proposal.height == .infinity, kind == .textEditor { result.height = .infinity }
        if tracesMeasurement {
            let line = "WinSwiftUI measure \(kind) \"\(look.title)\" items \(look.items.count) "
                + "proposed \(proposal.width.map { "\($0)" } ?? "nil") x \(proposal.height.map { "\($0)" } ?? "nil") "
                + "-> \(result.width) x \(result.height)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        return result
    }

    /// `WSU_TRACE_MEASURE=1` prints every measurement of a platform control
    /// to standard error: what a layout on a real platform was told.
    private static let tracesMeasurement = ProcessInfo.processInfo.environment["WSU_TRACE_MEASURE"] == "1"

    /// The height an editor of `kind` needs for `text` at a width.
    static func contentHeight(of kind: ControlKind, text: String, look: _ControlLook, width: CGFloat,
                              platform: any PlatformServices) -> CGFloat {
        guard let field = measurer(for: platform).control(kind, on: platform) as? any PlatformField else { return 0 }
        look.apply(to: field)
        field.text = text
        return CGFloat(field.contentHeight(forWidth: Double(width)))
    }
}

internal func _isFieldKind(_ kind: ControlKind) -> Bool {
    kind == .textField || kind == .secureField || kind == .textEditor
}

/// Whether a control takes all the width it is offered.
internal func _stretchesAcross(_ kind: ControlKind, look: _ControlLook) -> Bool {
    switch kind {
    case .slider, .textField, .secureField, .textEditor: return true
    case .progress: return !(look.progress?.isCircular ?? false)
    default: return false
    }
}

extension _ViewNode {
    /// The platform the node's controls are measured and made with.
    @MainActor
    internal var _controlPlatform: (any PlatformServices)? { host?.elementPlatform }
}

// MARK: - Focus

/// Makes a control element report its keyboard focus to the host: focus on
/// the element is focus on `node`, so `@FocusState` bound around the node
/// follows the user. See `Runtime/DataFlow.swift`.
@MainActor
internal func _reportFocus(of element: any PlatformElement, to node: _ViewNode) {
    element.input.focusChanged = { [weak node, weak element] isFocused in
        guard let node, let host = node.host else { return }
        if isFocused {
            host.dataFlow.focusedControlElement = element
            host.requestFocus(node)
        } else {
            // The platform's focus has gone already: clearing the host's
            // focus must not take it from wherever it went.
            if host.dataFlow.focusedControlElement === element { host.dataFlow.focusedControlElement = nil }
            if host.focusedNode === node { host.resignFocus() }
        }
    }
}

// MARK: - A stock control

/// One stock control with no label of its own: a switch, a check box, a
/// slider, a progress indicator, a drop-down or a segmented control. The
/// controls compose these with their labels.
internal struct _ControlLeaf: View, _PrimitiveView {
    typealias Body = Never

    var kind: ControlKind
    /// The value the control shows. Read when the node is updated, and again
    /// after the user changes the control or a model it was read from
    /// changes, so that it follows its binding.
    var value: @MainActor () -> Double = { 0 }
    var range: _ControlRange?
    var items: [String] = []
    /// The indexes of the items the user cannot choose.
    var disabledItems = IndexSet()
    /// For a drop-down: whether it is as wide as the item it shows needs,
    /// and not as its widest item does.
    var fitsShownItem = false
    var progress: _ProgressLook?
    var prominence: ControlProminence = .standard
    var valueChanged: (@MainActor (Double) -> Void)?
    var editingChanged: (@MainActor (Bool) -> Void)?

    @MainActor func _makeNode() -> _ViewNode { _ControlLeafNode() }
}

/// The node of a `_ControlLeaf`: a control element, sized by the platform.
@MainActor
internal final class _ControlLeafNode: _ViewNode, _ElementNode, _FocusableControlNode {
    private(set) var leaf: _ControlLeaf?
    private(set) var value: Double = 0
    private(set) var isEnabled = true
    private var size: WSUPlatform.ControlSize = .regular

    private struct Pushed {
        var value: Double?
        var range: _ControlRange?
        var items: [String]?
        var disabledItems: IndexSet?
        var progress: _ProgressLook?
        var prominence: ControlProminence?
        var size: WSUPlatform.ControlSize?
        var isEnabled: Bool?
    }

    private var pushed = Pushed()

    override func update(_ view: any View) {
        guard let leaf = view as? _ControlLeaf else { return }
        let previous = self.leaf.map { (kind: $0.kind, look: look) }
        self.leaf = leaf
        value = observing(leaf.value)
        isEnabled = environment.isEnabled
        size = environment.controlSize._platformSize
        // What it is measured with.
        keepsLayout = previous?.kind == leaf.kind && previous?.look == look
    }

    /// Reads the value again: a model changed, or the user changed the
    /// control, and the binding may not have taken the change.
    override func refresh() {
        guard let leaf else { return }
        let previous = look
        value = observing(leaf.value)
        if look != previous { invalidateLayout() }
    }

    /// What the control is measured with.
    private var look: _ControlLook {
        var items = leaf?.items ?? []
        if leaf?.fitsShownItem == true, let shown = Int(exactly: value), items.indices.contains(shown) {
            items = [items[shown]]
        }
        return _ControlLook(size: size, prominence: leaf?.prominence ?? .standard, items: items, progress: leaf?.progress)
    }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        guard let leaf, let platform = _controlPlatform else { return .zero }
        return _ControlMeasurer.size(of: leaf.kind, look: look, proposal: proposal, platform: platform)
    }

    var acceptsElementFocus: Bool { isEnabled && leaf?.kind != .progress }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let control = platform.makeControl(leaf?.kind ?? .button)
        control.handlers.valueChanged = { [weak self] newValue in self?.userChanged(newValue) }
        control.handlers.editingChanged = { [weak self] isEditing in self?.leaf?.editingChanged?(isEditing) }
        _reportFocus(of: control, to: self)
        return control
    }

    private func userChanged(_ newValue: Double) {
        // The control shows the value already; pushing it again would echo.
        pushed.value = newValue
        leaf?.valueChanged?(newValue)
        invalidate()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard let control = element as? any PlatformControl, let leaf else { return }
        if pushed.size != self.size {
            control.controlSize = self.size
            pushed.size = self.size
        }
        if pushed.prominence != leaf.prominence {
            control.prominence = leaf.prominence
            pushed.prominence = leaf.prominence
        }
        if let range = leaf.range, pushed.range != range {
            control.setRange(minimum: range.minimum, maximum: range.maximum, step: range.step)
            pushed.range = range
        }
        if let progress = leaf.progress, pushed.progress != progress {
            control.setProgressStyle(isIndeterminate: progress.isIndeterminate, isCircular: progress.isCircular)
            pushed.progress = progress
        }
        // Items before the value: a picker's value is an index into them.
        if (leaf.kind == .picker || leaf.kind == .segmented) {
            if pushed.items != leaf.items {
                control.items = leaf.items
                pushed.items = leaf.items
                // Setting the items enables every one of them.
                pushed.disabledItems = IndexSet()
            }
            if pushed.disabledItems != leaf.disabledItems {
                control.disabledItems = leaf.disabledItems
                pushed.disabledItems = leaf.disabledItems
            }
        }
        // A value that comes back through a binding that scales it (a
        // slider's bounds) may differ from the one the user set in its last
        // bits; that is the same value.
        if !(pushed.value.map { abs($0 - value) <= 1e-9 * max(1, abs(value)) } ?? false) {
            control.value = value
            pushed.value = value
        }
        if pushed.isEnabled != isEnabled {
            control.isEnabled = isEnabled
            pushed.isEnabled = isEnabled
        }
        // Named by the label of the composed control it is part of.
        _nameControl(control, _composedControlLabel)
        host?.takePendingElementFocus(for: self, element: control)
    }

    override var debugName: String { "Control(\(leaf.map { "\($0.kind)" } ?? "?"))" }
}

// MARK: - Content that is pressed

/// Content in a container that acts as a button: pressed while the primary
/// button is down on it and the pointer inside, performing `action` when the
/// press ends inside. With no action the container takes no pointer input
/// of its own and only carries whether its content is enabled.
internal struct _Pressable: View, _PrimitiveView {
    typealias Body = Never

    var action: (@MainActor () -> Void)?
    /// Told when the content becomes pressed or stops being pressed.
    var pressedChanged: (@MainActor (Bool) -> Void)?
    /// Whether the content is drawn at half strength while it is disabled.
    var dimsWhenDisabled = false
    var content: any View

    @MainActor func _makeNode() -> _ViewNode { _PressableNode() }
}

/// How strongly a disabled plain button draws its label. Apple says that the
/// plain style decorates its content with nothing but a visual effect for the
/// pressed, focused and enabled state; on a Mac a disabled one is drawn at
/// half strength, whatever colours the label has.
internal let _disabledPlainOpacity = 0.5

/// The node of `_Pressable`: a container around the content that tracks the
/// press through pointer handlers.
@MainActor
internal final class _PressableNode: _ViewNode, _EffectElementNode {
    private var child: _ViewNode?
    private var action: (@MainActor () -> Void)?
    private var pressedChanged: (@MainActor (Bool) -> Void)?
    private var isEnabled = true
    private var opacity = 1.0
    /// The press began on the content and has not ended.
    private var isTracking = false
    /// The press is under way with the pointer inside.
    private(set) var isPressed = false
    private var bounds = CGRect.zero
    private var pushed: (isEnabled: Bool, takesInput: Bool)?
    private var pushedOpacity = 1.0

    override var children: [_ViewNode] { child.map { [$0] } ?? [] }
    override var hasLayoutOfItsOwn: Bool { false }

    override func update(_ view: any View) {
        guard let pressable = view as? _Pressable else { return }
        action = pressable.action
        pressedChanged = pressable.pressedChanged
        isEnabled = environment.isEnabled
        opacity = pressable.dimsWhenDisabled && !isEnabled ? _disabledPlainOpacity : 1
        child = reconcile(child, with: pressable.content, environment: environment)
    }

    override func appendItems(to items: inout [any _LayoutItem]) {
        child?.appendItems(to: &items)
    }

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let container = platform.makeContainer()
        if action != nil { container.input = handlers(for: container) }
        pushed = (container.isEnabled, action != nil)
        return container
    }

    private func handlers(for element: any PlatformElement) -> InputHandlers {
        var input = InputHandlers()
        input.pointerDown = { [weak self, weak element] event in
            guard let self, self.isEnabled, self.action != nil, event.button == .primary else { return false }
            self.isTracking = true
            self.setPressed(true)
            _capturePointer(element)
            return true
        }
        input.pointerMoved = { [weak self] event in
            guard let self, self.isTracking else { return false }
            self.setPressed(self.bounds.contains(event.location))
            return true
        }
        input.pointerUp = { [weak self, weak element] event in
            guard let self, self.isTracking, event.button == .primary else { return false }
            self.isTracking = false
            let inside = self.bounds.contains(event.location)
            self.setPressed(false)
            _releasePointer(element)
            if inside, self.isEnabled { self.action?() }
            return true
        }
        input.pointerCanceled = { [weak self] in
            guard let self else { return }
            self.isTracking = false
            self.setPressed(false)
        }
        return input
    }

    private func setPressed(_ pressed: Bool) {
        guard pressed != isPressed else { return }
        isPressed = pressed
        pressedChanged?(pressed)
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        bounds = CGRect(origin: .zero, size: size)
        let takesInput = action != nil
        if pushed?.takesInput != takesInput {
            element.input = takesInput ? handlers(for: element) : InputHandlers()
        }
        if pushed?.isEnabled != isEnabled {
            element.isEnabled = isEnabled
        }
        pushed = (isEnabled, takesInput)
        if pushedOpacity != opacity {
            element.opacity = opacity
            pushedOpacity = opacity
        }
    }

    override var debugName: String { "Pressable" }
}

// MARK: - Style configurations' labels

extension ToggleStyleConfiguration.Label {
    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { ($0 as? ToggleStyleConfiguration.Label)?._content }
    }
}

/// Evaluates a style's body as a view's body is evaluated: the style's own
/// state and environment properties keep their storage in `node`, and what
/// the body reads of observable models refreshes the node.
@MainActor
internal struct _StyleEvaluator {
    private var slots: [Any?] = []
    private var styleType: ObjectIdentifier?

    mutating func body(of style: Any, for node: _ViewNode, _ make: () -> any View) -> any View {
        let type = ObjectIdentifier(Swift.type(of: style))
        if type != styleType {
            slots = []
            styleType = type
        }
        _linkProperties(of: style, to: node, slots: &slots)
        return withObservationTracking {
            make()
        } onChange: { [weak node] in
            node?.invalidate()
        }
    }
}

// MARK: - Toggle

@MainActor
private func _toggleBody<S: ToggleStyle>(_ style: S, _ configuration: ToggleStyleConfiguration) -> any View {
    style.makeBody(configuration: configuration)
}

/// The node of a `Toggle`. Its style, the one in the environment or the
/// default, makes its body; the built-in styles show stock controls (see
/// `_toggleDisplay`). In a menu the toggle is a checked item, and only its
/// label is kept here, for the menu builder.
@MainActor
internal final class _ToggleNode<Label: View>: _ForwardingNode {
    private(set) var toggle: Toggle<Label>?
    private var evaluator = _StyleEvaluator()
    private(set) var isMenuItem = false

    override var isStructural: Bool { false }

    override func update(_ view: any View) {
        toggle = view as? Toggle<Label>
        compose()
    }

    override func refresh() {
        compose()
    }

    private func compose() {
        guard let toggle else { return }
        isMenuItem = environment._isMenuContent
        if isMenuItem {
            child = reconcile(child, with: toggle._label, environment: environment)
            return
        }
        let style: any ToggleStyle = environment._toggleStyle ?? DefaultToggleStyle()
        let configuration = ToggleStyleConfiguration(label: ToggleStyleConfiguration.Label(_content: toggle._label),
                                                     isOn: toggle._isOn, isMixed: false)
        let body = evaluator.body(of: style, for: self) { _toggleBody(style, configuration) }
        child = reconcile(child, with: body, environment: environment)
    }

    override var debugName: String { "Toggle" }
}

extension Toggle {
    @MainActor func _makeNode() -> _ViewNode { _ToggleNode<Label>() }
}

/// A toggle's AppKit stand-in covers the toggle with its label, as a check
/// box's `NSButton` includes its title. In the switch style it is an
/// `NSSwitch`, which has no title, and covers the switch only. A menu's item
/// has none. See Runtime/StandIns.swift.
extension _ToggleNode: _SwitchStandInNode {
    var standInKind: _StandInKind {
        let style = _contextualToggleStyle(environment._toggleStyle ?? DefaultToggleStyle(), in: environment)
        return style is SwitchToggleStyle ? .toggleSwitch : .view
    }

    var standInFrame: CGRect? {
        if isMenuItem { return nil }
        guard standInKind == .toggleSwitch else { return layoutBounds }
        return _controlPart(of: self) { ($0 as? _ControlLeafNode)?.leaf?.kind == .toggle }?.frame
    }

    var isOn: Bool { toggle?._isOn.wrappedValue ?? false }
    func flip() { toggle?._isOn.wrappedValue.toggle() }
}

/// The style that `style` is where the environment is: the automatic style is
/// the switch style in a grouped form and the check-box style elsewhere, as
/// on macOS. Apple says only that it varies by context.
@MainActor
private func _contextualToggleStyle(_ style: Any, in environment: EnvironmentValues) -> Any {
    guard style is DefaultToggleStyle else { return style }
    return environment._isInGroupedForm ? SwitchToggleStyle() : CheckboxToggleStyle()
}

extension VerticalAlignment {
    private enum FirstLineCentre: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            (context.height - (context[.lastTextBaseline] - context[.firstTextBaseline])) / 2
        }
    }

    /// The middle of a view's first line of text, and of a view without text
    /// the middle: it puts a control beside the first line of its label.
    fileprivate static let _firstLineCentre = VerticalAlignment(FirstLineCentre.self)
}

/// What a built-in toggle style shows. A check box (macOS's default) has its
/// label after it; a switch has its label before it, as macOS lays them out.
/// Clicking the label toggles as clicking the control does. The button style
/// is the platform's toggle button, which stays pressed while the toggle is
/// on, with the label on top: white while on, since the platform fills a
/// pressed toggle button with the accent colour, as it does a prominent
/// button. In a grouped form's row the label is at the leading edge and the
/// check box or switch at the trailing edge.
/// The control is beside the first line of a label that has several.
@MainActor
internal func _toggleDisplay(style: Any, configuration: ToggleStyleConfiguration,
                             environment: EnvironmentValues) -> any View {
    let isOn = configuration.$isOn
    let flip: @MainActor () -> Void = { isOn.wrappedValue.toggle() }
    let label = configuration.label
    let showsLabel = !environment._labelsHidden
    let isRow = environment._isGroupedFormRow
    switch _contextualToggleStyle(style, in: environment) {
    case is ButtonToggleStyle:
        return _SystemButton(prominence: .standard, labelStyle: isOn.wrappedValue ? .prominent : .standard,
                             action: nil,
                             toggle: _ButtonToggle(isOn: { isOn.wrappedValue }, setOn: { isOn.wrappedValue = $0 }),
                             label: label)
    case is SwitchToggleStyle:
        return HStack(alignment: ._firstLineCentre, spacing: _controlLabelSpacing) {
            if showsLabel { _Pressable(action: flip, content: label)._controlLabelPart() }
            if isRow { Spacer(minLength: 0) }
            _ControlLeaf(kind: .toggle, value: { isOn.wrappedValue ? 1 : 0 },
                         valueChanged: { isOn.wrappedValue = $0 != 0 })
        }
        ._controlLabelScope()
    default:
        let checkBox = _ControlLeaf(kind: .checkBox, value: { isOn.wrappedValue ? 1 : 0 },
                                    valueChanged: { isOn.wrappedValue = $0 != 0 })
        if isRow {
            return HStack(alignment: ._firstLineCentre, spacing: _controlLabelSpacing) {
                if showsLabel { _Pressable(action: flip, content: label)._controlLabelPart() }
                Spacer(minLength: 0)
                checkBox
            }
            ._controlLabelScope()
        }
        return HStack(alignment: ._firstLineCentre, spacing: _controlLabelSpacing) {
            checkBox
            if showsLabel { _Pressable(action: flip, content: label)._controlLabelPart() }
        }
        ._controlLabelScope()
    }
}

// MARK: - Slider

/// The node of a `Slider`: a stock slider over the range 0 to 1, the value's
/// fraction of the way through the slider's bounds. macOS lays out the label
/// before the slider and the value labels at its two ends.
@MainActor
internal final class _SliderNode<Label: View, ValueLabel: View>: _ForwardingNode {
    override var isStructural: Bool { false }

    override func update(_ view: any View) {
        guard let slider = view as? Slider<Label, ValueLabel> else { return }
        let fraction = slider._fraction
        let showsLabel = !environment._labelsHidden
        let built = HStack(spacing: _controlLabelSpacing) {
            if showsLabel { slider._label._controlLabelPart() }
            slider._minimumValueLabel
            _ControlLeaf(kind: .slider, value: { fraction.wrappedValue },
                         range: _ControlRange(minimum: 0, maximum: 1, step: slider._step ?? 0),
                         valueChanged: { fraction.wrappedValue = $0 },
                         editingChanged: { slider._onEditingChanged($0) })
            slider._maximumValueLabel
        }
        ._controlLabelScope()
        child = reconcile(child, with: built, environment: environment)
    }

    override var debugName: String { "Slider" }
}

extension Slider {
    @MainActor func _makeNode() -> _ViewNode { _SliderNode<Label, ValueLabel>() }
}

/// A slider seen without its labels' types.
@MainActor
internal protocol _AnySliderNode: _ViewNode {}

/// A slider's AppKit stand-in covers the track only, the stock slider, as an
/// `NSSlider` has no label. See Runtime/StandIns.swift.
extension _SliderNode: _ControlStandInNode, _AnySliderNode {
    var standInFrame: CGRect? {
        _controlPart(of: self) { ($0 as? _ControlLeafNode)?.leaf?.kind == .slider }?.frame
    }
}

// MARK: - ProgressView

/// The node of a `ProgressView`. With no value it is a spinning indicator,
/// as on macOS, with its label below it; with a value it is a bar, with its
/// label above and the current value's label below, leading-aligned.
@MainActor
internal final class _ProgressNode<Label: View, CurrentValueLabel: View>: _ForwardingNode {
    /// How much is done, from 0 to 1, or nil when that is not known.
    private(set) var fraction: Double?

    override var isStructural: Bool { false }

    override func update(_ view: any View) {
        guard let progress = view as? ProgressView<Label, CurrentValueLabel> else { return }
        fraction = progress._fractionCompleted
        let built: any View
        if let fraction = progress._fractionCompleted {
            built = VStack(alignment: .leading, spacing: _controlLabelSpacing) {
                progress._label
                _ControlLeaf(kind: .progress, value: { fraction }, range: _ControlRange(minimum: 0, maximum: 1, step: 0),
                             progress: _ProgressLook(isIndeterminate: false, isCircular: false))
                progress._currentValueLabel
            }
        } else {
            built = VStack(spacing: _controlLabelSpacing) {
                _ControlLeaf(kind: .progress, progress: _ProgressLook(isIndeterminate: true, isCircular: true))
                progress._label
            }
        }
        child = reconcile(child, with: built, environment: environment)
    }

    override var debugName: String { "ProgressView" }
}

extension ProgressView {
    @MainActor func _makeNode() -> _ViewNode { _ProgressNode<Label, CurrentValueLabel>() }
}

/// A progress view's AppKit stand-in is an `NSProgressIndicator` at the
/// spinner or bar, without the labels. See Runtime/StandIns.swift.
extension _ProgressNode: _ProgressStandInNode {
    var standInFrame: CGRect? {
        _controlPart(of: self) { ($0 as? _ControlLeafNode)?.leaf?.kind == .progress }?.frame
    }
}

// MARK: - TextField and SecureField

/// What a text field shows, from its view: a `TextField` or a `SecureField`.
internal struct _TextFieldSource {
    var view: any View
    var text: Binding<String>
    /// Called when editing ends, to replace the text with the value's canonical form.
    var commitFormat: (() -> Void)?
    /// The title, as plain text, when the label is a `Text`.
    var title: String?
    var prompt: Text?
    var axis: Axis?
    var isSecure: Bool
}

/// The node of a `TextField` or a `SecureField`: a stock field. The prompt,
/// or failing that the title, is its placeholder; macOS shows no separate
/// label outside a form. A text field on the vertical axis is an editor that
/// grows with its text.
///
/// In a host with an owner view the field is an `NSTextField` (an
/// `NSSecureTextField` for a secure field) of the node's own, hosted as a
/// representable's view is; in a host without one, the platform's field is
/// the node's element. One `measure` serves both. See
/// Runtime/TextFieldViews.swift. A field on the vertical axis stays an
/// element in both: AppKit's text field here edits one line only.
@MainActor
internal final class _TextFieldNode<Label: View>: _ViewNode, _ElementNode, _FocusableControlNode,
    _ResponderControlNode, _HostedViewNode, _TextFieldViewOwner {
    private(set) var source: _TextFieldSource?
    /// What the field shows, as last read from the view and environment.
    private(set) var look = _TextFieldLook()

    var text: String { look.text }
    var isEnabled: Bool { look.isEnabled }
    /// The view, for an alert's text fields.
    var field: (any View)? { source?.view }

    // MARK: Element mode

    private struct Pushed {
        var text: String?
        var placeholder: String?
        var font: FontDescription?
        var color: PlatformColor?
        var alignment: WSUPlatform.TextAlignment?
        var isPlain: Bool?
        var isEnabled: Bool?
        var size: WSUPlatform.ControlSize?
    }

    private var pushed = Pushed()

    /// The selection to give the element when it is next committed: the
    /// field's when the node left AppKit mode with focus.
    private var carriedSelection: NSRange?

    private var kind: ControlKind {
        if source?.isSecure == true { return .secureField }
        return source?.axis == .vertical ? .textEditor : .textField
    }

    // MARK: AppKit mode

    /// Whether the field is shown as an `NSTextField` now.
    private(set) var showsAppKitView = false
    /// The AppKit view, made the first time the node is in AppKit mode.
    private(set) var textField: (any _HostingTextFieldView)?
    /// What was last pushed to the AppKit view.
    private var viewLook: _TextFieldLook?
    /// Set while the node changes mode, so that the old mode's loss of focus
    /// is not taken for the user's.
    private var isSwitchingMode = false

    var hostedView: NSView? { showsAppKitView ? textField : nil }

    // MARK: Update

    override func update(_ view: any View) {
        if let field = view as? TextField<Label> {
            source = _TextFieldSource(view: field, text: field._text, commitFormat: field._commitFormat,
                                      title: (field._label as? Text)?._plainString, prompt: field._prompt,
                                      axis: field._axis, isSecure: false)
        } else if let field = view as? SecureField<Label> {
            source = _TextFieldSource(view: field, text: field._text, commitFormat: nil,
                                      title: (field._label as? Text)?._plainString, prompt: field._prompt,
                                      axis: nil, isSecure: true)
        }
        read()
        updateMode()
        pushToView()
    }

    /// Reads the binding again: a model changed, the user edited the text, or
    /// editing ended and a formatted field's text is its value's canonical
    /// form again.
    override func refresh() {
        read()
        pushToView()
    }

    private func read() {
        guard let source else { return }
        var look = _TextFieldLook()
        look.text = observing { source.text.wrappedValue }
        look.placeholder = source.prompt?._plainString ?? source.title ?? ""
        // The field's text is drawn as a `Text` would be in this environment.
        if let run = Text(verbatim: "M")._resolve(in: environment).runs.first {
            look.font = run.font
            look.color = run.color
        }
        switch environment.multilineTextAlignment {
        case .leading: look.alignment = .leading
        case .center: look.alignment = .center
        case .trailing: look.alignment = .trailing
        }
        look.isPlain = environment._textFieldStyle is PlainTextFieldStyle
        look.isRoundedBezel = environment._textFieldStyle is RoundedBorderTextFieldStyle
        look.isEnabled = environment.isEnabled
        look.size = environment.controlSize._platformSize
        self.look = look
    }

    private var measuringLook: _ControlLook { _ControlLook(size: look.size, font: look.font) }

    override func measure(_ proposal: ProposedViewSize) -> CGSize {
        guard let platform = _controlPlatform else { return .zero }
        let fieldKind: ControlKind = source?.isSecure == true ? .secureField : .textField
        let field = _ControlMeasurer.size(of: fieldKind, look: measuringLook, proposal: proposal, platform: platform)
        guard kind == .textEditor else { return field }
        // An editor is one line high at least, and as high as its text.
        let height = _ControlMeasurer.contentHeight(of: .textEditor, text: text, look: measuringLook,
                                                    width: field.width, platform: platform)
        return CGSize(width: field.width, height: max(field.height, height))
    }

    // MARK: Choosing the mode

    /// Shows the field as an AppKit view when the host has an owner view,
    /// and as an element of its own when it has none. A change lets go of
    /// what the other mode showed and carries the selection and the focus
    /// over; the text is the binding's in both. A field in the content of a
    /// menu, a picker or an alert's actions is an item that is never shown
    /// in place (an alert shows its fields in its accessory), and has no
    /// AppKit view.
    private func updateMode() {
        let wanted = host?.ownerView != nil && source?.axis != .vertical && !environment._isMenuContent
        guard wanted != showsAppKitView else { return }
        isSwitchingMode = true
        defer { isSwitchingMode = false }
        var hadFocus = false
        var selection: NSRange?
        if showsAppKitView, let view = textField {
            hadFocus = _TextFieldLink.hasKeyboardFocus(view)
            selection = (view.currentEditor() as? NSTextView)?.selectedRange()
            view._platformElementDidChange = nil
            // Leaving the window resigns the first responder.
            view.removeFromSuperview()
            if host?.dataFlow.focusedResponderControl === self { host?.dataFlow.focusedResponderControl = nil }
        } else if let element = element as? any PlatformField {
            hadFocus = element.window?.focusedElement === element
            selection = element.selection
            // The element leaves the platform's tree at the next commit;
            // until then it must not report the focus it loses.
            element.handlers = ControlHandlers()
            element.input.focusChanged = nil
            if host?.dataFlow.focusedControlElement === element { host?.dataFlow.focusedControlElement = nil }
        }
        element = nil
        committed = _CommittedState()
        pushed = Pushed()
        showsAppKitView = wanted
        if wanted {
            let view = textField ?? makeTextField()
            viewLook = nil
            pushToView()
            attachToAppKitContainer()
            if hadFocus {
                if takeKeyboardFocus() {
                    if let selection, let editor = view.currentEditor() as? NSTextView { editor.setSelectedRange(selection) }
                } else {
                    host?.dataFlow.pendingElementFocus = self
                }
            }
        } else if hadFocus {
            carriedSelection = selection
            host?.dataFlow.pendingElementFocus = self
        }
        host?.setNeedsLayout()
    }

    private func makeTextField() -> any _HostingTextFieldView {
        let view: any _HostingTextFieldView = source?.isSecure == true
            ? _HostingSecureTextField(owner: self) : _HostingTextField(owner: self)
        textField = view
        return view
    }

    /// The host's owner view changed: the mode follows, and the field goes
    /// to its container.
    func attachHostedView() {
        updateMode()
        attachToAppKitContainer()
    }

    override func willUnmount() {
        guard let view = textField else { return }
        textField = nil
        view._platformElementDidChange = nil
        // Leaving the window resigns the first responder, which the host
        // hears as a loss of focus while the node is still in the tree.
        view.removeFromSuperview()
        view.link.owner = nil
        if host?.dataFlow.focusedResponderControl === self { host?.dataFlow.focusedResponderControl = nil }
    }

    // MARK: Layout

    /// Where layout put the node; in AppKit mode the view's frame follows,
    /// in its container's coordinates (flipped, the host's moved to the
    /// container's origin).
    override func place(at origin: CGPoint, size: CGSize) {
        super.place(at: origin, size: size)
        updateMode()
        guard showsAppKitView, let view = textField else { return }
        let frame = _frameInAppKitContainer(of: self)
        if view.frame != frame { view.frame = frame }
    }

    // MARK: The AppKit view (AppKit mode)

    /// Gives the AppKit view what the field shows now. The text is compared
    /// with the view's own, so that an edit the binding did not take is
    /// undone.
    private func pushToView() {
        guard showsAppKitView, let view = textField else { return }
        look.push(to: view, previous: viewLook)
        viewLook = look
    }

    func hostedViewWillCommit(hidden: Bool, takesHits: Bool) {
        guard let view = textField else { return }
        if view.isHidden != hidden { view.isHidden = hidden }
        view.link.takesHits = takesHits
        host?.takePendingFocus(for: self)
    }

    func fieldTextDidChange(_ text: String) {
        guard let source, source.text.wrappedValue != text else { return }
        source.text.wrappedValue = text
        // A binding that does not take the text brings the field back to
        // what it holds at the next update.
        invalidate()
    }

    func fieldDidEndEditing() {
        source?.commitFormat?()
        invalidate()
    }

    func fieldFocusDidChange(_ hasFocus: Bool) {
        guard let host, isMounted else { return }
        if hasFocus {
            host.dataFlow.focusedResponderControl = self
            host.requestFocus(self)
        } else {
            if host.dataFlow.focusedResponderControl === self { host.dataFlow.focusedResponderControl = nil }
            if !isSwitchingMode { host.controlLostFocus(self) }
        }
    }

    func fieldDidSubmit() {
        environment._submit(.text)
    }

    var fieldExitAction: (() -> Void)? { _commandAction(.exit, for: self) }

    // MARK: Focus

    var acceptsElementFocus: Bool { isEnabled }

    func takeKeyboardFocus() -> Bool {
        guard showsAppKitView else { return _focusElement(of: self) }
        guard let view = textField, let window = view.window else { return false }
        if !_TextFieldLink.hasKeyboardFocus(view) { window.makeFirstResponder(view) }
        return true
    }

    func resignKeyboardFocus() {
        guard showsAppKitView, let view = textField, let window = view.window,
              _TextFieldLink.hasKeyboardFocus(view) else { return }
        window.makeFirstResponder(nil)
    }

    // MARK: The platform's field (element mode)

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let element = platform.makeField(kind)
        element.handlers.textChanged = { [weak self] newText in self?.userEdited(newText) }
        element.handlers.editingChanged = { [weak self] isEditing in
            guard let self, !isEditing else { return }
            self.source?.commitFormat?()
            self.invalidate()
        }
        element.handlers.activated = { [weak self] in
            guard let self else { return }
            self.environment._submit(.text)
        }
        _reportFocus(of: element, to: self)
        return element
    }

    private func userEdited(_ newText: String) {
        // The field shows the text already; pushing it again would echo.
        pushed.text = newText
        source?.text.wrappedValue = newText
        invalidate()
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {
        guard let element = element as? any PlatformField else { return }
        if pushed.size != look.size {
            element.controlSize = look.size
            pushed.size = look.size
        }
        if pushed.font != look.font || pushed.color != look.color {
            element.setFont(look.font, color: look.color)
            pushed.font = look.font
            pushed.color = look.color
        }
        if pushed.placeholder != look.placeholder {
            element.placeholder = look.placeholder
            pushed.placeholder = look.placeholder
        }
        if pushed.alignment != look.alignment {
            element.alignment = look.alignment
            pushed.alignment = look.alignment
        }
        if pushed.isPlain != look.isPlain {
            element.isPlain = look.isPlain
            pushed.isPlain = look.isPlain
        }
        if pushed.text != look.text {
            element.text = look.text
            pushed.text = look.text
        }
        if pushed.isEnabled != look.isEnabled {
            element.isEnabled = look.isEnabled
            pushed.isEnabled = look.isEnabled
        }
        if let selection = carriedSelection {
            carriedSelection = nil
            element.selection = selection
        }
        host?.takePendingElementFocus(for: self, element: element)
    }

    override var debugName: String { source?.isSecure == true ? "SecureField" : "TextField" }
}

extension TextField {
    @MainActor func _makeNode() -> _ViewNode { _TextFieldNode<Label>() }
}

extension SecureField {
    @MainActor func _makeNode() -> _ViewNode { _TextFieldNode<Label>() }
}

// MARK: - Picker

/// One option of a picker: a view of its content with a tag.
internal struct _PickerOption: Equatable {
    var tag: AnyHashable
    var title: String
    var isEnabled: Bool
}

/// The strings of the text nodes under `node`, in tree order, joined.
@MainActor
internal func _textTitle(of node: _ViewNode?) -> String {
    var parts: [String] = []
    node?.walkShown { if let text = $0 as? _TextNode { parts.append(text.string) } }
    return parts.joined(separator: " ")
}

/// The node of a `Picker`.
///
/// The content's nodes are built under the picker, under the menu-content
/// flag, and never laid out or drawn: they are read for the options, so
/// that `ForEach`, conditionals and state in the content work as anywhere
/// else. Each view with a `tag` is one option, titled by its text. When
/// state inside the content changes the options, the picker shows the new
/// ones in the same pass.
///
/// The menu style (macOS's default) is a stock drop-down; the segmented and
/// palette styles a stock segmented control; the radio-group style a column
/// of radio buttons, as Apple documents it, each followed by its option's
/// title. Apple does not say how the inline style looks outside a menu or a
/// list on macOS; it is a radio group here too, as one of several choices
/// shown in place. The label comes first unless labels are hidden. Options
/// made with `disabled` are shown and cannot be chosen.
@MainActor
internal final class _PickerNode<Label: View, SelectionValue: Hashable, Content: View>: _ViewNode {
    private(set) var picker: Picker<Label, SelectionValue, Content>?
    private(set) var display: _ViewNode?
    private(set) var content: _ViewNode?
    private(set) var options: [_PickerOption] = []
    private(set) var isMenuItem = false

    override var children: [_ViewNode] { [display, content].compactMap { $0 } }
    override var drawingChildren: [_ViewNode] { display.map { [$0] } ?? [] }

    override func appendItems(to items: inout [any _LayoutItem]) {
        display?.appendItems(to: &items)
    }

    override var hasLayoutOfItsOwn: Bool { false }

    override func update(_ view: any View) {
        picker = view as? Picker<Label, SelectionValue, Content>
        guard let picker else { return }
        var contentEnvironment = environment
        contentEnvironment._isMenuContent = true
        content = reconcile(content, with: picker._content, environment: contentEnvironment)
        compose()
    }

    override func refresh() {
        compose()
    }

    override func didMount() {
        host?.observeUpdates(self)
    }

    /// State inside the content may have changed the options without the
    /// picker being updated; if so, the picker is shown again.
    override func treeDidUpdate() {
        if currentOptions() != options { invalidate() }
    }

    /// The options the content's nodes give now: each view with a `tag`, and
    /// each element of a `ForEach` that has none inside it, tagged with the
    /// element's identifier, as Apple documents for pickers ("ForEach
    /// automatically applies a tag to each enumerated view using the id
    /// parameter"). An identifier of another type than the selection's is
    /// still an option, which no selection matches, as on macOS.
    func currentOptions() -> [_PickerOption] {
        var found: [_PickerOption] = []
        func hasTag(_ node: _ViewNode) -> Bool {
            var tagged = false
            node.walk { if $0 is any _AnyTagNode { tagged = true } }
            return tagged
        }
        func visit(_ node: _ViewNode) {
            if let tagged = node as? any _AnyTagNode {
                found.append(_PickerOption(tag: tagged.anyTag, title: _textTitle(of: tagged),
                                           isEnabled: tagged.environment.isEnabled))
                return
            }
            if let forEach = node as? any _AnyForEachNode {
                for (id, element) in forEach.identifiedChildren {
                    if hasTag(element) {
                        visit(element)
                    } else {
                        found.append(_PickerOption(tag: id, title: _textTitle(of: element),
                                                   isEnabled: element.environment.isEnabled))
                    }
                }
                return
            }
            for child in node.children { visit(child) }
        }
        if let content { visit(content) }
        return found
    }

    /// The index of the option the selection holds, or -1 for none.
    func selectedIndex(among options: [_PickerOption]) -> Int {
        guard let picker else { return -1 }
        let selection = picker._selection.wrappedValue
        return options.firstIndex { ($0.tag.base as? SelectionValue) == selection } ?? -1
    }

    /// Writes an option's tag through the selection binding.
    func select(_ option: _PickerOption) {
        guard let picker, let value = option.tag.base as? SelectionValue else { return }
        picker._selection.wrappedValue = value
    }

    /// The picker's style, by kind.
    enum Kind { case menu, segmented, inline }

    var kind: Kind {
        switch environment._pickerStyle {
        case is SegmentedPickerStyle, is PalettePickerStyle: return .segmented
        case is InlinePickerStyle, is RadioGroupPickerStyle: return .inline
        default: return .menu
        }
    }

    private func compose() {
        guard let picker else { return }
        options = currentOptions()
        isMenuItem = environment._isMenuContent
        if isMenuItem {
            display = reconcile(display, with: picker._label, environment: environment)
            return
        }
        let showsLabel = !environment._labelsHidden
        // In a grouped form's row: the label at the leading edge, the control
        // at the trailing edge, and a drop-down as wide as the chosen option,
        // as macOS has it there.
        let isRow = environment._isGroupedFormRow
        let options = options
        let index: @MainActor () -> Double = { [weak self] in Double(self?.selectedIndex(among: options) ?? -1) }
        let choose: @MainActor (Double) -> Void = { [weak self] value in
            let index = Int(value)
            guard let self, options.indices.contains(index) else { return }
            self.select(options[index])
        }
        let built: any View
        switch kind {
        case .menu, .segmented:
            // An option made with `disabled` is shown and cannot be chosen.
            let disabled = IndexSet(options.indices.filter { !options[$0].isEnabled })
            built = HStack(spacing: _controlLabelSpacing) {
                if showsLabel { picker._label._controlLabelPart() }
                if isRow { Spacer(minLength: 0) }
                _ControlLeaf(kind: kind == .menu ? .picker : .segmented, value: index, items: options.map(\.title),
                             disabledItems: disabled, fitsShownItem: isRow, valueChanged: choose)
            }
            ._controlLabelScope()
        case .inline:
            let selection = picker._selection
            built = HStack(alignment: .top, spacing: _controlLabelSpacing) {
                if showsLabel { picker._label }
                if isRow { Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: _controlLabelSpacing) {
                    ForEach(options, id: \.tag) { option in
                        _PickerRow(option: option, isSelected: {
                            (option.tag.base as? SelectionValue) == selection.wrappedValue
                        }, select: {
                            if let value = option.tag.base as? SelectionValue { selection.wrappedValue = value }
                        })
                    }
                }
            }
        }
        display = reconcile(display, with: built, environment: environment)
    }

    override var debugName: String { "Picker" }
}

/// One option of an inline or radio-group picker: a radio button, on when
/// the option is selected, and the option's title, which names the button
/// and which a click selects the option by too.
///
/// The platform's radio buttons are not grouped: the user turns one on, its
/// option is selected, and the pass that follows turns the others off from
/// the selection.
internal struct _PickerRow: View, _PrimitiveView {
    typealias Body = Never
    var option: _PickerOption
    var isSelected: @MainActor () -> Bool
    var select: @MainActor () -> Void

    @MainActor func _makeNode() -> _ViewNode {
        _ContentNode { view in
            guard let row = view as? _PickerRow else { return nil }
            let select = row.select, isSelected = row.isSelected
            return HStack(spacing: _controlLabelSpacing) {
                // A selection that does not take the option turns the radio
                // button off again after the pass.
                _ControlLeaf(kind: .radioButton, value: { isSelected() ? 1 : 0 }, valueChanged: { _ in select() })
                _Pressable(action: select, content: Text(verbatim: row.option.title))._controlLabelPart()
            }
            ._controlLabelScope()
            .disabled(!row.option.isEnabled)
        }
    }
}

extension Picker {
    @MainActor func _makeNode() -> _ViewNode { _PickerNode<Label, SelectionValue, Content>() }
}

/// A picker's AppKit stand-in covers the control without the picker's
/// label, as AppKit's pop-up button, segmented control or matrix of radio
/// buttons would: the drop-down or the segments, or the radio buttons with
/// their options' titles. In the menu style it is an `NSPopUpButton`. A
/// menu's item has none. See Runtime/StandIns.swift.
extension _PickerNode: _PopUpStandInNode {
    var standInKind: _StandInKind { kind == .menu ? .popUpButton : .view }

    var standInPullsDown: Bool { false }

    /// The selected option's title.
    var standInTitle: String {
        let selected = selectedIndex(among: options)
        return options.indices.contains(selected) ? options[selected].title : ""
    }

    func standInMenu() -> _StandInMenuContent {
        let options = options, selected = selectedIndex(among: options)
        let items = options.enumerated().map { index, option in
            MenuItem(title: option.title, tag: UInt64(index), isEnabled: environment.isEnabled && option.isEnabled,
                     state: index == selected ? .on : .off)
        }
        return _StandInMenuContent(items: items, choose: { [weak self] tag in self?.select(options[Int(tag)]) })
    }

    func openStandInMenu() {
        _AppKitMouseDispatcher.refuse("performClick(_:) of a SwiftUI pop-up picker's NSPopUpButton")
    }

    var standInFrame: CGRect? {
        guard !isMenuItem, let display else { return nil }
        switch kind {
        case .menu, .segmented:
            return _controlPart(of: display) { $0 is _ControlLeafNode }?.frame
        case .inline:
            let rows = _controlParts(of: display) { $0.viewType == _PickerRow.self }.compactMap(\.layoutBounds)
            return rows.dropFirst().reduce(rows.first) { $0?.union($1) }
        }
    }
}
