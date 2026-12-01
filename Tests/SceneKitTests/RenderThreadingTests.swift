import XCTest
@testable import WSUSceneKit

/// Rendering on one thread while another changes the scene, the way Apple
/// documents for a secondary thread: inside SCNTransaction, holding
/// SCNTransaction's lock.
final class RenderThreadingTests: RenderTestCase {
    func testAFrameShowsTheSceneAsItWasAtOneMoment() {
        // Two quads of side 0.25, red at x = -0.5 and green at x = 0.5, both
        // always at the same height y. Pixel column 16 shows x = -0.48 and
        // column 48 shows x = 0.52: the first lit row of each is the same in
        // a frame that is not torn.
        let (scene, _, renderer) = scene()
        let red = add(quad(size: 0.25), constant(1, 0, 0), to: scene)
        let green = add(quad(size: 0.25), constant(0, 1, 0), to: scene)
        red.simdPosition = SIMD3(-0.5, 0, 0)
        green.simdPosition = SIMD3(0.5, 0, 0)

        let stop = ManagedAtomicFlag()
        let finished = expectation(description: "mover")
        let mover = Thread {
            var step = 0
            while !stop.isSet {
                step += 1
                let y = Float(step % 40) / 40 - 0.5
                SCNTransaction.lock()
                SCNTransaction.begin()
                red.simdPosition.y = y
                // Something that takes a while between the two changes.
                for _ in 0..<200 { _ = scene.rootNode.childNodes.count }
                green.simdPosition.y = y
                // Children come and go too.
                let extra = SCNNode(geometry: self.quad(size: 0.05, x: 0, y: 0.9))
                scene.rootNode.addChildNode(extra)
                SCNTransaction.commit()
                SCNTransaction.unlock()
                SCNTransaction.lock()
                extra.removeFromParentNode()
                SCNTransaction.unlock()
            }
            finished.fulfill()
        }
        mover.start()
        defer {
            stop.set()
            wait(for: [finished], timeout: 30)
        }

        func firstLitRow(_ image: [UInt8], column: Int) -> Int? {
            (0..<64).first { rgba(image, column, $0, width: 64)[3] != 0 }
        }
        var heights = Set<Int>()
        for _ in 0..<40 {
            let target = target()
            render(renderer, into: target)
            let image = bytes(target.readable)
            let left = firstLitRow(image, column: 16), right = firstLitRow(image, column: 48)
            XCTAssertNotNil(left)
            XCTAssertEqual(left, right, "torn frame")
            if let left { heights.insert(left) }
        }
        XCTAssertGreaterThan(heights.count, 1, "the quads moved while frames were drawn")
    }
}

/// A flag one thread sets and another reads.
final class ManagedAtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }

    func set() { lock.withLock { value = true } }
}
