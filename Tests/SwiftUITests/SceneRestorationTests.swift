import Foundation
import WSUPlatform
import XCTest

@testable import WSUAppKit
@testable import WSUSwiftUI

// Scene windows kept for the next launch, on the headless platform. Each
// launch is a fresh platform and runtime given the same file, in the test's
// own temporary folder.

private struct Sheet: Codable, Hashable {
    var name: String
}

/// What each window's content showed last, and its scene storage, by the
/// name of the sheet it presents ("untitled" for none).
@MainActor
private final class SheetRecorder {
    var notes: [String: Binding<String>] = [:]
    var shownNotes: [String: String] = [:]
    var shownCounts: [String: Int] = [:]
    var counts: [String: Binding<Int>] = [:]
}

@MainActor private let sheets = SheetRecorder()

private struct SheetView: View {
    @Binding var sheet: Sheet?
    @SceneStorage("note") private var note = ""
    @SceneStorage("count") private var count = 0

    var body: some View {
        let name = sheet?.name ?? "untitled"
        sheets.notes[name] = $note
        sheets.counts[name] = $count
        sheets.shownNotes[name] = note
        sheets.shownCounts[name] = count
        return Text(name)
            .font(.system(size: 10))
            .frame(minWidth: 200, minHeight: 100)
    }
}

private struct SheetsApp: App {
    var body: some Scene {
        WindowGroup("Sheets", id: "sheet", for: Sheet.self) { $sheet in
            SheetView(sheet: $sheet)
        }
        .defaultSize(width: 600, height: 400)
        Settings { Text("settings").font(.system(size: 10)).padding(20) }
    }
}

@MainActor
final class SceneRestorationTests: XCTestCase {
    private var folder: URL!
    /// Every runtime the test made, so that none writes after the test.
    private var runtimes: [_AppRuntime] = []
    private var file: URL { folder.appendingPathComponent("windows.plist") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SceneRestorationTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sheets.notes = [:]
        sheets.shownNotes = [:]
        sheets.shownCounts = [:]
        sheets.counts = [:]
    }

    override func tearDown() async throws {
        for runtime in runtimes { runtime.restorationURL = nil }
        runtimes = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func install(quitsWithLastWindow: Bool = false) -> HeadlessPlatform {
        let application = NSApplication.shared
        application._resetRuntimeState()
        application.delegate = nil
        let platform = HeadlessPlatform()
        platform.characterWidthFactor = 1
        platform.lineHeightFactor = 2
        platform.quitsWithLastWindow = quitsWithLastWindow
        // Windows of the scene have a menu bar, which is in their frames.
        platform.menuBarHeight = 20
        Platform.install(platform)
        return platform
    }

    /// The app launched as `main()` launches it, keeping its windows in the
    /// test's file.
    private func launch(_ platform: HeadlessPlatform) -> _AppRuntime {
        let runtime = _AppRuntime(SheetsApp())
        runtimes.append(runtime)
        runtime.restorationURL = file
        runtime.start()
        platform.launch(delegate: NSApplication.shared._platformDelegate)
        NSApplication.shared.finishLaunching()
        settle(runtime)
        return runtime
    }

    private func settle(_ runtime: _AppRuntime) {
        for window in runtime.windows { window.window.contentView?.layoutSubtreeIfNeeded() }
    }

    private func window(_ runtime: _AppRuntime, presenting name: String?) throws -> NSWindow {
        try XCTUnwrap(runtime.windows.first { $0.presents(name.map { Sheet(name: $0) }) }?.window)
    }

    private func names(_ runtime: _AppRuntime) -> [String] {
        runtime.windows.map { window in
            window.sceneIndex == 1 ? "settings"
                : ["untitled", "plate", "bracket"].first { window.presents($0 == "untitled" ? nil : Sheet(name: $0)) } ?? "?"
        }
    }

    private func userCloses(_ window: NSWindow) throws {
        let platformWindow = try XCTUnwrap(window._platformWindow as? HeadlessWindow)
        XCTAssertTrue(platformWindow.userCloses())
    }

    func testNothingIsKeptOnTheHeadlessPlatformUnlessAFileIsGiven() {
        _ = install()
        XCTAssertNil(_AppRuntime(SheetsApp()).restorationURL)
    }

    func testTheWindowsOpenAtTerminationComeBackWithTheirValuesStorageAndFrames() throws {
        var platform = install()
        var runtime = launch(platform)
        runtime.open(id: "sheet", value: Sheet(name: "plate"))
        settle(runtime)
        try XCTUnwrap(sheets.notes["plate"]).wrappedValue = "kept"
        try XCTUnwrap(sheets.counts["plate"]).wrappedValue = 3
        let plate = try window(runtime, presenting: "plate")
        plate.setFrame(NSRect(x: 100, y: 120, width: 700, height: 500), display: false)
        let plateFrame = plate.frame
        // The untitled window is in front as the app ends.
        try window(runtime, presenting: nil).makeKeyAndOrderFront(nil)
        platform.terminate(force: false)
        XCTAssertTrue(platform.isTerminated)

        platform = install()
        runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["plate", "untitled"], "the key window last, so in front")
        XCTAssertTrue(NSApplication.shared.keyWindow === runtime.windows.last?.window)
        XCTAssertEqual(try window(runtime, presenting: "plate").frame, plateFrame)
        XCTAssertEqual(sheets.shownNotes["plate"], "kept")
        XCTAssertEqual(sheets.shownCounts["plate"], 3)
        XCTAssertEqual(sheets.shownNotes["untitled"], "")
    }

    func testAWindowTheUserClosesDoesNotComeBack() throws {
        var platform = install()
        var runtime = launch(platform)
        runtime.open(id: "sheet", value: Sheet(name: "plate"))
        settle(runtime)
        try userCloses(try window(runtime, presenting: "plate"))
        platform.runPostedWork()
        platform.terminate(force: false)

        platform = install()
        runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["untitled"])
    }

    func testOnAMacClosingTheLastWindowLeavesNothingToComeBack() throws {
        var platform = install()
        var runtime = launch(platform)
        try XCTUnwrap(sheets.notes["untitled"]).wrappedValue = "closed"
        try userCloses(try window(runtime, presenting: nil))
        platform.runPostedWork()
        XCTAssertFalse(platform.isTerminated, "on a Mac the app goes on without windows")
        platform.terminate(force: false)

        platform = install()
        runtime = launch(platform)
        // A new window, not the one that closed.
        XCTAssertEqual(names(runtime), ["untitled"])
        XCTAssertEqual(sheets.shownNotes["untitled"], "")
    }

    func testWhereClosingTheLastWindowQuitsTheAppThatWindowComesBack() throws {
        var platform = install(quitsWithLastWindow: true)
        var runtime = launch(platform)
        runtime.open(id: "sheet", value: Sheet(name: "plate"))
        settle(runtime)
        try XCTUnwrap(sheets.notes["plate"]).wrappedValue = "last"
        // A window closed while another stays does not come back.
        try userCloses(try window(runtime, presenting: nil))
        platform.runPostedWork()
        XCTAssertFalse(platform.isTerminated)
        // Closing the last one quits the app.
        try userCloses(try window(runtime, presenting: "plate"))
        platform.runPostedWork()
        XCTAssertTrue(platform.isTerminated)

        platform = install(quitsWithLastWindow: true)
        runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["plate"])
        XCTAssertEqual(sheets.shownNotes["plate"], "last")
    }

    func testAWindowThatOpensAsTheLastClosesMeansTheAppGoesOnRunning() throws {
        var platform = install(quitsWithLastWindow: true)
        var runtime = launch(platform)
        try userCloses(try window(runtime, presenting: nil))
        runtime.open(id: "sheet", value: Sheet(name: "bracket"))
        platform.runPostedWork()
        XCTAssertFalse(platform.isTerminated)
        platform.terminate(force: false)

        platform = install(quitsWithLastWindow: true)
        runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["bracket"])
    }

    func testAZoomedWindowComesBackZoomedOverItsOwnFrame() throws {
        var platform = install()
        var runtime = launch(platform)
        var untitled = try window(runtime, presenting: nil)
        untitled.setFrame(NSRect(x: 200, y: 150, width: 800, height: 600), display: false)
        let own = untitled.frame
        untitled.zoom(nil)
        XCTAssertTrue(untitled.isZoomed)
        platform.terminate(force: false)

        platform = install()
        runtime = launch(platform)
        untitled = try window(runtime, presenting: nil)
        XCTAssertTrue(untitled.isZoomed)
        untitled.zoom(nil)
        XCTAssertEqual(untitled.frame, own)
    }

    func testAWindowKeptOffEveryScreenOpensInTheMiddleAtItsSize() throws {
        _SceneRestorationFile.write([
            _RestorableWindow(sceneID: "sheet", sceneIndex: 0, value: nil, sceneStorage: ["note": .string("far")],
                              frame: [50_000, 50_000, 700, 500], isZoomed: false),
        ], to: file)
        let platform = install()
        let runtime = launch(platform)
        let untitled = try window(runtime, presenting: nil)
        XCTAssertEqual(untitled.frame.size, NSSize(width: 700, height: 500))
        XCTAssertTrue(NSScreen.screens[0].frame.contains(untitled.frame))
        XCTAssertEqual(sheets.shownNotes["untitled"], "far")
    }

    func testASettingsWindowKeptAloneComesBackOverTheFirstScenesWindow() throws {
        var platform = install()
        var runtime = launch(platform)
        runtime.openSettings()
        try userCloses(try window(runtime, presenting: nil))
        platform.runPostedWork()
        platform.terminate(force: false)

        platform = install()
        runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["untitled", "settings"])
        XCTAssertTrue(NSApplication.shared.keyWindow === runtime.windows.last?.window)
    }

    func testAWindowTheAppMadeUnrestorableIsNotKept() throws {
        var platform = install()
        var runtime = launch(platform)
        runtime.open(id: "sheet", value: Sheet(name: "plate"))
        try window(runtime, presenting: "plate").isRestorable = false
        platform.terminate(force: false)

        platform = install()
        runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["untitled"])
    }

    func testAKeptWindowsSceneThatIsGoneOpensNothing() throws {
        _SceneRestorationFile.write([
            _RestorableWindow(sceneID: "gone", sceneIndex: 0, value: nil, sceneStorage: [:],
                              frame: nil, isZoomed: false),
        ], to: file)
        let platform = install()
        let runtime = launch(platform)
        XCTAssertEqual(names(runtime), ["untitled"])
    }

    func testChangesAreWrittenAMomentLaterWhileTheAppRuns() throws {
        let platform = install()
        let runtime = _AppRuntime(SheetsApp())
        runtimes.append(runtime)
        runtime.restorationURL = file
        runtime.restorationDelay = 0.05
        runtime.start()
        platform.launch(delegate: NSApplication.shared._platformDelegate)
        NSApplication.shared.finishLaunching()
        settle(runtime)
        try XCTUnwrap(sheets.notes["untitled"]).wrappedValue = "written"
        runtime.open(id: "sheet", value: Sheet(name: "plate"))

        let waited = expectation(description: "a moment")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { waited.fulfill() }
        wait(for: [waited], timeout: 5)
        let kept = _SceneRestorationFile.read(file)
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept.first?.sceneStorage["note"], .string("written"))
        XCTAssertNotNil(kept.last?.value, "the plate window, in front, last")
    }
}
