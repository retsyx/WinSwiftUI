@testable import WSUAppKit
@testable import WSUWebKit
import WinSDK
import WSUBridgePlatform
import WSUPlatform
import XCTest

/// The processes that draw a page: they end when the web view is let go,
/// whatever they are doing, and with the program; one that ends by itself is
/// an error to the calls that waited for it. And what there is where no
/// engine can start.
///
/// Every process these tests end is one their own web view started, found
/// from the web view's own browser process.
@MainActor
final class WebViewProcessTests: XCTestCase {
    private var site: TestSite!

    override func setUp() async throws {
        try WebKitTesting.prepare()
        site = TestSite()
        site.page("page", "<!DOCTYPE html><body></body>")
    }

    /// The data folders this process's web views have in the temporary folder.
    private func dataFolders() -> [String] {
        let prefix = "WSUWebView-" + String(GetCurrentProcessId(), radix: 16) + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.sorted()
    }

    /// How long each process of the family takes to be gone, in seconds,
    /// looking for at most a minute, or `limit`; nil for one that is still
    /// there then.
    private func endings(of family: ProcessFamily, within limit: Double = 60) async -> [UInt32: Double?] {
        let start = ContinuousClock.now
        var gone: [UInt32: Double?] = Dictionary(uniqueKeysWithValues: family.identifiers.map { ($0, nil) })
        _ = await WebKitTesting.wait(limit) {
            let running = family.running
            for process in family.identifiers where gone[process]! == nil && !running.contains(process) {
                let taken = ContinuousClock.now - start
                gone[process] = Double(taken.components.seconds) + Double(taken.components.attoseconds) / 1e18
            }
            return running.isEmpty
        }
        return gone
    }

    /// Every process of the family is gone within the minute. Windows ends
    /// a process at once in that none of its code runs again, but the
    /// process is gone only when it has closed its handles and given back
    /// its memory, for which it needs a processor: a fraction of a second on
    /// a quiet machine, and up to twenty on one with every processor busy.
    private func assertGone(_ endings: [UInt32: Double?], _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(endings.values.allSatisfy { $0 != nil },
                      "\(message): seconds each process took to be gone: \(endings.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.map { String(format: "%.2f", $0) } ?? "still there")" })",
                      file: file, line: line)
    }

    /// Two seconds after a web view was let go none of its processes runs
    /// freely: each is gone or being ended. This is what tells the bridge's
    /// ending them from the browser's own leave-taking, which takes five
    /// seconds and more and does not come at all to a page that is busy.
    private func assertEndedAtOnce(_ family: ProcessFamily, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(family.stillFree(), [], "No process of the web view runs on once it is let go.", file: file, line: line)
    }

    func testLettingGoOfAWebViewEndsItsProcessesAndRemovesItsData() async throws {
        let before = dataFolders()
        var webView: WKWebView? = site.makeWebView()
        try await site.load(webView!, "page")
        let browser = try XCTUnwrap(webView?._page?.processIdentifier)
        XCTAssertNotEqual(browser, 0)
        let family = ProcessFamily(browser: browser)
        XCTAssertGreaterThan(family.identifiers.count, 1, "The browser has a process for the page.")
        XCTAssertEqual(family.running, family.identifiers)
        let folders = dataFolders().filter { !before.contains($0) }
        XCTAssertEqual(folders.count, 1, "The web view's data is in a folder of its own in the temporary folder.")
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
        XCTAssertFalse(FileManager.default.fileExists(atPath: executable.path + ".WebView2"),
                       "Nothing is kept beside the program, where the engine would keep its data by default.")

        webView = nil
        try await assertEndedAtOnce(family)
        assertGone(await endings(of: family), "Every process of the web view ends with it")
        let removed = await WebKitTesting.wait(30) { self.dataFolders().filter { !before.contains($0) }.isEmpty }
        XCTAssertTrue(removed, "Its data is removed: \(dataFolders())")
    }

    /// A script that never ends keeps its process busy for good; the web
    /// view lets go of it all the same, and the main thread never waits.
    func testLettingGoEndsAProcessThatWillNeverFinish() async throws {
        var webView: WKWebView? = site.makeWebView()
        try await site.load(webView!, "page")
        let browser = try XCTUnwrap(webView?._page?.processIdentifier)
        var answer: Result<Any, any Error>?
        webView?.callAsyncJavaScript("while (true) {}", arguments: [:], in: nil, in: .defaultClient) { answer = $0 }
        // A snapshot of a page that is busy for good does not come either.
        var snapshot: (NSImage?, (any Error)?)?
        webView?.takeSnapshot(with: nil) { image, error in snapshot = (image, error) }
        try await Task.sleep(for: .milliseconds(1500))
        XCTAssertNil(answer, "The script is still running.")
        XCTAssertNil(snapshot.map { _ in true }, "The page cannot be drawn while its script runs.")
        let family = ProcessFamily(browser: browser)
        XCTAssertGreaterThan(family.identifiers.count, 1)

        let start = ContinuousClock.now
        webView = nil
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500), "Letting go does not wait for the processes.")
        try await assertEndedAtOnce(family)
        assertGone(await endings(of: family), "A process that is busy for good ends as the others do")

        // The next web view is none the worse for it.
        let next = site.makeWebView()
        try await site.load(next, "page")
        let sum = try await next.run("return 1 + 1")
        XCTAssertEqual(sum as? Int, 2)
    }

    func testAProcessThatEndsFailsWhatWaitedForIt() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let browser = try XCTUnwrap(webView._page?.processIdentifier)
        var answer: Result<Any, any Error>?
        webView.callAsyncJavaScript("await new Promise(() => {})", arguments: [:], in: nil, in: .defaultClient) { answer = $0 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(answer)
        // The processes that draw the page and run its scripts. The browser stays.
        let family = ProcessFamily(browser: browser)
        let content = try family.contentProcesses()
        XCTAssertFalse(content.isEmpty, "The page has a process of its own.")
        for process in content { family.end(process) }
        let answered = await WebKitTesting.wait { answer != nil }
        XCTAssertTrue(answered, "The call must not wait for a process that is gone.")
        if case .failure(let error as WKError)? = answer {
            XCTAssertEqual(error.code, .webContentProcessTerminated)
        } else {
            XCTFail("\(String(describing: answer))")
        }
        XCTAssertTrue(site.events.contains("terminated"), "\(site.events)")

        // A load starts a new process for the page.
        try await site.load(webView, "page")
        let sum = try await webView.run("return 2 + 2")
        XCTAssertEqual(sum as? Int, 4)
    }

    /// The program is ended, not asked to end: its web view's processes go
    /// with it. The program is this test product, started again by the test
    /// to run `testHoldsAWebViewOpenForAnotherTest` below.
    func testAWebViewsProcessesEndWithTheProgram() async throws {
        // What a program that ended without letting go left behind: the next program's first web view removes it.
        let temporary = FileManager.default.temporaryDirectory
        let stale = temporary.appendingPathComponent("WSUWebView-7ffffff0-1d0000000000000-1")
        try FileManager.default.createDirectory(at: stale.appendingPathComponent("EBWebView"), withIntermediateDirectories: true)
        try Data("left".utf8).write(to: stale.appendingPathComponent("EBWebView/file"))
        defer { try? FileManager.default.removeItem(at: stale) }

        let holder = Foundation.Process()
        holder.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        holder.arguments = ["WebKitTests.WebViewProcessTests/testHoldsAWebViewOpenForAnotherTest"]
        var environment = ProcessInfo.processInfo.environment
        environment["WSU_WEBKIT_TEST_HOLD"] = "1"
        holder.environment = environment
        let output = Pipe()
        holder.standardOutput = output
        holder.standardError = FileHandle.nullDevice
        try holder.run()
        defer { if holder.isRunning { holder.terminate() } }

        // It prints its browser's process once its page is loaded.
        let reader = LineReader(output.fileHandleForReading)
        var browser: UInt32?
        let found = await WebKitTesting.wait(60) {
            for line in reader.lines where line.hasPrefix("BROWSER ") { browser = UInt32(line.dropFirst(8).trimmingCharacters(in: .whitespaces)) }
            return browser != nil
        }
        XCTAssertTrue(found, "The other program must load its page.")
        let identifier = try XCTUnwrap(browser)
        let family = ProcessFamily(browser: identifier)
        XCTAssertTrue(family.running.contains(identifier))
        XCTAssertGreaterThan(family.identifiers.count, 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "A new program removes the data of one that is gone.")
        let prefix = "WSUWebView-" + String(holder.processIdentifier, radix: 16) + "-"
        let names = try FileManager.default.contentsOfDirectory(atPath: temporary.path).filter { $0.hasPrefix(prefix) }
        XCTAssertEqual(names.count, 1, "The other program's web view has its data folder.")

        holder.terminate()
        // Windows ends them as it closes the ended program's handles. Nobody is left to hasten them as the bridge
        // does for a view that is let go, so on a busy machine they are there for a while after they were ended:
        // more than a minute was seen (Bridge/INTERFACE-NOTES.md, 178).
        let ended = await WebKitTesting.wait(60) { family.unended.isEmpty }
        XCTAssertTrue(ended, "No process of the web view runs on once the program that had it is ended: \(family.unended)")
        assertGone(await endings(of: family, within: 300), "The web view's processes end with the program that had it")
        // The program had no chance to remove its folder; the test, which started it, does.
        for name in names {
            let folder = temporary.appendingPathComponent(name)
            _ = await WebKitTesting.wait(10) { (try? FileManager.default.removeItem(at: folder)) != nil || !FileManager.default.fileExists(atPath: folder.path) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        }
    }

    /// A program that simply ends, its web view still open, leaves no data
    /// folder in the temporary folder: the bridge ends the view's processes
    /// and removes the folder as it is unloaded, if the processes are gone
    /// within five seconds, as they are unless the machine is very busy;
    /// and a folder left then is removed by the next program's first web
    /// view. The program is this test product again, running
    /// `testEndsWithAWebViewOpenForAnotherTest`.
    func testAProgramThatEndsWithAWebViewOpenLeavesNoData() async throws {
        /// Runs the other program to its end, and returns its data folder's name.
        func run() async throws -> String {
            let holder = Foundation.Process()
            holder.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            holder.arguments = ["WebKitTests.WebViewProcessTests/testEndsWithAWebViewOpenForAnotherTest"]
            var environment = ProcessInfo.processInfo.environment
            environment["WSU_WEBKIT_TEST_HOLD"] = "2"
            holder.environment = environment
            let output = Pipe()
            holder.standardOutput = output
            holder.standardError = FileHandle.nullDevice
            try holder.run()
            defer { if holder.isRunning { holder.terminate() } }
            let reader = LineReader(output.fileHandleForReading)
            let ended = await WebKitTesting.wait(120) { !holder.isRunning }
            XCTAssertTrue(ended, "The other program must end by itself.")
            let folder = reader.lines.last { $0.hasPrefix("FOLDER ") }.map { String($0.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            let name = try XCTUnwrap(folder, "The other program had a web view: \(reader.lines.suffix(3))")
            XCTAssertTrue(name.hasPrefix("WSUWebView-" + String(holder.processIdentifier, radix: 16) + "-"), name)
            return name
        }
        let temporary = FileManager.default.temporaryDirectory
        let first = temporary.appendingPathComponent(try await run())
        if FileManager.default.fileExists(atPath: first.path) {
            // The machine is busy: the browser was not gone in time. It holds a lock file while it is there.
            let lock = first.appendingPathComponent("EBWebView/lockfile").path
            let gone = await WebKitTesting.wait(90) { !FileManager.default.fileExists(atPath: lock) }
            XCTAssertTrue(gone, "The program's browser ends with it.")
            try await Task.sleep(for: .seconds(2))
            let second = temporary.appendingPathComponent(try await run())
            XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "The next program's first web view removes what the last one left.")
            // What the second left, if it did, is the test's to remove: it started the program.
            _ = await WebKitTesting.wait(90) { (try? FileManager.default.removeItem(at: second)) != nil || !FileManager.default.fileExists(atPath: second.path) }
        }
        try? FileManager.default.removeItem(at: first)
    }

    /// A web view that is let go while its engine starts has begun a
    /// browser already: that is ended with the view, as a ready view's is,
    /// and not left to go by itself, which takes it seconds; and the view's
    /// data is removed.
    func testAWebViewLetGoWhileItStartsEndsTheBrowserItHadBegun() async throws {
        let before = dataFolders()
        var webView: WKWebView? = site.makeWebView()
        // The browser process is there some time before the view is ready: the view is let go in between.
        var browser: UInt32?
        let came = await WebKitTesting.wait(30) {
            browser = ProcessFamily.browsersStartedByThisProgram().first
            return browser != nil
        }
        XCTAssertTrue(came, "The view's browser process comes.")
        let family = ProcessFamily(browser: try XCTUnwrap(browser))
        let wasReady = (webView?._page?.processIdentifier ?? 0) != 0
        let start = ContinuousClock.now
        webView = nil
        try XCTSkipIf(wasReady, "The view was ready before it could be let go: nothing of its start was seen.")
        let ended = await WebKitTesting.wait(30) { family.unended.isEmpty }
        let taken = ContinuousClock.now - start
        XCTAssertTrue(ended, "The browser that had begun is ended.")
        XCTAssertLessThan(taken, .seconds(3), "It is ended with the view, not left to go by itself: \(taken)")
        let removed = await WebKitTesting.wait(60) { self.dataFolders().filter { !before.contains($0) }.isEmpty }
        XCTAssertTrue(removed, "The view's data is removed: \(dataFolders())")
        let browsers = try ProcessFamily.browsersOfThisProgram()
        XCTAssertEqual(browsers, [], "And no browser of its is left.")
    }

    /// The first web view of a program removes what programs that are gone
    /// left behind. That is the view's own thread's work: the main thread,
    /// which made the view and asks things of it, does not wait for it. The
    /// program is this test product again, running
    /// `testMakesAWebViewBesideOldDataForAnotherTest`.
    func testTheMainThreadDoesNotWaitForOldDataToBeRemoved() async throws {
        // What a program that is gone left: a folder with enough in it that removing it takes a while.
        let stale = FileManager.default.temporaryDirectory.appendingPathComponent("WSUWebView-7fffffe0-1d0000000000000-1")
        try? FileManager.default.removeItem(at: stale)
        defer { try? FileManager.default.removeItem(at: stale) }
        for folder in 0..<40 {
            let inside = stale.appendingPathComponent("EBWebView/\(folder)")
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            for file in 0..<100 { try Data("left".utf8).write(to: inside.appendingPathComponent("\(file)")) }
        }

        let holder = Foundation.Process()
        holder.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        holder.arguments = ["WebKitTests.WebViewProcessTests/testMakesAWebViewBesideOldDataForAnotherTest"]
        var environment = ProcessInfo.processInfo.environment
        environment["WSU_WEBKIT_TEST_HOLD"] = "3"
        environment["WSU_WEBKIT_TEST_STALE"] = stale.path
        holder.environment = environment
        let output = Pipe()
        holder.standardOutput = output
        holder.standardError = FileHandle.nullDevice
        try holder.run()
        defer { if holder.isRunning { holder.terminate() } }
        let reader = LineReader(output.fileHandleForReading)
        let ended = await WebKitTesting.wait(120) { !holder.isRunning }
        XCTAssertTrue(ended, "The other program must end by itself.")
        let line = try XCTUnwrap(reader.lines.last { $0.hasPrefix("ASKED ") }, "\(reader.lines.suffix(3))")
        let parts = line.split(separator: " ")
        let milliseconds = try XCTUnwrap(parts.count == 3 ? Double(parts[1]) : nil, line)
        XCTAssertEqual(String(parts[2]), "true", "The old data was still being removed when the main thread had its answer: \(line)")
        XCTAssertLessThan(milliseconds, 100, "What the main thread asked of the new view took \(milliseconds) ms.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "The old data is removed by the time the program ends.")
    }

    func testMakesAWebViewBesideOldDataForAnotherTest() async throws {
        guard ProcessInfo.processInfo.environment["WSU_WEBKIT_TEST_HOLD"] == "3",
              let stale = ProcessInfo.processInfo.environment["WSU_WEBKIT_TEST_STALE"] else {
            throw XCTSkip("Only run by testTheMainThreadDoesNotWaitForOldDataToBeRemoved.")
        }
        let webView = site.makeWebView()
        // The view's thread has begun by now; what the main thread asks next meets it at its work.
        Sleep(50)
        let start = ContinuousClock.now
        webView.setFrameSize(NSSize(width: 120, height: 90))
        let taken = ContinuousClock.now - start
        let there = FileManager.default.fileExists(atPath: stale)
        let milliseconds = Double(taken.components.seconds) * 1000 + Double(taken.components.attoseconds) / 1e15
        print("ASKED \(milliseconds) \(there)")
        fflush(stdout)
        try await site.load(webView, "page")
    }

    /// With its process gone and no load since, the page has nothing to run
    /// a script in: the call fails, it does not wait.
    func testAScriptCalledAfterThePagesProcessEndedFailsAndDoesNotWait() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        let family = ProcessFamily(browser: try XCTUnwrap(webView._page?.processIdentifier))
        let content = try family.contentProcesses()
        XCTAssertFalse(content.isEmpty)
        for process in content { family.end(process) }
        let told = await WebKitTesting.wait { self.site.events.contains("terminated") }
        XCTAssertTrue(told, "\(site.events)")
        do {
            _ = try await webView.run("return 1", timeout: 5)
            XCTFail("There is no process to run the script.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .webContentProcessTerminated)
        } catch {
            XCTFail("The call must fail, not wait: \(error)")
        }
        // A load brings a process, and scripts run again.
        try await site.load(webView, "page")
        let sum = try await webView.run("return 2 + 2")
        XCTAssertEqual(sum as? Int, 4)
    }

    /// A task the handler still owes an answer is stopped when the page's
    /// process ends: nobody is left to take the answer.
    func testAPagesProcessEndingStopsItsTasks() async throws {
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        site.holdsTasks = true
        webView.callAsyncJavaScript("await fetch('held'); return 1", in: nil, in: .defaultClient) { _ in }
        let asked = await WebKitTesting.wait { self.site.held.count == 1 }
        XCTAssertTrue(asked, "\(site.events)")
        let family = ProcessFamily(browser: try XCTUnwrap(webView._page?.processIdentifier))
        for process in try family.contentProcesses() { family.end(process) }
        let told = await WebKitTesting.wait { self.site.events.contains("terminated") }
        XCTAssertTrue(told, "\(site.events)")
        let stop = site.events.firstIndex(of: "stop wsu-test://site/held"), terminated = site.events.firstIndex(of: "terminated")
        XCTAssertNotNil(stop, "The handler is told that its task is not wanted: \(site.events)")
        if let stop, let terminated { XCTAssertLessThan(stop, terminated, "\(site.events)") }
        XCTAssertTrue(site.stopped.first === site.held.first)
    }

    /// The web view that outlives `testEndsWithAWebViewOpenForAnotherTest`.
    private static var keptOpen: WKWebView?

    func testEndsWithAWebViewOpenForAnotherTest() async throws {
        guard ProcessInfo.processInfo.environment["WSU_WEBKIT_TEST_HOLD"] == "2" else {
            throw XCTSkip("Only run by testAProgramThatEndsWithAWebViewOpenLeavesNoData.")
        }
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        print("FOLDER \(dataFolders().last ?? "")")
        fflush(stdout)
        Self.keptOpen = webView
    }

    func testHoldsAWebViewOpenForAnotherTest() async throws {
        guard ProcessInfo.processInfo.environment["WSU_WEBKIT_TEST_HOLD"] == "1" else {
            throw XCTSkip("Only run by testAWebViewsProcessesEndWithTheProgram.")
        }
        let webView = site.makeWebView()
        try await site.load(webView, "page")
        print("BROWSER \(webView._page?.processIdentifier ?? 0)")
        fflush(stdout)
        try await Task.sleep(for: .seconds(120))
    }

    // MARK: Where there is no engine

    /// As on a machine without the WebView2 Runtime: the loader is pointed
    /// at a folder with no browser in it.
    func testWithoutTheRuntimeALoadFailsWithAnErrorThatSaysSo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WSUWebKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        WebKitTesting.setEnvironment("WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", folder.path)
        defer { WebKitTesting.setEnvironment("WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", nil) }

        let webView = site.makeWebView()
        do {
            try await site.load(webView, "page")
            XCTFail("There is no browser to load with.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .unknown)
            XCTAssertTrue(error.localizedDescription.contains("WebView2 Runtime"), error.localizedDescription)
        }
        XCTAssertTrue(site.events.last?.hasPrefix("fail provisional") == true, "\(site.events)")
        do {
            _ = try await webView.run("return 1")
            XCTFail("There is no page to run a script in.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .unknown)
        }
        do {
            _ = try await webView.picture()
            XCTFail("There is no page to draw.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .unknown)
        }
        // A later load fails the same way, at once.
        do {
            try await site.load(webView, "page", timeout: 5)
            XCTFail("There is still no browser.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .unknown)
        }
    }

    /// A program that does not link the bridge has no engine at all.
    func testWithoutAnEngineALoadFailsWithAnError() async throws {
        let make = WebEngine.makeDefault
        WebEngine.makeDefault = nil
        WebEngine.install(nil)
        defer { WebEngine.makeDefault = make }
        let webView = site.makeWebView()
        do {
            try await site.load(webView, "page", timeout: 5)
            XCTFail("There is no engine to load with.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .unknown)
        }
        do {
            _ = try await webView.run("return 1", timeout: 5)
            XCTFail("There is no page.")
        } catch let error as WKError {
            XCTAssertEqual(error.code, .unknown)
        }
    }

    func testAWebViewNeedsADataStoreThatKeepsNothing() {
        let configuration = WKWebViewConfiguration()
        XCTAssertTrue(configuration.websiteDataStore.isPersistent)
        XCTAssertTrue(WKWebsiteDataStore.default() === WKWebsiteDataStore.default())
        let store = WKWebsiteDataStore.nonPersistent()
        XCTAssertFalse(store.isPersistent)
        XCTAssertFalse(store === WKWebsiteDataStore.nonPersistent(), "Each is a store of its own.")
        XCTAssertTrue(configuration.defaultWebpagePreferences.allowsContentJavaScript)
    }
}

/// Reads a pipe's text as it comes, on a thread of its own.
private final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    init(_ handle: FileHandle) {
        Thread.detachNewThread { [self] in
            while true {
                let data = handle.availableData
                if data.isEmpty { return }
                lock.lock()
                text += String(decoding: data, as: UTF8.self)
                lock.unlock()
            }
        }
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }
}
