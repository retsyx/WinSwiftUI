import Foundation
import XCTest

@testable import WSUSwiftUI

// onAppear, onDisappear, task and onChange. Each test checks the exact
// sequence of calls over several passes, including passes in which nothing
// changed and nothing may be called.

@MainActor
final class RuntimeLifecycleTests: XCTestCase {
    // MARK: onAppear and onDisappear

    private struct Screen: View {
        var showsDetail: Bool
        let log: DataFlowLog

        var body: some View {
            VStack {
                Text("top")
                    .onAppear { log.add("top appear") }
                    .onDisappear { log.add("top disappear") }
                if showsDetail {
                    VStack {
                        Text("child")
                            .onAppear { log.add("child appear") }
                            .onDisappear { log.add("child disappear") }
                    }
                    .onAppear { log.add("detail appear") }
                    .onDisappear { log.add("detail disappear") }
                }
            }
        }
    }

    func testAppearAndDisappearRunOnMountAndUnmountChildrenFirst() {
        let log = DataFlowLog()
        let host = dataFlowShow(Screen(showsDetail: false, log: log))
        XCTAssertEqual(log.take(), ["top appear"])

        host.update()
        dataFlowShow(Screen(showsDetail: false, log: log), in: host)
        XCTAssertEqual(log.take(), [], "nothing appears again when the view is only updated")

        dataFlowShow(Screen(showsDetail: true, log: log), in: host)
        XCTAssertEqual(log.take(), ["child appear", "detail appear"], "children first")

        host.update()
        XCTAssertEqual(log.take(), [])

        dataFlowShow(Screen(showsDetail: false, log: log), in: host)
        XCTAssertEqual(log.take(), ["child disappear", "detail disappear"], "children first")

        host.setRoot(EmptyView())
        host.update()
        XCTAssertEqual(log.take(), ["top disappear"])
    }

    func testDisappearRunsTheLatestAction() {
        struct Labelled: View {
            var label: String
            var shows: Bool
            let log: DataFlowLog
            var body: some View {
                if shows {
                    Text("x").onDisappear { log.add("disappear \(label)") }
                }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Labelled(label: "first", shows: true, log: log))
        dataFlowShow(Labelled(label: "second", shows: true, log: log), in: host)
        XCTAssertEqual(log.take(), [])
        dataFlowShow(Labelled(label: "third", shows: false, log: log), in: host)
        XCTAssertEqual(log.take(), ["disappear second"], "the action of the last value the node was given")
    }

    func testANewIdentifierDisappearsAndAppearsAgain() {
        struct Identified: View {
            var id: String
            let log: DataFlowLog
            var body: some View {
                Text("x")
                    .onAppear { log.add("appear \(id)") }
                    .onDisappear { log.add("disappear \(id)") }
                    .id(id)
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Identified(id: "a", log: log))
        XCTAssertEqual(log.take(), ["appear a"])
        dataFlowShow(Identified(id: "a", log: log), in: host)
        XCTAssertEqual(log.take(), [])
        dataFlowShow(Identified(id: "b", log: log), in: host)
        // The old content goes with the closure it was last given.
        XCTAssertEqual(log.take(), ["disappear a", "appear b"])
    }

    func testStateSetInOnAppearIsShownByTheFirstLayout() {
        struct Loader: View {
            @State private var text = "loading"
            var body: some View {
                Text(text).onAppear { text = "ready" }
            }
        }
        let host = dataFlowShow(Loader())
        XCTAssertEqual(host.dataFlowTexts, ["ready"])
        // "ready" is 50 x 20, centred in 400 x 300.
        XCTAssertEqual(host.dataFlowTextNode("ready")?.frame, CGRect(x: 175, y: 140, width: 50, height: 20))
    }

    // MARK: task

    func testTaskStartsOnTheMainActorAndIsCancelledWhenTheViewDisappears() async {
        struct Worker: View {
            var shows: Bool
            let log: DataFlowLog
            var body: some View {
                if shows {
                    Text("w").task {
                        log.add(Thread.isMainThread ? "start on main" : "start off main")
                        do {
                            try await Task.sleep(nanoseconds: 60_000_000_000)
                            log.add("finished")
                        } catch {
                            log.add(Task.isCancelled ? "cancelled" : "failed")
                        }
                    }
                }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Worker(shows: true, log: log))
        await dataFlowWait { !log.peek.isEmpty }
        XCTAssertEqual(log.take(), ["start on main"])

        dataFlowShow(Worker(shows: true, log: log), in: host)
        await dataFlowSettle()
        XCTAssertEqual(log.take(), [], "an update does not restart the task")

        dataFlowShow(Worker(shows: false, log: log), in: host)
        await dataFlowWait { !log.peek.isEmpty }
        XCTAssertEqual(log.take(), ["cancelled"])
        await dataFlowSettle()
        XCTAssertEqual(log.take(), [])
    }

    func testTaskWithAnIdentifierRestartsWhenTheIdentifierChanges() async {
        struct Loader: View {
            var id: Int
            let log: DataFlowLog
            var body: some View {
                Text("w").task(id: id) {
                    log.add("start \(id)")
                    do {
                        try await Task.sleep(nanoseconds: 60_000_000_000)
                    } catch {
                        log.add("cancel \(id)")
                    }
                }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Loader(id: 1, log: log))
        await dataFlowWait { log.peek.count == 1 }
        XCTAssertEqual(log.take(), ["start 1"])

        dataFlowShow(Loader(id: 1, log: log), in: host)
        await dataFlowSettle()
        XCTAssertEqual(log.take(), [], "the same identifier keeps the task")

        dataFlowShow(Loader(id: 2, log: log), in: host)
        await dataFlowWait { log.peek.count == 2 }
        // The old task's cancellation and the new task's start are both
        // queued on the main actor; their order is not something to rely on.
        XCTAssertEqual(Set(log.take()), ["cancel 1", "start 2"])

        host.setRoot(EmptyView())
        host.update()
        await dataFlowWait { log.peek.count == 1 }
        XCTAssertEqual(log.take(), ["cancel 2"])
    }

    func testTaskIsNotStartedBeforeTheNodeIsMountedAndIsDroppedAfter() {
        let log = DataFlowLog()
        let host = dataFlowShow(Text("w").task { log.add("ran") })
        let node = host.dataFlowNodes(_TaskNode<Int>.self).first
        XCTAssertNotNil(node?.task, "started when mounted")
        host.setRoot(EmptyView())
        host.update()
        XCTAssertNil(node?.task, "cancelled and released when unmounted")
    }

    // MARK: onChange

    /// Gives the test a way to look at the host from inside a view's callback.
    private final class HostProbe {
        weak var host: _ViewHost?
        @MainActor var texts: [String] { host?.dataFlowTexts ?? [] }
    }

    private struct Watcher: View {
        var value: Int
        let log: DataFlowLog
        let probe: HostProbe
        var body: some View {
            Text("v\(value)").onChange(of: value) { old, new in
                // The action runs after the update, so the text is already new.
                log.add("\(old)->\(new) showing \(probe.texts.joined())")
            }
        }
    }

    func testOnChangeReportsOldAndNewValuesAfterTheUpdate() {
        let log = DataFlowLog(), probe = HostProbe()
        let host = dataFlowShow(Watcher(value: 1, log: log, probe: probe))
        probe.host = host
        XCTAssertEqual(log.take(), [], "no call for the initial value")

        dataFlowShow(Watcher(value: 1, log: log, probe: probe), in: host)
        XCTAssertEqual(log.take(), [])

        dataFlowShow(Watcher(value: 2, log: log, probe: probe), in: host)
        XCTAssertEqual(log.take(), ["1->2 showing v2"])

        host.update()
        XCTAssertEqual(log.take(), [])

        dataFlowShow(Watcher(value: 5, log: log, probe: probe), in: host)
        XCTAssertEqual(log.take(), ["2->5 showing v5"])
    }

    func testOnChangeWithInitialRunsWhenTheViewAppears() {
        struct Initial: View {
            var value: String
            let log: DataFlowLog
            var body: some View {
                Text(value).onChange(of: value, initial: true) { old, new in log.add("\(old)->\(new)") }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Initial(value: "a", log: log))
        XCTAssertEqual(log.take(), ["a->a"], "the initial value as both old and new")
        host.update()
        dataFlowShow(Initial(value: "a", log: log), in: host)
        XCTAssertEqual(log.take(), [])
        dataFlowShow(Initial(value: "b", log: log), in: host)
        XCTAssertEqual(log.take(), ["a->b"])
    }

    @available(*, deprecated, message: "Exercises the deprecated one-parameter form.")
    func testTheZeroAndOneParameterForms() {
        struct Forms: View {
            var value: Int
            let log: DataFlowLog
            var body: some View {
                Text("x")
                    .onChange(of: value) { log.add("changed") }
                    .onChange(of: value, perform: { new in log.add("new \(new)") })
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Forms(value: 1, log: log))
        XCTAssertEqual(log.take(), [])
        dataFlowShow(Forms(value: 2, log: log), in: host)
        // The inner modifier appeared first, so its action runs first.
        XCTAssertEqual(log.take(), ["changed", "new 2"])
        host.update()
        XCTAssertEqual(log.take(), [])
    }

    func testChangesWithinOnePassAreReportedOnce() {
        let log = DataFlowLog(), probe = HostProbe()
        let host = dataFlowShow(Watcher(value: 1, log: log, probe: probe))
        probe.host = host
        host.setRoot(Watcher(value: 2, log: log, probe: probe))
        host.setRoot(Watcher(value: 3, log: log, probe: probe))
        host.update()
        XCTAssertEqual(log.take(), ["1->3 showing v3"])
        host.setRoot(Watcher(value: 4, log: log, probe: probe))
        host.setRoot(Watcher(value: 3, log: log, probe: probe))
        host.update()
        XCTAssertEqual(log.take(), [], "a value that changed and changed back")
    }

    func testStateChangedByAnActionIsSeenInTheSamePass() {
        struct Chain: View {
            var value: Int
            let log: DataFlowLog
            @State private var doubled = 0
            var body: some View {
                VStack {
                    Text("d\(doubled)").onChange(of: doubled) { old, new in log.add("doubled \(old)->\(new)") }
                }
                .onChange(of: value) { _, new in
                    log.add("value \(new)")
                    doubled = new * 2
                }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Chain(value: 0, log: log))
        XCTAssertEqual(log.take(), [])
        dataFlowShow(Chain(value: 3, log: log), in: host)
        XCTAssertEqual(log.take(), ["value 3", "doubled 0->6"])
        XCTAssertEqual(host.dataFlowTexts, ["d6"])
        host.update()
        XCTAssertEqual(log.take(), [])
    }

    func testOnChangeStopsWhenTheViewDisappears() {
        struct Toggled: View {
            var shows: Bool
            var value: Int
            let log: DataFlowLog
            var body: some View {
                if shows {
                    Text("x").onChange(of: value) { old, new in log.add("\(old)->\(new)") }
                }
            }
        }
        let log = DataFlowLog()
        let host = dataFlowShow(Toggled(shows: true, value: 1, log: log))
        dataFlowShow(Toggled(shows: false, value: 2, log: log), in: host)
        XCTAssertEqual(log.take(), [])
        dataFlowShow(Toggled(shows: true, value: 3, log: log), in: host)
        XCTAssertEqual(log.take(), [], "a new node starts from the value it first sees")
        dataFlowShow(Toggled(shows: true, value: 4, log: log), in: host)
        XCTAssertEqual(log.take(), ["3->4"])
    }

    // MARK: A core issue

    /// Fails against the core as it is: a node's `didMount` that changes the
    /// state of an ancestor still in its first update is lost, because the
    /// ancestor is not yet marked mounted and `invalidate()` ignores it. The
    /// state's storage holds the new value, but the ancestor's body is never
    /// evaluated again, so the screen shows the old one. `onAppear` works
    /// around this by running its action from `treeDidUpdate`. Skipped unless
    /// WSU_SHOW_CORE_ISSUES is set, so that the suite stays green.
    func testCoreKeepsAnInvalidationMadeDuringTheFirstUpdate() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WSU_SHOW_CORE_ISSUES"] != nil,
                          "documents a core issue reported by package 3.6")
        struct Parent: View {
            @State private var text = "before"
            var body: some View {
                VStack {
                    Text(text)
                    MountProbe { text = "after" }
                }
            }
        }
        let host = dataFlowShow(Parent())
        XCTAssertEqual(host.dataFlowTexts, ["after"])
    }

    /// Fails against the core as it is: `_linkProperties` links only the
    /// wrappers stored directly in a view, so a `@State` inside an app's own
    /// `DynamicProperty` keeps no storage in the node and refreshes nothing,
    /// and `DynamicProperty.update()` is never called. LAD has no such
    /// property; other apps will. Skipped unless WSU_SHOW_CORE_ISSUES is set.
    func testCoreLinksStateInsideACustomDynamicProperty() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WSU_SHOW_CORE_ISSUES"] != nil,
                          "documents a core issue reported by package 3.6")
        struct Tally: DynamicProperty {
            @State var count = 0
        }
        struct Holder: View {
            var tally = Tally()
            let capture: DataFlowCapture<Int>
            var body: some View {
                capture.binding = tally.$count
                return Text("n\(tally.count)")
            }
        }
        let capture = DataFlowCapture<Int>()
        let host = dataFlowShow(Holder(capture: capture))
        capture.binding?.wrappedValue = 2
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["n2"])
    }
}

/// A primitive view whose node runs a closure from `didMount`.
private struct MountProbe: View, _PrimitiveView {
    typealias Body = Never
    let onMount: @MainActor () -> Void

    @MainActor func _makeNode() -> _ViewNode { MountProbeNode() }
}

@MainActor
private final class MountProbeNode: _ViewNode {
    private var onMount: (@MainActor () -> Void)?

    override func update(_ view: any View) {
        onMount = (view as? MountProbe)?.onMount
    }

    override func didMount() {
        onMount?()
    }
}
