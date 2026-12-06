// Members that take a block Foundation runs on another thread or queue.
//
// On a Mac they come from Objective-C, where the block is marked sendable, and
// Swift treats every such imported declaration as `@preconcurrency`: Swift 5
// code may pass a block that changes a captured variable, or that calls a
// method of a class which is main-actor through AppKit, with no diagnostic.
// Windows Foundation declares them in Swift with a plain `@Sendable` block, and
// the same code gets warnings ("mutation of captured var in concurrently-
// executing code", "call to main actor-isolated instance method in a
// synchronous nonisolated context"). The standard overlay pins them with
// `@preconcurrency` inside app modules and forwards them here, to
// Foundation's own member.

import Foundation

extension NotificationCenter {
    /// Foundation's `addObserver(forName:object:queue:using:)`.
    public func _wsuAddObserver(
        forName name: NSNotification.Name?, object obj: Any?, queue: OperationQueue?,
        using block: @escaping @Sendable (Notification) -> Void
    ) -> any NSObjectProtocol {
        addObserver(forName: name, object: obj, queue: queue, using: block)
    }
}

extension Thread {
    /// Foundation's `init(block:)`. The second parameter keeps `Thread { ... }`
    /// from matching this initialiser as well.
    public convenience init(_wsuBlock block: @escaping @Sendable () -> Void, _: Void) {
        self.init(block: block)
    }
}
