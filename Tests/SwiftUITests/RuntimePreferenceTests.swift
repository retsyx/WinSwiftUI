import Foundation
import XCTest

@testable import WSUSwiftUI

// preference, transformPreference, onPreferenceChange, onGeometryChange,
// preferredColorScheme and navigationTitle.

/// Collects names in view order.
private struct NamesKey: PreferenceKey {
    static var defaultValue: [String] { [] }
    static func reduce(value: inout [String], nextValue: () -> [String]) {
        value += nextValue()
    }
}

/// A height reported by a child: the largest wins.
private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct Change<Value: Equatable>: Equatable {
    var old: Value
    var new: Value
}

/// Calls of an action, in order.
private final class Calls<Value> {
    private var calls: [Value] = []
    func record(_ value: Value) { calls.append(value) }
    func take() -> [Value] {
        defer { calls.removeAll() }
        return calls
    }
}

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

@MainActor
final class RuntimePreferenceTests: XCTestCase {
    // MARK: Writing and reading

    private struct Names: View {
        var names: [String]
        let calls: Calls<[String]>
        var body: some View {
            VStack {
                ForEach(names, id: \.self) { name in
                    Text(name).preference(key: NamesKey.self, value: [name])
                }
            }
            .onPreferenceChange(NamesKey.self) { calls.record($0) }
        }
    }

    func testPreferencesTravelUpInViewOrderAndTheActionRunsOnlyOnChange() {
        let calls = Calls<[String]>()
        let host = dataFlowShow(Names(names: ["a", "b"], calls: calls))
        XCTAssertEqual(calls.take(), [["a", "b"]])
        XCTAssertEqual(host.root.preference(NamesKey.self), ["a", "b"], "the action does not consume the value")

        host.update()
        dataFlowShow(Names(names: ["a", "b"], calls: calls), in: host)
        XCTAssertEqual(calls.take(), [], "same value, no call")

        dataFlowShow(Names(names: ["b", "a", "c"], calls: calls), in: host)
        XCTAssertEqual(calls.take(), [["b", "a", "c"]])

        dataFlowShow(Names(names: [], calls: calls), in: host)
        XCTAssertEqual(calls.take(), [[]])
        host.update()
        XCTAssertEqual(calls.take(), [])
    }

    func testTheActionDoesNotRunForTheDefaultValue() {
        let calls = Calls<[String]>()
        let host = dataFlowShow(Names(names: [], calls: calls))
        XCTAssertEqual(calls.take(), [], "the content sets nothing but the default")
        dataFlowShow(Names(names: ["x"], calls: calls), in: host)
        XCTAssertEqual(calls.take(), [["x"]])
    }

    func testAWrittenPreferenceReplacesWhatItsContentSet() {
        let view = VStack {
            Text("a").preference(key: NamesKey.self, value: ["a"])
            Text("b").preference(key: NamesKey.self, value: ["b"])
        }
        .preference(key: NamesKey.self, value: ["outer"])
        let host = dataFlowShow(HStack { Text("before").preference(key: NamesKey.self, value: ["before"]); view })
        XCTAssertEqual(host.root.preference(NamesKey.self), ["before", "outer"])
    }

    func testOtherKeysPassThroughAWriter() {
        let host = dataFlowShow(
            Text("a").preference(key: HeightKey.self, value: 12).preference(key: NamesKey.self, value: ["a"]))
        XCTAssertEqual(host.root.preference(HeightKey.self), 12)
        XCTAssertEqual(host.root.preference(NamesKey.self), ["a"])
    }

    func testTransformPreferenceChangesTheValueOfItsContent() {
        let host = dataFlowShow(VStack {
            Text("x").preference(key: NamesKey.self, value: ["x"])
            VStack {
                Text("a").preference(key: NamesKey.self, value: ["a"])
                Text("b").preference(key: NamesKey.self, value: ["b"])
            }
            .transformPreference(NamesKey.self) { $0 = $0.map { $0.uppercased() } + ["!"] }
        })
        XCTAssertEqual(host.root.preference(NamesKey.self), ["x", "A", "B", "!"])
    }

    func testAPreferenceActionThatSetsStateSettles() {
        struct Measured: View {
            let calls: Calls<CGFloat>
            @State private var height: CGFloat = 0
            var body: some View {
                VStack {
                    Text("h\(Int(height))")
                    Color.clear.preference(key: HeightKey.self, value: 42)
                }
                .onPreferenceChange(HeightKey.self) {
                    calls.record($0)
                    height = $0
                }
            }
        }
        let calls = Calls<CGFloat>()
        let host = dataFlowShow(Measured(calls: calls))
        XCTAssertEqual(calls.take(), [42])
        XCTAssertEqual(host.dataFlowTexts, ["h42"])
        host.update()
        XCTAssertEqual(calls.take(), [])
    }

    // MARK: Geometry

    private struct Tracked: View {
        var label: String
        let calls: Calls<Change<CGRect>>
        var body: some View {
            Text(label).onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in
                calls.record(Change(old: old, new: new))
            }
        }
    }

    func testGeometryChangeReportsTheFrameAfterLayoutWhenItChanges() {
        let calls = Calls<Change<CGRect>>()
        let host = dataFlowShow(Tracked(label: "ab", calls: calls))
        // "ab" is 20 x 20, centred in 400 x 300. The first report has the
        // first value as both old and new.
        let first = rect(190, 140, 20, 20)
        XCTAssertEqual(calls.take(), [Change(old: first, new: first)])

        host.update()
        dataFlowShow(Tracked(label: "ab", calls: calls), in: host)
        XCTAssertEqual(calls.take(), [], "laid out again in the same place")

        dataFlowShow(Tracked(label: "abcd", calls: calls), in: host)
        // 40 x 20, centred.
        XCTAssertEqual(calls.take(), [Change(old: first, new: rect(180, 140, 40, 20))])

        host.size = CGSize(width: 100, height: 100)
        host.update()
        XCTAssertEqual(calls.take(), [Change(old: rect(180, 140, 40, 20), new: rect(30, 40, 40, 20))])
        host.update()
        XCTAssertEqual(calls.take(), [])
    }

    func testGeometryInAStackAndTheOneValueForm() {
        let widths = Calls<CGFloat>()
        let frames = Calls<Change<CGRect>>()
        let host = dataFlowShow(VStack(spacing: 0) {
            Text("a")
            Text("bb")
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths.record($0) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.record(Change(old: $0, new: $1)) }
        }, width: 100, height: 100)
        // The stack is 20 x 40, centred at (40, 30); "bb" is its second row.
        XCTAssertEqual(widths.take(), [20])
        XCTAssertEqual(frames.take(), [Change(old: rect(40, 50, 20, 20), new: rect(40, 50, 20, 20))])
        XCTAssertEqual(host.dataFlowTextNode("bb")?.frame, rect(40, 50, 20, 20))
    }

    func testGeometryActionThatSetsStateSettles() {
        struct Echo: View {
            let calls: Calls<CGFloat>
            @State private var width: CGFloat = 0
            var body: some View {
                VStack(spacing: 0) {
                    Text("abc").onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                        calls.record($0)
                        width = $0
                    }
                    Text("w\(Int(width))")
                }
            }
        }
        let calls = Calls<CGFloat>()
        let host = dataFlowShow(Echo(calls: calls))
        XCTAssertEqual(calls.take(), [30])
        XCTAssertEqual(host.dataFlowTexts, ["abc", "w30"])
        host.update()
        XCTAssertEqual(calls.take(), [])
    }

    // MARK: Values for the window

    func testColorSchemeAndTitleArePublishedForTheWindow() {
        let plain = dataFlowShow(Text("x"))
        XCTAssertNil(plain.preferredColorScheme)
        XCTAssertNil(plain.navigationTitle)

        let host = dataFlowShow(VStack {
            Text("a").navigationTitle("Inner").preferredColorScheme(.light)
        }
        .navigationTitle("Outer")
        .preferredColorScheme(.dark))
        XCTAssertEqual(host.preferredColorScheme, .dark)
        XCTAssertEqual(host.navigationTitle?._plainString, "Outer")
    }

    func testANilColorSchemeLetsTheContentsThrough() {
        let host = dataFlowShow(VStack {
            Text("a").preferredColorScheme(nil)
            Text("b").preferredColorScheme(.dark)
        }
        .preferredColorScheme(nil))
        XCTAssertEqual(host.preferredColorScheme, .dark)
    }

    func testTitleFollowsTheView() {
        struct Titled: View {
            var title: String
            var body: some View { Text("x").navigationTitle(title) }
        }
        let host = dataFlowShow(Titled(title: "One"))
        XCTAssertEqual(host.navigationTitle?._plainString, "One")
        dataFlowShow(Titled(title: "Two"), in: host)
        XCTAssertEqual(host.navigationTitle?._plainString, "Two")
    }
}
