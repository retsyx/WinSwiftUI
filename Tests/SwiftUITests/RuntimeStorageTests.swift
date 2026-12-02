import Foundation
import XCTest

@testable import WSUSwiftUI

// @AppStorage and @SceneStorage. Every test that touches UserDefaults uses a
// suite of its own, named with a fresh UUID, and removes it at the end:
// nothing is written to the user's real defaults.

/// Runs `body` with a fresh suite of defaults, removed afterwards.
@MainActor
private func withTestDefaults(_ body: (UserDefaults, String) async throws -> Void) async rethrows {
    let name = "WinSwiftUI.RuntimeStorageTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    do {
        try await body(defaults, name)
    } catch {
        defaults.removePersistentDomain(forName: name)
        throw error
    }
    defaults.removePersistentDomain(forName: name)
}

private enum Mode: String {
    case compact, expanded
}

@MainActor
final class RuntimeStorageTests: XCTestCase {
    // MARK: AppStorage

    private struct Counter: View {
        @AppStorage private var count: Int
        let capture: DataFlowCapture<Int>
        let evaluations: DataFlowLog

        init(key: String, defaults: UserDefaults, capture: DataFlowCapture<Int>, evaluations: DataFlowLog) {
            _count = AppStorage(wrappedValue: 0, key, store: defaults)
            self.capture = capture
            self.evaluations = evaluations
        }

        var body: some View {
            evaluations.add("body")
            capture.binding = $count
            return Text("count \(count)")
        }
    }

    func testAppStorageReadsWritesAndRefreshesOnlyForItsKey() async {
        await withTestDefaults { defaults, suite in
            let key = "count", capture = DataFlowCapture<Int>(), evaluations = DataFlowLog()
            let host = dataFlowShow(Counter(key: key, defaults: defaults, capture: capture, evaluations: evaluations))
            XCTAssertEqual(host.dataFlowTexts, ["count 0"])
            XCTAssertEqual(evaluations.take(), ["body"])
            XCTAssertNil(defaults.object(forKey: key), "reading the default writes nothing")

            // Through the binding: stored at once, shown in the next pass.
            capture.binding?.wrappedValue = 3
            XCTAssertEqual(defaults.integer(forKey: key), 3)
            XCTAssertEqual(host.dataFlowTexts, ["count 0"])
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["count 3"])
            XCTAssertEqual(evaluations.take(), ["body"])
            host.update()
            XCTAssertEqual(evaluations.take(), [], "nothing changed")

            // Through another @AppStorage, here one outside any view, on
            // another instance of the same suite: seen at once.
            let elsewhere = AppStorage(wrappedValue: 0, key, store: UserDefaults(suiteName: suite)!)
            elsewhere.wrappedValue = 5
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["count 5"])
            XCTAssertEqual(evaluations.take(), ["body"])

            // Written with UserDefaults directly: Windows Foundation announces
            // nothing, so the change is found by the watch's poll, which
            // `checkAll()` stands in for here (the next test waits for it).
            defaults.set(7, forKey: key)
            _AppStorageWatch.shared.checkAll()
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["count 7"])
            XCTAssertEqual(evaluations.take(), ["body"])

            // Another key, or the same value again, does not refresh the view.
            defaults.set("x", forKey: "other")
            defaults.set(7, forKey: key)
            elsewhere.wrappedValue = 7
            _AppStorageWatch.shared.checkAll()
            host.update()
            XCTAssertEqual(evaluations.take(), [])

            // Removing the key brings back the default.
            defaults.removeObject(forKey: key)
            _AppStorageWatch.shared.checkAll()
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["count 0"])
            XCTAssertEqual(evaluations.take(), ["body"])

            XCTAssertNil(UserDefaults.standard.object(forKey: "count"), "the standard store is untouched")
        }
    }

    func testADirectWriteIsFoundByThePollWithoutHelp() async {
        await withTestDefaults { defaults, _ in
            let capture = DataFlowCapture<Int>(), evaluations = DataFlowLog()
            let host = dataFlowShow(Counter(key: "n", defaults: defaults, capture: capture, evaluations: evaluations))
            _ = evaluations.take()
            defaults.set(4, forKey: "n")
            // The poll runs every half second on the main queue.
            await dataFlowWait(timeout: 3) {
                host.update()
                return host.dataFlowTexts == ["count 4"]
            }
            XCTAssertEqual(host.dataFlowTexts, ["count 4"])
            XCTAssertEqual(evaluations.take(), ["body"])
        }
    }

    func testAppStorageChangedOnAnotherThreadRefreshesOnTheMainActor() async {
        await withTestDefaults { defaults, _ in
            let capture = DataFlowCapture<Int>(), evaluations = DataFlowLog()
            let host = dataFlowShow(Counter(key: "n", defaults: defaults, capture: capture, evaluations: evaluations))
            _ = evaluations.take()
            let written = DataFlowLog()
            // UserDefaults is documented as thread-safe, but Windows Foundation marks it not Sendable.
            nonisolated(unsafe) let shared = defaults
            DispatchQueue.global().async {
                shared.set(11, forKey: "n")
                written.add("written")
            }
            await dataFlowWait { !written.peek.isEmpty }
            await dataFlowWait(timeout: 3) {
                host.update()
                return host.dataFlowTexts == ["count 11"]
            }
            XCTAssertEqual(host.dataFlowTexts, ["count 11"])
            XCTAssertEqual(evaluations.take(), ["body"])

            // Through @AppStorage on another thread: the refresh is queued
            // on the main actor.
            DispatchQueue.global().async {
                AppStorage(wrappedValue: 0, "n", store: shared).wrappedValue = 12
                written.add("written")
            }
            await dataFlowWait { written.peek.count == 2 }
            await dataFlowWait(timeout: 3) {
                host.update()
                return host.dataFlowTexts == ["count 12"]
            }
            XCTAssertEqual(host.dataFlowTexts, ["count 12"])
            XCTAssertEqual(evaluations.take(), ["body"])
        }
    }

    func testAppStorageOptionalAndRawRepresentableValues() async {
        struct Settings: View {
            @AppStorage private var name: String?
            @AppStorage private var mode: Mode
            let names: DataFlowCapture<String?>
            let modes: DataFlowCapture<Mode>

            init(defaults: UserDefaults, names: DataFlowCapture<String?>, modes: DataFlowCapture<Mode>) {
                _name = AppStorage("name", store: defaults)
                _mode = AppStorage(wrappedValue: .compact, "mode", store: defaults)
                self.names = names
                self.modes = modes
            }

            var body: some View {
                names.binding = $name
                modes.binding = $mode
                return Text("\(name ?? "nil") \(mode.rawValue)")
            }
        }
        await withTestDefaults { defaults, _ in
            let names = DataFlowCapture<String?>(), modes = DataFlowCapture<Mode>()
            let host = dataFlowShow(Settings(defaults: defaults, names: names, modes: modes))
            XCTAssertEqual(host.dataFlowTexts, ["nil compact"])
            names.binding?.wrappedValue = "ada"
            modes.binding?.wrappedValue = .expanded
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["ada expanded"])
            XCTAssertEqual(defaults.string(forKey: "mode"), "expanded", "stored as its raw value")
            names.binding?.wrappedValue = nil
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["nil expanded"])
            XCTAssertNil(defaults.object(forKey: "name"), "nil removes the key")
        }
    }

    func testDefaultAppStorageSetsTheStoreOfTheViewsInside() async {
        struct Reader: View {
            @AppStorage("greeting") private var greeting = "none"
            var body: some View { Text(greeting) }
        }
        await withTestDefaults { defaults, _ in
            defaults.set("hello", forKey: "greeting")
            let host = dataFlowShow(VStack { Reader() }.defaultAppStorage(defaults))
            XCTAssertEqual(host.dataFlowTexts, ["hello"])
            AppStorage(wrappedValue: "", "greeting", store: defaults).wrappedValue = "again"
            host.update()
            XCTAssertEqual(host.dataFlowTexts, ["again"])
        }
    }

    // MARK: SceneStorage

    private struct Pane: View {
        var label: String
        @SceneStorage("tab") private var tab = "first"
        let capture: DataFlowCapture<String>
        let evaluations: DataFlowLog

        var body: some View {
            evaluations.add(label)
            capture.binding = $tab
            return Text("\(label) \(tab)")
        }
    }

    private struct TwoPanes: View {
        let a: DataFlowCapture<String>
        let b: DataFlowCapture<String>
        let evaluations: DataFlowLog
        var body: some View {
            VStack {
                Pane(label: "a", capture: a, evaluations: evaluations)
                Pane(label: "b", capture: b, evaluations: evaluations)
            }
        }
    }

    func testSceneStorageIsSharedWithinAHostAndRefreshesEveryViewShowingIt() {
        let a = DataFlowCapture<String>(), b = DataFlowCapture<String>(), evaluations = DataFlowLog()
        let host = dataFlowShow(TwoPanes(a: a, b: b, evaluations: evaluations))
        XCTAssertEqual(host.dataFlowTexts, ["a first", "b first"])
        XCTAssertEqual(evaluations.take(), ["a", "b"])

        a.binding?.wrappedValue = "second"
        XCTAssertEqual(host.dataFlowTexts, ["a first", "b first"], "not before the next pass")
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["a second", "b second"])
        XCTAssertEqual(evaluations.take(), ["a", "b"])
        host.update()
        XCTAssertEqual(evaluations.take(), [])

        // The value outlives a rebuild of the views.
        dataFlowShow(TwoPanes(a: a, b: b, evaluations: evaluations), in: host)
        XCTAssertEqual(host.dataFlowTexts, ["a second", "b second"])

        // Another host is another scene.
        let other = dataFlowShow(TwoPanes(a: DataFlowCapture(), b: DataFlowCapture(), evaluations: DataFlowLog()))
        XCTAssertEqual(other.dataFlowTexts, ["a first", "b first"])
    }

    func testSceneStorageCanBeSavedAndRestored() {
        let capture = DataFlowCapture<String>(), evaluations = DataFlowLog()
        let host = dataFlowShow(Pane(label: "p", capture: capture, evaluations: evaluations))
        var saves = 0
        host.dataFlow.sceneStorage.valuesDidChange = { saves += 1 }
        XCTAssertEqual(host.dataFlow.sceneStorage.savedValues["tab"] as? String, "first")
        capture.binding?.wrappedValue = "chosen"
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(host.dataFlow.sceneStorage.savedValues["tab"] as? String, "chosen")
        let saved = host.dataFlow.sceneStorage.savedValues

        // Restored before the view appears: the view starts with the value.
        let restored = _ViewHost(platform: DataFlowPlatform())
        restored.size = CGSize(width: 400, height: 300)
        restored.dataFlow.sceneStorage.restore(saved)
        restored.setRoot(Pane(label: "p", capture: DataFlowCapture(), evaluations: DataFlowLog()))
        restored.update()
        XCTAssertEqual(restored.dataFlowTexts, ["p chosen"])

        // Restored while the view is showing: it refreshes.
        _ = evaluations.take()
        host.dataFlow.sceneStorage.restore(["tab": "later"])
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["p later"])
        XCTAssertEqual(evaluations.take(), ["p"])
    }

    func testSceneStorageOfRawRepresentableAndOptionalValues() {
        struct Layout: View {
            @SceneStorage("mode") private var mode = Mode.compact
            @SceneStorage("selection") private var selection: String?
            let modes: DataFlowCapture<Mode>
            let selections: DataFlowCapture<String?>
            var body: some View {
                modes.binding = $mode
                selections.binding = $selection
                return Text("\(mode.rawValue) \(selection ?? "nil")")
            }
        }
        let modes = DataFlowCapture<Mode>(), selections = DataFlowCapture<String?>()
        let host = dataFlowShow(Layout(modes: modes, selections: selections))
        XCTAssertEqual(host.dataFlowTexts, ["compact nil"])
        XCTAssertNil(host.dataFlow.sceneStorage.savedValues["selection"], "a nil optional is left out")
        modes.binding?.wrappedValue = .expanded
        selections.binding?.wrappedValue = "row 3"
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["expanded row 3"])
        let saved = host.dataFlow.sceneStorage.savedValues
        XCTAssertEqual(saved["mode"] as? String, "expanded", "saved as its raw value")
        XCTAssertEqual(saved["selection"] as? String, "row 3")

        host.dataFlow.sceneStorage.restore(["mode": "compact", "selection": "row 1"])
        host.update()
        XCTAssertEqual(host.dataFlowTexts, ["compact row 1"])
    }
}
