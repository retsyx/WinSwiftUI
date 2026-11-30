// Command buffers: each records into a Direct3D deferred context. `commit()`
// finishes the context into a command list and hands it to the device's
// submission queue, which, in commit order, uploads the buffer ranges the
// commands use, executes the list, presents the drawables registered with
// `present(_:)`, and then marks the buffer completed. Completion handlers run
// after that, in order, on a queue of their own.
//
// "Completed" means executed and presented, not finished by the GPU:
// Direct3D 11 has no cheap notice of the latter. `gpuStartTime` and
// `gpuEndTime` are the times execution began and ended.

import Foundation
import WinSDK
import WinSDK.DirectX.Direct3D11

/// A drawable that the submission queue presents after the commands of the
/// command buffer it was registered with. Not Apple API: the seam between
/// the Metal shim and the layers whose drawables it presents.
public protocol _MTLSubmissionPresentable: AnyObject, Sendable {
    /// Presents the drawable. Called on the device's submission queue.
    func _presentOnSubmissionQueue()
}

/// Runs `body` on the device's submission queue after everything already
/// submitted to it. Not Apple API: for layers that present on their own.
public func _MTLEnqueueOnSubmissionQueue(_ device: any MTLDevice, _ body: @escaping @Sendable () -> Void) {
    ours(device, as: Direct3DDevice.self, "The device").submission.async { _ in body() }
}

final class CommandBuffer: NSObject, MTLCommandBuffer, @unchecked Sendable {
    let queue: CommandQueue
    let owner: Direct3DDevice

    // Recording. Used by one thread at a time, as Metal requires.
    private var recording: ComPtr<ID3D11DeviceContext>?
    private var commandList: ComPtr<ID3D11CommandList>?
    private(set) var uploads = UploadSet()
    private var pooled: [(size: Int, buffer: ComPtr<ID3D11Buffer>)] = []
    private var constants: [ConstantKey: ComPtr<ID3D11Buffer>] = [:]
    private var retained: [AnyObject] = []
    private var presentations: [any _MTLSubmissionPresentable] = []
    private var foreignDrawables: [any MTLDrawable] = []
    private var annotation: ComPtr<ID3DUserDefinedAnnotation>?
    var activeEncoder: RenderCommandEncoder?

    // State, read from any thread.
    private let condition = NSCondition()
    private var currentStatus: MTLCommandBufferStatus = .notEnqueued
    private var currentError: (any Error)?
    private var scheduledHandlers: [MTLCommandBufferHandler] = []
    private var completedHandlers: [MTLCommandBufferHandler] = []
    private var startTime: TimeInterval = 0
    private var endTime: TimeInterval = 0
    private var storedLabel: String?
    private var holdsSlot = true

    private struct ConstantKey: Hashable {
        var buffer: ObjectIdentifier
        var offset: Int
        var size: Int
    }

    init(queue: CommandQueue) {
        self.queue = queue
        owner = queue.owner
        super.init()
    }

    deinit {
        // A buffer dropped without being committed gives its place back.
        if holdsSlot { queue.slots.signal() }
    }

    // MARK: Properties

    var device: any MTLDevice { owner }
    var commandQueue: any MTLCommandQueue { queue }
    var retainedReferences: Bool { true }

    var label: String? {
        get { condition.lock(); defer { condition.unlock() }; return storedLabel }
        set { condition.lock(); storedLabel = newValue; condition.unlock() }
    }

    var status: MTLCommandBufferStatus {
        condition.lock()
        defer { condition.unlock() }
        return currentStatus
    }

    var error: (any Error)? {
        condition.lock()
        defer { condition.unlock() }
        return currentError
    }

    var gpuStartTime: TimeInterval {
        condition.lock()
        defer { condition.unlock() }
        return startTime
    }

    var gpuEndTime: TimeInterval {
        condition.lock()
        defer { condition.unlock() }
        return endTime
    }

    var isCommitted: Bool { status.rawValue >= MTLCommandBufferStatus.committed.rawValue }

    // MARK: Recording

    /// The deferred context commands are recorded into.
    var context: ComPtr<ID3D11DeviceContext> {
        if let recording { return recording }
        precondition(status.rawValue < MTLCommandBufferStatus.committed.rawValue, "encoding into a committed command buffer")
        let made = owner.takeDeferredContext()
        recording = made
        return made
    }

    /// Keeps an object alive until the buffer has completed.
    func retain(_ object: AnyObject) {
        retained.append(object)
    }

    func addUpload(_ upload: BufferUpload) {
        uploads.add(upload)
        retained.append(upload.source)
    }

    /// A constant buffer holding `size` bytes of `buffer` from `offset`, as
    /// they are when the commands run. One per distinct binding.
    func constantBuffer(for buffer: Buffer, offset: Int, size: Int) -> ComPtr<ID3D11Buffer> {
        let key = ConstantKey(buffer: ObjectIdentifier(buffer), offset: offset, size: size)
        if let existing = constants[key] { return existing }
        let rounded = max(16, (size + 15) / 16 * 16)
        let made = owner.constantPool.take(size: rounded)
        pooled.append((rounded, made))
        constants[key] = made
        uploads.add(BufferUpload(destination: made, range: 0..<rounded, source: buffer, sourceBase: offset, wholeBuffer: true))
        retained.append(buffer)
        return made
    }

    // MARK: MTLCommandBuffer

    func enqueue() {
        condition.lock()
        guard currentStatus == .notEnqueued else {
            condition.unlock()
            return
        }
        currentStatus = .enqueued
        condition.unlock()
        queue.enqueue(self)
    }

    func commit() {
        precondition(activeEncoder == nil, "commit() on a command buffer whose encoder has not ended encoding")
        if status == .notEnqueued { enqueue() }
        precondition(status == .enqueued, "commit() on a command buffer that was already committed")
        if let recording {
            commandList = comMake("ID3D11DeviceContext::FinishCommandList") {
                recording.call.FinishCommandList(recording.pointer, false, $0)
            }
            annotation = nil
            owner.returnDeferredContext(recording)
            self.recording = nil
        }
        condition.lock()
        currentStatus = .committed
        condition.unlock()
        queue.flush()
    }

    func addScheduledHandler(_ block: @escaping MTLCommandBufferHandler) {
        condition.lock()
        defer { condition.unlock() }
        precondition(currentStatus.rawValue < MTLCommandBufferStatus.committed.rawValue,
                     "addScheduledHandler after commit()")
        scheduledHandlers.append(block)
    }

    func addCompletedHandler(_ block: @escaping MTLCommandBufferHandler) {
        condition.lock()
        defer { condition.unlock() }
        precondition(currentStatus.rawValue < MTLCommandBufferStatus.committed.rawValue,
                     "addCompletedHandler after commit()")
        completedHandlers.append(block)
    }

    func present(_ drawable: any MTLDrawable) {
        if let presentable = drawable as? any _MTLSubmissionPresentable {
            presentations.append(presentable)
        } else {
            foreignDrawables.append(drawable)
        }
    }

    /// Presents as soon as the commands have run: the time is not honoured.
    func present(_ drawable: any MTLDrawable, atTime presentationTime: TimeInterval) {
        present(drawable)
    }

    func waitUntilScheduled() {
        condition.lock()
        while currentStatus.rawValue < MTLCommandBufferStatus.scheduled.rawValue { condition.wait() }
        condition.unlock()
    }

    func waitUntilCompleted() {
        condition.lock()
        while currentStatus.rawValue < MTLCommandBufferStatus.completed.rawValue { condition.wait() }
        condition.unlock()
    }

    func makeRenderCommandEncoder(descriptor renderPassDescriptor: MTLRenderPassDescriptor) -> (any MTLRenderCommandEncoder)? {
        precondition(activeEncoder == nil, "a new encoder while another has not ended encoding")
        let encoder = RenderCommandEncoder(commandBuffer: self, pass: renderPassDescriptor)
        activeEncoder = encoder
        return encoder
    }

    func pushDebugGroup(_ string: String) {
        annotations()?.begin(string)
    }

    func popDebugGroup() {
        annotations()?.end()
    }

    /// The deferred context's annotation interface, which tools such as PIX
    /// show as debug groups.
    func annotations() -> ComPtr<ID3DUserDefinedAnnotation>? {
        if let annotation { return annotation }
        annotation = context.query(IID_ID3DUserDefinedAnnotation, as: ID3DUserDefinedAnnotation.self)
        return annotation
    }

    // MARK: Execution

    private static func now() -> TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }

    /// Runs the buffer. Called on the submission queue, in commit order.
    func execute(_ immediate: ComPtr<ID3D11DeviceContext>) {
        condition.lock()
        currentStatus = .scheduled
        startTime = Self.now()
        let scheduled = scheduledHandlers
        scheduledHandlers = []
        condition.broadcast()
        condition.unlock()
        for handler in scheduled { handler(self) }

        uploads.perform(immediate)
        if let commandList {
            immediate.call.ExecuteCommandList(immediate.pointer, commandList.pointer, false)
        }
        for drawable in presentations { drawable._presentOnSubmissionQueue() }
        let removed = owner.d3d.call.GetDeviceRemovedReason(owner.d3d.pointer)

        owner.constantPool.giveBack(pooled)
        pooled = []
        constants = [:]
        commandList = nil
        uploads = UploadSet()

        condition.lock()
        endTime = Self.now()
        if removed < 0 {
            currentError = NSError(domain: "MTLCommandBufferErrorDomain", code: 4,
                                   userInfo: [NSLocalizedDescriptionKey: "The Direct3D device was removed (\(Direct3DError(call: "GetDeviceRemovedReason", status: removed)))"])
            currentStatus = .error
        } else {
            currentStatus = .completed
        }
        let completed = completedHandlers
        completedHandlers = []
        holdsSlot = false
        condition.broadcast()
        condition.unlock()
        queue.slots.signal()

        // The resources and drawables are let go here, on the submission
        // queue, so that whatever runs next on it (resizing a swap chain,
        // which needs every reference to its buffers gone) sees them gone.
        retained = []
        presentations = []
        let foreign = foreignDrawables
        foreignDrawables = []
        owner.submission.handlers.async {
            for drawable in foreign { drawable.present() }
            for handler in completed { handler(self) }
        }
    }
}

extension ComPtr where Interface == ID3DUserDefinedAnnotation {
    func begin(_ name: String) {
        Array(name.utf16 + [0]).withUnsafeBufferPointer { _ = call.BeginEvent(pointer, $0.baseAddress) }
    }

    func end() {
        _ = call.EndEvent(pointer)
    }

    func marker(_ name: String) {
        Array(name.utf16 + [0]).withUnsafeBufferPointer { call.SetMarker(pointer, $0.baseAddress) }
    }
}
