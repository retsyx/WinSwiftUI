import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// An app's scenes as windows, on the headless platform. With the factors set
// below and a 10-point font, a character is 10 points wide and a line 20 high.

private struct Document: Codable, Hashable {
    var name: String
}

private final class Recorder: ObservableObject {
    var open: OpenWindowAction?
    var dismissWindow: DismissWindowAction?
    var dismiss: DismissAction?
    var bodies = 0
}

/// The delegate the test app declares, to see that it is installed.
private final class TestDelegate: NSObject, NSApplicationDelegate {
    var launched = 0
    func applicationDidFinishLaunching(_ notification: Notification) { launched += 1 }
}

private let recorder = Recorder()

private struct DocumentView: View {
    @Binding var document: Document?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        recorder.open = openWindow
        recorder.dismissWindow = dismissWindow
        recorder.dismiss = dismiss
        recorder.bodies += 1
        return Text(document?.name ?? "untitled")
            .font(.system(size: 10))
            .frame(minWidth: 200, minHeight: 100)
            .navigationTitle(document?.name ?? "Untitled")
            .preferredColorScheme(.dark)
    }
}

private struct TestApp: App {
    @NSApplicationDelegateAdaptor(TestDelegate.self, _make: { TestDelegate() }) private var delegate

    var body: some Scene {
        WindowGroup("Documents", id: "document", for: Document.self) { $document in
            DocumentView(document: $document)
        }
        .defaultSize(width: 600, height: 400)
        .windowStyle(.hiddenTitleBar)
        Settings { Text("settings").font(.system(size: 10)).padding(20) }
    }
}

@MainActor
final class SceneRuntimeTests: XCTestCase {
    private func install() -> HeadlessPlatform {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        Platform.install(platform)
        return platform
    }

    /// The app's runtime, launched as `main()` launches it but without
    /// entering the loop.
    private func launch(_ platform: HeadlessPlatform) -> _AppRuntime {
        let runtime = _AppRuntime(TestApp())
        runtime.start()
        platform.launch(delegate: NSApplication.shared._platformDelegate)
        NSApplication.shared.finishLaunching()
        return runtime
    }

    /// Runs the display pass of every window, as the loop does before it waits.
    private func settle(_ runtime: _AppRuntime) {
        for window in runtime.windows { window.window.contentView?.layoutSubtreeIfNeeded() }
    }

    func testScenesAreReadWithTheirModifiers() {
        _ = install()
        let runtime = _AppRuntime(TestApp())
        XCTAssertEqual(runtime.scenes.count, 2)
        let group = runtime.scenes[0]
        XCTAssertEqual(group.id, "document")
        XCTAssertEqual(group.title?._plainString, "Documents")
        XCTAssertEqual(group.defaultSize, CGSize(width: 600, height: 400))
        XCTAssertTrue(group.hidesTitleBar)
        XCTAssertTrue(group.valueType == Document.self)
        XCTAssertTrue(runtime.scenes[1].kind == .settings)
        XCTAssertNil(runtime.scenes[1].defaultSize)
    }

    func testLaunchingInstallsTheDelegateAndOpensTheFirstScenesWindow() throws {
        let platform = install()
        let runtime = launch(platform)
        let delegate = try XCTUnwrap(NSApplication.shared.delegate as? TestDelegate)
        XCTAssertEqual(delegate.launched, 1)

        XCTAssertEqual(runtime.windows.count, 1)
        let window = try XCTUnwrap(runtime.windows.first?.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertTrue(NSApplication.shared.windows.contains { $0 === window })
        // The scene's default size, and its window style.
        XCTAssertEqual(window.contentView?.frame.size, NSSize(width: 600, height: 400))
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertTrue(window.contentView is NSHostingView<AnyView>)
    }

    func testAWindowFollowsWhatItsContentAsksOfIt() throws {
        let platform = install()
        let runtime = launch(platform)
        settle(runtime)
        let window = try XCTUnwrap(runtime.windows.first?.window)
        // The navigation title, the preferred colour scheme, and the smallest
        // size the content can take.
        XCTAssertEqual(window.title, "Untitled")
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        // The platform window's own theme is dark: its title bar and menu bar too.
        let platformWindow = try XCTUnwrap(window._platformWindow as? HeadlessWindow)
        XCTAssertEqual(platformWindow.theme, .dark)
        platform.setTheme(.light)
        XCTAssertEqual(platformWindow.effectiveTheme, .dark, "the window keeps its own when the application's changes")
        XCTAssertEqual(window.contentMinSize, NSSize(width: 200, height: 100))
        // The content sees the scheme it asked for.
        settle(runtime)
        let content = (window.contentView!._platformElement as! HeadlessElement).children[0]
        let text = try XCTUnwrap(content.subtree.compactMap { $0 as? HeadlessTextElement }.first)
        XCTAssertEqual(text.string, "untitled")
        XCTAssertEqual(text.runs[0].color, PlatformColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    }

    func testOpenWindowPresentsAValueOncePerValue() throws {
        let platform = install()
        let runtime = launch(platform)
        settle(runtime)
        let open = try XCTUnwrap(recorder.open)

        open(id: "document", value: Document(name: "plate"))
        XCTAssertEqual(runtime.windows.count, 2)
        settle(runtime)
        XCTAssertEqual(runtime.windows[1].window.title, "plate")

        // The same value again brings its window forward and opens nothing.
        open(id: "document", value: Document(name: "plate"))
        XCTAssertEqual(runtime.windows.count, 2)
        XCTAssertTrue(NSApplication.shared.keyWindow === runtime.windows[1].window)

        // By the value's type alone.
        open(value: Document(name: "bracket"))
        XCTAssertEqual(runtime.windows.count, 3)

        // An identifier no scene has opens nothing.
        open(id: "nothing")
        XCTAssertEqual(runtime.windows.count, 3)
    }

    func testClosingAWindowForgetsItAndDismissClosesTheWindowItIsIn() throws {
        let platform = install()
        let runtime = launch(platform)
        settle(runtime)
        let first = try XCTUnwrap(runtime.windows.first)
        try XCTUnwrap(recorder.open)(id: "document", value: Document(name: "plate"))
        settle(runtime)
        XCTAssertEqual(runtime.windows.count, 2)

        // The recorder holds the actions of the window whose body ran last.
        try XCTUnwrap(recorder.dismiss)()
        XCTAssertEqual(runtime.windows.count, 1)
        XCTAssertTrue(runtime.windows.first === first)

        first.window.close()
        XCTAssertTrue(runtime.windows.isEmpty)
    }

    func testTheSettingsWindowIsOneWindowSizedByItsContent() throws {
        let platform = install()
        let runtime = launch(platform)
        runtime.openSettings()
        XCTAssertEqual(runtime.windows.count, 2)
        let settings = try XCTUnwrap(runtime.windows.last?.window)
        // "settings" is 80 by 20, padded by 20 on every side.
        XCTAssertEqual(settings.contentView?.frame.size, NSSize(width: 120, height: 60))
        XCTAssertEqual(settings.title, "Settings")
        XCTAssertFalse(settings.styleMask.contains(.resizable))
        runtime.openSettings()
        XCTAssertEqual(runtime.windows.count, 2)
    }
}
