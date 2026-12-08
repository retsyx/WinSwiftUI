import FoundationCompat

// How the application and its windows message their delegates. AppKit asks a
// delegate whether it responds to an optional method before sending it, and
// the send goes where the delegate forwards what it has no method for. Here
// `_objcMessageTarget` gives the object that receives the message: the
// delegate, the object its `forwardingTarget(for:)` names, or nil when its
// own `responds(to:)` says no. Then the call is an ordinary Swift call, which
// reaches the receiver's method or the protocol's default (DESIGN.md 6.7).
//
// The selectors are the ones `objc-lower` derives from Swift names, which is
// what an app class's methods are registered under.

/// The selector of the delegate method that hears of the notification `name`:
/// `NSWindowDidResizeNotification` is heard by `windowDidResize:`.
func _delegateSelector(for name: NSNotification.Name) -> Selector {
    var text = Substring(name.rawValue)
    if text.hasPrefix("NS") { text = text.dropFirst(2) }
    if text.hasSuffix("Notification") { text = text.dropLast(12) }
    guard let first = text.first else { return Selector(name.rawValue) }
    return Selector(first.lowercased() + text.dropFirst() + ":")
}
