// The device's submission queue: one serial queue that owns the Direct3D 11
// immediate context. Command lists execute here in commit order, and so does
// everything else that needs the immediate context: texture uploads and
// read-backs, presenting, resizing a swap chain. Nothing else touches the
// immediate context, so no other lock is needed for it.

import Dispatch
import Foundation
import WinSDK
import WinSDK.DirectX.Direct3D11

final class SubmissionQueue: @unchecked Sendable {
    private let queue: DispatchQueue
    private let key = DispatchSpecificKey<ObjectIdentifier>()
    /// The immediate context. Use only inside `sync` or `async`.
    private let context: ComPtr<ID3D11DeviceContext>

    /// Completion handlers run here, in the order their command buffers
    /// completed, so that a handler may wait on the submission queue.
    let handlers = DispatchQueue(label: "WSUMetal completion handlers")

    init(context: ComPtr<ID3D11DeviceContext>) {
        self.context = context
        queue = DispatchQueue(label: "WSUMetal submission", qos: .userInteractive)
        queue.setSpecific(key: key, value: ObjectIdentifier(self))
    }

    /// Whether the caller is running on this queue.
    var isCurrent: Bool { DispatchQueue.getSpecific(key: key) == ObjectIdentifier(self) }

    /// Runs `body` with the immediate context after everything submitted so
    /// far, and waits for it. Runs at once when called on the queue itself.
    func sync<T>(_ body: (ComPtr<ID3D11DeviceContext>) throws -> T) rethrows -> T {
        if isCurrent { return try body(context) }
        return try queue.sync { try body(context) }
    }

    /// Runs `body` with the immediate context after everything submitted so far.
    func async(_ body: @escaping @Sendable (ComPtr<ID3D11DeviceContext>) -> Void) {
        let context = context
        queue.async { body(context) }
    }
}
