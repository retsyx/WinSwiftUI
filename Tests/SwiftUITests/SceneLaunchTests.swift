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

@MainActor
final class SceneLaunchTests: XCTestCase {
    private func launch<A: App>(_ app: A, with names: [String]) -> (platform: HeadlessPlatform, runtime: _AppRuntime) {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.launchURLs = names.map { URL(fileURLWithPath: "C:/Designs/\($0)") }
        Platform.install(platform)
        events = []
        openDocument = nil
        let runtime = _AppRuntime(app)
        runtime.start()
        platform.launch(delegate: application._platformDelegate)
        platform.runPostedWork()
        return (platform, runtime)
    }

    /// The document each window shows, by the value it presents.
    private func documents(_ runtime: _AppRuntime) -> [String?] {
        runtime.windows.map { window in
            window.restorableState().value.flatMap { try? JSONDecoder().decode(String.self, from: $0) }
        }
    }

    func testTheCommandsAreThereBeforeTheAppHasLaunched() {
        let (_, runtime) = launch(DocumentApp(), with: [])
        XCTAssertEqual(events.prefix(2), ["commands", "launched"])
        XCTAssertEqual(documents(runtime), [nil])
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
