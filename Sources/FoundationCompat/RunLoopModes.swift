// AppKit's event-tracking and modal-panel run-loop modes on Windows
// Foundation: Docs/mac-file-semantics.md, "Run-loop modes".
//
// On a Mac AppKit makes `.eventTracking` and `.modalPanel` common modes of
// the main run loop, so a timer or a block added for `.common` runs while the
// loop runs in either: AppKit runs it in `.eventTracking` while the user
// drags, and Mac code that drives a drag itself does the same. Windows
// Foundation keeps its Core Foundation private, and a mode cannot be made
// common (Docs/reports/3.18A-appkit-groundwork.md, item 5): running the loop
// in `.eventTracking` runs only what was added for that mode by name, and
// returns at once when nothing was.
//
// So, by the lead's ruling, the two modes are the default mode in app
// modules: the standard overlay pins the `RunLoop` members that take a mode
// to the functions here, which give the default mode where either is named.
// - `run(mode:before:)`, `acceptInput(forMode:before:)` and
//   `limitDate(forMode:)` run the default mode, so what was added for
//   `.common`, or for `.default`, runs.
// - `add(_:forMode:)` and `perform(inModes:block:)` add for the default mode
//   what is added for either, so it runs when the loop runs "in" that mode.
// - `currentMode`, inside such a run, is the mode that was asked for, as on a
//   Mac; it is `.default` inside a run of the default mode nested in it.
//
// What Mac code can notice: what was added for the default mode alone (a
// `Timer.scheduledTimer`, a delayed `perform`) fires during tracking and in a
// modal panel too, where on a Mac it waits until tracking ends; and what was
// added for `.eventTracking` alone fires in the default mode too. A run made
// by code outside app modules (the general layer's own) runs the mode as
// named, and inside one `currentMode` is Foundation's.
//
// Foundation's loop tells no observer of its stages (WSUCoreFoundation keeps
// them), so a run made here does: that a pass begins and that it is over. It
// cannot tell when the loop waits.

extension RunLoop.Mode {
    /// The mode the loop runs for this one: the default mode for AppKit's
    /// event-tracking and modal-panel modes, else the mode itself. Not Apple API.
    public var _wsuRunnable: RunLoop.Mode {
        switch rawValue {
        case "NSEventTrackingRunLoopMode", "NSModalPanelRunLoopMode": return .default
        default: return self
        }
    }
}

extension RunLoop {
    // Each of these is Foundation's member of the same name without `_wsu`,
    // with the two modes run as the default mode. Not Apple API: the
    // standard overlay pins each to the one here.

    public func _wsuRun(mode: RunLoop.Mode, before limitDate: Date) -> Bool {
        AskedModes.push(mode, on: self)
        defer { AskedModes.pop(on: self) }
        return Self.tellingObservers(of: mode) { run(mode: mode._wsuRunnable, before: limitDate) }
    }

    /// Windows Foundation takes the mode's name here; Apple's takes the mode.
    public func _wsuAcceptInput(forMode mode: RunLoop.Mode, before limitDate: Date) {
        AskedModes.push(mode, on: self)
        defer { AskedModes.pop(on: self) }
        Self.tellingObservers(of: mode) { acceptInput(forMode: mode._wsuRunnable.rawValue, before: limitDate) }
    }

    /// Reports the stages of a pass of the calling thread's loop around `pass`.
    private static func tellingObservers<Result>(of mode: RunLoop.Mode, _ pass: () -> Result) -> Result {
        let loop = CFRunLoopGetCurrent()!, mode = CFRunLoopMode(mode.rawValue as CFString)
        for stage in [CFRunLoopActivity.entry, .beforeTimers, .beforeSources] { loop._notifyObservers(stage, in: mode) }
        defer { loop._notifyObservers(.exit, in: mode) }
        return pass()
    }

    public func _wsuLimitDate(forMode mode: RunLoop.Mode) -> Date? {
        AskedModes.push(mode, on: self)
        defer { AskedModes.pop(on: self) }
        return limitDate(forMode: mode._wsuRunnable)
    }

    public func _wsuAdd(_ timer: Timer, forMode mode: RunLoop.Mode) {
        add(timer, forMode: mode._wsuRunnable)
    }

    public func _wsuPerform(inModes modes: [RunLoop.Mode], block: @escaping @Sendable () -> Void) {
        var runnable: [RunLoop.Mode] = []
        for mode in modes where !runnable.contains(mode._wsuRunnable) { runnable.append(mode._wsuRunnable) }
        perform(inModes: runnable, block: block)
    }

    /// The mode the loop is running in: the one that was asked for, when the
    /// run in progress is one of the functions above.
    public var _wsuCurrentMode: RunLoop.Mode? {
        guard let running = currentMode else { return nil }
        if let asked = AskedModes.innermost(on: self), asked._wsuRunnable == running { return asked }
        return running
    }
}

/// The modes asked for by the runs in progress, innermost last, for each run
/// loop. A run loop runs on its own thread, and `RunLoop.current` and
/// `RunLoop.main` give the same object each time, so the object identifies it.
private enum AskedModes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stacks: [ObjectIdentifier: [RunLoop.Mode]] = [:]

    static func push(_ mode: RunLoop.Mode, on loop: RunLoop) {
        lock.withLock { stacks[ObjectIdentifier(loop), default: []].append(mode) }
    }

    static func pop(on loop: RunLoop) {
        lock.withLock {
            let key = ObjectIdentifier(loop)
            stacks[key]?.removeLast()
            if stacks[key]?.isEmpty == true { stacks[key] = nil }
        }
    }

    static func innermost(on loop: RunLoop) -> RunLoop.Mode? {
        lock.withLock { stacks[ObjectIdentifier(loop)]?.last }
    }
}
