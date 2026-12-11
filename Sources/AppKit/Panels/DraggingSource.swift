import WSUPlatform

// Dragging out: a view starts a drag with `beginDraggingSession(with:event:
// source:)`, from a mouse-down or mouse-dragged event, over its element's
// `beginDrag`.
//
// The items are written to the drag pasteboard as `writeObjects` writes them,
// and the platform is given each type once. An `NSFilePromiseProvider` among
// them is also a file promise for the platform, which its delegate names as
// the drag begins and writes only if another application takes the drop
// (FilePromises.swift). The platform's drag has one set of
// allowed operations for its whole life, where AppKit asks the source for one
// inside the application and one outside it; the set is both answers
// together. `generic` and `private` alone stand for copy, which is what the
// platform does when the destination leaves the choice to the source. The
// drag image is the first item's first image component, if it is an image.
//
// The source hears `willBeginAt` before the drag starts and
// `endedAt:operation:` when it is over, with the operation the destination
// performed (none when it was cancelled or refused). The platform does not
// report the drag's moves to its source, so `movedTo` is not called. While
// the drag is in progress it is this application's, so a destination in the
// application sees the source as `draggingSource`.

/// Where a drag starts and ends: says what may be done with the data and
/// hears how the drag went.
@preconcurrency @MainActor public protocol NSDraggingSource: NSObjectProtocol {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint)
    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint)
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation)
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool
}

/// Every requirement but the operation mask is optional in Apple's protocol
/// and does nothing by default here.
extension NSDraggingSource {
    public func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {}
    public func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {}
    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {}
    public func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { false }
}

/// Whether a drag is over this application or another.
public enum NSDraggingContext: Int, Sendable {
    case outsideApplication = 0
    case withinApplication = 1
}

/// A drag that a view started.
@preconcurrency @MainActor open class NSDraggingSession: NSObject {
    init(_pasteboard pasteboard: NSPasteboard, source: any NSDraggingSource, sequenceNumber: Int) {
        draggingPasteboard = pasteboard
        _source = source
        draggingSequenceNumber = sequenceNumber
        super.init()
    }

    /// The source, held while the drag lasts.
    let _source: any NSDraggingSource

    /// The items the source wrote, which a destination in this application
    /// reads (Runtime/PasteboardStores.swift).
    var _items: [_NSPasteboardItemContents] = []

    open var draggingFormation: NSDraggingFormation = .default
    open var animatesToStartingPositionsOnCancelOrFail: Bool = true
    open var draggingLeaderIndex: Int = 0
    public let draggingPasteboard: NSPasteboard
    public let draggingSequenceNumber: Int

    /// The pointer's position in screen coordinates.
    open var draggingLocation: NSPoint { _NSDraggingSessions.pointerOnScreen }
}

/// The drag this application has in progress.
@MainActor
enum _NSDraggingSessions {
    static var active: NSDraggingSession?

    /// The source of the drag in progress, if this application started it.
    static var activeSource: Any? { active?._source }

    static var pointerOnScreen: NSPoint {
        let platform = Platform.current
        return _NSGeometry.appKitScreenPoint(platform.pointerLocation, primary: _NSGeometry.primaryScreenFrame(platform.screens))
    }

    /// The drag is over: the source hears where and with what operation.
    static func end(_ session: NSDraggingSession, performed: DragOperations) {
        if active === session { active = nil }
        session._source.draggingSession(session, endedAt: pointerOnScreen, operation: _NSDragOperations.appKit(performed))
    }

    /// The platform's operations for a source's mask.
    static func platformOperations(_ mask: NSDragOperation) -> DragOperations {
        var result: DragOperations = []
        if mask.contains(.copy) { result.insert(.copy) }
        if mask.contains(.link) { result.insert(.link) }
        if mask.contains(.move) { result.insert(.move) }
        if result.isEmpty, mask.contains(.generic) || mask.contains(.private) { result.insert(.copy) }
        return result
    }
}

extension NSView {
    /// Starts a drag of `items` from the view, for the mouse event that is
    /// being handled. The session is returned at once; the source hears how
    /// the drag ended.
    @discardableResult
    public func beginDraggingSession(with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource) -> NSDraggingSession {
        let pasteboard = NSPasteboard(name: .drag)
        pasteboard.clearContents()
        pasteboard.writeObjects(items.compactMap { $0.item as? NSPasteboardWriting })
        let dataItems = pasteboard._platformItems
        let promises = items.compactMap { ($0.item as? NSFilePromiseProvider)?._platformPromise() }
        let application = NSApplication.shared
        application._dragSequenceNumber += 1
        let session = NSDraggingSession(_pasteboard: pasteboard, source: source, sequenceNumber: application._dragSequenceNumber)
        session._items = pasteboard._store.items
        let mask = source.draggingSession(session, sourceOperationMaskFor: .outsideApplication)
            .union(source.draggingSession(session, sourceOperationMaskFor: .withinApplication))
        let allowed = _NSDraggingSessions.platformOperations(mask)
        let preview = (items.first?.imageComponents?.first?.contents as? NSImage)?._platformImage()
        let start = window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? _NSDraggingSessions.pointerOnScreen
        source.draggingSession(session, willBeginAt: start)
        let box = _UncheckedBox(session)
        guard let element = _element ?? window?._rootElement else {
            Platform.current.post { _NSDraggingSessions.end(box.value, performed: []) }
            return session
        }
        _NSDraggingSessions.active = session
        let started = element.beginDrag(items: dataItems, promises: promises, preview: preview, allowed: allowed) { performed in
            _NSDraggingSessions.end(box.value, performed: performed)
        }
        if started {
            window?._noteDraggingSessionBegan()
        } else {
            // The drag could not start: it ends at once, after this returns,
            // as a refused drag would.
            _NSDraggingSessions.active = nil
            Platform.current.post { _NSDraggingSessions.end(box.value, performed: []) }
        }
        return session
    }
}
