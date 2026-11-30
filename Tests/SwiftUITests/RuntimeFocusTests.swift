import Foundation
import Observation
import XCTest

@testable import WSUSwiftUI

// @FocusState with focused(_:) and focused(_:equals:), the host's focus, and
// the focused values: focusedValue, focusedSceneValue, focusedObject,
// focusedSceneObject, @FocusedValue, @FocusedBinding and @FocusedObject.

private enum Field: Hashable {
    case name, email
}

private struct TitleKey: FocusedValueKey {
    typealias Value = String
}

private struct CountKey: FocusedValueKey {
    typealias Value = Binding<Int>
}

extension FocusedValues {
    fileprivate var dataFlowTitle: String? {
        get { self[TitleKey.self] }
        set { self[TitleKey.self] = newValue }
    }

    fileprivate var dataFlowCount: Binding<Int>? {
        get { self[CountKey.self] }
        set { self[CountKey.self] = newValue }
    }
}

private final class Document: ObservableObject {
    @Published var name = "untitled"
}

@Observable
private final class Selection {
    var item = "none"
}

@MainActor
final class RuntimeFocusTests: XCTestCase {
    // MARK: FocusState

    private struct SignUp: View {
        @FocusState private var focus: Field?
        let capture: DataFlowCapture<Field?>
        let evaluations: DataFlowLog
        var showsEmail = true

        var body: some View {
            evaluations.add("body")
            let state = $focus
            capture.binding = Binding(get: { state.wrappedValue }, set: { state.wrappedValue = $0 })
            return VStack {
                Text("name").focused($focus, equals: .name)
                if showsEmail { Text("email").focused($focus, equals: .email) }
                Text("plain")
                Text("focus \(focus.map { "\($0)" } ?? "none")")
            }
        }
    }

    private func focusNode(above text: String, in host: _ViewHost) -> _ViewNode? {
        host.dataFlowNode(_FocusedNode<Field?>.self, above: text)
    }

    func testSettingTheStateMovesFocus() {
        let capture = DataFlowCapture<Field?>(), evaluations = DataFlowLog()
        let host = dataFlowShow(SignUp(capture: capture, evaluations: evaluations))
        var moves: [_ViewNode?] = []
        host.dataFlow.focusDidChange = { moves.append($0) }
        XCTAssertNil(host.focusedNode)
        XCTAssertEqual(host.dataFlowTexts.last, "focus none")
        XCTAssertEqual(evaluations.take(), ["body"])

        capture.binding?.wrappedValue = .name
        XCTAssertNil(host.focusedNode, "focus moves in the next pass")
        host.update()
        XCTAssertTrue(host.focusedNode === focusNode(above: "name", in: host))
        XCTAssertEqual(moves.count, 1, "the platform is told once")
        XCTAssertTrue(moves.first! === host.focusedNode)
        XCTAssertEqual(host.dataFlowTexts.last, "focus name")
        XCTAssertEqual(evaluations.take(), ["body"], "one evaluation for the change; taking focus adds none")
        host.update()
        XCTAssertEqual(evaluations.take(), [])

        capture.binding?.wrappedValue = .email
        host.update()
        XCTAssertTrue(host.focusedNode === focusNode(above: "email", in: host))
        XCTAssertEqual(evaluations.take(), ["body"])

        capture.binding?.wrappedValue = nil
        host.update()
        XCTAssertNil(host.focusedNode)
        XCTAssertEqual(host.dataFlowTexts.last, "focus none")
        XCTAssertEqual(evaluations.take(), ["body"])
        host.update()
        XCTAssertEqual(evaluations.take(), [])
    }

    func testMovingFocusWritesTheState() {
        let capture = DataFlowCapture<Field?>(), evaluations = DataFlowLog()
        let host = dataFlowShow(SignUp(capture: capture, evaluations: evaluations))
        _ = evaluations.take()

        // The platform focuses the control inside the bound view.
        let email = host.dataFlowTextNode("email")!
        XCTAssertTrue(host.requestFocus(email))
        XCTAssertTrue(host.focusedNode === email)
        XCTAssertEqual(capture.binding?.wrappedValue, .email, "written at once")
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "focus email")
        XCTAssertEqual(evaluations.take(), ["body"])
        XCTAssertTrue(host.focusedNode === email, "the state agreeing does not move focus")

        // Focus moves to a view with no binding: the state is cleared.
        host.requestFocus(host.dataFlowTextNode("plain")!)
        XCTAssertEqual(capture.binding?.wrappedValue, Field?.none)
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "focus none")
        XCTAssertEqual(evaluations.take(), ["body"])

        host.requestFocus(host.dataFlowTextNode("name")!)
        XCTAssertEqual(capture.binding?.wrappedValue, .name)
        host.resignFocus()
        XCTAssertNil(host.focusedNode)
        XCTAssertEqual(capture.binding?.wrappedValue, Field?.none)
        host.update()
        XCTAssertEqual(evaluations.take(), ["body"], "two writes before the pass, one evaluation")
        XCTAssertEqual(host.dataFlowTexts.last, "focus none")
    }

    func testAFocusedViewThatDisappearsTakesFocusWithIt() {
        let capture = DataFlowCapture<Field?>(), evaluations = DataFlowLog()
        let host = dataFlowShow(SignUp(capture: capture, evaluations: evaluations))
        host.requestFocus(host.dataFlowTextNode("email")!)
        host.update()
        let removed = host.dataFlowTextNode("email")!

        dataFlowShow(SignUp(capture: capture, evaluations: evaluations, showsEmail: false), in: host)
        XCTAssertNil(host.focusedNode)
        XCTAssertEqual(capture.binding?.wrappedValue, Field?.none)
        XCTAssertEqual(host.dataFlowTexts.last, "focus none")
        XCTAssertFalse(host.requestFocus(removed), "an unmounted node cannot take focus")
    }

    func testBooleanFocusStates() {
        struct Rename: View {
            @FocusState private var isEditing: Bool
            @FocusState private var isSearching: Bool
            let editing: DataFlowCapture<Bool>
            let searching: DataFlowCapture<Bool>
            var body: some View {
                let editingState = $isEditing, searchingState = $isSearching
                editing.binding = Binding(get: { editingState.wrappedValue }, set: { editingState.wrappedValue = $0 })
                searching.binding = Binding(get: { searchingState.wrappedValue }, set: { searchingState.wrappedValue = $0 })
                return VStack {
                    Text("editor").focused($isEditing)
                    Text("search").focused($isSearching)
                    Text("\(isEditing) \(isSearching)")
                }
            }
        }
        let editing = DataFlowCapture<Bool>(), searching = DataFlowCapture<Bool>()
        let host = dataFlowShow(Rename(editing: editing, searching: searching))
        XCTAssertEqual(host.dataFlowTexts.last, "false false")

        editing.binding?.wrappedValue = true
        host.update()
        XCTAssertTrue(host.focusedNode === host.dataFlowNode(_FocusedNode<Bool>.self, above: "editor"))
        XCTAssertEqual(host.dataFlowTexts.last, "true false")

        // Focusing the other view clears the first state.
        searching.binding?.wrappedValue = true
        host.update()
        XCTAssertTrue(host.focusedNode === host.dataFlowNode(_FocusedNode<Bool>.self, above: "search"))
        XCTAssertEqual(editing.binding?.wrappedValue, false)
        XCTAssertEqual(host.dataFlowTexts.last, "false true")

        // Setting the state to false gives focus up.
        searching.binding?.wrappedValue = false
        host.update()
        XCTAssertNil(host.focusedNode)
        XCTAssertEqual(host.dataFlowTexts.last, "false false")
    }

    // MARK: Focused values

    private struct TitleReader: View {
        @FocusedValue(\.dataFlowTitle) private var title
        let evaluations: DataFlowLog
        var body: some View {
            evaluations.add("reader")
            return Text("reader \(title ?? "none")")
        }
    }

    private struct Panels: View {
        var sceneTitle: String?
        var titleOfA = "A"
        let evaluations: DataFlowLog
        var body: some View {
            VStack {
                Text("a").focusedValue(\.dataFlowTitle, titleOfA)
                VStack { Text("b") }.focusedValue(\.dataFlowTitle, "B")
                Text("plain")
                TitleReader(evaluations: evaluations)
            }
            .focusedSceneValue(\.dataFlowTitle, sceneTitle)
        }
    }

    func testFocusedValuesFollowFocus() {
        let evaluations = DataFlowLog()
        let host = dataFlowShow(Panels(evaluations: evaluations))
        var announced = 0
        host.dataFlow.focusedValuesDidChange = { announced += 1 }
        XCTAssertEqual(host.dataFlowTexts.last, "reader none")
        XCTAssertEqual(evaluations.take(), ["reader"])
        host.update()
        XCTAssertEqual(evaluations.take(), [])

        host.requestFocus(host.dataFlowTextNode("a")!)
        XCTAssertEqual(host.focusedValues.dataFlowTitle, "A")
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "reader A")
        XCTAssertEqual(evaluations.take(), ["reader"])

        // Focus on a node inside the publisher counts.
        host.requestFocus(host.dataFlowTextNode("b")!)
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "reader B")
        XCTAssertEqual(evaluations.take(), ["reader"])

        host.requestFocus(host.dataFlowTextNode("plain")!)
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "reader none")
        XCTAssertEqual(evaluations.take(), ["reader"])

        host.resignFocus()
        host.update()
        XCTAssertEqual(evaluations.take(), [], "no focus and no value, as before")
        XCTAssertEqual(announced, 3)
    }

    func testAPublishedValueThatChangesRefreshesTheReader() {
        let evaluations = DataFlowLog()
        let host = dataFlowShow(Panels(evaluations: evaluations))
        host.requestFocus(host.dataFlowTextNode("a")!)
        host.update()
        _ = evaluations.take()

        // The parent rebuilds everything: the reader is updated with it, and
        // reads the new value the first time.
        dataFlowShow(Panels(titleOfA: "A2", evaluations: evaluations), in: host)
        XCTAssertEqual(host.dataFlowTexts.last, "reader A2")
        XCTAssertEqual(evaluations.take(), ["reader"])
        dataFlowShow(Panels(titleOfA: "A2", evaluations: evaluations), in: host)
        XCTAssertEqual(evaluations.take(), ["reader"], "updated by its parent, but not refreshed again")
    }

    func testSceneValuesApplyWithoutFocusAndViewValuesWin() {
        let evaluations = DataFlowLog()
        let host = dataFlowShow(Panels(sceneTitle: "S", evaluations: evaluations))
        XCTAssertEqual(host.dataFlowTexts.last, "reader S")
        XCTAssertEqual(evaluations.take(), ["reader"])

        host.requestFocus(host.dataFlowTextNode("a")!)
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "reader A")

        host.requestFocus(host.dataFlowTextNode("plain")!)
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "reader S")

        // A nil scene value withdraws it.
        dataFlowShow(Panels(sceneTitle: nil, evaluations: evaluations), in: host)
        XCTAssertEqual(host.dataFlowTexts.last, "reader none")
    }

    func testAPublisherThatDisappearsWithdrawsItsValue() {
        struct Withdrawing: View {
            var publishes: Bool
            let evaluations: DataFlowLog
            var body: some View {
                VStack {
                    if publishes { Text("p").focusedSceneValue(\.dataFlowTitle, "P") }
                    TitleReader(evaluations: evaluations)
                }
            }
        }
        let evaluations = DataFlowLog()
        let host = dataFlowShow(Withdrawing(publishes: true, evaluations: evaluations))
        XCTAssertEqual(host.dataFlowTexts.last, "reader P")
        dataFlowShow(Withdrawing(publishes: false, evaluations: evaluations), in: host)
        XCTAssertEqual(host.dataFlowTexts.last, "reader none")
    }

    func testFocusedObjectRefreshesWhenTheObjectChanges() {
        struct Reader: View {
            @FocusedObject private var document: Document?
            let evaluations: DataFlowLog
            var body: some View {
                evaluations.add("reader")
                return Text("doc \(document?.name ?? "none")")
            }
        }
        struct Window: View {
            let document: Document
            let evaluations: DataFlowLog
            var body: some View {
                VStack { Reader(evaluations: evaluations) }.focusedSceneObject(document)
            }
        }
        let document = Document(), evaluations = DataFlowLog()
        let host = dataFlowShow(Window(document: document, evaluations: evaluations))
        XCTAssertEqual(host.dataFlowTexts, ["doc untitled"])
        XCTAssertEqual(evaluations.take(), ["reader"])
        document.name = "plans"
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["doc plans"])
        XCTAssertEqual(evaluations.take(), ["reader"])
        host.update()
        XCTAssertEqual(evaluations.take(), [])
    }

    func testFocusedObservableObjectAndViewObject() {
        struct Reader: View {
            @FocusedValue(Selection.self) private var selection
            @FocusedObject private var document: Document?
            var body: some View {
                Text("\(selection?.item ?? "none") \(document?.name ?? "none")")
            }
        }
        let selection = Selection(), document = Document()
        let host = dataFlowShow(VStack {
            Text("field").focusedValue(selection).focusedObject(document)
            Reader()
        })
        XCTAssertEqual(host.dataFlowTexts.last, "none none", "view values need focus")
        host.requestFocus(host.dataFlowTextNode("field")!)
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "none untitled")
        selection.item = "row 2"
        host.update()
        XCTAssertEqual(host.dataFlowTexts.last, "row 2 untitled", "the reader's body tracks the @Observable object")
    }

    func testFocusedBindingWritesThroughAndFollowsTheValue() {
        struct Counter: View {
            @State private var count = 1
            var body: some View {
                Text("source \(count)").focusedSceneValue(\.dataFlowCount, $count)
            }
        }
        struct Reader: View {
            @FocusedBinding(\.dataFlowCount) private var count: Int?
            let capture: DataFlowCapture<Int?>
            let evaluations: DataFlowLog
            var body: some View {
                evaluations.add("reader")
                capture.binding = $count
                return Text("reader \(count.map { "\($0)" } ?? "none")")
            }
        }
        let capture = DataFlowCapture<Int?>(), evaluations = DataFlowLog()
        let host = dataFlowShow(VStack {
            Counter()
            Reader(capture: capture, evaluations: evaluations)
        })
        XCTAssertEqual(host.dataFlowTexts, ["source 1", "reader 1"])
        XCTAssertEqual(evaluations.take(), ["reader"])

        capture.binding?.wrappedValue = 5
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["source 5", "reader 5"])
        XCTAssertEqual(evaluations.take(), ["reader"])
        host.update()
        XCTAssertEqual(evaluations.take(), [])
    }
}
