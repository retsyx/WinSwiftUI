import Dispatch
import ShimSupport

// Run-loop sources.
//
// A source has work to do on a run loop's thread when it is signalled. Whoever
// has the work signals it from any thread (`CFRunLoopSource.signal`), and the
// loops the source was added to run it. In this module that is a local
// `CFMessagePort`.
//
// The main thread's loop is not always Foundation's. In an app it is the
// platform's message loop, which runs what is put on the main dispatch queue;
// in a test or a tool it is `RunLoop.main`, which runs the queue as well, but
// not while it is itself run from a block on that queue. So a signal for the
// main loop goes both ways, onto the queue and into a timer on `RunLoop.main`,
// and whichever comes first runs the source. Another thread's loop is
// Foundation's and gets the timer.

/// Work a run loop does when it is signalled.
public final class CFRunLoopSource: @unchecked Sendable {
    fileprivate let order: CFIndex
    private let lock = NSLock()
    private var work: (() -> Void)?
    private var places: [Place] = []
    private var isSignalled = false

    /// One mode of one loop the source was added to.
    private struct Place {
        let loop: CFRunLoop
        let mode: CFRunLoopMode
        /// Keeps Foundation's loop from ending for want of anything to wait
        /// for: it does not know of the source.
        let anchor: Timer
        /// The timer that carries the signal, until it is delivered.
        var alarm: Timer?
    }

    /// `work` runs on the loop's thread after a signal.
    internal init(order: CFIndex, work: @escaping () -> Void) {
        if order != 0 { unimplemented("a CFRunLoopSource with an order other than 0") }
        self.order = order
        self.work = work
    }

    fileprivate var isValid: Bool { lock.withLock { work != nil } }

    /// Asks the loops the source is on, or will be added to, to run it. Many
    /// signals before it runs are one.
    internal func signal() {
        lock.withLock {
            isSignalled = true
            alert()
        }
    }

    /// Tells every loop of a pending signal. Called with the lock held.
    private func alert() {
        guard isSignalled, work != nil else { return }
        for index in places.indices where places[index].alarm == nil {
            let loop = places[index].loop, mode = places[index].mode
            let alarm = Timer(timeInterval: 0, repeats: false) { [weak self] _ in self?.perform(on: loop, mode) }
            places[index].alarm = alarm
            loop.foundation.add(alarm, forMode: mode.foundation)
            // The platform's loop runs the main queue in every mode it has.
            if loop === CFRunLoopGetMain(), mode == .commonModes || mode == .defaultMode {
                DispatchQueue.main.async { [weak self] in self?.perform(on: loop, mode) }
            }
        }
    }

    /// The signal has reached a loop's thread.
    private func perform(on loop: CFRunLoop, _ mode: CFRunLoopMode) {
        let due: (() -> Void)? = lock.withLock {
            guard isSignalled, places.contains(where: { $0.loop === loop && $0.mode == mode }) else { return nil }
            isSignalled = false
            quiet()
            return work
        }
        due?()
    }

    /// Takes back the timers of a signal. Called with the lock held.
    private func quiet() {
        for index in places.indices {
            places[index].alarm?.invalidate()
            places[index].alarm = nil
        }
    }

    fileprivate func add(to loop: CFRunLoop, _ mode: CFRunLoopMode) {
        lock.withLock {
            guard work != nil, !places.contains(where: { $0.loop === loop && $0.mode == mode }) else { return }
            let anchor = Timer(fire: .distantFuture, interval: 0, repeats: false) { _ in }
            loop.foundation.add(anchor, forMode: mode.foundation)
            places.append(Place(loop: loop, mode: mode, anchor: anchor, alarm: nil))
            alert()
        }
    }

    fileprivate func remove(from loop: CFRunLoop, _ mode: CFRunLoopMode) {
        lock.withLock {
            places.removeAll { place in
                guard place.loop === loop, place.mode == mode else { return false }
                place.anchor.invalidate()
                place.alarm?.invalidate()
                return true
            }
        }
    }

    fileprivate func isOn(_ loop: CFRunLoop, _ mode: CFRunLoopMode) -> Bool {
        lock.withLock { places.contains { $0.loop === loop && $0.mode == mode } }
    }

    internal func invalidate() {
        let dropped: (() -> Void)? = lock.withLock {
            quiet()
            for place in places { place.anchor.invalidate() }
            places = []
            defer { work = nil }
            return work
        }
        // What the work holds goes after the lock has been let go of.
        withExtendedLifetime(dropped) {}
    }
}

extension CFRunLoopMode {
    /// The mode's name in Foundation. The default and the common modes are
    /// named otherwise there.
    internal var foundation: RunLoop.Mode {
        if self == .commonModes { return .common }
        if self == .defaultMode { return .default }
        return RunLoop.Mode(rawValue as String)
    }
}

/// Adds a source to a run loop in a mode.
public func CFRunLoopAddSource(_ rl: CFRunLoop!, _ source: CFRunLoopSource!, _ mode: CFRunLoopMode!) {
    source.add(to: rl, mode)
}

/// Removes a source from a run loop's mode.
public func CFRunLoopRemoveSource(_ rl: CFRunLoop!, _ source: CFRunLoopSource!, _ mode: CFRunLoopMode!) {
    source.remove(from: rl, mode)
}

/// Whether a run loop has the source in a mode.
public func CFRunLoopContainsSource(_ rl: CFRunLoop!, _ source: CFRunLoopSource!, _ mode: CFRunLoopMode!) -> Bool {
    source.isOn(rl, mode)
}

/// Stops a source for good and removes it from its run loops.
public func CFRunLoopSourceInvalidate(_ source: CFRunLoopSource!) {
    source.invalidate()
}

/// Whether a source can still run.
public func CFRunLoopSourceIsValid(_ source: CFRunLoopSource!) -> Bool {
    source.isValid
}

/// A source's position among the sources of its run loop: 0, since each runs
/// when its signal arrives.
public func CFRunLoopSourceGetOrder(_ source: CFRunLoopSource!) -> CFIndex {
    source.order
}
