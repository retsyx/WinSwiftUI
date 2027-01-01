import Observation
import XCTest

@testable import WSUSwiftUI

/// A platform with arithmetic text: every character is 10 points wide and
/// every line 20 points high, wrapping at whole characters.
@MainActor
private final class FakePlatform: _Platform {
    func measureText(_ string: String, font: Font?, lineLimit: Int?, width: CGFloat?) -> CGSize {
        let ideal = CGFloat(string.count) * 10
        guard let width, width < ideal else { return CGSize(width: ideal, height: 20) }
        let perLine = max(1, Int(width / 10))
        var lines = Int((Double(string.count) / Double(perLine)).rounded(.up))
        if let lineLimit { lines = min(lines, lineLimit) }
        return CGSize(width: CGFloat(min(string.count, perLine)) * 10, height: CGFloat(lines) * 20)
    }
}

@MainActor
private func show<V: View>(_ view: V, width: CGFloat = 400, height: CGFloat = 300) -> _ViewHost {
    let host = _ViewHost(platform: FakePlatform())
    host.size = CGSize(width: width, height: height)
    host.setRoot(view)
    host.update()
    return host
}

extension _ViewHost {
    /// The frame of the text node showing `string`, if there is exactly one.
    fileprivate func frame(ofText string: String) -> CGRect? {
        var frames: [CGRect] = []
        root.walk { if $0.debugName == "Text(\(string))" { frames.append($0.frame) } }
        return frames.count == 1 ? frames[0] : nil
    }

    fileprivate func frames(named name: String) -> [CGRect] {
        var frames: [CGRect] = []
        root.walk { if $0.debugName == name { frames.append($0.frame) } }
        return frames
    }

    fileprivate var texts: [String] {
        var strings: [String] = []
        root.walk { if let text = $0 as? _TextNode { strings.append(text.string) } }
        return strings
    }
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

@MainActor
final class RuntimeLayoutTests: XCTestCase {
    // MARK: Stacks

    func testHStackPlacesChildrenSideBySideAndIsCentred() {
        let host = show(HStack(spacing: 5) { Text("ab"); Text("cde") })
        // The stack is 20 + 5 + 30 wide and 20 high, centred in 400 x 300.
        XCTAssertEqual(host.frame(ofText: "ab"), rect(172.5, 140, 20, 20))
        XCTAssertEqual(host.frame(ofText: "cde"), rect(197.5, 140, 30, 20))
    }

    func testDefaultSpacingIsUsedWhenNoneIsGiven() {
        let host = show(HStack { Text("a"); Text("b") })
        let a = host.frame(ofText: "a")!, b = host.frame(ofText: "b")!
        XCTAssertEqual(b.minX - a.maxX, 8)
    }

    func testSpacerTakesTheRemainingLength() {
        let host = show(VStack(spacing: 0) { Text("a"); Spacer(); Text("b") }, width: 100, height: 200)
        XCTAssertEqual(host.frame(ofText: "a"), rect(45, 0, 10, 20))
        XCTAssertEqual(host.frame(ofText: "b"), rect(45, 180, 10, 20))
    }

    /// A text that is too long for the row wraps where the spacer's least
    /// length begins, not at half the row.
    func testSpacerGetsWhatALongTextLeaves() {
        let long = String(repeating: "a", count: 30)
        let host = show(HStack { Text(long); Spacer() }, width: 200, height: 100)
        XCTAssertEqual(host.frame(ofText: long), rect(0, 30, 190, 40))
        let pair = show(HStack { Text(long); Spacer(minLength: 0); Text("bb") }, width: 200, height: 100)
        XCTAssertEqual(pair.frame(ofText: long), rect(0, 30, 180, 40))
        XCTAssertEqual(pair.frame(ofText: "bb"), rect(180, 40, 20, 20))
    }

    func testSpacerAddsNoSpacingOfItsOwn() {
        // With default spacing, the only gap around a spacer is the spacer.
        let host = show(HStack { Text("a"); Spacer(); Text("b") }, width: 100, height: 20)
        XCTAssertEqual(host.frame(ofText: "a")?.minX, 0)
        XCTAssertEqual(host.frame(ofText: "b")?.maxX, 100)
    }

    func testStackAlignment() {
        let host = show(VStack(alignment: .leading, spacing: 0) { Text("a"); Text("bcd") })
        XCTAssertEqual(host.frame(ofText: "a")?.minX, host.frame(ofText: "bcd")?.minX)
        let trailing = show(VStack(alignment: .trailing, spacing: 0) { Text("a"); Text("bcd") })
        XCTAssertEqual(trailing.frame(ofText: "a")?.maxX, trailing.frame(ofText: "bcd")?.maxX)
    }

    func testLessFlexibleChildIsSizedFirst() {
        // 100 points for two 20-character texts: each is offered half, and wraps.
        let long = String(repeating: "a", count: 20), other = String(repeating: "b", count: 20)
        let host = show(HStack(spacing: 0) { Text(long); Text(other) }, width: 100, height: 300)
        XCTAssertEqual(host.frame(ofText: long)?.width, 50)
        XCTAssertEqual(host.frame(ofText: other)?.width, 50)
        XCTAssertEqual(host.frame(ofText: long)?.height, 80)
    }

    func testLayoutPriorityIsServedFirst() {
        let long = String(repeating: "a", count: 8), other = String(repeating: "b", count: 8)
        let host = show(HStack(spacing: 0) { Text(long); Text(other).layoutPriority(1) }, width: 100, height: 300)
        // The second text takes its full 80; the first is left 20.
        XCTAssertEqual(host.frame(ofText: other)?.width, 80)
        XCTAssertEqual(host.frame(ofText: long)?.width, 20)
    }

    func testZStackOverlaysAndAligns() {
        let host = show(ZStack(alignment: .bottomTrailing) { Text("abcdef"); Text("x") })
        let big = host.frame(ofText: "abcdef")!, small = host.frame(ofText: "x")!
        XCTAssertEqual(small.maxX, big.maxX)
        XCTAssertEqual(small.maxY, big.maxY)
    }

    // MARK: Modifiers

    func testPaddingAndFixedFrame() {
        let host = show(Text("abcd").padding(10).frame(width: 100, height: 80, alignment: .topLeading))
        XCTAssertEqual(host.frame(ofText: "abcd"), rect(160, 120, 40, 20))
    }

    func testPaddingOnSomeEdges() {
        let host = show(Text("ab").padding(.leading, 30), width: 100, height: 20)
        // The padded box is 50 wide, centred in 100; the text is at its trailing end.
        XCTAssertEqual(host.frame(ofText: "ab"), rect(55, 0, 20, 20))
    }

    func testFlexibleFrameFillsTheOfferAndAligns() {
        let host = show(Text("ab").frame(maxWidth: .infinity, alignment: .leading))
        XCTAssertEqual(host.frame(ofText: "ab"), rect(0, 140, 20, 20))
        let minimum = show(Text("ab").frame(minWidth: 60, alignment: .trailing), width: 200, height: 20)
        // The frame is 60 wide, centred in 200, with the text at its trailing edge.
        XCTAssertEqual(minimum.frame(ofText: "ab"), rect(110, 0, 20, 20))
    }

    func testFixedSizeStopsWrapping() {
        let text = String(repeating: "a", count: 10)
        XCTAssertEqual(show(Text(text), width: 50, height: 300).frame(ofText: text)?.height, 40)
        XCTAssertEqual(show(Text(text).fixedSize(), width: 50, height: 300).frame(ofText: text)?.size,
                       CGSize(width: 100, height: 20))
    }

    func testOffsetMovesWithoutChangingLayout() {
        let host = show(HStack(spacing: 0) { Text("a").offset(x: 7, y: -3); Text("b") }, width: 20, height: 20)
        XCTAssertEqual(host.frame(ofText: "a"), rect(7, -3, 10, 20))
        XCTAssertEqual(host.frame(ofText: "b"), rect(10, 0, 10, 20))
    }

    func testOverlayAndBackgroundTakeTheContentSize() {
        let host = show(Text("abcd").overlay(alignment: .bottomTrailing) { Text("x") }.background { Color.red })
        let content = host.frame(ofText: "abcd")!
        XCTAssertEqual(host.frame(ofText: "x"), rect(content.maxX - 10, content.minY, 10, 20))
        XCTAssertEqual(host.frames(named: "Color"), [content])
    }

    func testModifierOnAGroupAppliesToEachMember() {
        let host = show(HStack(spacing: 0) { Group { Text("a"); Text("b") }.padding(5) }, width: 40, height: 30)
        XCTAssertEqual(host.frame(ofText: "a"), rect(5, 5, 10, 20))
        XCTAssertEqual(host.frame(ofText: "b"), rect(25, 5, 10, 20))
    }

    func testEnvironmentReachesDescendants() {
        let text = String(repeating: "a", count: 10)
        let host = show(VStack { Text(text) }.environment(\.lineLimit, 1), width: 50, height: 300)
        XCTAssertEqual(host.frame(ofText: text)?.height, 20)
    }

    func testCustomModifierWithBody() {
        struct Inset: ViewModifier {
            func body(content: Content) -> some View { content.padding(7) }
        }
        let host = show(Text("ab").modifier(Inset()), width: 34, height: 34)
        XCTAssertEqual(host.frame(ofText: "ab"), rect(7, 7, 20, 20))
    }

    func testCustomLayout() {
        struct Diagonal: Layout {
            func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
                subviews.reduce(CGSize.zero) { total, subview in
                    let size = subview.sizeThatFits(.unspecified)
                    return CGSize(width: total.width + size.width, height: total.height + size.height)
                }
            }

            func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
                var point = bounds.origin
                for subview in subviews {
                    let size = subview.sizeThatFits(.unspecified)
                    subview.place(at: point, proposal: .unspecified)
                    point.x += size.width
                    point.y += size.height
                }
            }
        }
        let host = show(Diagonal { Text("a"); Text("bc") }, width: 30, height: 40)
        XCTAssertEqual(host.frame(ofText: "a"), rect(0, 0, 10, 20))
        XCTAssertEqual(host.frame(ofText: "bc"), rect(10, 20, 20, 20))
    }

    // MARK: Structure

    func testConditionalAndOptionalContent() {
        struct Sample: View {
            var flag: Bool
            var extra: String?
            var body: some View {
                VStack(spacing: 0) {
                    if flag { Text("yes") } else { Text("no") }
                    if let extra { Text(extra) }
                }
            }
        }
        let host = show(Sample(flag: true, extra: nil))
        XCTAssertEqual(host.texts, ["yes"])
        host.setRoot(Sample(flag: false, extra: "more"))
        host.update()
        XCTAssertEqual(host.texts, ["no", "more"])
    }

    func testForEachLaysOutEachElement() {
        let host = show(VStack(spacing: 0) { ForEach(0..<3) { Text("r\($0)") } }, width: 20, height: 60)
        XCTAssertEqual(host.frame(ofText: "r0")?.minY, 0)
        XCTAssertEqual(host.frame(ofText: "r1")?.minY, 20)
        XCTAssertEqual(host.frame(ofText: "r2")?.minY, 40)
    }

    // MARK: Alignment guides
    //
    // The fake platform has no font metrics, so a line's baseline is four
    // fifths of the way down it: 16 points into a 20-point line.

    func testTextAlignsOnItsFirstAndLastBaselines() {
        // "bbbb" wraps to two lines in 20 points: 20 by 40.
        let first = show(HStack(alignment: .firstTextBaseline, spacing: 0) { Text("a"); Text("bbbb").frame(width: 20) })
        XCTAssertEqual(first.frame(ofText: "a"), rect(185, 130, 10, 20))
        XCTAssertEqual(first.frame(ofText: "bbbb"), rect(195, 130, 20, 40))
        let last = show(HStack(alignment: .lastTextBaseline, spacing: 0) { Text("a"); Text("bbbb").frame(width: 20) })
        XCTAssertEqual(last.frame(ofText: "a"), rect(185, 150, 10, 20))
        XCTAssertEqual(last.frame(ofText: "bbbb"), rect(195, 130, 20, 40))
    }

    func testAStackHasTheBaselinesOfItsText() {
        // The inner stack's first baseline is its first text's, and its last
        // baseline its last text's.
        let first = show(HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("a")
            VStack(spacing: 0) { Text("b"); Text("c") }
        })
        XCTAssertEqual(first.frame(ofText: "a"), rect(190, 130, 10, 20))
        XCTAssertEqual(first.frame(ofText: "b"), rect(200, 130, 10, 20))
        let last = show(HStack(alignment: .lastTextBaseline, spacing: 0) {
            Text("a")
            VStack(spacing: 0) { Text("b"); Text("c") }
        })
        XCTAssertEqual(last.frame(ofText: "a"), rect(190, 150, 10, 20))
        XCTAssertEqual(last.frame(ofText: "c"), rect(200, 150, 10, 20))
    }

    func testFramesAndPaddingCarryTheContentsGuides() {
        // "b" is centred in a frame 60 high, so its baseline is 36 down the
        // frame, and "a" comes down to meet it.
        let framed = show(HStack(alignment: .firstTextBaseline, spacing: 0) { Text("a"); Text("b").frame(height: 60) })
        XCTAssertEqual(framed.frame(ofText: "a"), rect(190, 140, 10, 20))
        XCTAssertEqual(framed.frame(ofText: "b"), rect(200, 140, 10, 20))
        let padded = show(HStack(alignment: .firstTextBaseline, spacing: 0) { Text("a"); Text("b").padding(.top, 10) })
        XCTAssertEqual(padded.frame(ofText: "a"), rect(190, 145, 10, 20))
        XCTAssertEqual(padded.frame(ofText: "b"), rect(200, 145, 10, 20))
    }

    func testAFrameAlignsItsContentByTheContentsGuides() {
        // The text's leading guide is 10 before its edge, so in a
        // leading-aligned frame the text starts 10 in.
        let host = show(Text("a").alignmentGuide(.leading) { _ in -10 }.frame(width: 100, alignment: .leading))
        XCTAssertEqual(host.frame(ofText: "a"), rect(160, 140, 10, 20))
    }

    func testANestedStackReportsItsAlignmentLine() {
        // The inner stack aligns its children 30 from its leading edge (the
        // guide "bbb" sets), and the outer stack puts that line on its own.
        let host = show(VStack(alignment: .leading, spacing: 0) {
            Text("a")
            VStack(alignment: .leading, spacing: 0) {
                Text("bbb").alignmentGuide(.leading) { $0.width }
                Text("c")
            }
        }, width: 40, height: 60)
        XCTAssertEqual(host.frame(ofText: "bbb"), rect(0, 20, 30, 20))
        XCTAssertEqual(host.frame(ofText: "c"), rect(30, 40, 10, 20))
        XCTAssertEqual(host.frame(ofText: "a"), rect(30, 0, 10, 20))
    }

    func testAModifiersFrameIsRecorded() {
        let host = show(Text("a").padding(10).id("padded"))
        var bounds: CGRect?
        host.root.walk { if $0 is _IdentityNode<String> { bounds = $0.layoutBounds } }
        XCTAssertEqual(bounds, rect(185, 130, 30, 40))
        XCTAssertEqual(host.frame(ofText: "a"), rect(195, 140, 10, 20))
    }

    // MARK: Scheduling

    func testAChangeMadeDuringAPassDoesNotAskForAnother() {
        let host = _ViewHost(platform: FakePlatform())
        var requests = 0
        host.scheduleUpdate = { requests += 1 }
        host.size = CGSize(width: 100, height: 100)
        // A geometry reader makes its content once it has a size, which is
        // during the pass.
        host.setRoot(GeometryReader { proxy in Text("w\(Int(proxy.size.width))") })
        XCTAssertEqual(requests, 1)
        host.update()
        XCTAssertEqual(host.texts, ["w100"])
        XCTAssertEqual(requests, 1)
        // A change after the pass asks again.
        host.size = CGSize(width: 50, height: 100)
        XCTAssertEqual(requests, 2)
        host.update()
        XCTAssertEqual(host.texts, ["w50"])
        XCTAssertEqual(requests, 2)
    }
}

// MARK: - State

private final class Capture<Value> {
    var binding: Binding<Value>?
}

private struct Counter: View {
    @State private var count = 0
    let capture: Capture<Int>
    var label = "n"

    var body: some View {
        capture.binding = $count
        return Text("\(label)\(count)")
    }
}

private final class Model: ObservableObject {
    @Published var name = "first"
}

@Observable
private final class Settings {
    var title = "one"
    var unrelated = 0
}

@MainActor
final class RuntimeStateTests: XCTestCase {
    func testChangingStateReevaluatesTheBody() {
        let capture = Capture<Int>()
        let host = show(Counter(capture: capture))
        XCTAssertEqual(host.texts, ["n0"])
        capture.binding?.wrappedValue = 5
        // Nothing changes until the host's next pass.
        XCTAssertEqual(host.texts, ["n0"])
        host.update()
        XCTAssertEqual(host.texts, ["n5"])
    }

    func testStateSurvivesTheParentRebuildingTheView() {
        let capture = Capture<Int>()
        let host = show(Counter(capture: capture, label: "a"))
        capture.binding?.wrappedValue = 3
        host.update()
        // A new value of the same view type at the same place keeps the state.
        host.setRoot(Counter(capture: capture, label: "b"))
        host.update()
        XCTAssertEqual(host.texts, ["b3"])
    }

    func testStateIsDroppedWhenTheViewIsReplaced() {
        struct Switcher: View {
            var showsFirst: Bool
            let capture: Capture<Int>
            var body: some View {
                if showsFirst { Counter(capture: capture, label: "x") } else { Counter(capture: capture, label: "y") }
            }
        }
        let capture = Capture<Int>()
        let host = show(Switcher(showsFirst: true, capture: capture))
        capture.binding?.wrappedValue = 9
        host.update()
        XCTAssertEqual(host.texts, ["x9"])
        host.setRoot(Switcher(showsFirst: false, capture: capture))
        host.update()
        XCTAssertEqual(host.texts, ["y0"])
    }

    func testForEachKeepsStateWithItsElement() {
        struct Rows: View {
            var ids: [Int]
            let captures: [Int: Capture<Int>]
            var body: some View {
                VStack(spacing: 0) {
                    ForEach(ids, id: \.self) { id in Counter(capture: captures[id]!, label: "r\(id)-") }
                }
            }
        }
        let captures = [1: Capture<Int>(), 2: Capture<Int>(), 3: Capture<Int>()]
        let host = show(Rows(ids: [1, 2, 3], captures: captures))
        captures[2]?.binding?.wrappedValue = 7
        host.update()
        XCTAssertEqual(host.texts, ["r1-0", "r2-7", "r3-0"])
        // Reordered, with one element gone: 2 keeps its state, and moves.
        host.setRoot(Rows(ids: [3, 2], captures: captures))
        host.update()
        XCTAssertEqual(host.texts, ["r3-0", "r2-7"])
    }

    func testChangingAnIdentifierRestartsState() {
        let capture = Capture<Int>()
        let host = show(Counter(capture: capture).id("a"))
        capture.binding?.wrappedValue = 4
        host.update()
        XCTAssertEqual(host.texts, ["n4"])
        host.setRoot(Counter(capture: capture).id("a"))
        host.update()
        XCTAssertEqual(host.texts, ["n4"], "the same identifier keeps the state")
        host.setRoot(Counter(capture: capture).id("b"))
        host.update()
        XCTAssertEqual(host.texts, ["n0"], "a new identifier is a new view")
    }

    func testObservableObjectChangeRefreshesItsObservers() {
        struct Label: View {
            @ObservedObject var model: Model
            var body: some View { Text(model.name) }
        }
        let model = Model()
        let host = show(Label(model: model))
        model.name = "second"
        host.update()
        XCTAssertEqual(host.texts, ["second"])
    }

    func testStateObjectIsMadeOnceAndObserved() {
        final class Tally: ObservableObject {
            nonisolated(unsafe) static var made = 0
            @Published var value = 1
            init() { Tally.made += 1 }
        }
        struct Owner: View {
            @StateObject private var tally = Tally()
            let capture: Capture<Int>
            var tag: String
            var body: some View {
                let tally = tally
                capture.binding = Binding(get: { tally.value }, set: { tally.value = $0 })
                return Text("\(tag)\(tally.value)")
            }
        }
        Tally.made = 0
        let capture = Capture<Int>()
        let host = show(Owner(capture: capture, tag: "a"))
        host.setRoot(Owner(capture: capture, tag: "b"))
        host.update()
        XCTAssertEqual(Tally.made, 1)
        capture.binding?.wrappedValue = 4
        host.update()
        XCTAssertEqual(host.texts, ["b4"])
    }

    func testObservationTracksOnlyWhatTheBodyRead() {
        struct Title: View {
            let settings: Settings
            let evaluations: Capture<Int>
            var body: some View {
                evaluations.binding?.wrappedValue += 1
                return Text(settings.title)
            }
        }
        var count = 0
        let evaluations = Capture<Int>()
        evaluations.binding = Binding(get: { count }, set: { count = $0 })
        let settings = Settings()
        let host = show(Title(settings: settings, evaluations: evaluations))
        XCTAssertEqual(count, 1)
        settings.unrelated = 1
        host.update()
        XCTAssertEqual(count, 1, "a property the body did not read must not refresh it")
        settings.title = "two"
        host.update()
        XCTAssertEqual(count, 2)
        XCTAssertEqual(host.texts, ["two"])
    }

    func testEnvironmentValueIsReadThroughTheWrapper() {
        struct Reader: View {
            @Environment(\.lineLimit) private var limit
            var body: some View { Text("limit \(limit ?? -1)") }
        }
        let host = show(Reader().environment(\.lineLimit, 3))
        XCTAssertEqual(host.texts, ["limit 3"])
    }

    func testOneRefreshWhenParentAndChildAreBothDirty() {
        struct Child: View {
            @ObservedObject var model: Model
            let evaluations: Capture<Int>
            var body: some View {
                evaluations.binding?.wrappedValue += 1
                return Text(model.name)
            }
        }
        struct Parent: View {
            @ObservedObject var model: Model
            let evaluations: Capture<Int>
            var body: some View { Child(model: model, evaluations: evaluations) }
        }
        var count = 0
        let evaluations = Capture<Int>()
        evaluations.binding = Binding(get: { count }, set: { count = $0 })
        let model = Model()
        let host = show(Parent(model: model, evaluations: evaluations))
        XCTAssertEqual(count, 1)
        model.name = "changed"
        host.update()
        XCTAssertEqual(count, 2, "the child is updated by its parent's refresh, not a second time on its own")
    }
}
