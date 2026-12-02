import Observation
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// A pass measures again only what changed and the nodes above it: a node's
// sizes are kept from one pass to the next while nothing under it changes.

/// Arithmetic text, as in the other layout tests (10 points a character, 20
/// a line), that counts how often each string is measured.
@MainActor
private final class CountingPlatform: _Platform {
    var measured: [String: Int] = [:]

    func measureText(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> CGSize {
        measured[string, default: 0] += 1
        let ideal = CGFloat(string.count) * 10
        guard let width, width < ideal else { return CGSize(width: ideal, height: 20) }
        let perLine = max(1, Int(width / 10))
        let lines = Int((Double(string.count) / Double(perLine)).rounded(.up))
        return CGSize(width: CGFloat(min(string.count, perLine)) * 10, height: CGFloat(lines) * 20)
    }
}

@MainActor
private func show<V: View>(_ view: V, platform: CountingPlatform? = nil,
                           width: CGFloat = 400, height: CGFloat = 300) -> _ViewHost {
    let host = _ViewHost(platform: platform ?? CountingPlatform())
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return host
}

extension _ViewHost {
    fileprivate func frame(ofText string: String) -> CGRect? {
        var frames: [CGRect] = []
        root.walk { if $0.debugName == "Text(\(string))" { frames.append($0.frame) } }
        return frames.count == 1 ? frames[0] : nil
    }

    /// Every node's name and frame, parents first.
    fileprivate var layout: [String] {
        var lines: [String] = []
        root.walk { lines.append("\($0.debugName) \($0.frame)") }
        return lines
    }
}

@Observable
private final class Draft {
    var text = "a"
}

private final class LayoutLog {
    var sizes = 0
}

/// A column that counts how often it is asked for its size.
private struct CountingColumn: Layout {
    let log: LayoutLog

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        log.sizes += 1
        return subviews.reduce(CGSize.zero) { total, subview in
            let size = subview.sizeThatFits(.unspecified)
            return CGSize(width: max(total.width, size.width), height: total.height + size.height)
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(size))
            y += size.height
        }
    }
}

/// The only view that reads the draft, so the only one evaluated again when it changes.
private struct Composer: View {
    let draft: Draft
    var body: some View { Text(draft.text) }
}

private struct Conversation: View {
    let log: LayoutLog
    var body: some View {
        CountingColumn(log: log) {
            ForEach(0..<20, id: \.self) { Text("message \($0)") }
        }
    }
}

private struct Workspace: View {
    let draft: Draft
    let log: LayoutLog
    var body: some View {
        VStack(spacing: 0) {
            Conversation(log: log)
            Composer(draft: draft)
            Text("status")
        }
    }
}

/// A view whose size its representable leaves to it.
private final class SizedView: NSView {
    var size = NSSize(width: 30, height: 10)
    override var intrinsicContentSize: NSSize { size }
}

private struct Sized: NSViewRepresentable {
    let view: SizedView
    func makeNSView(context: Context) -> SizedView { view }
    func updateNSView(_ nsView: SizedView, context: Context) {}
}

@MainActor
final class IncrementalLayoutTests: XCTestCase {
    func testAChangeLeavesWhatIsBesideItUnmeasured() {
        let draft = Draft(), log = LayoutLog(), platform = CountingPlatform()
        let host = show(Workspace(draft: draft, log: log), platform: platform)
        let sizes = log.sizes
        XCTAssertGreaterThan(sizes, 0)
        platform.measured = [:]
        draft.text = "ab"
        host.update()
        XCTAssertEqual(host.frame(ofText: "ab")?.width, 20)
        // The conversation beside the composer is neither laid out nor measured again.
        XCTAssertEqual(log.sizes, sizes)
        XCTAssertEqual(platform.measured.keys.sorted(), ["ab"])
    }

    func testAChangeMovesWhatFollowsItAsAFreshLayoutWould() {
        let draft = Draft(), log = LayoutLog()
        let host = show(Workspace(draft: draft, log: log), width: 100)
        // 27 characters wrap to three lines in 100 points.
        draft.text = "a draft long enough to wrap"
        host.update()
        let composer = host.frame(ofText: "a draft long enough to wrap")
        XCTAssertEqual(composer?.height, 60)
        XCTAssertEqual(host.frame(ofText: "status")?.minY, composer?.maxY)
        let fresh = show(Workspace(draft: draft, log: LayoutLog()), width: 100)
        XCTAssertEqual(host.layout, fresh.layout)
    }

    func testABodyEvaluatedAgainDoesNotMeasureItsUnchangedTextAgain() {
        struct Page: View {
            let draft: Draft
            var body: some View {
                VStack { Text("title"); Text(draft.text) }
            }
        }
        let draft = Draft(), platform = CountingPlatform()
        let host = show(Page(draft: draft), platform: platform)
        platform.measured = [:]
        draft.text = "ab"
        host.update()
        XCTAssertNil(platform.measured["title"])
        XCTAssertNotNil(platform.measured["ab"])
    }

    func testResizingTheHostLaysEverythingOutForTheNewSize() {
        let draft = Draft(), log = LayoutLog()
        let host = show(Workspace(draft: draft, log: log), width: 400)
        for width in stride(from: 380, through: 60, by: -20) {
            host.size = CGSize(width: CGFloat(width), height: 300)
            host.update()
        }
        draft.text = "a draft long enough to wrap"
        host.update()
        let fresh = show(Workspace(draft: draft, log: LayoutLog()), width: 60)
        XCTAssertEqual(host.layout, fresh.layout)
    }

    func testARepresentableWhoseIntrinsicSizeChangesIsMeasuredAgain() {
        let view = SizedView(frame: .zero)
        let host = show(HStack(spacing: 0) { Sized(view: view); Text("x") })
        // 30 + 10 points, centred in 400.
        XCTAssertEqual(host.frame(ofText: "x")?.minX, 210)
        view.size = NSSize(width: 50, height: 10)
        view.invalidateIntrinsicContentSize()
        host.update()
        XCTAssertEqual(host.frame(ofText: "x")?.minX, 220)
    }
}
