import Observation
import WSUCombine
import XCTest

@testable import WSUSwiftUI

/// What the bodies in these tests record, in the order they are evaluated.
private let log = DataFlowLog()

@Observable
private final class Model: @unchecked Sendable {
    var name = "model"
    var other = 0
}

private final class Store: ObservableObject {
    @Published var count = 0
}

private struct UnreadKey: EnvironmentKey {
    static let defaultValue = 0
}

private struct ActionKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    fileprivate var number: Int {
        get { self[UnreadKey.self] }
        set { self[UnreadKey.self] = newValue }
    }

    fileprivate var action: () -> Void {
        get { self[ActionKey.self] }
        set { self[ActionKey.self] = newValue }
    }
}

/// A row that is equal to another by its title only. Its `==` runs outside
/// the main actor, as `Equatable` asks.
private struct Row: View, Equatable {
    let title: String
    var ignored = 0
    @State private var taps = 0
    static nonisolated(unsafe) var tap: (() -> Void)?

    nonisolated static func == (one: Self, other: Self) -> Bool { one.title == other.title }

    var body: some View {
        let _ = log.add(title)
        let _ = Self.tap = { taps += 1 }
        Text("\(title) \(ignored) \(taps)")
    }
}

/// Evaluated whenever the view above it is.
private struct Plain: View {
    let name: String

    var body: some View {
        let _ = log.add(name)
        Text(name)
    }
}

@MainActor
final class EquatableViewTests: XCTestCase {
    override func setUp() async throws { _ = log.take() }

    func testAnEqualValueIsNotEvaluatedAgain() {
        let host = dataFlowShow(Row(title: "a", ignored: 1).equatable())
        XCTAssertEqual(log.take(), ["a"])

        dataFlowShow(Row(title: "a", ignored: 2).equatable(), in: host)
        XCTAssertEqual(log.take(), [])
        // The view stays the one its content was made from.
        XCTAssertEqual(host.dataFlowTexts, ["a 1 0"])

        dataFlowShow(Row(title: "b", ignored: 3).equatable(), in: host)
        XCTAssertEqual(log.take(), ["b"])
        XCTAssertEqual(host.dataFlowTexts, ["b 3 0"])
    }

    func testAViewThatIsEquatableIsEvaluatedAgainWithoutTheModifier() {
        let host = dataFlowShow(Row(title: "a"))
        dataFlowShow(Row(title: "a"), in: host)
        XCTAssertEqual(log.take(), ["a", "a"])
    }

    func testItsOwnStateUpdatesIt() {
        let host = dataFlowShow(Row(title: "a").equatable())
        _ = log.take()
        Row.tap?()
        host.update()
        XCTAssertEqual(log.take(), ["a"])
        XCTAssertEqual(host.dataFlowTexts, ["a 0 1"])

        // The state outlives equal and unequal values alike.
        dataFlowShow(Row(title: "a").equatable(), in: host)
        XCTAssertEqual(host.dataFlowTexts, ["a 0 1"])
        dataFlowShow(Row(title: "b").equatable(), in: host)
        XCTAssertEqual(host.dataFlowTexts, ["b 0 1"])
    }

    func testNothingUnderItIsVisited() {
        struct Outer: View, Equatable {
            var body: some View {
                VStack { Plain(name: "one"); HStack { Plain(name: "two") } }
            }
        }
        let host = dataFlowShow(VStack { Outer().equatable(); Plain(name: "beside") })
        XCTAssertEqual(log.take(), ["one", "two", "beside"])
        dataFlowShow(VStack { Outer().equatable(); Plain(name: "beside") }, in: host)
        XCTAssertEqual(log.take(), ["beside"])
    }

    func testWhatIsObservedUnderItUpdatesIt() {
        struct Observing: View, Equatable {
            let model: Model
            @ObservedObject var store: Store
            nonisolated static func == (one: Self, other: Self) -> Bool { one.model === other.model }

            var body: some View {
                let _ = log.add("observing")
                VStack {
                    Text("\(model.name) \(store.count)")
                    Plain(name: "below")
                }
            }
        }
        let model = Model(), store = Store()
        let host = dataFlowShow(Observing(model: model, store: store).equatable())
        dataFlowShow(Observing(model: model, store: store).equatable(), in: host)
        XCTAssertEqual(log.take(), ["observing", "below"])

        model.name = "renamed"
        host.update()
        XCTAssertEqual(host.dataFlowTexts.first, "renamed 0")
        XCTAssertEqual(log.take(), ["observing", "below"])
        model.other += 1
        host.update()
        XCTAssertEqual(log.take(), [])
        store.count = 3
        host.update()
        XCTAssertEqual(host.dataFlowTexts.first, "renamed 3")
    }

    /// A change under an equatable view is not lost when the view above it
    /// is evaluated in the same pass.
    func testAChangeUnderItInTheSamePassAsOneAbove() {
        struct Parent: View {
            var number: Int
            var body: some View { Row(title: "b").equatable().environment(\.number, number) }
        }
        let host = dataFlowShow(Parent(number: 1))
        _ = log.take()
        Row.tap?()
        dataFlowShow(Parent(number: 2), in: host)
        XCTAssertEqual(log.take(), ["b"])
        XCTAssertEqual(host.dataFlowTexts, ["b 0 1"])
    }

    func testAChangedEnvironmentReachesOnlyWhatReadsIt() {
        struct Reader: View {
            @Environment(\.number) private var number
            var body: some View {
                let _ = log.add("reader")
                Text("number \(number)")
                Plain(name: "under reader")
            }
        }
        struct Outer: View, Equatable {
            var body: some View {
                let _ = log.add("outer")
                VStack {
                    Plain(name: "plain")
                    Reader()
                    ForEach(0..<2) { Plain(name: "row \($0)") }
                }
            }
        }
        func content(_ number: Int, lineSpacing: CGFloat = 0) -> some View {
            Outer().equatable().environment(\.number, number).environment(\.lineSpacing, lineSpacing)
        }
        let host = dataFlowShow(content(1))
        XCTAssertEqual(log.take(), ["outer", "plain", "reader", "under reader", "row 0", "row 1"])

        dataFlowShow(content(1), in: host)
        XCTAssertEqual(log.take(), [])
        dataFlowShow(content(2), in: host)
        XCTAssertEqual(log.take(), ["reader", "under reader"])
        XCTAssertTrue(host.dataFlowTexts.contains("number 2"))
        // Something that no view reads changes nothing.
        dataFlowShow(content(2, lineSpacing: 3), in: host)
        XCTAssertEqual(log.take(), [])
    }

    /// Text takes its font from the environment, without a body.
    func testAChangedFontReachesTheTextUnderIt() {
        let host = dataFlowShow(Row(title: "a").equatable().font(.body))
        dataFlowShow(Row(title: "a").equatable().font(.title), in: host)
        XCTAssertEqual(log.take(), ["a"])
        XCTAssertEqual(host.dataFlowNodes(_TextNode.self).first?.environment.font, .title)
    }

    /// An action set in a body is a new closure each time the body runs.
    /// What reads it is given the new one; the rest is left alone.
    func testAClosureInTheEnvironment() {
        final class Kept { var run: (() -> Void)? }
        struct Reader: View, Equatable {
            let kept: Kept
            @Environment(\.action) private var action
            nonisolated static func == (one: Self, other: Self) -> Bool { true }
            var body: some View {
                let _ = log.add("reader")
                let _ = kept.run = action
                Plain(name: "under reader")
            }
        }
        struct Parent: View {
            let count: Int
            let kept: Kept
            var body: some View {
                VStack {
                    Row(title: "row").equatable()
                    Reader(kept: kept).equatable()
                }
                .environment(\.action) { [count] in log.add("ran \(count)") }
            }
        }
        let kept = Kept()
        let host = dataFlowShow(Parent(count: 1, kept: kept))
        XCTAssertEqual(log.take(), ["row", "reader", "under reader"])
        dataFlowShow(Parent(count: 2, kept: kept), in: host)
        XCTAssertEqual(log.take(), ["reader", "under reader"])
        kept.run?()
        XCTAssertEqual(log.take(), ["ran 2"])
    }

    func testNestedInForEachWithIdentifiers() {
        struct Section: View, Equatable {
            let titles: [String]
            var body: some View {
                let _ = log.add("section \(titles.count)")
                VStack { ForEach(titles, id: \.self) { Row(title: $0).equatable().id($0) } }
            }
        }
        struct List: View {
            let sections: [[String]]
            var body: some View {
                VStack { ForEach(sections, id: \.first) { Section(titles: $0).equatable() } }
            }
        }
        let host = dataFlowShow(List(sections: [["a", "b"], ["c"]]))
        XCTAssertEqual(log.take(), ["section 2", "a", "b", "section 1", "c"])
        // One more row in the second section makes that section and that row.
        dataFlowShow(List(sections: [["a", "b"], ["c", "d"]]), in: host)
        XCTAssertEqual(log.take(), ["section 2", "d"])
        XCTAssertEqual(host.dataFlowTexts, ["a 0 0", "b 0 0", "c 0 0", "d 0 0"])
        dataFlowShow(List(sections: [["c", "d"]]), in: host)
        XCTAssertEqual(log.take(), [])
        XCTAssertEqual(host.dataFlowTexts, ["c 0 0", "d 0 0"])
    }

    /// Two views' bindings to one value are equal whatever it was, so `==`
    /// cannot tell that it changed.
    func testAChangedBindingUpdatesIt() {
        struct Field: View, Equatable {
            @Binding var text: String
            nonisolated static func == (one: Self, other: Self) -> Bool { true }
            var body: some View {
                let _ = log.add("field")
                Text(text)
            }
        }
        struct Parent: View {
            @State private var text = "before"
            let capture: DataFlowCapture<String>
            var body: some View {
                let _ = capture.binding = $text
                Field(text: $text).equatable()
            }
        }
        let capture = DataFlowCapture<String>()
        let host = dataFlowShow(Parent(capture: capture))
        dataFlowShow(Parent(capture: capture), in: host)
        XCTAssertEqual(log.take(), ["field"])
        capture.binding?.wrappedValue = "after"
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["after"])
    }

    /// The content of a modifier whose body holds an equatable view changes
    /// though the equatable view does not.
    func testAModifiersContentInsideAnEquatableView() {
        struct Boxed<Content: View>: View, Equatable {
            let content: Content
            nonisolated static func == (one: Self, other: Self) -> Bool { true }
            var body: some View {
                let _ = log.add("boxed")
                VStack { content }
            }
        }
        struct Box: ViewModifier {
            func body(content: Content) -> some View { Boxed(content: content).equatable() }
        }
        let host = dataFlowShow(Text("one").modifier(Box()))
        dataFlowShow(Text("two").modifier(Box()), in: host)
        XCTAssertEqual(host.dataFlowTexts, ["two"])
        XCTAssertEqual(log.take(), ["boxed"])
    }

    /// The closure of a `ForEach` runs after the body that wrote it.
    func testAnObservedValueReadInTheClosureOfAForEach() {
        struct Rows: View, Equatable {
            let model: Model
            nonisolated static func == (one: Self, other: Self) -> Bool { true }
            var body: some View {
                let _ = log.add("rows")
                VStack { ForEach(0..<2) { Text("\($0) \(model.name)") } }
            }
        }
        let model = Model()
        let host = dataFlowShow(Rows(model: model).equatable())
        XCTAssertEqual(host.dataFlowTexts, ["0 model", "1 model"])
        model.name = "new"
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["0 new", "1 new"])
        XCTAssertEqual(log.take(), ["rows"])
    }

    /// The bodies a control makes from its style are not kept back by an
    /// environment that alone changed.
    func testAStyleChangedAboveIt() {
        struct Labelled: View, Equatable {
            var body: some View { Label("name", systemImage: "star") }
        }
        struct Parent: View {
            let hidesIcon: Bool
            var body: some View {
                if hidesIcon { Text("other") }
                Labelled().equatable().environment(\.isEnabled, !hidesIcon).font(hidesIcon ? .body : .title)
            }
        }
        let host = dataFlowShow(Parent(hidesIcon: false))
        dataFlowShow(Parent(hidesIcon: true), in: host)
        XCTAssertEqual(host.dataFlowNodes(_TextNode.self).last?.environment.font, .body)
        XCTAssertEqual(host.dataFlowNodes(_TextNode.self).last?.environment.isEnabled, false)
    }

    /// A layout is not run again for an equal value.
    func testAnEqualValueKeepsItsLayout() {
        final class Counter: @unchecked Sendable { var count = 0 }
        struct Counting: Layout {
            let counter: Counter
            func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
                counter.count += 1
                return CGSize(width: 50, height: 50)
            }
            func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
        }
        struct Laid: View, Equatable {
            let counter: Counter
            nonisolated static func == (one: Self, other: Self) -> Bool { true }
            var body: some View { Counting(counter: counter) { Text("a") } }
        }
        let counter = Counter()
        let host = dataFlowShow(VStack { Text("x"); Laid(counter: counter).equatable() })
        counter.count = 0
        dataFlowShow(VStack { Text("y"); Laid(counter: counter).equatable() }, in: host)
        XCTAssertEqual(counter.count, 0)
        dataFlowShow(VStack { Text("y"); Laid(counter: counter) }, in: host)
        XCTAssertGreaterThan(counter.count, 0)
    }
}
