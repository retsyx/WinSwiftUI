import Foundation
import XCTest
@testable import WSUMetal

/// Command buffers: order, status, handlers, waiting, threads.
final class CommandBufferTests: MetalTestCase {
    private lazy var flat = library(flatShaders)

    /// A thread-safe log of events.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func add(_ entry: String) { lock.lock(); entries.append(entry); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return entries }
    }

    /// A command buffer that clears `target` to `value` in its red channel.
    private func clearing(_ target: any MTLTexture, to value: Double, queue: (any MTLCommandQueue)? = nil) -> any MTLCommandBuffer {
        let commandBuffer = (queue ?? self.queue).makeCommandBuffer()!
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(target, clear: MTLClearColor(red: value, green: 0, blue: 0, alpha: 1)))!
        encoder.endEncoding()
        return commandBuffer
    }

    func testStatusAndProperties() {
        let commandBuffer = queue.makeCommandBuffer()!
        XCTAssertEqual(commandBuffer.status, .notEnqueued)
        XCTAssertTrue(commandBuffer.commandQueue === queue)
        XCTAssertTrue(commandBuffer.device === device)
        XCTAssertTrue(commandBuffer.retainedReferences)
        commandBuffer.label = "frame"
        XCTAssertEqual(commandBuffer.label, "frame")
        commandBuffer.enqueue()
        XCTAssertEqual(commandBuffer.status, .enqueued)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(commandBuffer.status, .completed)
        XCTAssertNil(commandBuffer.error)
        XCTAssertGreaterThan(commandBuffer.gpuStartTime, 0)
        XCTAssertGreaterThanOrEqual(commandBuffer.gpuEndTime, commandBuffer.gpuStartTime)
        commandBuffer.waitUntilScheduled()
    }

    func testCompletionHandlersRunOnceInCommitOrder() {
        let log = Log()
        let target = makeTexture(.r32Float, 1, 1)
        var buffers: [any MTLCommandBuffer] = []
        let done = expectation(description: "all handlers")
        done.expectedFulfillmentCount = 20
        for index in 0..<20 {
            let commandBuffer = clearing(target, to: Double(index))
            commandBuffer.addScheduledHandler { buffer in
                XCTAssertEqual(buffer.status, .scheduled)
                log.add("scheduled \(index)")
            }
            commandBuffer.addCompletedHandler { buffer in
                XCTAssertEqual(buffer.status, .completed)
                log.add("completed \(index)")
                done.fulfill()
            }
            buffers.append(commandBuffer)
        }
        for commandBuffer in buffers { commandBuffer.commit() }
        wait(for: [done], timeout: 30)
        let completed = log.all.filter { $0.hasPrefix("completed") }
        XCTAssertEqual(completed, (0..<20).map { "completed \($0)" })
        let scheduled = log.all.filter { $0.hasPrefix("scheduled") }
        XCTAssertEqual(scheduled, (0..<20).map { "scheduled \($0)" })
        XCTAssertEqual(pixels(target, as: Float.self, components: 1), [19])
        // A handler may wait on the device: here, read a texture back.
        let readBack = expectation(description: "read back in a handler")
        let last = clearing(target, to: 7)
        last.addCompletedHandler { [self] _ in
            XCTAssertEqual(pixels(target, as: Float.self, components: 1), [7])
            readBack.fulfill()
        }
        last.commit()
        wait(for: [readBack], timeout: 30)
    }

    func testEnqueueFixesTheOrder() {
        let log = Log()
        let target = makeTexture(.r32Float, 1, 1)
        let first = clearing(target, to: 1)
        let second = clearing(target, to: 2)
        first.addCompletedHandler { _ in log.add("first") }
        second.addCompletedHandler { _ in log.add("second") }
        // `second` takes its place first, so it runs first even though it is committed last.
        second.enqueue()
        first.enqueue()
        first.commit()
        XCTAssertEqual(first.status, .committed, "waits for the buffer enqueued before it")
        second.commit()
        first.waitUntilCompleted()
        second.waitUntilCompleted()
        // Handlers run after completion on their own queue; wait for them.
        let flushed = expectation(description: "handlers ran")
        let marker = queue.makeCommandBuffer()!
        marker.addCompletedHandler { _ in flushed.fulfill() }
        marker.commit()
        wait(for: [flushed], timeout: 10)
        XCTAssertEqual(log.all, ["second", "first"])
        XCTAssertEqual(pixels(target, as: Float.self, components: 1), [1])
    }

    func testWaitUntilCompletedSeesTheResult() {
        let state = pipeline(flat, "quad_vertex", "flat_fragment", formats: [.rgba32Float])
        let target = makeTexture(.rgba32Float, 64, 64)
        for round in 0..<5 {
            let commandBuffer = queue.makeCommandBuffer()!
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(target))!
            encoder.setRenderPipelineState(state)
            var color = SIMD4<Float>(Float(round), 1, 2, 3)
            encoder.setFragmentBytes(&color, length: 16, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(commandBuffer.status, .completed)
            XCTAssertEqual(Array(pixels(target, as: Float.self)[0..<4]), [Float(round), 1, 2, 3])
        }
    }

    /// Two threads, each encoding and committing its own command buffers on
    /// its own queue, into its own target.
    func testTwoThreadsEncodingAndCommitting() {
        let state = pipeline(flat, "flat_vertex", "flat_fragment", formats: [.rgba32Float])
        let quad = buffer([SIMD4<Float>(-1, -1, 0, 1), SIMD4<Float>(1, -1, 0, 1), SIMD4<Float>(-1, 1, 0, 1), SIMD4<Float>(1, 1, 0, 1)])
        let targets = [makeTexture(.rgba32Float, 16, 16), makeTexture(.rgba32Float, 16, 16)]
        let queues = [device.makeCommandQueue()!, device.makeCommandQueue()!]
        let log = Log()
        let group = DispatchGroup()
        for thread in 0..<2 {
            group.enter()
            Thread {
                var last: (any MTLCommandBuffer)?
                for frame in 0..<50 {
                    let commandBuffer = queues[thread].makeCommandBuffer()!
                    let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: self.pass(targets[thread]))!
                    encoder.setRenderPipelineState(state)
                    encoder.setVertexBuffer(quad, offset: 0, index: 0)
                    var color = SIMD4<Float>(Float(thread), Float(frame), 0, 1)
                    encoder.setFragmentBytes(&color, length: 16, index: 0)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                    encoder.endEncoding()
                    commandBuffer.addCompletedHandler { _ in log.add("\(thread) \(frame)") }
                    commandBuffer.commit()
                    last = commandBuffer
                }
                last?.waitUntilCompleted()
                group.leave()
            }.start()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
        // Completion handlers have run or are about to; give them a moment.
        let deadline = Date().addingTimeInterval(10)
        while log.all.count < 100 && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        for thread in 0..<2 {
            XCTAssertEqual(Array(pixels(targets[thread], as: Float.self)[0..<4]), [Float(thread), 49, 0, 1])
            // Each queue's buffers completed in its own commit order.
            XCTAssertEqual(log.all.filter { $0.hasPrefix("\(thread) ") }, (0..<50).map { "\(thread) \($0)" })
        }
    }

    func testDebugGroupsAndSignposts() {
        let commandBuffer = queue.makeCommandBuffer()!
        commandBuffer.pushDebugGroup("frame")
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass(makeTexture(.rgba8Unorm, 1, 1)))!
        encoder.label = "pass"
        XCTAssertEqual(encoder.label, "pass")
        encoder.pushDebugGroup("draws")
        encoder.insertDebugSignpost("here")
        encoder.popDebugGroup()
        encoder.endEncoding()
        commandBuffer.popDebugGroup()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        XCTAssertEqual(commandBuffer.status, .completed)
    }
}
