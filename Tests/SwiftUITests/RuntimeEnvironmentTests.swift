import Foundation
import Observation
import XCTest

@testable import WSUSwiftUI

// Environment objects, @Bindable, the style-writing modifiers, the modifiers
// that register handlers for the platform layer, and transactions.

private final class Account: ObservableObject {
    @Published var name = "ada"
}

@Observable
private final class Preferences {
    var theme = "light"
}

@Observable
private final class Session {
    var user = ""
}

@MainActor
final class RuntimeEnvironmentTests: XCTestCase {
    // MARK: Objects in the environment

    func testEnvironmentObjectReachesDescendantsAndRefreshesThem() {
        struct Badge: View {
            @EnvironmentObject private var account: Account
            let evaluations: DataFlowLog
            var body: some View {
                evaluations.add("badge")
                return Text("user \(account.name)")
            }
        }
        let account = Account(), evaluations = DataFlowLog()
        let host = dataFlowShow(VStack { Badge(evaluations: evaluations) }.environmentObject(account))
        XCTAssertEqual(host.dataFlowTexts, ["user ada"])
        XCTAssertEqual(evaluations.take(), ["badge"])
        account.name = "grace"
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["user grace"])
        XCTAssertEqual(evaluations.take(), ["badge"])
        host.update()
        XCTAssertEqual(evaluations.take(), [])
    }

    func testObservableObjectInTheEnvironment() {
        struct Themed: View {
            @Environment(Preferences.self) private var preferences
            @Environment(Session.self) private var missing: Session?
            var body: some View { Text("\(preferences.theme) \(missing == nil)") }
        }
        let preferences = Preferences()
        let host = dataFlowShow(VStack { Themed() }.environment(preferences))
        XCTAssertEqual(host.dataFlowTexts, ["light true"])
        preferences.theme = "dark"
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["dark true"])
    }

    func testBindableMakesBindingsThatWriteThroughAndRefresh() {
        struct Editor: View {
            @Bindable var preferences: Preferences
            let capture: DataFlowCapture<String>
            var body: some View {
                capture.binding = $preferences.theme
                return Text("theme \(preferences.theme)")
            }
        }
        let preferences = Preferences(), capture = DataFlowCapture<String>()
        let host = dataFlowShow(Editor(preferences: preferences, capture: capture))
        capture.binding?.wrappedValue = "sepia"
        XCTAssertEqual(preferences.theme, "sepia")
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["theme sepia"])
    }

    // MARK: Styles and other values for descendants

    private struct Outlined: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    func testStylesReachTheViewsInsideAndTheNearestWins() {
        let host = dataFlowShow(VStack {
            Text("inner").buttonStyle(.bordered)
            Text("custom").buttonStyle(Outlined())
            Text("outer")
        }
        .buttonStyle(.plain)
        .toggleStyle(.switch)
        .pickerStyle(.segmented)
        .textFieldStyle(.roundedBorder)
        .menuStyle(.button)
        .formStyle(.grouped))
        let inner = host.dataFlowTextNode("inner")!.environment
        let custom = host.dataFlowTextNode("custom")!.environment
        let outer = host.dataFlowTextNode("outer")!.environment
        XCTAssertTrue(inner._buttonStyle is BorderedButtonStyle)
        XCTAssertTrue(custom._buttonStyle is Outlined)
        XCTAssertTrue(outer._buttonStyle is PlainButtonStyle)
        XCTAssertTrue(outer._toggleStyle is SwitchToggleStyle)
        XCTAssertTrue(outer._pickerStyle is SegmentedPickerStyle)
        XCTAssertTrue(outer._textFieldStyle is RoundedBorderTextFieldStyle)
        XCTAssertTrue(outer._menuStyle is ButtonMenuStyle)
        XCTAssertTrue(outer._formStyle is GroupedFormStyle)
        XCTAssertTrue(inner._toggleStyle is SwitchToggleStyle, "other kinds pass through")
        XCTAssertNil(dataFlowShow(Text("bare")).dataFlowTextNode("bare")?.environment._buttonStyle)
    }

    func testValueModifiersReachTheViewsInside() {
        let host = dataFlowShow(VStack { Text("x") }
            .controlSize(.small)
            .tint(Color.red)
            .foregroundStyle(.blue)
            .font(.title)
            .disabled(true))
        let environment = host.dataFlowTextNode("x")!.environment
        XCTAssertEqual(environment.controlSize, .small)
        XCTAssertNotNil(environment._tint)
        XCTAssertEqual(environment._foregroundStyles.count, 1)
        XCTAssertNotNil(environment.font)
        XCTAssertFalse(environment.isEnabled)
    }

    // MARK: Handlers for the platform layer

    func testTagIsReachableAndReplacedOnUpdate() {
        struct Row: View {
            var tag: String
            var body: some View { Text("row").tag(tag) }
        }
        let host = dataFlowShow(Row(tag: "a"))
        XCTAssertEqual(host.dataFlowNode(_TagNode<String>.self, above: "row")?.tag, "a")
        dataFlowShow(Row(tag: "b"), in: host)
        XCTAssertEqual(host.dataFlowNodes((any _AnyTagNode).self).map(\.anyTag), [AnyHashable("b")])
    }

    func testHelpTextIsReachableAndReplacedOnUpdate() {
        struct Tipped: View {
            var tip: String
            var body: some View { Text("x").help(tip) }
        }
        let host = dataFlowShow(Tipped(tip: "first"))
        XCTAssertEqual(host.dataFlowNode(_HelpNode.self, above: "x")?.helpText._plainString, "first")
        dataFlowShow(Tipped(tip: "second"), in: host)
        XCTAssertEqual(host.dataFlowNode(_HelpNode.self, above: "x")?.helpText._plainString, "second")
    }

    func testHoverHandlerIsReachableAndReplacedOnUpdate() {
        struct Hovered: View {
            var label: String
            let log: DataFlowLog
            var body: some View { Text("x").onHover { log.add("\(label) \($0)") } }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Hovered(label: "a", log: log))
        XCTAssertEqual(log.take(), [], "nothing until the pointer moves")
        host.dataFlowNode(_HoverNode.self, above: "x")?.hoverChanged(true)
        XCTAssertEqual(log.take(), ["a true"])
        dataFlowShow(Hovered(label: "b", log: log), in: host)
        host.dataFlowNode(_HoverNode.self, above: "x")?.hoverChanged(false)
        XCTAssertEqual(log.take(), ["b false"])
    }

    func testSubmitActionsAreInTheEnvironmentInnermostFirst() {
        struct Fields: View {
            var label: String
            let log: DataFlowLog
            var body: some View {
                VStack {
                    Text("field").onSubmit { log.add("inner \(label)") }
                }
                .onSubmit(of: .search) { log.add("search") }
                .onSubmit { log.add("outer") }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Fields(label: "a", log: log))
        XCTAssertEqual(log.take(), [])
        host.dataFlowTextNode("field")?.environment._submit(.text)
        XCTAssertEqual(log.take(), ["inner a", "outer"])
        host.dataFlowTextNode("field")?.environment._submit(.search)
        XCTAssertEqual(log.take(), ["search"])
        dataFlowShow(Fields(label: "b", log: log), in: host)
        host.dataFlowTextNode("field")?.environment._submit(.text)
        XCTAssertEqual(log.take(), ["inner b", "outer"])
    }

    func testExitAndDeleteCommandsGoToTheNearestHandler() {
        struct Editor: View {
            var label: String
            var innerHandles = true
            let log: DataFlowLog
            var body: some View {
                VStack {
                    Text("field").onExitCommand(perform: innerHandles ? { log.add("exit inner \(label)") } : nil)
                    Text("other")
                }
                .onExitCommand { log.add("exit outer") }
                .onDeleteCommand { log.add("delete \(label)") }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Editor(label: "a", log: log))
        XCTAssertEqual(log.take(), [])
        let field = host.dataFlowTextNode("field")!, other = host.dataFlowTextNode("other")!
        _commandAction(.exit, for: field)?()
        _commandAction(.exit, for: other)?()
        _commandAction(.delete, for: field)?()
        XCTAssertEqual(log.take(), ["exit inner a", "exit outer", "delete a"])

        dataFlowShow(Editor(label: "b", log: log), in: host)
        _commandAction(.exit, for: field)?()
        _commandAction(.delete, for: other)?()
        XCTAssertEqual(log.take(), ["exit inner b", "delete b"])

        // A nil action does not handle the command; it goes on up.
        dataFlowShow(Editor(label: "c", innerHandles: false, log: log), in: host)
        _commandAction(.exit, for: field)?()
        XCTAssertEqual(log.take(), ["exit outer"])
        XCTAssertNil(_commandAction(.exit, for: host.root))
    }

    func testOpenURLAndExternalEventsAreReachableAndReplacedOnUpdate() {
        struct Window: View {
            var label: String
            let log: DataFlowLog
            var body: some View {
                Text("x")
                    .handlesExternalEvents(preferring: ["*"], allowing: [label])
                    .onOpenURL { log.add("\(label) \($0.lastPathComponent)") }
            }
        }
        let log = DataFlowLog(), url = URL(fileURLWithPath: "/projects/plan.lad")
        let host = dataFlowShow(Window(label: "a", log: log))
        XCTAssertEqual(host.openURLActions.count, 1)
        host.openURLActions.forEach { $0(url) }
        XCTAssertEqual(log.take(), ["a plan.lad"])
        XCTAssertEqual(host.dataFlowNode(_ExternalEventsNode.self, above: "x")?.allowing, ["a"])
        XCTAssertEqual(host.dataFlowNode(_ExternalEventsNode.self, above: "x")?.preferring, ["*"])

        dataFlowShow(Window(label: "b", log: log), in: host)
        host.openURLActions.forEach { $0(url) }
        XCTAssertEqual(log.take(), ["b plan.lad"])
        XCTAssertEqual(host.dataFlowNode(_ExternalEventsNode.self, above: "x")?.allowing, ["b"])
    }

    // MARK: Transactions and animation

    func testTransactionAndAnimationModifiersChangeNothingYet() {
        struct Animated: View {
            var value: Int
            var body: some View {
                Text("v\(value)")
                    .animation(.easeIn, value: value)
                    .transaction { $0.disablesAnimations = true }
            }
        }
        let host = dataFlowShow(Animated(value: 1))
        // Laid out as the bare text: 20 x 20, centred in 400 x 300.
        XCTAssertEqual(host.dataFlowTextNode("v1")?.frame, CGRect(x: 190, y: 140, width: 20, height: 20))
        let animation = host.dataFlowNode(_AnimationNode<Int>.self, above: "v1")
        XCTAssertEqual(animation?.animation, .easeIn)
        XCTAssertEqual(animation?.value, 1)
        XCTAssertEqual(host.dataFlowNode(_TransactionNode.self, above: "v1")?.transaction(from: Transaction()).disablesAnimations, true)

        dataFlowShow(Animated(value: 2), in: host)
        XCTAssertEqual(host.dataFlowTexts, ["v2"], "the change applies at once")
        XCTAssertEqual(host.dataFlowNode(_AnimationNode<Int>.self, above: "v2")?.value, 2)
    }

    func testAnimatedStateChangesApplyInTheNextPass() {
        let capture = DataFlowCapture<Int>()
        struct Counter: View {
            @State private var count = 0
            let capture: DataFlowCapture<Int>
            var body: some View {
                capture.binding = $count
                return Text("n\(count)")
            }
        }
        let host = dataFlowShow(Counter(capture: capture))
        withAnimation(.spring) { capture.binding?.wrappedValue = 1 }
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["n1"])
        capture.binding?.animation(.linear).wrappedValue = 2
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["n2"])
        withTransaction(Transaction(animation: .default)) { capture.binding?.wrappedValue = 3 }
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["n3"])
    }
}
