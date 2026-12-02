import Synchronization
import XCTest
@testable import WSUSceneKit

/// `prepare`, in both forms: what it builds, that a frame afterwards builds
/// nothing it could have built, the abort block and the completion handler.
///
/// The device's caches are shared by the whole process, so each test uses a
/// modifier text no other test uses: nothing has built its program before.
final class RenderPreparationTests: RenderTestCase {
    private var resources: SceneRenderResources { SceneRenderResources.shared(for: device) }

    /// A scene with a quad whose material has a modifier no one has compiled.
    private func freshScene(hidden: Bool = false) -> (scene: SCNScene, renderer: SCNRenderer, node: SCNNode) {
        let (scene, _, renderer) = scene()
        let node = add(quad(size: 0.5), freshMaterial(), to: scene)
        node.isHidden = hidden
        return (scene, renderer, node)
    }

    private func freshMaterial() -> SCNMaterial {
        let unique = Int.random(in: 1..<1_000_000_000)
        let material = constant(1, 0, 0)
        material.shaderModifiers = [.fragment: "#pragma body\nfloat testUnique = \(unique).0;\n_output.color.a = _output.color.a + testUnique * 0.0;"]
        return material
    }

    func testAfterPrepareAFrameBuildsNothing() {
        let (scene, renderer, _) = freshScene()
        let before = resources.builtCounts
        XCTAssertTrue(renderer.prepare(scene, shouldAbortBlock: nil))
        let prepared = resources.builtCounts
        XCTAssertEqual(prepared.libraries - before.libraries, 1)
        XCTAssertEqual(prepared.compiledPrograms - before.compiledPrograms, 1)
        XCTAssertGreaterThanOrEqual(prepared.buffers - before.buffers, 2, "the quad's positions and indices")
        // A frame into the configuration prepare builds for (and every one
        // seen before) translates, compiles, makes and uploads nothing.
        let target = target()
        render(renderer, into: target)
        XCTAssertEqual(resources.builtCounts, prepared)
        XCTAssertEqual(rgba(bytes(target.readable), 32, 32, width: 64), [255, 0, 0, 255])
    }

    func testAFrameIntoANewConfigurationOnlyMakesPipelinesAndPrepareThenCoversIt() {
        let (scene, renderer, _) = freshScene()
        XCTAssertTrue(renderer.prepare(scene, shouldAbortBlock: nil))
        let prepared = resources.builtCounts
        // Another configuration: LAD's revealage pass, one half-float
        // channel with four samples.
        let target = target(.r16Float, samples: 4)
        render(renderer, into: target)
        let afterFrame = resources.builtCounts
        XCTAssertEqual(afterFrame.libraries, prepared.libraries)
        XCTAssertEqual(afterFrame.compiledPrograms, prepared.compiledPrograms)
        XCTAssertEqual(afterFrame.buffers, prepared.buffers)
        // Now that a frame has drawn into it, prepare builds for it too.
        let node = add(quad(size: 0.2, x: 0.6), freshMaterial(), to: scene)
        XCTAssertTrue(renderer.prepare(node, shouldAbortBlock: nil))
        let again = resources.builtCounts
        render(renderer, into: target)
        XCTAssertEqual(resources.builtCounts, again)
    }

    func testPrepareIncludesHiddenNodesAndGeometriesAndMaterials() {
        let (scene, renderer, node) = freshScene(hidden: true)
        XCTAssertTrue(renderer.prepare(scene, shouldAbortBlock: nil))
        let prepared = resources.builtCounts
        node.isHidden = false
        render(renderer, into: target())
        XCTAssertEqual(resources.builtCounts, prepared)

        let geometry = quad(size: 0.3)
        geometry.materials = [freshMaterial()]
        let before = resources.builtCounts
        XCTAssertTrue(renderer.prepare(geometry, shouldAbortBlock: nil))
        XCTAssertEqual(resources.builtCounts.libraries - before.libraries, 1)
        let material = freshMaterial()
        XCTAssertTrue(renderer.prepare(material, shouldAbortBlock: nil))
        XCTAssertEqual(resources.builtCounts.libraries - before.libraries, 2)
    }

    func testTheAbortBlockIsPolledBetweenObjectsAndStopsTheWork() {
        let (scene, renderer, _) = freshScene()
        add(quad(size: 0.2, x: 0.6), freshMaterial(), to: scene)
        let before = resources.builtCounts
        XCTAssertFalse(renderer.prepare(scene, shouldAbortBlock: { true }))
        XCTAssertEqual(resources.builtCounts.libraries, before.libraries, "stopped before the first object")
        // Stopped after the first of the two objects.
        var polls = 0
        XCTAssertFalse(renderer.prepare(scene, shouldAbortBlock: {
            polls += 1
            return polls > 1
        }))
        XCTAssertEqual(resources.builtCounts.libraries - before.libraries, 1)
        XCTAssertEqual(polls, 2)
        // Never asked to stop, it completes.
        XCTAssertTrue(renderer.prepare(scene, shouldAbortBlock: { false }))
        XCTAssertEqual(resources.builtCounts.libraries - before.libraries, 2)
    }

    func testTheCompletionHandlerRunsOnceOffTheCallersStack() {
        let (scene, renderer, _) = freshScene()
        let called = expectation(description: "handler")
        called.assertForOverFulfill = true
        let seen = Mutex((onMainThread: true, result: false))
        let before = resources.builtCounts
        renderer.prepare([scene], completionHandler: { completed in
            seen.withLock {
                $0.onMainThread = Thread.isMainThread
                $0.result = completed
            }
            called.fulfill()
        })
        wait(for: [called], timeout: 60)
        seen.withLock {
            XCTAssertFalse($0.onMainThread, "the handler runs on another thread than the caller's")
            XCTAssertTrue($0.result)
        }
        let prepared = resources.builtCounts
        XCTAssertEqual(prepared.libraries - before.libraries, 1)
        render(renderer, into: target())
        XCTAssertEqual(resources.builtCounts, prepared)
        // The async form waits for the same work.
        let task = Task { await renderer.prepare([SCNNode(geometry: quad(size: 0.1))]) }
        let done = expectation(description: "async")
        Task {
            let completed = await task.value
            XCTAssertTrue(completed)
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
    }
}
