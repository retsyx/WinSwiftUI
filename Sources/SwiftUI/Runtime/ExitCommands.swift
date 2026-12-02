import WSUAppKit
import WSUPlatform

// The exit command (Escape) in SwiftUI content.
//
// On a Mac, Escape while a view has focus runs the nearest `onExitCommand`
// at or above it: AppKit interprets the key as `cancelOperation(_:)`, which
// travels the responder chain to the hosting view, and SwiftUI finds the
// handler from the focused view. Here a key reaches SwiftUI content by one
// of two paths, and each finds the handler from the view that has focus:
//
// - A key on a platform element (a control of the content, or of content in
//   a popover or a sheet) bubbles up the element tree to the root element
//   of its host, before AppKit's window sees it. The root element's key
//   handler runs the exit command of the host's focused node
//   (`_ViewHost.focusedNode`), and the key is handled.
// - A key on an AppKit view inside the view the content is shown in (a
//   hosting view, or the content view of a popover's or a sheet's window),
//   such as a representable's view or a `TextField` shown as an
//   `NSTextField`, is interpreted by AppKit; `cancelOperation(_:)` goes up
//   the responder chain to that view, which runs the exit command of the
//   node whose view holds the first responder, or failing that of the
//   focused node.
//
// With no handler, or nothing focused, the key goes on as before: up the
// responder chain, and to the platform, which closes a popover on an
// unhandled Escape (a popover's window closes it on a `cancelOperation(_:)`
// nothing took, as a Mac's does). Apple documents the command "while the
// view has focus"; with nothing focused nothing runs. Modifiers other than
// Caps Lock make the key another one.

extension _ViewHost {
    /// Runs the exit command for `node`, or for the focused node when none
    /// is given: the nearest `onExitCommand` at or above it. False when
    /// there is none.
    func performExitCommand(for node: _ViewNode? = nil) -> Bool {
        guard let node = node ?? focusedNode, node.isMounted, node.host === self,
              let action = _commandAction(.exit, for: node) else { return false }
        action()
        return true
    }

    /// Gives the host's root element the key handler of the first path above.
    func installCommandKeys(on element: any PlatformElement) {
        var input = element.input
        input.keyDown = { [weak self] key in
            guard key.virtualKey == VirtualKey.escape, key.modifiers.subtracting(.capsLock).isEmpty else { return false }
            return self?.performExitCommand() ?? false
        }
        element.input = input
    }

    /// The second path above: `cancelOperation(_:)` reached the view the
    /// content is shown in from `responder`. The exit command of the node
    /// whose view holds the responder runs, or failing that the focused
    /// node's.
    func performExitCommand(from responder: NSResponder?) -> Bool {
        if let view = responder as? NSView, let node = hostedViewNode(containing: view),
           performExitCommand(for: node) {
            return true
        }
        return performExitCommand()
    }

    /// The node whose hosted AppKit view is `view` or holds it, if any.
    func hostedViewNode(containing view: NSView) -> _ViewNode? {
        var found: _ViewNode?
        root.walk { node in
            guard found == nil, let hosted = node as? any _HostedViewNode, let shown = hosted.hostedView,
                  view === shown || view.isDescendant(of: shown) else { return }
            found = node
        }
        return found
    }
}

extension _HostingCore {
    /// The second path above: `cancelOperation(_:)` reached the hosting view
    /// from `responder`. Content that has never been shown has no focus.
    func performExitCommand(from responder: NSResponder?) -> Bool {
        guard hasRootElement else { return false }
        return host.performExitCommand(from: responder)
    }
}
