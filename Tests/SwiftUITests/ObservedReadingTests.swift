import Observation
import Synchronization
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A reading of observable models that is made again before anything it read
// has changed takes the place of the one before.

@Observable
private final class Model: @unchecked Sendable {
    var inner = 0
    var outer = 0
    var other = 0
}

private final class Calls: Sendable {
    private let count = Atomic(0)
    func add() { count.add(1, ordering: .relaxed) }
    func take() -> Int { count.exchange(0, ordering: .relaxed) }
}

private final class Counts {
    var updates = 0
    var bodies = 0
    var hosting: NSHostingView<Inside>?
    var step: (() -> Void)?
}

private struct Inside: View {
    let model: Model
    let counts: Counts
    @State private var steps = 0
    var body: some View {
        let _ = counts.bodies += 1
        let _ = counts.step = { steps += 1 }
        Text("\(model.inner) \(steps)")
    }
}

private struct Outside: NSViewRepresentable {
    let model: Model
    let counts: Counts
    func makeNSView(context: Context) -> NSView { NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 50)) }
    func updateNSView(_ view: NSView, context: Context) {
        counts.updates += 1
        _ = model.outer
        if counts.hosting == nil {
            let hosting = NSHostingView(rootView: Inside(model: model, counts: counts))
            hosting.frame = view.bounds
            view.addSubview(hosting)
            counts.hosting = hosting
        }
        counts.hosting?.rootView = Inside(model: model, counts: counts)
        counts.hosting?.layoutSubtreeIfNeeded()
    }
}

@MainActor
final class ObservedReadingTests: XCTestCase {
    private let model = Model()

    func testOnlyTheLastReadingIsToldOfAChange() {
        let reading = _ObservedReading(), calls = Calls()
        for _ in 0..<1000 { _ = reading.read { model.inner } onChange: { calls.add() } }
        XCTAssertEqual(calls.take(), 0)
        model.inner += 1
        XCTAssertEqual(calls.take(), 1)
        model.inner += 1
        XCTAssertEqual(calls.take(), 0, "a change ends the observation")

        // What only an earlier reading read is of no interest.
        _ = reading.read { model.inner } onChange: { calls.add() }
        _ = reading.read { model.outer } onChange: { calls.add() }
        model.inner += 1
        XCTAssertEqual(calls.take(), 0)
        model.outer += 1
        XCTAssertEqual(calls.take(), 1)
    }

    /// A reading that is not there any more hears nothing.
    func testAReadingEndsWithItsOwner() {
        let calls = Calls()
        var reading: _ObservedReading? = _ObservedReading()
        _ = reading?.read { model.inner } onChange: { calls.add() }
        reading = nil
        model.inner += 1
        XCTAssertEqual(calls.take(), 0)
    }

    func testAReadingInsideAnother() {
        let outer = _ObservedReading(), inner = _ObservedReading()
        let outerCalls = Calls(), innerCalls = Calls()
        func readInner() { _ = inner.read { model.inner } onChange: { innerCalls.add() } }
        func readOuter() {
            outer.read {
                _ = model.outer
                readInner()
            } onChange: { outerCalls.add() }
        }
        for _ in 0..<3 {
            for _ in 0..<5 { readOuter() }
            // Made again by itself, the inner one leaves the outer one be.
            for _ in 0..<5 { readInner() }
            XCTAssertEqual(outerCalls.take(), 0)
            XCTAssertEqual(innerCalls.take(), 0)
            model.outer += 1
            XCTAssertEqual(outerCalls.take(), 1)
            XCTAssertEqual(innerCalls.take(), 0)
            readOuter()
            model.inner += 1
            XCTAssertEqual(outerCalls.take(), 1, "what is read inside is read")
            XCTAssertEqual(innerCalls.take(), 1)
        }
    }

    /// A representable whose `updateNSView` lays out a hosting view: what
    /// changes inside that one does not update the representable, however
    /// often, and both follow the model.
    func testAHostingViewLaidOutByARepresentable() throws {
        NSApplication.shared._resetRuntimeState()
        Platform.install(HeadlessPlatform())
        let counts = Counts()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: false)
        let outer = NSHostingView(rootView: Outside(model: model, counts: counts))
        window.contentView = outer
        window.makeKeyAndOrderFront(nil)
        outer.layoutSubtreeIfNeeded()
        let inner = try XCTUnwrap(counts.hosting)
        func shown() -> [String] { inner._core.host.layoutTexts }
        XCTAssertEqual(shown(), ["0 0"])
        for round in 1...3 {
            (counts.updates, counts.bodies) = (0, 0)
            for _ in 0..<5 {
                counts.step?()
                inner.layoutSubtreeIfNeeded()
            }
            outer.layoutSubtreeIfNeeded()
            XCTAssertEqual(counts.updates, 0)
            XCTAssertEqual(counts.bodies, 5)
            XCTAssertEqual(shown(), ["\(round - 1) \(round * 5)"])
            model.outer += 1
            outer.layoutSubtreeIfNeeded()
            XCTAssertEqual(counts.updates, 1)
            model.inner += 1
            outer.layoutSubtreeIfNeeded()
            inner.layoutSubtreeIfNeeded()
            XCTAssertEqual(shown(), ["\(round) \(round * 5)"])
        }
        window.close()
    }
}
