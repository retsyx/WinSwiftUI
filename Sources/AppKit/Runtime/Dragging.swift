import WSUPlatform

// Dragging destinations.
//
// A view that registered dragged types makes its element a drop target, so
// the platform finds the frontmost registered view under a drag, among
// everything else that takes drops. Hit testing plays no part: a view whose
// `hitTest` returns nil still receives drags, which overlays that let clicks
// through rely on.
//
// The window then decides which view is the destination: the view the
// platform found, or the nearest view above it, that registered a type the
// drag offers. It sends the destination AppKit's sequence: entered, updated,
// exited, and for a drop prepare, perform and conclude, then ended.

/// A drag over a window, as its destination sees it.
@MainActor
final class _NSPlatformDraggingInfo: NSObject, NSDraggingInfo {
    weak var window: NSWindow?
    let pasteboard: NSPasteboard
    let sequenceNumber: Int
    var location: NSPoint = .zero
    var sourceOperations: NSDragOperation = []

    init(window: NSWindow, session: any PlatformDragSession, sequenceNumber: Int) {
        self.window = window
        // A drag this application started is the only drag there is while
        // it lasts, so a drag over its windows then is that one.
        pasteboard = NSPasteboard(_name: .drag, store: _NSDragSessionStore(session: session,
                                                                          ownItems: _NSDraggingSessions.active?._items))
        self.sequenceNumber = sequenceNumber
        super.init()
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { sourceOperations }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    /// The platform shows the dragged image itself and does not hand it over.
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    /// The source of a drag this application started (Panels/DraggingSource.swift),
    /// or nil for a drag from elsewhere.
    var draggingSource: Any? { _NSDraggingSessions.activeSource }
    var draggingSequenceNumber: Int { sequenceNumber }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {
        // The image is the platform's: there is none here to slide.
    }

    func resetSpringLoading() {}

    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        let objects = pasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []
        var stop: ObjCBool = false
        for (index, object) in objects.enumerated() {
            let writer: any NSPasteboardWriting
            switch object {
            case let url as URL: writer = url as NSURL
            case let string as String: writer = string as NSString
            case let other as any NSPasteboardWriting: writer = other
            default: continue
            }
            block(NSDraggingItem(pasteboardWriter: writer), index, &stop)
            if stop.boolValue { break }
        }
    }
}

/// What a window remembers of the drag over it.
struct _NSDragState {
    var info: _NSPlatformDraggingInfo?
    /// The session `info` describes, to tell a new drag from the same one.
    var session: (any PlatformDragSession)?
    weak var destination: NSView?
    /// What the destination answered when the drag entered it. A destination
    /// that does not implement `draggingUpdated` keeps this answer.
    var enteredOperation: NSDragOperation = []
    /// Every view the drag entered, each of which hears that it ended.
    var entered: [_WeakView] = []
}

enum _NSDragOperations {
    static func appKit(_ operations: DragOperations) -> NSDragOperation {
        var result: NSDragOperation = []
        if operations.contains(.copy) { result.insert(.copy) }
        if operations.contains(.link) { result.insert(.link) }
        if operations.contains(.move) { result.insert(.move) }
        return result
    }

    /// The platform's operation for a destination's answer. `generic` and
    /// `private` leave the choice to the destination, which the platform
    /// cannot express, so they become the first operation the source allows.
    static func platform(_ operation: NSDragOperation, allowed: DragOperations) -> DragOperations {
        var result: DragOperations = []
        if operation.contains(.copy) { result.insert(.copy) }
        if operation.contains(.link) { result.insert(.link) }
        if operation.contains(.move) { result.insert(.move) }
        result.formIntersection(allowed)
        if result.isEmpty, operation.contains(.generic) || operation.contains(.private) {
            for candidate in [DragOperations.copy, .move, .link] where allowed.contains(candidate) { return candidate }
        }
        return result
    }
}

extension NSView {
    /// Makes the view's element a drop target while the view has registered
    /// dragged types, and stops when it has none.
    func _syncDropTarget() {
        guard let element = _element, !(self is _NSWindowFrameView) else { return }
        guard !registeredDraggedTypes.isEmpty else {
            element.dropHandlers = nil
            return
        }
        guard element.dropHandlers == nil else { return }
        let box = _UncheckedBox(_WeakView(self))
        var handlers = DropHandlers()
        handlers.entered = { session, location, allowed in
            box.value.view?._dragMoved(session, at: location, allowed: allowed) ?? []
        }
        handlers.updated = { session, location, allowed in
            box.value.view?._dragMoved(session, at: location, allowed: allowed) ?? []
        }
        handlers.exited = { session in box.value.view?.window?._dragExited(session) }
        handlers.dropped = { _, location, _ in
            guard let view = box.value.view, let window = view.window, let element = view._element else { return false }
            let content = window._contentPoint(fromPlatform: element.convertToWindow(location))
            return window._dragDropped(at: _NSGeometry.windowPoint(fromContent: content, contentArea: window._contentArea))
        }
        handlers.ended = { box.value.view?.window?._dragEnded() }
        element.dropHandlers = handlers
    }

    /// A drag is over the view's element, at a point in the element's
    /// coordinates.
    private func _dragMoved(_ session: any PlatformDragSession, at location: CGPoint, allowed: DragOperations) -> DragOperations {
        guard let window, let element = _element else { return [] }
        let content = window._contentPoint(fromPlatform: element.convertToWindow(location))
        let point = _NSGeometry.windowPoint(fromContent: content, contentArea: window._contentArea)
        return window._dragMoved(session, over: self, at: point, allowed: allowed)
    }
}

extension NSWindow {
    private func _dragInfo(for session: any PlatformDragSession, at point: NSPoint, allowed: DragOperations) -> _NSPlatformDraggingInfo {
        let info: _NSPlatformDraggingInfo
        if let current = _input.drag.info, _input.drag.session === session {
            info = current
        } else {
            let application = NSApplication.shared
            application._dragSequenceNumber += 1
            info = _NSPlatformDraggingInfo(window: self, session: session, sequenceNumber: application._dragSequenceNumber)
            _input.drag = _NSDragState(info: info, session: session)
        }
        info.location = point
        info.sourceOperations = _NSDragOperations.appKit(allowed)
        return info
    }

    /// A drag moved over `view`'s element. Returns what the destination
    /// would do with a drop there.
    func _dragMoved(_ session: any PlatformDragSession, over view: NSView, at point: NSPoint, allowed: DragOperations) -> DragOperations {
        let info = _dragInfo(for: session, at: point, allowed: allowed)
        let offered = Set(session.types)
        var destination: NSView? = view
        while let candidate = destination,
              !candidate.registeredDraggedTypes.contains(where: { offered.contains($0.rawValue) }) {
            destination = candidate.superview
        }
        let operation: NSDragOperation
        if destination !== _input.drag.destination {
            _input.drag.destination?.draggingExited(info)
            _input.drag.destination = destination
            _input.drag.enteredOperation = []
            guard let destination else { return [] }
            if !_input.drag.entered.contains(where: { $0.view === destination }) {
                _input.drag.entered.append(_WeakView(destination))
            }
            operation = destination.draggingEntered(info)
            _input.drag.enteredOperation = operation
        } else if let destination {
            operation = destination.draggingUpdated(info)
        } else {
            return []
        }
        return _NSDragOperations.platform(operation, allowed: allowed)
    }

    /// The drag left the element it was over, without a drop.
    func _dragExited(_ session: any PlatformDragSession) {
        guard let info = _input.drag.info, let destination = _input.drag.destination else { return }
        _input.drag.destination = nil
        _input.drag.enteredOperation = []
        destination.draggingExited(info)
    }

    /// The drag was dropped on the destination. True when it took the drop.
    func _dragDropped(at point: NSPoint) -> Bool {
        guard let info = _input.drag.info, let destination = _input.drag.destination else { return false }
        info.location = point
        // A destination that took the drop is not exited as well.
        _input.drag.destination = nil
        guard destination.prepareForDragOperation(info), destination.performDragOperation(info) else { return false }
        destination.concludeDragOperation(info)
        return true
    }

    /// The drag is over, wherever it ended. Every view it entered is told,
    /// once. The platform says so once per element it entered; the first
    /// call does the telling.
    func _dragEnded() {
        guard let info = _input.drag.info else { return }
        let entered = _input.drag.entered
        _input.drag = _NSDragState()
        for view in entered.compactMap(\.view) { view.draggingEnded(info) }
    }
}
