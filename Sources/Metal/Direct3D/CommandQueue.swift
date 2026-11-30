// Command queues: they order their command buffers. A command buffer takes
// its place in the order when it is enqueued (by `enqueue()`, or by
// `commit()` if it was not), and goes to the device's submission queue once
// it and every buffer before it have been committed.

import Foundation

final class CommandQueue: NSObject, MTLCommandQueue, @unchecked Sendable {
    let owner: Direct3DDevice
    private let lock = NSLock()
    private var storedLabel: String?
    /// Enqueued command buffers not yet handed to the submission queue.
    private var waiting: [CommandBuffer] = []
    /// Limits the command buffers that exist and have not completed.
    let slots: DispatchSemaphore

    init(device: Direct3DDevice, maxCommandBufferCount: Int) {
        owner = device
        slots = DispatchSemaphore(value: max(1, maxCommandBufferCount))
        super.init()
    }

    var device: any MTLDevice { owner }

    var label: String? {
        get { lock.lock(); defer { lock.unlock() }; return storedLabel }
        set { lock.lock(); storedLabel = newValue; lock.unlock() }
    }

    /// A new command buffer. Waits while the queue's maximum number of
    /// command buffers are outstanding, as Metal does.
    func makeCommandBuffer() -> (any MTLCommandBuffer)? {
        slots.wait()
        return CommandBuffer(queue: self)
    }

    /// Gives `buffer` its place in the order.
    func enqueue(_ buffer: CommandBuffer) {
        lock.lock()
        waiting.append(buffer)
        lock.unlock()
    }

    /// Hands every committed buffer at the head of the order to the
    /// submission queue, in order.
    func flush() {
        lock.lock()
        var ready: [CommandBuffer] = []
        while let first = waiting.first, first.isCommitted {
            ready.append(waiting.removeFirst())
        }
        // Submitted while the lock is held, so that two threads flushing
        // at once cannot reorder them.
        for buffer in ready {
            owner.submission.async { context in buffer.execute(context) }
        }
        lock.unlock()
    }
}
