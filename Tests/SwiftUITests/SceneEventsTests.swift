import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// What reaches an app's scenes from outside: URLs it is asked to open, and
// being started again while it runs. On the headless platform.

private final class URLLog {
    var opened: [String] = []
}

private let log = URLLog()

/// A view that records the URLs it is given, and may claim external events.
private struct Receiver: View {
    let name: String
    let claims: Bool

    var body: some View {
        let content = Text(name).onOpenURL { log.opened.append("\(name) \($0.absoluteString)") }
        if claims {
            content.handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        } else {
            content
        }
    }
}

/// Its window claims every URL, as LAD's does.
private struct ClaimingApp: App {
    var body: some Scene {
        WindowGroup { Receiver(name: "claiming", claims: true) }
    }
}

/// Its windows claim nothing, so each URL gets a window of its own.
private struct PlainApp: App {
    var body: some Scene {
        WindowGroup { Receiver(name: "plain", claims: false) }
    }
}

/// Two scenes that say which URLs they open for.
private struct TwoSceneApp: App {
    var body: some Scene {
        WindowGroup("Projects", id: "projects") { Receiver(name: "project", claims: false) }
            .handlesExternalEvents(matching: ["project"])
        WindowGroup("Notes", id: "notes") { Receiver(name: "note", claims: false) }
            .handlesExternalEvents(matching: ["note"])
    }
}

@MainActor
final class SceneEventsTests: XCTestCase {
    private func launch<A: App>(_ app: A) -> (platform: HeadlessPlatform, runtime: _AppRuntime) {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        Platform.install(platform)
        log.opened = []
        let runtime = _AppRuntime(app)
        runtime.start()
        platform.launch(delegate: application._platformDelegate)
        application.finishLaunching()
        return (platform, runtime)
    }

    private let file = URL(string: "file:///C:/Designs/bracket.project")!

    func testAWindowThatClaimsExternalEventsTakesAnOpenedURL() {
        let (platform, runtime) = launch(ClaimingApp())
        XCTAssertEqual(runtime.windows.count, 1)
        platform.userOpens([file])
        XCTAssertEqual(runtime.windows.count, 1, "the open window took it")
        XCTAssertEqual(log.opened, ["claiming file:///C:/Designs/bracket.project"])
    }

    func testWithNoWindowOpenAURLOpensOneAndGoesToIt() {
        let (platform, runtime) = launch(ClaimingApp())
        runtime.windows.first?.window.close()
        XCTAssertTrue(runtime.windows.isEmpty)
        platform.userOpens([file])
        XCTAssertEqual(runtime.windows.count, 1)
        XCTAssertEqual(log.opened, ["claiming file:///C:/Designs/bracket.project"])
    }

    func testAWindowGroupThatClaimsNothingGetsAWindowPerURL() {
        let (platform, runtime) = launch(PlainApp())
        platform.userOpens([file, URL(string: "file:///C:/Designs/plate.project")!])
        XCTAssertEqual(runtime.windows.count, 3, "the launch window and one for each URL")
        XCTAssertEqual(log.opened, ["plain file:///C:/Designs/bracket.project", "plain file:///C:/Designs/plate.project"])
    }

    func testAURLOpensAWindowOfTheSceneThatMatchesIt() {
        let (platform, runtime) = launch(TwoSceneApp())
        XCTAssertEqual(runtime.windows.map(\.sceneIndex), [0])
        platform.userOpens([URL(string: "app://note/7")!])
        XCTAssertEqual(runtime.windows.map(\.sceneIndex), [0, 1])
        XCTAssertEqual(log.opened, ["note app://note/7"])

        // A URL no scene's conditions cover goes to the delegate; with none,
        // nowhere, and no window opens for it.
        platform.userOpens([URL(string: "app://other")!])
        XCTAssertEqual(runtime.windows.count, 2)
        XCTAssertEqual(log.opened.count, 1)
    }

    func testStartingTheAppAgainOpensAWindowOnlyWhenThereIsNone() {
        let (platform, runtime) = launch(ClaimingApp())
        platform.userReopens()
        XCTAssertEqual(runtime.windows.count, 1, "a window is on screen: nothing opens")

        runtime.windows.first?.window.close()
        XCTAssertTrue(runtime.windows.isEmpty)
        platform.userReopens()
        XCTAssertEqual(runtime.windows.count, 1)
        XCTAssertTrue(runtime.windows[0].window.isVisible)
    }
}
