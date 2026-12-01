import Foundation
import FoundationCompat
import WSUPlatform
import WSUUniformTypeIdentifiers

// Dragging out of a view (`onDrag`) and dropping on one (`onDrop`).
//
// Both put a container element around the modified view, covering its
// bounds: one with pointer handlers that start a drag, the other with drop
// handlers that turn the platform's drag session into `DropInfo` and call
// the delegate. The handlers read the node's current modifier when they fire.

// MARK: - Dragging out

/// The node of `onDrag(_:)` and `onDrag(_:preview:)`.
///
/// A primary press on the view that moves more than 4 points, before the
/// button comes up, becomes a drag. The node watches the press without
/// handling it: the press and its release still reach whatever handles them
/// inside or around the view, and a press that something inside handles (a
/// button) is never seen here, so a click on a button inside works as
/// before. A disabled view starts no drag.
///
/// At the threshold the provider is made, once, and the data of each type it
/// registers is asked for, in registration order. The platform starts a drag
/// only from within the pointer handler, so the data has to arrive before the
/// handler returns: a load handler that calls its completion at once (the
/// usual case, and LAD's) is waited for, and the drag starts as soon as the
/// last of them has answered. If any data is still missing when the handler
/// returns, no drag starts for that press, the press goes on as an ordinary
/// press, and data that arrives later is dropped. A type whose load fails is
/// left out; with no data at all there is no drag.
///
/// The drag image is the preview, shown in a host of its own and rendered,
/// or without a preview the view itself, rendered; nil (the platform's own
/// image) when the platform cannot render it. The drag allows copying and
/// moving.
///
/// A press sent through AppKit (`NSApp.sendEvent`, `NSWindow.sendEvent`)
/// reaches this view as a real one would (Runtime/AppKitEvents.swift), but
/// its moves never start a drag: the platform's drag is a system loop that
/// takes the real pointer, which no button holds. Passing the threshold then
/// traps, naming "a drag started by events sent through AppKit", before the
/// provider is asked for anything.
@MainActor
internal final class _DragNode<Preview: View>: _ModifierNode<_DragModifier<Preview>>, _EffectElementNode {
    /// How far, in points, a press moves before it becomes a drag.
    static var threshold: CGFloat { 4 }

    /// Where the press under way began, in the window's content coordinates.
    private(set) var pressStart: CGPoint?

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let element = platform.makeContainer()
        var input = InputHandlers()
        input.pointerDown = { [weak self] event in
            self?.pressBegan(event)
            return false
        }
        input.pointerMoved = { [weak self, weak element] event in
            guard let self, let element else { return false }
            return self.pointerMoved(event, on: element)
        }
        input.pointerUp = { [weak self] _ in
            self?.pressStart = nil
            return false
        }
        input.pointerCanceled = { [weak self] in self?.pressStart = nil }
        element.input = input
        return element
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {}

    private func pressBegan(_ event: PointerEvent) {
        pressStart = event.button == .primary && environment.isEnabled ? event.windowLocation : nil
    }

    private func pointerMoved(_ event: PointerEvent, on element: any PlatformElement) -> Bool {
        guard let start = pressStart else { return false }
        guard event.buttons.contains(.primary) else {
            pressStart = nil
            return false
        }
        let dx = event.windowLocation.x - start.x, dy = event.windowLocation.y - start.y
        guard (dx * dx + dy * dy).squareRoot() > Self.threshold else { return false }
        pressStart = nil
        return beginDrag(from: element)
    }

    /// Asks the provider for its data and starts the drag. Returns whether it started.
    private func beginDrag(from element: any PlatformElement) -> Bool {
        if _AppKitMouseDispatcher.isDispatching {
            _AppKitMouseDispatcher.refuse("a drag started by events sent through AppKit")
            return false
        }
        let provider = modifier.data()
        var types: [String] = []
        for type in provider.registeredTypeIdentifiers where !types.contains(type) { types.append(type) }
        let loads = _DragLoads(count: types.count)
        for (index, type) in types.enumerated() {
            provider._wsuLoadDataInPlace(forTypeIdentifier: type) { data, _ in loads.set(data, at: index) }
        }
        guard let loaded = loads.takeIfComplete() else { return false }
        let items = zip(types, loaded).compactMap { type, data in data.map { DataItem(type: type, data: $0) } }
        guard !items.isEmpty else { return false }
        return element.beginDrag(items: items, preview: dragImage(of: element), allowed: [.copy, .move]) { _ in }
    }

    /// The image the platform drags: the preview, or the view itself, drawn
    /// before the pointer handler returns (`renderImage`) at the scale of the
    /// view's window. The preview is laid out at its ideal size in a host of
    /// its own, which goes once it is drawn.
    private func dragImage(of element: any PlatformElement) -> (any PlatformImage)? {
        guard let platform = host?.elementPlatform else { return nil }
        let scale = element.window?.scale ?? 1
        if Preview.self == EmptyView.self { return element.renderImage(scale: scale) }
        let preview = _PresentedHost(services: platform) {}
        preview.setContent(modifier.preview, environment: environment)
        preview.update()
        defer { preview.tearDown() }
        guard let root = preview.rootElement else { return nil }
        return root.renderImage(scale: scale)
    }

    override var debugName: String { "OnDrag" }
}

extension _DragModifier {
    @MainActor func _makeNode() -> _ViewNode { _DragNode<Preview>() }
}

/// The data of a drag's types as it arrives, from whichever thread a load
/// handler answers on.
internal final class _DragLoads: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Data?]
    private var answered: [Bool]
    private var isTaken = false

    init(count: Int) {
        values = Array(repeating: nil, count: count)
        answered = Array(repeating: false, count: count)
    }

    func set(_ data: Data?, at index: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard !isTaken, !answered[index] else { return }
        values[index] = data
        answered[index] = true
    }

    /// The data of every type, if every load has answered. Either way, no
    /// later answer is kept.
    func takeIfComplete() -> [Data?]? {
        lock.lock()
        defer { lock.unlock() }
        isTaken = true
        return answered.allSatisfy { $0 } ? values : nil
    }
}

// MARK: - Dropping in

/// The node of `onDrop(of:delegate:)` and the closure forms of `onDrop`.
///
/// A drag over the view is a candidate when it carries an item conforming
/// to one of the supported types; the delegate's `validateDrop` is then
/// asked, on entering and at every move. A drag that passes is validated:
/// `dropEntered` is called when it becomes so, then `dropUpdated` on entering
/// and at every move, whose proposal is the operation the platform shows (nil
/// proposes copying; `cancel` and `forbidden` accept nothing). A validated
/// drag that leaves, stops passing, or ends without a drop here gets
/// `dropExited`. A drop is validated again; then `performDrop` is called and
/// its answer is the platform's, and `dropExited` is not called after it.
/// `DropInfo.location` is in the modified view's coordinates.
@MainActor
internal final class _DropNode: _ModifierNode<_DropModifier>, _EffectElementNode {
    /// A validated drag is over the view: `dropEntered` was called and
    /// `dropExited` not yet.
    private(set) var isTargeted = false
    private var lastLocation = CGPoint.zero

    func makeElement(_ platform: any PlatformServices) -> any PlatformElement {
        let element = platform.makeContainer()
        var handlers = DropHandlers()
        handlers.entered = { [weak self] session, location, _ in self?.dragMoved(session, to: location) ?? [] }
        handlers.updated = { [weak self] session, location, _ in self?.dragMoved(session, to: location) ?? [] }
        handlers.exited = { [weak self] session in self?.dragLeft(session) }
        handlers.dropped = { [weak self] session, location, _ in self?.dropped(session, at: location) ?? false }
        handlers.ended = { [weak self] in self?.dragEnded() }
        element.dropHandlers = handlers
        return element
    }

    func updateElement(_ element: any PlatformElement, size: CGSize) {}

    private func info(_ session: any PlatformDragSession, at location: CGPoint, isDropping: Bool = false) -> DropInfo {
        DropInfo(_session: _PlatformDropSession(session, location: location, isDropping: isDropping,
                                                platform: host?.elementPlatform ?? Platform.current))
    }

    /// Whether the drag carries a supported type and the delegate accepts it.
    private func validates(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: modifier.supportedContentTypes) && modifier.delegate.validateDrop(info: info)
    }

    private func dragMoved(_ session: any PlatformDragSession, to location: CGPoint) -> DragOperations {
        lastLocation = location
        let delegate = modifier.delegate
        let info = info(session, at: location)
        guard validates(info) else {
            if isTargeted {
                isTargeted = false
                delegate.dropExited(info: info)
            }
            return []
        }
        if !isTargeted {
            isTargeted = true
            delegate.dropEntered(info: info)
        }
        return _dragOperations(for: delegate.dropUpdated(info: info))
    }

    private func dragLeft(_ session: any PlatformDragSession) {
        guard isTargeted else { return }
        isTargeted = false
        modifier.delegate.dropExited(info: info(session, at: lastLocation))
    }

    private func dropped(_ session: any PlatformDragSession, at location: CGPoint) -> Bool {
        lastLocation = location
        let delegate = modifier.delegate
        let info = info(session, at: location, isDropping: true)
        guard validates(info) else {
            if isTargeted {
                isTargeted = false
                delegate.dropExited(info: info)
            }
            return false
        }
        isTargeted = false
        return delegate.performDrop(info: info)
    }

    /// The drag ended. One that is still validated here without having
    /// left (the platform gave no exit) leaves now.
    private func dragEnded() {
        guard isTargeted else { return }
        isTargeted = false
        modifier.delegate.dropExited(info: DropInfo(_session: _EndedDropSession(location: lastLocation)))
    }

    override var debugName: String { "OnDrop" }
}

extension _DropModifier {
    @MainActor func _makeNode() -> _ViewNode { _DropNode() }
}

/// The platform's operation for a delegate's proposal. No proposal copies.
internal func _dragOperations(for proposal: DropProposal?) -> DragOperations {
    switch proposal?.operation ?? .copy {
    case .copy: return .copy
    case .move: return .move
    case .cancel, .forbidden: return []
    }
}

/// The platform's drag session, as `DropInfo` asks about it.
///
/// A type matches when its `UTType` conforms to one of the types asked for,
/// or, for a type identifier no declaration knows, when it is one of them.
/// The session's types make one item: `itemProviders(for:)` returns one
/// provider with a representation for each matching type, in the session's
/// order, or none. During a drop the provider holds the data, read from the
/// session there and then, since a session may give its data only while the
/// drop is handled; otherwise it reads the session when its data is asked for.
internal final class _PlatformDropSession: _DropSession {
    private let session: any PlatformDragSession
    private let point: CGPoint
    private let isDropping: Bool
    private let platform: any PlatformServices

    @MainActor
    init(_ session: any PlatformDragSession, location: CGPoint, isDropping: Bool, platform: any PlatformServices) {
        self.session = session
        point = location
        self.isDropping = isDropping
        self.platform = platform
        super.init()
    }

    override var location: CGPoint { point }

    override func hasItemsConforming(to contentTypes: [UTType]) -> Bool {
        !matchingTypes(contentTypes).isEmpty
    }

    override func itemProviders(for contentTypes: [UTType]) -> [NSItemProvider] {
        MainActor.assumeIsolated {
            let types = matchingTypes(contentTypes)
            guard !types.isEmpty else { return [] }
            let provider = NSItemProvider()
            for type in types {
                if isDropping {
                    let data = session.data(forType: type)
                    provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { completion in
                        completion(data, data == nil ? _unavailable(type) : nil)
                        return nil
                    }
                } else {
                    let reference = _SessionReference(session, platform: platform)
                    provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { completion in
                        reference.platform.post {
                            let data = reference.session?.data(forType: type)
                            completion(data, data == nil ? _unavailable(type) : nil)
                        }
                        return nil
                    }
                }
            }
            return [provider]
        }
    }

    private func matchingTypes(_ contentTypes: [UTType]) -> [String] {
        MainActor.assumeIsolated {
            session.types.filter { type in
                if let declared = UTType(type) { return contentTypes.contains { declared.conforms(to: $0) } }
                return contentTypes.contains { $0.identifier.caseInsensitiveCompare(type) == .orderedSame }
            }
        }
    }
}

/// A drag that has ended, for the `dropExited` that follows it: it carries nothing.
internal final class _EndedDropSession: _DropSession {
    private let point: CGPoint

    init(location: CGPoint) {
        point = location
        super.init()
    }

    override var location: CGPoint { point }
    override func hasItemsConforming(to contentTypes: [UTType]) -> Bool { false }
    override func itemProviders(for contentTypes: [UTType]) -> [NSItemProvider] { [] }
}

/// A drag session held weakly by a provider's load handler, which reads it
/// on the platform's queue.
private final class _SessionReference: @unchecked Sendable {
    weak var session: (any PlatformDragSession)?
    let platform: any PlatformServices
    init(_ session: any PlatformDragSession, platform: any PlatformServices) {
        self.session = session
        self.platform = platform
    }
}

private func _unavailable(_ type: String) -> NSError {
    NSError(domain: NSItemProvider.errorDomain, code: NSItemProvider.ErrorCode.itemUnavailableError.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "The drag no longer offers data of type \(type)"])
}
