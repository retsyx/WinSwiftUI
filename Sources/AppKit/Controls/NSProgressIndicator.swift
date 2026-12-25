import ShimSupport
import WSUPlatform

/// Shows the progress of a task: how much of it is done, or that the app is
/// busy with it. It is the platform's progress bar or ring.
///
/// An indeterminate indicator moves only between `startAnimation(_:)` and
/// `stopAnimation(_:)`. Stopped, it is shown empty, or not at all when
/// `isDisplayedWhenStopped` is false.
@preconcurrency @MainActor open class NSProgressIndicator: NSView {
    public enum Style: UInt, Sendable {
        case bar = 0
        case spinning = 1
    }

    // MARK: What is shown

    open var style: Style = .bar {
        didSet {
            guard style != oldValue else { return }
            _progressDidChange()
            invalidateIntrinsicContentSize()
        }
    }

    open var isIndeterminate: Bool = true {
        didSet { if isIndeterminate != oldValue { _progressDidChange() } }
    }

    open var controlSize: NSControl.ControlSize = .regular {
        didSet {
            guard controlSize != oldValue else { return }
            _progressDidChange()
            invalidateIntrinsicContentSize()
        }
    }

    // MARK: Progress

    // An indeterminate indicator uses none of these.

    open var minValue: Double = 0 {
        didSet { if minValue != oldValue { _progressDidChange() } }
    }

    open var maxValue: Double = 100 {
        didSet { if maxValue != oldValue { _progressDidChange() } }
    }

    open var doubleValue: Double = 0 {
        didSet { if doubleValue != oldValue { _progressDidChange() } }
    }

    open func increment(by delta: Double) { doubleValue += delta }

    /// Windows' `Progress` does not tell of its changes.
    open var observedProgress: Progress? {
        get { nil }
        set { if newValue != nil { unimplemented("NSProgressIndicator.observedProgress: Foundation's Progress cannot be observed here") } }
    }

    // MARK: Animation

    private var _isAnimating = false

    open func startAnimation(_ sender: Any?) {
        guard !_isAnimating else { return }
        _isAnimating = true
        _progressDidChange()
    }

    open func stopAnimation(_ sender: Any?) {
        guard _isAnimating else { return }
        _isAnimating = false
        _progressDidChange()
    }

    /// Whether the indicator is shown while it is not animating.
    open var isDisplayedWhenStopped: Bool = true {
        didSet { if isDisplayedWhenStopped != oldValue { _progressDidChange() } }
    }

    /// The platform always animates its controls on a thread of its own.
    open var usesThreadedAnimation: Bool = true

    // MARK: Size

    /// The size the platform's control wants; a bar is as wide as it is made.
    open override var intrinsicContentSize: NSSize {
        let size = _naturalSize
        return NSSize(width: style == .bar ? NSView.noIntrinsicMetric : size.width, height: size.height)
    }

    /// Makes the indicator as large as its style and size want: a bar keeps
    /// its width.
    open func sizeToFit() {
        let size = _naturalSize
        setFrameSize(NSSize(width: style == .bar ? frame.width : size.width, height: size.height))
    }

    private var _naturalSize: CGSize {
        let control = _shownControl ?? _makeShownControl()
        return control.measure(CGSize(width: CGFloat.infinity, height: CGFloat.infinity))
    }

    // MARK: The platform control

    /// What shows the indicator while it is in a window.
    private(set) var _shownControl: (any PlatformControl)?

    private func _makeShownControl() -> any PlatformControl {
        let control = Platform.current.makeControl(.progress)
        _push(to: control)
        return control
    }

    private func _push(to control: any PlatformControl) {
        control.controlSize = _NSControlMapping.controlSize(controlSize)
        // The platform's indeterminate control always moves.
        control.setProgressStyle(isIndeterminate: isIndeterminate && _isAnimating, isCircular: style == .spinning)
        // Out of order while the app sets one end and then the other.
        control.setRange(minimum: min(minValue, maxValue), maximum: max(minValue, maxValue), step: 0)
        control.value = isIndeterminate ? minValue : doubleValue
        control.isHidden = !_isAnimating && !isDisplayedWhenStopped
    }

    private func _progressDidChange() {
        if let control = _shownControl { _push(to: control) }
    }

    override func _elementDidAttach() {
        super._elementDidAttach()
        guard _element != nil, _shownControl == nil else { return }
        let control = _makeShownControl()
        _shownControl = control
        _hostedElement = control
    }

    override func _elementWillDetach() {
        if let control = _shownControl, _hostedElement === control { _hostedElement = nil }
        _shownControl = nil
        super._elementWillDetach()
    }
}
