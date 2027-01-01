// `UndoManager`, which Windows Foundation leaves out.
//
// Operations are closures registered with `registerUndo(withTarget:handler:)`.
// The selector and invocation forms of registration are not declared: they
// need Objective-C message forwarding.
//
// On macOS, with `groupsByEvent` set, the operations registered during one
// pass of the run loop form one group. Here that group is opened by the first
// registration and closed by a run-loop observer (WSUCoreFoundation) before the
// loop waits, or as a pass begins that the app runs itself (RunLoopModes.swift);
// by the main queue when it comes round (the loop of a process that no platform
// runs, such as a test's, does not say when it waits); or by `undo()` if none of
// these has happened yet.

extension NSNotification.Name {
    public static let NSUndoManagerCheckpoint = NSNotification.Name("NSUndoManagerCheckpointNotification")
    public static let NSUndoManagerWillUndoChange = NSNotification.Name("NSUndoManagerWillUndoChangeNotification")
    public static let NSUndoManagerDidUndoChange = NSNotification.Name("NSUndoManagerDidUndoChangeNotification")
    public static let NSUndoManagerWillRedoChange = NSNotification.Name("NSUndoManagerWillRedoChangeNotification")
    public static let NSUndoManagerDidRedoChange = NSNotification.Name("NSUndoManagerDidRedoChangeNotification")
    public static let NSUndoManagerDidOpenUndoGroup = NSNotification.Name("NSUndoManagerDidOpenUndoGroupNotification")
    public static let NSUndoManagerWillCloseUndoGroup = NSNotification.Name("NSUndoManagerWillCloseUndoGroupNotification")
    public static let NSUndoManagerDidCloseUndoGroup = NSNotification.Name("NSUndoManagerDidCloseUndoGroupNotification")
}

/// Records operations that reverse changes, and replays them to undo and redo.
open class UndoManager: NSObject {
    private struct Operation {
        weak var target: AnyObject?
        var perform: () -> Void
    }

    private struct Group {
        var operations: [Operation] = []
        var actionName = ""
    }

    private var undoStack: [Group] = []
    private var redoStack: [Group] = []
    /// Open groups, outermost first.
    private var open: [Group] = []
    private var implicitGroupIsOpen = false
    private var disabledCount = 0
    private var eventObserver: CFRunLoopObserver?

    public override init() {
        super.init()
    }

    deinit {
        if let eventObserver { CFRunLoopObserverInvalidate(eventObserver) }
    }

    // MARK: Registering

    /// Records a closure that undoes the change being made. The target is not retained.
    open func registerUndo<TargetType: AnyObject>(withTarget target: TargetType, handler: @escaping (TargetType) -> Void) {
        guard isUndoRegistrationEnabled else { return }
        if open.isEmpty {
            precondition(groupsByEvent, "registerUndo(withTarget:handler:) needs an open undo group when groupsByEvent is false")
            beginUndoGrouping()
            implicitGroupIsOpen = true
            scheduleEndOfEventGroup()
        }
        open[open.count - 1].operations.append(Operation(target: target) { [weak target] in
            if let target { handler(target) }
        })
        if !isUndoing, !isRedoing { redoStack.removeAll() }
    }

    /// Whether registrations are recorded.
    open var isUndoRegistrationEnabled: Bool { disabledCount == 0 }

    open func disableUndoRegistration() {
        disabledCount += 1
    }

    open func enableUndoRegistration() {
        precondition(disabledCount > 0, "enableUndoRegistration() without a matching disableUndoRegistration()")
        disabledCount -= 1
    }

    // MARK: Grouping

    /// Whether the operations registered during one run-loop pass form one group.
    open var groupsByEvent = true

    /// The most groups kept on each stack; zero means no limit.
    open var levelsOfUndo = 0 {
        didSet { trim() }
    }

    /// The number of open groups.
    open var groupingLevel: Int { open.count }

    open func beginUndoGrouping() {
        NotificationCenter.default.post(name: .NSUndoManagerCheckpoint, object: self)
        open.append(Group())
        NotificationCenter.default.post(name: .NSUndoManagerDidOpenUndoGroup, object: self)
    }

    open func endUndoGrouping() {
        precondition(!open.isEmpty, "endUndoGrouping() without a matching beginUndoGrouping()")
        NotificationCenter.default.post(name: .NSUndoManagerCheckpoint, object: self)
        NotificationCenter.default.post(name: .NSUndoManagerWillCloseUndoGroup, object: self)
        let group = open.removeLast()
        if open.isEmpty {
            implicitGroupIsOpen = false
            if !group.operations.isEmpty {
                if isUndoing { redoStack.append(group) } else { undoStack.append(group) }
                trim()
            }
        } else {
            // A nested group's operations are undone as part of its parent.
            open[open.count - 1].operations.append(Operation(target: self) { [operations = group.operations] in
                for operation in operations.reversed() where operation.target != nil { operation.perform() }
            })
        }
        NotificationCenter.default.post(name: .NSUndoManagerDidCloseUndoGroup, object: self)
    }

    /// Counts the groups opened for an event, so that what was to close one
    /// does not close a later one.
    private var eventGroups = 0

    private func scheduleEndOfEventGroup() {
        eventGroups += 1
        if Thread.isMainThread {
            nonisolated(unsafe) weak let manager = self
            let group = eventGroups
            DispatchQueue.main.async {
                if let manager, manager.eventGroups == group { manager.closeImplicitGroup() }
            }
        }
        guard eventObserver == nil else { return }
        // A pass that only polls does not wait.
        let activities: CFRunLoopActivity = [.beforeTimers, .beforeWaiting]
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { [weak self] _, _ in
            self?.closeImplicitGroup()
        }
        CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, .commonModes)
        eventObserver = observer
    }

    private func closeImplicitGroup() {
        if implicitGroupIsOpen, open.count == 1 { endUndoGrouping() }
    }

    private func trim() {
        guard levelsOfUndo > 0 else { return }
        if undoStack.count > levelsOfUndo { undoStack.removeFirst(undoStack.count - levelsOfUndo) }
        if redoStack.count > levelsOfUndo { redoStack.removeFirst(redoStack.count - levelsOfUndo) }
    }

    // MARK: Undoing and redoing

    open private(set) var isUndoing = false
    open private(set) var isRedoing = false

    open var canUndo: Bool { !undoStack.isEmpty || open.contains { !$0.operations.isEmpty } }
    open var canRedo: Bool { !redoStack.isEmpty }

    /// Closes the event's group if it is the only open one, then undoes the last group.
    open func undo() {
        closeImplicitGroup()
        precondition(open.isEmpty, "undo() was called with an undo group still open")
        undoNestedGroup()
    }

    /// Undoes the last group, registering what it does as one redo group.
    open func undoNestedGroup() {
        guard let group = undoStack.popLast() else { return }
        NotificationCenter.default.post(name: .NSUndoManagerWillUndoChange, object: self)
        isUndoing = true
        replay(group)
        isUndoing = false
        NotificationCenter.default.post(name: .NSUndoManagerDidUndoChange, object: self)
    }

    /// Redoes the last undone group, registering what it does as one undo group.
    open func redo() {
        closeImplicitGroup()
        guard let group = redoStack.popLast() else { return }
        NotificationCenter.default.post(name: .NSUndoManagerWillRedoChange, object: self)
        isRedoing = true
        replay(group)
        isRedoing = false
        NotificationCenter.default.post(name: .NSUndoManagerDidRedoChange, object: self)
    }

    private func replay(_ group: Group) {
        beginUndoGrouping()
        open[open.count - 1].actionName = group.actionName
        for operation in group.operations.reversed() where operation.target != nil { operation.perform() }
        endUndoGrouping()
    }

    // MARK: Clearing

    /// Forgets every recorded operation and re-enables registration.
    open func removeAllActions() {
        undoStack.removeAll()
        redoStack.removeAll()
        open.removeAll()
        implicitGroupIsOpen = false
        disabledCount = 0
    }

    /// Forgets the operations recorded for one target.
    open func removeAllActions(withTarget target: Any) {
        let object = target as AnyObject
        func strip(_ groups: inout [Group]) {
            for index in groups.indices { groups[index].operations.removeAll { $0.target === object } }
        }
        strip(&undoStack)
        strip(&redoStack)
        strip(&open)
        undoStack.removeAll { $0.operations.isEmpty }
        redoStack.removeAll { $0.operations.isEmpty }
    }

    // MARK: Action names

    /// Names the operation being registered, for the Undo and Redo menu items.
    open func setActionName(_ actionName: String) {
        if !open.isEmpty {
            open[0].actionName = actionName
        } else if !undoStack.isEmpty {
            undoStack[undoStack.count - 1].actionName = actionName
        }
    }

    open var undoActionName: String { open.first?.actionName ?? undoStack.last?.actionName ?? "" }
    open var redoActionName: String { redoStack.last?.actionName ?? "" }

    open var undoMenuItemTitle: String { undoMenuTitle(forUndoActionName: undoActionName) }
    open var redoMenuItemTitle: String { redoMenuTitle(forUndoActionName: redoActionName) }

    open func undoMenuTitle(forUndoActionName actionName: String) -> String {
        actionName.isEmpty ? "Undo" : "Undo \(actionName)"
    }

    open func redoMenuTitle(forUndoActionName actionName: String) -> String {
        actionName.isEmpty ? "Redo" : "Redo \(actionName)"
    }
}
