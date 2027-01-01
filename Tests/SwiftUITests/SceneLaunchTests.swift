import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// What an app is started to open, and its commands before it has a window.
// On the headless platform.

/// What happened, in order.
@MainActor
private var events: [String] = []
/// Opens a window for a file: learnt by the commands, as an app does that is
/// asked to open documents before it has a window.
@MainActor
private var openDocument: ((String) -> Void)?

private final class Delegate: NSObject, NSApplicationDelegate {
    private var waiting: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        events.append("launched")
        desk.launch()
        for url in waiting { openDocument?(url.lastPathComponent) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        events.append("delegate " + urls.map(\.lastPathComponent).joined(separator: " "))
        waiting = urls
    }
}

private struct DocumentCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        let _ = events.append("commands")
        let _ = openDocument = { openWindow(id: "document", value: $0) }
        CommandGroup(replacing: .newItem) {
            Button("New") { openWindow(id: "document", value: "new") }
        }
    }
}

/// Its windows take no URL, so its delegate has them all.
private struct DocumentApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self, _make: { Delegate() }) private var delegate

    var body: some Scene {
        WindowGroup(id: "document", for: String.self) { name in
            Text(name.wrappedValue ?? "empty")
        }
        .handlesExternalEvents(matching: [])
        .commands { DocumentCommands() }
    }
}

/// Its windows take what has "project" in it, and its delegate the rest.
private struct SharingApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self, _make: { Delegate() }) private var delegate

    var body: some Scene {
        WindowGroup { Text("window").onOpenURL { events.append("window \($0.lastPathComponent)") } }
            .handlesExternalEvents(matching: ["project"])
    }
}

/// What an app knows of the documents its windows show. A window says so only
/// once the app has launched, as a Mac restores what it showed by then.
@MainActor
private final class Desk {
    var shown: Set<String> = []
    private var hasLaunched = false
    private var starts: [() -> Void] = []

    func show(_ name: String?) {
        let start = { if let name { _ = self.shown.insert(name) } }
        if hasLaunched { start() } else { starts.append(start) }
    }

    func launch() {
        hasLaunched = true
        for start in starts { start() }
        starts = []
    }
}

@MainActor private var desk = Desk()

/// Opens a file it is started with in a window of its own, unless a window
/// shows it already.
private final class DeskDelegate: NSObject, NSApplicationDelegate {
    private var waiting: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) { waiting = urls }

    func applicationDidFinishLaunching(_ notification: Notification) {
        events.append("launched over \(NSApplication.shared.windows.count)")
        desk.launch()
        for name in waiting.map(\.lastPathComponent) {
            if desk.shown.contains(name) { events.append("found \(name)") } else { openDocument?(name) }
        }
    }
}

private struct DeskApp: App {
    @NSApplicationDelegateAdaptor(DeskDelegate.self, _make: { DeskDelegate() }) private var delegate

    var body: some Scene {
        WindowGroup(id: "document", for: String.self) { name in
            Text(name.wrappedValue ?? "empty")
                .onAppear { events.append("appeared") }
                .task {
                    events.append("began")
                    desk.show(name.wrappedValue)
                }
        }
        .handlesExternalEvents(matching: [])
        .commands { DocumentCommands() }
    }
}

/// Opens what it is started with at once, before it has launched.
private final class EagerDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { openDocument?(url.lastPathComponent) }
    }
}

private struct EagerApp: App {
    @NSApplicationDelegateAdaptor(EagerDelegate.self, _make: { EagerDelegate() }) private var delegate

    var body: some Scene {
        WindowGroup(id: "document", for: String.self) { Text($0.wrappedValue ?? "empty") }
            .handlesExternalEvents(matching: [])
            .commands { DocumentCommands() }
    }
}

@MainActor
final class SceneLaunchTests: XCTestCase {
    /// Launches an app as `main()` does, as far as its windows, with what an
    /// earlier launch kept in `file`.
    private func begin<A: App>(_ app: A, with names: [String], keeping file: URL? = nil)
        -> (platform: HeadlessPlatform, runtime: _AppRuntime) {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.launchURLs = names.map { URL(fileURLWithPath: "C:/Designs/\($0)") }
        Platform.install(platform)
        events = []
        openDocument = nil
        desk = Desk()
        let runtime = _AppRuntime(app)
        runtime.restorationURL = file
        runtime.start()
        platform.launch(delegate: application._platformDelegate)
        return (platform, runtime)
    }

    private func launch<A: App>(_ app: A, with names: [String], keeping file: URL? = nil)
        -> (platform: HeadlessPlatform, runtime: _AppRuntime) {
        let (platform, runtime) = begin(app, with: names, keeping: file)
        NSApplication.shared.finishLaunching()
        platform.runPostedWork()
        return (platform, runtime)
    }

    /// Launches with the main queue going on until the app has launched.
    private func launchInTurns<A: App>(_ app: A, with names: [String], keeping file: URL? = nil) async throws -> _AppRuntime {
        let runtime = begin(app, with: names, keeping: file).runtime
        let deadline = ContinuousClock.now + .seconds(10)
        while NSApplication.shared._launchStage != .finished {
            guard ContinuousClock.now < deadline else {
                XCTFail("the app never launched")
                break
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        return runtime
    }

    /// A file for the windows kept between launches, which goes with the test.
    private func keptFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SceneLaunchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent("windows.plist")
    }

    /// Ends a run: its windows are kept for the next.
    private func end(_ runtime: _AppRuntime) {
        runtime.saveWindows()
        runtime.restorationURL = nil
    }

    /// The document each window shows, by the value it presents.
    private func documents(_ runtime: _AppRuntime) -> [String?] {
        runtime.windows.map { window in
            window.restorableState().value.flatMap { try? JSONDecoder().decode(String.self, from: $0) }
        }
    }

    func testTheCommandsAreThereBeforeTheAppHasLaunched() {
        let (_, runtime) = launch(DocumentApp(), with: [])
        XCTAssertEqual(events.first, "commands")
        XCTAssertEqual(events.last, "launched")
        XCTAssertEqual(documents(runtime), [nil])
    }

    /// As on a Mac: the delegate finds the window of the launch, and what its
    /// content starts as it appears has begun.
    func testTheWindowsAreThereWhenTheAppHasLaunched() async throws {
        let runtime = try await launchInTurns(DeskApp(), with: [])
        XCTAssertEqual(events.filter { $0 != "commands" }, ["appeared", "began", "launched over 1"])
        XCTAssertEqual(documents(runtime), [nil])
    }

    /// An app started again with the file it showed: its window comes back,
    /// and the app finds it there instead of opening another.
    func testAFileOfARestoredWindowOpensNoOther() async throws {
        let file = try keptFile()
        var runtime = try await launchInTurns(DeskApp(), with: ["a.lad"], keeping: file)
        XCTAssertEqual(documents(runtime), ["a.lad"])
        end(runtime)
        for _ in 0..<2 {
            runtime = try await launchInTurns(DeskApp(), with: ["a.lad"], keeping: file)
            XCTAssertEqual(documents(runtime), ["a.lad"])
            XCTAssertTrue(events.contains("found a.lad"))
            end(runtime)
        }
        runtime = try await launchInTurns(DeskApp(), with: ["b.lad"], keeping: file)
        XCTAssertEqual(documents(runtime), ["a.lad", "b.lad"])
        end(runtime)
    }

    /// `openWindow` with a value that a restored window presents brings that
    /// window to the front, once the app has launched or before.
    func testOpeningWhatARestoredWindowPresents() throws {
        let file = try keptFile()
        var runtime = launch(DocumentApp(), with: ["a.lad", "b.lad"], keeping: file).runtime
        end(runtime)
        runtime = launch(DocumentApp(), with: ["a.lad"], keeping: file).runtime
        XCTAssertEqual(documents(runtime), ["a.lad", "b.lad"])
        XCTAssertTrue(runtime.windows[0].window.isKeyWindow)
        end(runtime)
        runtime = launch(EagerApp(), with: ["a.lad"], keeping: file).runtime
        XCTAssertEqual(documents(runtime).compactMap { $0 }.sorted(), ["a.lad", "b.lad"])
        end(runtime)
    }

    func testTheDelegateOpensWhatTheAppWasStartedWith() {
        let (platform, runtime) = launch(DocumentApp(), with: ["a.lad", "b.lad"])
        XCTAssertEqual(events.prefix(3), ["commands", "delegate a.lad b.lad", "launched"])
        XCTAssertEqual(documents(runtime), ["a.lad", "b.lad"], "and no empty window beside them")

        // What the commands gave the app before there was a window still works
        // when the last has gone.
        for window in runtime.windows { window.window.close() }
        openDocument?("c.lad")
        platform.runPostedWork()
        XCTAssertEqual(documents(runtime), ["c.lad"])
    }

    func testAURLThatASceneTakesWaitsForItsWindow() {
        let (_, runtime) = launch(SharingApp(), with: ["one.project", "notes.txt"])
        XCTAssertEqual(events, ["delegate notes.txt", "launched", "window one.project"])
        XCTAssertEqual(runtime.windows.count, 2, "the launch window, which claims nothing, and the URL's")
    }
}
