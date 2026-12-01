import FoundationCompat
import WSUPlatform
import WSUUniformTypeIdentifiers
import XCTest

@testable import WSUSwiftUI

// Dragging out of views and dropping on them, through the headless
// platform's pointer and drag sessions. With a 10-point font a character is
// 10 points wide and a line 20 high; a stock button is 32 high and its label
// plus 24 wide; the window's content is 400 by 300.

private let textType = "public.utf8-plain-text"
private let thingType = "com.example.thing"

/// A provider of "hello" as text and "thing" as a private type, whose load
/// handlers answer at once.
private func makeProvider() -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: textType, visibility: .all) { completion in
        completion(Data("hello".utf8), nil)
        return nil
    }
    provider.registerDataRepresentation(forTypeIdentifier: thingType, visibility: .ownProcess) { completion in
        completion(Data("thing".utf8), nil)
        return nil
    }
    return provider
}

/// A load handler's completion kept for later.
private final class PendingLoad: @unchecked Sendable {
    var completion: (@Sendable (Data?, (any Error)?) -> Void)?
}

private struct DragHost: View {
    let log: DataFlowLog
    let provider: () -> NSItemProvider

    var body: some View {
        // The stack is 100 by 72, centred at (150, 114): the button (44 by
        // 32) at (178, 114), the handle at (150, 146).
        VStack(spacing: 0) {
            Button("Go") { log.add("go") }
            Text("handle").frame(width: 100, height: 40)
        }
        .onDrag {
            log.add("provider")
            return provider()
        }
    }
}

private struct PreviewDragHost: View {
    var body: some View {
        Text("handle").frame(width: 100, height: 40)
            .onDrag({ makeProvider() }, preview: { Text("preview") })
    }
}

private final class DropReceipt: @unchecked Sendable {
    var providerCount = 0
    var data: Data?
    let loaded: XCTestExpectation

    init(_ loaded: XCTestExpectation) { self.loaded = loaded }
}

private func describe(_ point: CGPoint) -> String { "\(Int(point.x)),\(Int(point.y))" }

private struct RecordingDropDelegate: DropDelegate {
    let log: DataFlowLog
    var proposal: DropProposal? = DropProposal(operation: .move)
    var receipt: DropReceipt?

    func validateDrop(info: DropInfo) -> Bool {
        log.add("validate \(describe(info.location))")
        return info.hasItemsConforming(to: [.utf8PlainText])
    }

    func dropEntered(info: DropInfo) { log.add("entered \(describe(info.location))") }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        log.add("updated \(describe(info.location))")
        return proposal
    }

    func dropExited(info: DropInfo) { log.add("exited \(describe(info.location))") }

    func performDrop(info: DropInfo) -> Bool {
        log.add("perform \(describe(info.location))")
        let providers = info.itemProviders(for: [.utf8PlainText])
        if let receipt {
            receipt.providerCount = providers.count
            providers.first?.loadDataRepresentation(forTypeIdentifier: textType) { data, _ in
                receipt.data = data
                receipt.loaded.fulfill()
            }
        }
        return true
    }
}

private struct DropHost: View {
    let delegate: RecordingDropDelegate

    var body: some View {
        // 100 by 40 at (150, 130).
        Color.red.frame(width: 100, height: 40).onDrop(of: [.utf8PlainText], delegate: delegate)
    }
}

private struct TargetedDropHost: View {
    @State private var isTargeted = false
    let log: DataFlowLog

    var body: some View {
        Text(isTargeted ? "on" : "off").frame(width: 100, height: 40)
            .onDrop(of: [.text], isTargeted: $isTargeted) { providers in
                log.add("dropped \(providers.count)")
                return true
            }
    }
}

@MainActor
final class DragDropTests: XCTestCase {
    // MARK: Dragging out

    func testAPressBecomesADragOnlyPastTheThreshold() throws {
        let log = DataFlowLog()
        let stage = controlStage(DragHost(log: log, provider: makeProvider))
        let source = try XCTUnwrap(stage.root.children.first)
        XCTAssertEqual(source.frame, controlRect(150, 114, 100, 72))

        stage.window.userPointerDown(at: CGPoint(x: 200, y: 166))
        stage.window.userPointerMove(to: CGPoint(x: 203, y: 166))
        XCTAssertNil(stage.platform.activeDrag, "3 points is not a drag")
        XCTAssertEqual(log.take(), [], "the provider is not made before the drag")

        stage.window.userPointerMove(to: CGPoint(x: 205, y: 166))
        let drag = try XCTUnwrap(stage.platform.activeDrag)
        XCTAssertEqual(log.take(), ["provider"])
        XCTAssertEqual(drag.items, [DataItem(type: textType, data: Data("hello".utf8)),
                                    DataItem(type: thingType, data: Data("thing".utf8))])
        XCTAssertEqual(drag.types, [textType, thingType])
        XCTAssertEqual(drag.allowed, [.copy, .move])
        XCTAssertTrue(drag.source === source)
        // Without a preview the drag image is the view itself, drawn at once.
        let image = try XCTUnwrap(drag.preview as? HeadlessImage)
        XCTAssertEqual(image.source, .elementRender(kind: "container"))
        XCTAssertEqual(image.size, CGSize(width: 100, height: 72))
        XCTAssertEqual(image.scale, stage.window.scale)
        XCTAssertEqual(source.renderImageCount, 1)

        stage.window.userPointerMove(to: CGPoint(x: 260, y: 166))
        XCTAssertEqual(log.take(), [], "the provider is asked once")
        drag.cancel()
    }

    func testAClickWithoutMovementStillReachesAButtonInside() throws {
        let log = DataFlowLog()
        let stage = controlStage(DragHost(log: log, provider: makeProvider))
        let button = try stage.control(.button)
        XCTAssertEqual(stage.frameInWindow(button), controlRect(178, 114, 44, 32))
        stage.window.userClick(at: stage.centre(of: button))
        XCTAssertEqual(log.take(), ["go"])
        XCTAssertNil(stage.platform.activeDrag)

        // A click on the handle, without movement, is no drag either.
        stage.window.userClick(at: CGPoint(x: 200, y: 166))
        XCTAssertNil(stage.platform.activeDrag)
        XCTAssertEqual(log.take(), [])
    }

    func testADragWhoseDataHasNotArrivedDoesNotStart() throws {
        let log = DataFlowLog(), pending = PendingLoad()
        let stage = controlStage(DragHost(log: log, provider: {
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: textType, visibility: .all) { completion in
                pending.completion = completion
                return nil
            }
            return provider
        }))
        stage.window.userPointerDown(at: CGPoint(x: 200, y: 166))
        stage.window.userPointerMove(to: CGPoint(x: 220, y: 166))
        XCTAssertEqual(log.take(), ["provider"])
        XCTAssertNil(stage.platform.activeDrag)
        // The data arrives too late, and the press is not asked again.
        pending.completion?(Data("late".utf8), nil)
        stage.window.userPointerMove(to: CGPoint(x: 240, y: 166))
        XCTAssertNil(stage.platform.activeDrag)
        XCTAssertEqual(log.take(), [])
        stage.window.userPointerUp(at: CGPoint(x: 240, y: 166))
    }

    func testADragWithAPreview() throws {
        let stage = controlStage(PreviewDragHost())
        stage.window.userPointerDown(at: CGPoint(x: 200, y: 150))
        stage.window.userPointerMove(to: CGPoint(x: 210, y: 150))
        let drag = try XCTUnwrap(stage.platform.activeDrag)
        XCTAssertEqual(drag.types, [textType, thingType])
        // The preview, "preview" at its ideal size, drawn in a host of its own.
        let image = try XCTUnwrap(drag.preview as? HeadlessImage)
        XCTAssertEqual(image.source, .elementRender(kind: "container"))
        XCTAssertEqual(image.size, CGSize(width: 70, height: 20))
        XCTAssertEqual(drag.source?.renderImageCount, 0, "the view itself is not drawn")
        XCTAssertFalse(stage.texts.contains("preview"), "the preview is not part of the view")
        drag.cancel()
    }

    func testADragImageIsDrawnAtTheWindowsScale() throws {
        let stage = controlStage(PreviewDragHost())
        stage.window.simulateScaleChange(to: 2)
        stage.window.userPointerDown(at: CGPoint(x: 200, y: 150))
        stage.window.userPointerMove(to: CGPoint(x: 210, y: 150))
        let drag = try XCTUnwrap(stage.platform.activeDrag)
        XCTAssertEqual((drag.preview as? HeadlessImage)?.scale, 2)
        drag.cancel()
    }

    // MARK: Dropping in

    func testADropDelegateFollowsTheDragInTheViewsCoordinates() throws {
        let log = DataFlowLog(), receipt = DropReceipt(expectation(description: "the provider's data"))
        let stage = controlStage(DropHost(delegate: RecordingDropDelegate(log: log, receipt: receipt)))
        let target = try XCTUnwrap(stage.root.children.first)
        XCTAssertEqual(target.frame, controlRect(150, 130, 100, 40))

        let drag = stage.window.userBeginsDrag(items: [DataItem(type: textType, data: Data("hi".utf8))],
                                               allowed: [.copy, .move], at: CGPoint(x: 10, y: 10))
        XCTAssertEqual(log.take(), [])

        XCTAssertEqual(drag.move(to: CGPoint(x: 160, y: 140)), .move, "the proposal's operation")
        XCTAssertEqual(log.take(), ["validate 10,10", "entered 10,10", "updated 10,10"])
        drag.move(to: CGPoint(x: 170, y: 150))
        XCTAssertEqual(log.take(), ["validate 20,20", "updated 20,20"])
        drag.move(to: CGPoint(x: 10, y: 10))
        XCTAssertEqual(log.take(), ["exited 20,20"])
        drag.move(to: CGPoint(x: 175, y: 155))
        XCTAssertEqual(log.take(), ["validate 25,25", "entered 25,25", "updated 25,25"])

        XCTAssertEqual(drag.drop(at: CGPoint(x: 180, y: 160)), .move)
        XCTAssertEqual(log.take(), ["validate 30,30", "updated 30,30", "validate 30,30", "perform 30,30"])
        wait(for: [receipt.loaded], timeout: 5)
        XCTAssertEqual(receipt.providerCount, 1)
        XCTAssertEqual(receipt.data, Data("hi".utf8))
    }

    func testADragWithoutASupportedTypeIsNotOffered() throws {
        let log = DataFlowLog()
        let stage = controlStage(DropHost(delegate: RecordingDropDelegate(log: log)))
        let drag = stage.window.userBeginsDrag(items: [DataItem(type: "public.png", data: Data([1]))],
                                               allowed: [.copy, .move], at: CGPoint(x: 160, y: 140))
        XCTAssertEqual(drag.operation, [])
        XCTAssertEqual(log.take(), [])
        XCTAssertEqual(drag.drop(), [])
        XCTAssertEqual(log.take(), [])
    }

    func testAForbiddingProposalAcceptsNothing() throws {
        let log = DataFlowLog()
        let stage = controlStage(DropHost(delegate: RecordingDropDelegate(log: log, proposal: DropProposal(operation: .forbidden))))
        let drag = stage.window.userBeginsDrag(items: [DataItem(type: textType, data: Data("hi".utf8))],
                                               allowed: [.copy, .move], at: CGPoint(x: 160, y: 140))
        XCTAssertEqual(drag.operation, [])
        XCTAssertEqual(log.take(), ["validate 10,10", "entered 10,10", "updated 10,10"])
        XCTAssertEqual(drag.drop(), [])
        XCTAssertEqual(log.take(), ["exited 10,10"])
    }

    func testIsTargetedFollowsTheDragAndADropCopiesByDefault() throws {
        let log = DataFlowLog()
        let stage = controlStage(TargetedDropHost(log: log))
        XCTAssertEqual(stage.texts, ["off"])

        let drag = stage.window.userBeginsDrag(items: [DataItem(type: textType, data: Data("hi".utf8))],
                                               at: CGPoint(x: 160, y: 140))
        XCTAssertEqual(drag.operation, .copy, "no proposal copies")
        stage.update()
        XCTAssertEqual(stage.texts, ["on"])

        drag.move(to: CGPoint(x: 10, y: 10))
        stage.update()
        XCTAssertEqual(stage.texts, ["off"])

        drag.move(to: CGPoint(x: 160, y: 140))
        stage.update()
        XCTAssertEqual(stage.texts, ["on"])
        XCTAssertEqual(drag.drop(), .copy)
        XCTAssertEqual(log.take(), ["dropped 1"])
        stage.update()
        XCTAssertEqual(stage.texts, ["off"])
    }
}
