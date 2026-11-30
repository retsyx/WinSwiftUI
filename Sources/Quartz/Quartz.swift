// WSUQuartz: stands in for Apple's Quartz umbrella framework. Of its parts,
// only Quick Look's preview view is declared.
// Owner: work package 1.5B.

@_exported import WSUAppKit
import ShimSupport

/// Something Quick Look can preview: a file, named by its URL.
///
/// `previewItemTitle` and `previewItemDisplayState` are optional requirements
/// in Apple's protocol. Here they are ordinary requirements with default
/// implementations that return nil, which is what Quick Look assumes of an
/// item that does not implement them.
public protocol QLPreviewItem: NSObjectProtocol {
    /// The file to preview.
    var previewItemURL: URL! { get }
    /// The title to show for the item, or nil to use the file's name.
    var previewItemTitle: String! { get }
    /// State a preview can restore, such as a page number.
    var previewItemDisplayState: Any! { get }
}

extension QLPreviewItem {
    public var previewItemTitle: String! { nil }
    public var previewItemDisplayState: Any! { nil }
}

/// A file URL previews the file it names.
extension NSURL: QLPreviewItem {
    public var previewItemURL: URL! { self as URL }
}

/// How much chrome a preview view shows.
public enum QLPreviewViewStyle: UInt, Sendable {
    case normal = 0
    case compact = 1
}

/// A view that shows a Quick Look preview of an item.
open class QLPreviewView: NSView {
    /// A preview view with a frame and a style.
    public init!(frame: NSRect, style: QLPreviewViewStyle) {
        unimplemented()
    }

    public required init?(coder: NSCoder) {
        unimplemented()
    }

    /// The item being previewed. Assigning one loads its preview.
    open var previewItem: (any QLPreviewItem)! {
        get { unimplemented() }
        set { unimplemented() }
    }

    /// Whether the view closes its preview when its window closes. When this
    /// is false, the owner calls `close()` once it is done with the view.
    open var shouldCloseWithWindow: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }

    /// Whether the preview starts playing or animating by itself.
    open var autostarts: Bool {
        get { unimplemented() }
        set { unimplemented() }
    }

    /// State of the current preview that can be restored later.
    open var displayState: Any! {
        get { unimplemented() }
        set { unimplemented() }
    }

    /// Reloads the preview of the current item.
    open func refreshPreviewItem() {
        unimplemented()
    }

    /// Releases the preview. The view cannot be used afterwards.
    open func close() {
        unimplemented()
    }
}
