import ShimSupport
import WSUPlatform

/// Displays one or more buttons in a single horizontal group.
///
/// It is the platform's segmented control, which shows labels, each segment
/// as wide as its label needs. So the distribution and the widths given to
/// segments decide the control's size and which segment a point is in, but
/// not where the platform shows them; and images, menus, tool tips and any
/// tracking but one selected segment trap by name.
@preconcurrency @MainActor open class NSSegmentedControl: NSControl {
    // MARK: Types

    /// What a click does to the selection.
    public enum SwitchTracking: UInt, Sendable {
        case selectOne = 0
        case selectAny = 1
        case momentary = 2
        case momentaryAccelerator = 3
    }

    public enum Style: Int, Sendable {
        case automatic = 0
        case rounded = 1
        case texturedRounded = 2
        case roundRect = 3
        case texturedSquare = 4
        case capsule = 5
        case smallSquare = 6
        case separated = 8
    }

    /// How the segments share the control's width.
    public enum Distribution: Int, Sendable {
        /// Each is as wide as its content, and what remains is left blank.
        case fit = 0
        /// Each is as wide as its content, and what remains is shared equally.
        case fill = 1
        /// All are the same width.
        case fillEqually = 2
        /// Each is as wide in proportion as its content.
        case fillProportionally = 3
    }

    private struct Segment {
        var label = ""
        /// 0 for as wide as the content needs.
        var width: CGFloat = 0
        var isEnabled = true
        var tag = 0
    }

    // MARK: Making one

    public convenience init(labels: [String], trackingMode: SwitchTracking, target: Any?, action: Selector?) {
        self.init(frame: .zero)
        _show(labels, trackingMode: trackingMode)
        self.target = target as AnyObject?
        self.action = action
    }

    // A method, so that a subclass's overrides are called (see `NSButton`).
    private func _show(_ labels: [String], trackingMode: SwitchTracking) {
        segmentCount = labels.count
        for (segment, label) in labels.enumerated() { setLabel(label, forSegment: segment) }
        self.trackingMode = trackingMode
    }

    public convenience init(images: [NSImage], trackingMode: SwitchTracking, target: Any?, action: Selector?) {
        unimplemented("NSSegmentedControl.init(images:trackingMode:target:action:): the platform's segments show labels only")
    }

    public convenience init(images: [NSImage], labels: [String], trackingMode: SwitchTracking, target: Any?, action: Selector?) {
        unimplemented("NSSegmentedControl.init(images:labels:trackingMode:target:action:): the platform's segments show labels only")
    }

    // MARK: Segments

    private var _segments: [Segment] = []

    /// The segment, which must be one of the control's: AppKit raises a
    /// range exception for any other.
    private subscript(segment: Int) -> Segment {
        get {
            precondition(_segments.indices.contains(segment), "NSSegmentedControl: segment \(segment) is out of bounds (\(_segments.count) segments)")
            return _segments[segment]
        }
        set {
            precondition(_segments.indices.contains(segment), "NSSegmentedControl: segment \(segment) is out of bounds (\(_segments.count) segments)")
            _segments[segment] = newValue
        }
    }

    /// The number of segments. Those added are at the end and have no label.
    open var segmentCount: Int {
        get { _segments.count }
        set {
            precondition(newValue >= 0, "NSSegmentedControl.segmentCount: \(newValue)")
            guard newValue != _segments.count else { return }
            if newValue < _segments.count {
                _segments.removeLast(_segments.count - newValue)
                if _selected >= newValue { _selected = -1 }
            } else {
                _segments += Array(repeating: Segment(), count: newValue - _segments.count)
            }
            _controlContentDidChange()
        }
    }

    open func setLabel(_ label: String, forSegment segment: Int) {
        guard self[segment].label != label else { return }
        self[segment].label = label
        _controlContentDidChange()
    }

    open func label(forSegment segment: Int) -> String? { self[segment].label }

    /// Gives the segment a width, or with 0 the one its content needs.
    open func setWidth(_ width: CGFloat, forSegment segment: Int) {
        guard self[segment].width != width else { return }
        self[segment].width = width
        _controlContentDidChange()
    }

    /// The width the segment was given, or 0 for the one its content needs.
    open func width(forSegment segment: Int) -> CGFloat { self[segment].width }

    open func setEnabled(_ enabled: Bool, forSegment segment: Int) {
        guard self[segment].isEnabled != enabled else { return }
        self[segment].isEnabled = enabled
        if let element = _shownElement { _pushState(to: element) }
    }

    open func isEnabled(forSegment segment: Int) -> Bool { self[segment].isEnabled }

    open func setTag(_ tag: Int, forSegment segment: Int) { self[segment].tag = tag }
    open func tag(forSegment segment: Int) -> Int { self[segment].tag }

    open func setImage(_ image: NSImage?, forSegment segment: Int) {
        _ = self[segment]
        if image != nil { unimplemented("NSSegmentedControl.setImage(_:forSegment:)") }
    }

    open func image(forSegment segment: Int) -> NSImage? {
        _ = self[segment]
        return nil
    }

    open func setMenu(_ menu: NSMenu?, forSegment segment: Int) {
        _ = self[segment]
        if menu != nil { unimplemented("NSSegmentedControl.setMenu(_:forSegment:)") }
    }

    open func menu(forSegment segment: Int) -> NSMenu? {
        _ = self[segment]
        return nil
    }

    open func setToolTip(_ toolTip: String?, forSegment segment: Int) {
        _ = self[segment]
        if toolTip != nil { unimplemented("NSSegmentedControl.setToolTip(_:forSegment:)") }
    }

    open func toolTip(forSegment segment: Int) -> String? {
        _ = self[segment]
        return nil
    }

    // MARK: Selection

    private var _selected = -1

    /// The selected segment, or -1 for none. Setting it sends no action.
    open var selectedSegment: Int {
        get { _selected }
        set {
            if newValue != -1 { _ = self[newValue] }
            guard newValue != _selected else { return }
            _selected = newValue
            if let element = _shownElement { _pushState(to: element) }
        }
    }

    open var indexOfSelectedItem: Int { _selected }

    open func setSelected(_ selected: Bool, forSegment segment: Int) {
        _ = self[segment]
        if selected {
            selectedSegment = segment
        } else if selectedSegment == segment {
            selectedSegment = -1
        }
    }

    open func isSelected(forSegment segment: Int) -> Bool {
        _ = self[segment]
        return selectedSegment == segment
    }

    /// Selects the segment with the tag. Returns whether there is one.
    @discardableResult
    open func selectSegment(withTag tag: Int) -> Bool {
        guard let segment = _segments.firstIndex(where: { $0.tag == tag }) else { return false }
        selectedSegment = segment
        return true
    }

    /// The platform's control keeps one segment selected: it neither selects
    /// several nor lets go of one the user chose without choosing again.
    open var trackingMode: SwitchTracking = .selectOne {
        didSet {
            switch trackingMode {
            case .selectOne: break
            case .selectAny: unimplemented("NSSegmentedControl.SwitchTracking.selectAny")
            case .momentary: unimplemented("NSSegmentedControl.SwitchTracking.momentary")
            case .momentaryAccelerator: unimplemented("NSSegmentedControl.SwitchTracking.momentaryAccelerator")
            }
        }
    }

    // MARK: Look

    /// Every style is the platform's segmented control.
    open var segmentStyle: Style = .automatic

    /// The colour of the selected segment "in appearances that support it",
    /// which the platform's, in the accent colour, does not; it is kept.
    open var selectedSegmentBezelColor: NSColor?

    open var segmentDistribution: Distribution = .fill {
        didSet { if segmentDistribution != oldValue { invalidateIntrinsicContentSize() } }
    }

    // MARK: Measuring

    /// What the platform needs to show the labels whole.
    private struct Measured {
        /// The control's size with each segment as wide as its label needs.
        var size: CGSize
        /// What each segment has of that width. The rest is the control's own.
        var segments: [CGFloat]
    }

    private var _measured: Measured?

    override func _controlContentDidChange() {
        _measured = nil
        super._controlContentDidChange()
    }

    /// The platform measures a whole control. A segment's share is what a
    /// control with that segment alone needs, less what such a control has
    /// around it, which the whole control has once and the single ones have
    /// each.
    private func _measureSegments() -> Measured? {
        if let _measured { return _measured }
        let unconstrained = CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        guard let control = _makeShownElement() as? any PlatformControl else { return nil }
        _pushState(to: control)
        let size = control.measure(unconstrained)
        guard _segments.count > 1 else {
            let measured = Measured(size: size, segments: _segments.map { _ in size.width })
            _measured = measured
            return measured
        }
        let alone = _segments.map { segment in
            control.items = [segment.label]
            return control.measure(unconstrained).width
        }
        let around = max(0, (alone.reduce(0, +) - size.width) / CGFloat(alone.count - 1))
        let measured = Measured(size: size, segments: alone.map { max(0, $0 - around) })
        _measured = measured
        return measured
    }

    /// The width each segment has at the least: the one it was given, or
    /// what its label needs.
    private func _fittingWidths(_ measured: Measured) -> [CGFloat] {
        zip(_segments, measured.segments).map { $0.width > 0 ? $0.width : $1 }
    }

    /// Segments of equal widths are as wide as the widest; any others are as
    /// wide as each needs.
    override func _measuredSize(_ proposed: CGSize) -> CGSize? {
        guard let measured = _measureSegments() else { return nil }
        let fitting = _fittingWidths(measured)
        let around = measured.size.width - measured.segments.reduce(0, +)
        let segments = segmentDistribution == .fillEqually ? (fitting.max() ?? 0) * CGFloat(fitting.count) : fitting.reduce(0, +)
        return CGSize(width: around + segments, height: measured.size.height)
    }

    // MARK: Where the segments are

    /// The segments' widths in the control's, from its leading edge on.
    private func _segmentWidths() -> [CGFloat] {
        guard let measured = _measureSegments(), !_segments.isEmpty else { return [] }
        let fitting = _fittingWidths(measured)
        let width = bounds.width, count = CGFloat(fitting.count), needed = fitting.reduce(0, +)
        switch segmentDistribution {
        case .fit:
            return fitting
        case .fill:
            return fitting.map { max(0, $0 + (width - needed) / count) }
        case .fillProportionally:
            return needed > 0 ? fitting.map { $0 * width / needed } : fitting.map { _ in width / count }
        case .fillEqually:
            guard needed <= width else { return fitting.map { _ in width / count } }
            // A segment whose label needs more than an equal share keeps
            // what it needs, and the others share the rest.
            var whole = Set<Int>(), share = width / count
            while let wider = fitting.indices.first(where: { !whole.contains($0) && fitting[$0] > share }) {
                whole.insert(wider)
                guard whole.count < fitting.count else { break }
                share = (width - whole.reduce(0) { $0 + fitting[$1] }) / CGFloat(fitting.count - whole.count)
            }
            return fitting.indices.map { whole.contains($0) ? fitting[$0] : share }
        }
    }

    /// The segment at a point in the control's coordinates.
    private func _segment(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        var end = bounds.minX
        for (segment, width) in _segmentWidths().enumerated() {
            end += width
            if point.x < end { return segment }
        }
        return nil
    }

    // MARK: Showing the control

    override func _makeShownElement() -> (any PlatformElement)? {
        Platform.current.makeControl(.segmented)
    }

    override func _pushState(to element: any PlatformElement) {
        super._pushState(to: element)
        guard let control = element as? any PlatformControl else { return }
        let labels = _segments.map(\.label)
        if control.items != labels { control.items = labels }
        // New items are all enabled.
        let disabled = IndexSet(_segments.indices.filter { !_segments[$0].isEnabled })
        if control.disabledItems != disabled { control.disabledItems = disabled }
        if control.value != Double(_selected) { control.value = Double(_selected) }
    }

    // MARK: The user's changes

    override func _installHandlers(on element: any PlatformElement) {
        super._installHandlers(on: element)
        guard let control = element as? any PlatformControl else { return }
        control.handlers.valueChanged = { [weak self] value in self?._userSelected(Int(value)) }
    }

    /// The user chose a segment: it is the selected one, and then the action
    /// is sent.
    private func _userSelected(_ segment: Int) {
        guard isEnabled, _segments.indices.contains(segment), _segments[segment].isEnabled else { return }
        selectedSegment = segment
        sendAction(action, to: target)
    }

    /// Every enabled control takes the keyboard focus on Windows, as with
    /// full keyboard access on a Mac, unless it refuses to.
    open override var acceptsFirstResponder: Bool { isEnabled && !refusesFirstResponder }

    /// The segment a press began in, to be chosen if it is released there.
    /// The platform's control takes the user's presses itself: these are
    /// events an app sends.
    private var _pressed: Int?

    open override func mouseDown(with event: NSEvent) {
        _pressed = isEnabled ? _segment(at: convert(event.locationInWindow, from: nil)) : nil
    }

    open override func mouseUp(with event: NSEvent) {
        guard let pressed = _pressed else { return }
        _pressed = nil
        guard _segment(at: convert(event.locationInWindow, from: nil)) == pressed, pressed != selectedSegment else { return }
        _userSelected(pressed)
    }

    /// The left and right arrows choose the next enabled segment that way,
    /// if there is one.
    open override func keyDown(with event: NSEvent) {
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        guard isEnabled, event.modifierFlags.isDisjoint(with: relevant), [_NSKey.leftArrow, _NSKey.rightArrow].contains(event.keyCode) else {
            return super.keyDown(with: event)
        }
        let step = event.keyCode == _NSKey.leftArrow ? -1 : 1
        var segment = selectedSegment + step
        while _segments.indices.contains(segment), !_segments[segment].isEnabled { segment += step }
        if _segments.indices.contains(segment) { _userSelected(segment) }
    }
}
