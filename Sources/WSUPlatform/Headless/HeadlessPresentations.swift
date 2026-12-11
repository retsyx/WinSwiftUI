import Foundation

// MARK: Clipboard

/// An in-memory clipboard.
///
/// Items of the types "org.nspasteboard.TransientType" and
/// "org.nspasteboard.ConcealedType" are markers, as the header says: they
/// are kept in `items` (a test can see the contents were marked) but are not
/// among the types, and carry no data.
@MainActor
public final class HeadlessClipboard: PlatformClipboard {
    public private(set) var items: [DataItem] = []
    public private(set) var changeCount: UInt64 = 0

    /// The nspasteboard.org types that mark contents to keep out of
    /// clipboard history; not listed among the types.
    public static let markerTypes: Set<String> = ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"]

    init() {}

    public func set(_ items: [DataItem]) {
        self.items = items
        changeCount += 1
    }

    /// The types on the clipboard, without repeats, in order, without the markers.
    public var types: [String] {
        var seen: [String] = []
        for item in items where !seen.contains(item.type) && !Self.markerTypes.contains(item.type) {
            seen.append(item.type)
        }
        return seen
    }

    /// Whether a marker type was among the items set.
    public func isMarked(_ markerType: String) -> Bool {
        items.contains { $0.type == markerType }
    }

    public func hasType(_ type: String) -> Bool {
        !Self.markerTypes.contains(type) && items.contains { $0.type == type }
    }

    /// The first item of the type; nil for a marker.
    public func data(forType type: String) -> Data? {
        guard !Self.markerTypes.contains(type) else { return nil }
        return items.first { $0.type == type }?.data
    }

    /// The "public.utf8-plain-text" item as a string.
    public var string: String? {
        data(forType: "public.utf8-plain-text").map { String(decoding: $0, as: UTF8.self) }
    }

    /// Replaces the contents with one "public.utf8-plain-text" item.
    public func setString(_ string: String) {
        set([DataItem(type: "public.utf8-plain-text", data: Data(string.utf8))])
    }
}

// MARK: Alerts and file dialogs

/// An alert as it was presented. A non-modal one waits for the test to
/// answer it with `respond` or `userPressesKey`, or for the app to dismiss
/// it (`dismiss(button:)`, which calls the completion at once).
@MainActor
public final class HeadlessAlertPresentation: PlatformAlertSession {
    public let alert: PlatformAlert
    public let window: (any PlatformWindow)?
    /// Shown by `runModalAlert` and answered from the queue.
    public let isModal: Bool
    public internal(set) var result: AlertResult?
    public var isAnswered: Bool { result != nil }
    /// The app closed it with `dismiss(button:)`.
    public private(set) var wasDismissedByApp = false
    private let completion: (@MainActor (AlertResult) -> Void)?

    init(alert: PlatformAlert, window: (any PlatformWindow)?, isModal: Bool,
         completion: (@MainActor (AlertResult) -> Void)?) {
        self.alert = alert
        self.window = window
        self.isModal = isModal
        self.completion = completion
    }

    /// The app closes the alert: the completion gets `button` (-1 for none)
    /// and the suppression check box's starting state. Does nothing once
    /// the alert is answered.
    public func dismiss(button: Int) {
        guard result == nil else { return }
        wasDismissedByApp = true
        finish(AlertResult(button: button, isSuppressed: alert.isSuppressionChecked))
    }

    private func finish(_ answer: AlertResult) {
        result = answer
        completion?(answer)
    }

    /// The user chooses the button at `button` and closes the alert. A
    /// disabled button cannot be chosen.
    public func respond(button: Int, suppressed: Bool = false) {
        precondition(!isModal, "HeadlessAlertPresentation.respond: a modal alert is answered from the queue")
        precondition(result == nil, "HeadlessAlertPresentation.respond: the alert \"\(alert.title)\" was already answered")
        precondition(alert.buttons.indices.contains(button),
                     "HeadlessAlertPresentation.respond: the alert \"\(alert.title)\" has no button \(button)")
        precondition(alert.buttons[button].isEnabled,
                     "HeadlessAlertPresentation.respond: the button \"\(alert.buttons[button].title)\" is disabled")
        finish(AlertResult(button: button, isSuppressed: suppressed))
    }

    /// The user presses a key while the alert is up: the enabled button
    /// whose shortcut it is, or else Enter for the first default button and
    /// Escape for the first cancel button, if enabled, is chosen, with the
    /// suppression check box at its starting state. Returns whether a button
    /// was chosen.
    @discardableResult
    public func userPressesKey(_ virtualKey: UInt32, modifiers: Modifiers = []) -> Bool {
        precondition(!isModal, "HeadlessAlertPresentation.userPressesKey: a modal alert is answered from the queue")
        guard result == nil else { return false }
        let pressed = KeyShortcut(virtualKey: virtualKey, modifiers: modifiers.subtracting(.capsLock))
        var index = alert.buttons.firstIndex { $0.shortcut == pressed }
        if index == nil, pressed.modifiers.isEmpty {
            if virtualKey == VirtualKey.enter { index = alert.buttons.firstIndex { $0.role == .default } }
            if virtualKey == VirtualKey.escape { index = alert.buttons.firstIndex { $0.role == .cancel } }
        }
        guard let index, alert.buttons[index].isEnabled else { return false }
        finish(AlertResult(button: index, isSuppressed: alert.isSuppressionChecked))
        return true
    }

    /// The user chooses the button with the title.
    public func respond(buttonTitled title: String, suppressed: Bool = false) {
        guard let index = alert.buttons.firstIndex(where: { $0.title == title }) else {
            preconditionFailure("HeadlessAlertPresentation.respond: the alert \"\(alert.title)\" has no button \"\(title)\"")
        }
        respond(button: index, suppressed: suppressed)
    }
}

/// A file dialog as it was presented, with the queued response it got.
@MainActor
public final class HeadlessFileDialogPresentation {
    public let options: FileDialogOptions
    public let parent: (any PlatformWindow)?
    /// Nil when the dialog was cancelled.
    public internal(set) var result: FileDialogResult?

    init(options: FileDialogOptions, parent: (any PlatformWindow)?) {
        self.options = options
        self.parent = parent
    }
}

// MARK: Sheets and popovers

/// A sheet shown over a window. It sits at the top of the content area,
/// centred across it.
@MainActor
public final class HeadlessSheetPresentation {
    public unowned let window: HeadlessWindow
    public let content: HeadlessElement
    public internal(set) var size: CGSize
    /// Every size it had, starting with the first.
    public internal(set) var sizes: [CGSize]
    public internal(set) var isShown = true

    init(window: HeadlessWindow, content: HeadlessElement, size: CGSize) {
        self.window = window
        self.content = content
        self.size = size
        sizes = [size]
    }

    /// The sheet's area in the window's content coordinates.
    public var frameInWindow: CGRect {
        CGRect(x: (Double(window.contentSize.width) - Double(size.width)) / 2, y: 0,
               width: size.width, height: size.height)
    }
}

/// A popover as it was presented. It sits against the preferred edge of
/// the anchor rectangle, centred along it, with no arrow, margin or flipping:
/// below it for `.bottom`, above for `.top`, left of it for `.leading`,
/// right of it for `.trailing`; then it moves inside the window's content
/// area if it would leave it (to its top-left when it is larger). Pressing
/// outside it, an unhandled Escape, `userDismisses()`, or its window being
/// deactivated, hidden, minimized or closed dismisses it.
@MainActor
public final class HeadlessPopoverPresentation {
    public let content: HeadlessElement
    public let anchor: HeadlessElement
    public let anchorRect: CGRect
    public let preferredEdge: PopoverEdge
    /// The window it was shown in: the anchor's.
    public private(set) weak var window: HeadlessWindow?
    public internal(set) var size: CGSize
    /// Every size it had, starting with the first.
    public internal(set) var sizes: [CGSize]
    public internal(set) var isShown = true
    let dismissed: @MainActor () -> Void

    init(content: HeadlessElement, size: CGSize, anchor: HeadlessElement, anchorRect: CGRect,
         preferredEdge: PopoverEdge, window: HeadlessWindow, dismissed: @escaping @MainActor () -> Void) {
        self.content = content
        self.size = size
        sizes = [size]
        self.anchor = anchor
        self.anchorRect = anchorRect
        self.preferredEdge = preferredEdge
        self.window = window
        self.dismissed = dismissed
    }

    /// The popover's area in its window's content coordinates.
    public var frameInWindow: CGRect {
        let corners = [CGPoint(x: anchorRect.minX, y: anchorRect.minY), CGPoint(x: anchorRect.maxX, y: anchorRect.minY),
                       CGPoint(x: anchorRect.minX, y: anchorRect.maxY), CGPoint(x: anchorRect.maxX, y: anchorRect.maxY)]
            .map(anchor.convertToWindow)
        let minX = corners.map(\.x).min() ?? 0, maxX = corners.map(\.x).max() ?? 0
        let minY = corners.map(\.y).min() ?? 0, maxY = corners.map(\.y).max() ?? 0
        let w = size.width, h = size.height
        var frame: CGRect
        switch preferredEdge {
        case .bottom: frame = CGRect(x: (minX + maxX) / 2 - w / 2, y: maxY, width: w, height: h)
        case .top: frame = CGRect(x: (minX + maxX) / 2 - w / 2, y: minY - h, width: w, height: h)
        case .leading: frame = CGRect(x: minX - w, y: (minY + maxY) / 2 - h / 2, width: w, height: h)
        case .trailing: frame = CGRect(x: maxX, y: (minY + maxY) / 2 - h / 2, width: w, height: h)
        }
        if let content = window?.contentSize {
            frame.origin.x = max(0, min(frame.origin.x, content.width - w))
            frame.origin.y = max(0, min(frame.origin.y, content.height - h))
        }
        return frame
    }

    /// Light dismissal: the user clicks elsewhere. Calls `dismissed`.
    public func userDismisses() {
        anchor.platform.dismiss(self)
    }
}

// MARK: Colour panel

/// The shared colour panel.
@MainActor
public final class HeadlessColorPanel {
    public private(set) var isVisible = false
    public private(set) var color = PlatformColor.white
    public private(set) var supportsAlpha = false
    /// How many times it was shown.
    public private(set) var showCount = 0
    private var changed: (@MainActor (PlatformColor) -> Void)?

    init() {}

    func show(initial: PlatformColor, supportsAlpha: Bool, changed: @escaping @MainActor (PlatformColor) -> Void) {
        isVisible = true
        color = initial
        self.supportsAlpha = supportsAlpha
        self.changed = changed
        showCount += 1
    }

    func hide() {
        isVisible = false
    }

    /// The user picks a colour: it is recorded and passed to the handler the
    /// panel was last shown with.
    public func userChooses(_ newColor: PlatformColor) {
        precondition(isVisible, "HeadlessColorPanel.userChooses: the colour panel is not shown")
        color = newColor
        changed?(newColor)
    }
}

// MARK: Drag and drop

/// A drag in progress, started by an element's `beginDrag` or by a test
/// (`HeadlessWindow.userBeginsDrag`). The test moves it, drops it or
/// cancels it; the window's pointer moves and releases do the same.
///
/// At each position the drop target is found by the window's hit testing
/// among elements with drop handlers. A new target gets `entered`, the old
/// one `exited`; the same target gets `updated` (keeping the last operation
/// when it has no `updated` handler). The operation is what the target
/// returned, intersected with the allowed operations. Dropping on a target
/// with a non-empty operation calls `dropped` with it; otherwise the target
/// is exited. Then every element entered during the drag gets `ended`, in the
/// order first entered, and the source's completion gets the operation
/// performed: the drop's operation if `dropped` returned true, else none.
/// `dropOutside` drops it on another application instead, which is when its
/// file promises are written.
@MainActor
public final class HeadlessDragSession: PlatformDragSession {
    public unowned let platform: HeadlessPlatform
    public let items: [DataItem]
    public let promises: [FilePromise]
    public let allowed: DragOperations
    public let preview: (any PlatformImage)?
    /// The element that began the drag, if one did.
    public private(set) weak var source: HeadlessElement?
    private let completion: (@MainActor (DragOperations) -> Void)?

    public private(set) var window: HeadlessWindow
    /// In the window's content coordinates.
    public private(set) var location: CGPoint
    public private(set) var target: HeadlessElement?
    public private(set) var operation: DragOperations = []
    /// Elements entered so far, in the order first entered.
    public private(set) var visited: [HeadlessElement] = []
    /// The operation performed, once the drag is over.
    public private(set) var result: DragOperations?
    public var isFinished: Bool { result != nil }
    private var hasMoved = false
    /// The folder of the drag's own where its promises are written, once
    /// another application has taken the drop. It is removed once the
    /// target has the files.
    public private(set) var promiseFolder: URL?
    /// Where each promise was asked to be written, in order.
    public private(set) var promiseURLs: [URL] = []
    /// Another application took the drop and the promises are being written.
    public private(set) var isWritingPromises = false

    init(platform: HeadlessPlatform, items: [DataItem], promises: [FilePromise] = [], allowed: DragOperations,
         preview: (any PlatformImage)?, source: HeadlessElement?, completion: (@MainActor (DragOperations) -> Void)?,
         window: HeadlessWindow, location: CGPoint) {
        self.platform = platform
        self.items = items
        self.promises = promises
        self.allowed = allowed
        self.preview = preview
        self.source = source
        self.completion = completion
        self.window = window
        self.location = location
    }

    public var types: [String] {
        var seen: [String] = []
        for item in items where !seen.contains(item.type) { seen.append(item.type) }
        return seen
    }

    /// The first item of the type. Always available.
    public func data(forType type: String) -> Data? {
        items.first { $0.type == type }?.data
    }

    /// Moves the drag to a point in `window` (by default, the drag's window)
    /// and returns the target's operation.
    @discardableResult
    public func move(to point: CGPoint, in window: HeadlessWindow? = nil) -> DragOperations {
        precondition(!isFinished && !isWritingPromises, "HeadlessDragSession.move: the drag is over")
        hasMoved = true
        if let window, window !== self.window {
            if let target { target.dropHandlers?.exited?(self) }
            target = nil
            operation = []
            self.window = window
        }
        location = point
        self.window.movePointer(to: point)
        let next = self.window.dropTarget(at: point)
        if next !== target {
            if let target { target.dropHandlers?.exited?(self) }
            target = next
            operation = []
            if let next {
                if !visited.contains(where: { $0 === next }) { visited.append(next) }
                let local = next.convertFromWindow(point) ?? .zero
                operation = (next.dropHandlers?.entered?(self, local, allowed) ?? []).intersection(allowed)
            }
        } else if let target, let updated = target.dropHandlers?.updated {
            operation = updated(self, target.convertFromWindow(point) ?? .zero, allowed).intersection(allowed)
        }
        return operation
    }

    /// Drops the drag, after moving it to `point` if one is given (or to its
    /// start, if it never moved). Returns the operation performed.
    @discardableResult
    public func drop(at point: CGPoint? = nil, in window: HeadlessWindow? = nil) -> DragOperations {
        precondition(!isFinished && !isWritingPromises, "HeadlessDragSession.drop: the drag is over")
        if let point {
            move(to: point, in: window)
        } else if !hasMoved {
            move(to: location)
        }
        var performed: DragOperations = []
        if let target {
            if !operation.isEmpty, let dropped = target.dropHandlers?.dropped {
                let accepted = dropped(self, target.convertFromWindow(location) ?? .zero, operation)
                performed = accepted ? operation : []
            } else {
                target.dropHandlers?.exited?(self)
            }
        }
        finish(performed)
        return performed
    }

    /// Ends the drag without a drop: the target is exited. While promises
    /// are being written for another application, the drop is called off:
    /// nothing is given to it, and the folder goes once the writers complete.
    public func cancel() {
        precondition(!isFinished, "HeadlessDragSession.cancel: the drag is over")
        if let target { target.dropHandlers?.exited?(self) }
        finish([])
    }

    /// The drag leaves the application's windows and another application
    /// takes the drop with `operation`, which the drag must allow: the
    /// promises are written, as `FilePromise` says, each in a folder of its
    /// own in `promiseFolder`. Once every writer has completed, what was
    /// written is moved (for a move) or copied into `destination`, as File
    /// Explorer does with files dropped on a folder, the folder of the
    /// drag's own is removed, and the drag ends with `operation`, or with
    /// none when nothing was written. That is on a later turn of the main
    /// queue; without promises, the drag ends at once with `operation`.
    public func dropOutside(into destination: URL, operation: DragOperations = .copy) {
        precondition(!isFinished && !isWritingPromises, "HeadlessDragSession.dropOutside: the drag is over")
        precondition(!operation.isEmpty && allowed.isSuperset(of: operation),
                     "HeadlessDragSession.dropOutside: the drag does not allow \(operation)")
        if let target { target.dropHandlers?.exited?(self) }
        target = nil
        self.operation = []
        guard !promises.isEmpty else { return finish(operation) }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(
            "WSUPromisedFiles-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
        promiseFolder = folder
        isWritingPromises = true
        let progress = PromiseProgress(count: promises.count)
        for (index, promise) in promises.enumerated() {
            let own = folder.appendingPathComponent(String(index), isDirectory: true)
            try? manager.createDirectory(at: own, withIntermediateDirectories: true)
            let url = own.appendingPathComponent(promise.name)
            promiseURLs.append(url)
            promise.write(url) { [platform] error in
                guard progress.complete(index, written: error == nil) else { return }
                platform.post { self.promisesWritten(progress, into: destination, operation: operation) }
            }
        }
    }

    /// Every writer has completed: the target takes what was written.
    private func promisesWritten(_ progress: PromiseProgress, into destination: URL, operation: DragOperations) {
        isWritingPromises = false
        let manager = FileManager.default
        var performed: DragOperations = []
        if !isFinished {
            for (index, url) in promiseURLs.enumerated() where progress.written(index) {
                let target = destination.appendingPathComponent(url.lastPathComponent)
                do {
                    if operation == .move { try manager.moveItem(at: url, to: target) } else { try manager.copyItem(at: url, to: target) }
                    performed = operation
                } catch {}
            }
        }
        if let promiseFolder { try? manager.removeItem(at: promiseFolder) }
        if !isFinished { finish(performed) }
    }

    private func finish(_ performed: DragOperations) {
        result = performed
        target = nil
        if platform.activeDrag === self { platform.activeDrag = nil }
        platform.currentPointerButtons = []
        for element in visited { element.dropHandlers?.ended?() }
        completion?(performed)
        if window.isVisible && !window.isClosed { window.endCapture() }
    }
}

/// Which of a drag's promises have completed, and which were written. The
/// writers complete on any thread.
private final class PromiseProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var completed: [Bool]
    private var results: [Bool]

    init(count: Int) {
        completed = Array(repeating: false, count: count)
        results = Array(repeating: false, count: count)
    }

    /// Records a writer's first completion. True when it was the last one
    /// outstanding.
    func complete(_ index: Int, written: Bool) -> Bool {
        lock.withLock {
            guard !completed[index] else { return false }
            completed[index] = true
            results[index] = written
            return !completed.contains(false)
        }
    }

    func written(_ index: Int) -> Bool { lock.withLock { results[index] } }
}
