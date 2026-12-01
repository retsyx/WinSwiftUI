/// A rectangle that takes part in Auto Layout like a view, without being
/// one: it draws nothing, takes no events and is not in the view tree. Its
/// frame is in its owning view's coordinates and is set when the owning view
/// is laid out.
@preconcurrency @MainActor open class NSLayoutGuide: NSObject {
    public override init() {
        super.init()
    }

    weak var _owningView: NSView?

    /// The view the guide belongs to, which does not keep it alive. Setting
    /// it adds the guide to that view, as `addLayoutGuide(_:)` does.
    open var owningView: NSView? {
        get { _owningView }
        set {
            guard newValue !== _owningView else { return }
            if let newValue {
                newValue._addLayoutGuide(self)
            } else {
                _owningView?._removeLayoutGuide(self)
            }
        }
    }

    open var identifier = NSUserInterfaceItemIdentifier("")

    var _frame: NSRect = .zero

    /// The guide's frame in its owning view's coordinates, as of the owning
    /// view's last layout.
    open var frame: NSRect { _frame }

    open var leadingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .leading) }
    open var trailingAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .trailing) }
    open var leftAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .left) }
    open var rightAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .right) }
    open var centerXAnchor: NSLayoutXAxisAnchor { NSLayoutXAxisAnchor(_item: self, attribute: .centerX) }
    open var topAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .top) }
    open var bottomAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .bottom) }
    open var centerYAnchor: NSLayoutYAxisAnchor { NSLayoutYAxisAnchor(_item: self, attribute: .centerY) }
    open var widthAnchor: NSLayoutDimension { NSLayoutDimension(_item: self, attribute: .width) }
    open var heightAnchor: NSLayoutDimension { NSLayoutDimension(_item: self, attribute: .height) }
}
