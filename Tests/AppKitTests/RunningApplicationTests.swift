@testable import WSUAppKit
import WSUPlatform
import XCTest

/// Records what the delegate hears as the application is launched, brought
/// forward and asked to open things.
private final class LaunchLog: NSObject, NSApplicationDelegate {
    var events: [String] = []
    var opened: [[URL]] = []
    var handlesReopen = true

    func applicationWillFinishLaunching(_ notification: Notification) { events.append("will finish launching") }
    func applicationDidFinishLaunching(_ notification: Notification) { events.append("did finish launching") }
    func applicationDidBecomeActive(_ notification: Notification) { events.append("active") }
    func applicationDidResignActive(_ notification: Notification) { events.append("inactive") }

    func application(_ application: NSApplication, open urls: [URL]) {
        events.append("open")
        opened.append(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        events.append("reopen \(flag)")
        return handlesReopen
    }
}

/// An application among others: what it is started with, how it and others
/// come forward, and what it sends and starts itself. On the headless
/// platform, whose other programs are the ones a test lists; nothing is
/// started or activated.
final class RunningApplicationTests: XCTestCase {
    @MainActor
    private func launch(with urls: [URL] = []) -> (HeadlessPlatform, LaunchLog) {
        let platform = installHeadlessPlatform()
        let log = LaunchLog()
        NSApp.delegate = log
        platform.launchURLs = urls
        platform.launch(delegate: NSApp._platformDelegate)
        return (platform, log)
    }

    private let other = PlatformProgram(processIdentifier: 4242, name: "Other", executablePath: #"C:\Programs\Other\Other.exe"#,
                                        launchDate: Date(timeIntervalSince1970: 1_000_000))

    // MARK: Launching

    func testWhatTheApplicationIsStartedToOpenComesBeforeItHasLaunched() {
        onMainActor {
            let urls = ["bracket", "plate"].map { URL(fileURLWithPath: "C:/designs/\($0).lad") }
            let (platform, log) = launch(with: urls)
            XCTAssertEqual(log.events, ["will finish launching", "open", "did finish launching"])
            XCTAssertEqual(log.opened, [urls], "all at once")
            platform.userOpens([urls[1]])
            XCTAssertEqual(log.opened, [urls, [urls[1]]], "a later request goes straight to the delegate")
        }
    }

    func testStartedWithNothingToOpenTheDelegateIsNotAsked() {
        onMainActor {
            let (_, log) = launch()
            XCTAssertEqual(log.events, ["will finish launching", "did finish launching"])
        }
    }

    // MARK: Running applications

    func testThisApplicationByItsProcessIdentifier() throws {
        try onMainActor {
            _ = launch()
            let identifier = pid_t(ProcessInfo.processInfo.processIdentifier)
            let application = try XCTUnwrap(NSRunningApplication(processIdentifier: identifier))
            XCTAssertEqual(application, .current)
            XCTAssertEqual(application.hash, NSRunningApplication.current.hash)
            XCTAssertEqual(application.bundleURL, Bundle.main.bundleURL)
            XCTAssertEqual(application.executableURL, Bundle.main.executableURL)
            XCTAssertNotNil(application.launchDate)
            XCTAssertFalse(application.isTerminated)
            XCTAssertFalse(application.isActive)
            _ = makeShownWindow()
            XCTAssertTrue(application.isActive)
        }
    }

    func testAnotherApplicationByItsProcessIdentifier() throws {
        try onMainActor {
            let (platform, _) = launch()
            XCTAssertNil(NSRunningApplication(processIdentifier: 4242), "no process has the identifier")
            platform.programs = [other]
            let application = try XCTUnwrap(NSRunningApplication(processIdentifier: 4242))
            XCTAssertEqual(application.processIdentifier, 4242)
            XCTAssertEqual(application.localizedName, "Other")
            XCTAssertEqual(application.launchDate, other.launchDate)
            XCTAssertEqual(application.executableURL, URL(fileURLWithPath: other.executablePath))
            XCTAssertEqual(application.bundleURL?.lastPathComponent, "Other", "its bundle is its folder, as this one's is")
            XCTAssertNotEqual(application, .current)
            XCTAssertEqual(application, NSRunningApplication(processIdentifier: 4242))
            XCTAssertFalse(application.isTerminated)

            // Another process with the same identifier is not the application.
            var later = other
            later.launchDate += 60
            platform.programs = [later]
            XCTAssertTrue(application.isTerminated)
            platform.programs = []
            XCTAssertTrue(application.isTerminated)
        }
    }

    // MARK: Activation

    func testAnApplicationHandsActivationOver() throws {
        try onMainActor {
            let (platform, log) = launch()
            platform.programs = [other]
            let application = try XCTUnwrap(NSRunningApplication(processIdentifier: 4242))
            XCTAssertFalse(application.activate(from: .current), "only the active application can put another in front")

            _ = makeShownWindow()
            XCTAssertFalse(application.isActive)
            NSApp.yieldActivation(to: application)
            XCTAssertEqual(platform.programsAllowedToActivate, [4242])
            XCTAssertTrue(NSApp.isActive, "yielding changes nothing until the other activates")
            XCTAssertTrue(application.activate(from: .current))
            XCTAssertTrue(application.isActive)
            XCTAssertFalse(NSApp.isActive)
            XCTAssertFalse(NSRunningApplication.current.isActive)
            XCTAssertEqual(Array(log.events.suffix(2)), ["active", "inactive"])

            XCTAssertTrue(NSRunningApplication.current.activate())
            XCTAssertTrue(NSApp.isActive)
            XCTAssertFalse(application.isActive)
        }
    }

    func testAnApplicationWithNoWindowBecomesActive() {
        onMainActor {
            let (platform, log) = launch()
            log.events = []
            NSApp.activate(ignoringOtherApps: true)
            XCTAssertTrue(NSApp.isActive)
            NSApp.activate(ignoringOtherApps: true)
            XCTAssertEqual(log.events, ["active"], "once")
            let window = makeShownWindow()
            XCTAssertEqual(log.events, ["active"], "its first window takes over from it")
            window.orderOut(nil)
            XCTAssertEqual(log.events, ["active", "inactive"])

            platform.activatesWithoutWindow = false
            NSApp.activate(ignoringOtherApps: true)
            XCTAssertFalse(NSApp.isActive, "where the system does not let it, it stays as it was")
        }
    }

    // MARK: The application starting itself

    @MainActor
    private func open(_ urls: [URL], new: Bool, arguments: [String] = [], environment: [String: String] = [:])
        -> Result<NSRunningApplication, any Error> {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = new
        configuration.arguments = arguments
        configuration.environment = environment
        return NSWorkspace.shared._open(urls, withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
    }

    func testAnotherInstanceOfThisApplicationIsStarted() throws {
        try onMainActor {
            let (platform, log) = launch()
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-instance-\(UUID().uuidString).txt")
            try Data().write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            log.events = []

            _ = try open([], new: true).get()
            _ = try open([file], new: true, arguments: ["-key", "value"], environment: ["WSU_ROLE": "second"]).get()
            XCTAssertEqual(platform.instances.map(\.arguments.count), [0, 3])
            XCTAssertEqual(platform.instances[1].arguments.suffix(2), ["-key", "value"])
            XCTAssertEqual(platform.instances[1].arguments.first.map { URL(fileURLWithPath: $0).lastPathComponent }, file.lastPathComponent)
            XCTAssertEqual(platform.instances[1].environment, ["WSU_ROLE": "second"])
            platform.runPostedWork()
            XCTAssertEqual(log.events, [], "this one is asked nothing")

            let missing = file.deletingLastPathComponent().appendingPathComponent("wsu-none-\(UUID().uuidString)")
            XCTAssertThrowsError(try open([missing], new: true).get()) {
                XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoSuchFile)
            }
            platform.opensSucceed = false
            XCTAssertThrowsError(try open([], new: true).get()) { XCTAssertEqual(($0 as? CocoaError)?.code, .executableLoad) }
        }
    }

    func testTheRunningInstanceOpensWhatItIsAskedToOpenWithItself() throws {
        try onMainActor {
            let (platform, log) = launch()
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("wsu-instance-\(UUID().uuidString).txt")
            try Data().write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            log.events = []

            XCTAssertEqual(try open([file], new: false).get(), .current)
            XCTAssertEqual(try open([], new: false).get(), .current)
            XCTAssertEqual(log.events, [], "not from inside the call")
            platform.runPostedWork()
            XCTAssertEqual(log.events, ["open", "reopen false"])
            XCTAssertEqual(log.opened, [[file]])
            XCTAssertTrue(platform.instances.isEmpty)
        }
    }

    // MARK: Apple events

    func testAReopenEventToTheProcessItselfIsAClickOnItsDockIcon() throws {
        try onMainActor {
            let (_, log) = launch()
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication), targetDescriptor: .currentProcess(),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            XCTAssertEqual(event.eventClass, 0x6165_7674)
            XCTAssertEqual(event.eventID, 0x7261_7070)
            log.events = []
            log.handlesReopen = false
            try event.sendEvent(options: .noReply, timeout: 0)
            XCTAssertEqual(log.events, ["reopen false"])

            // Where the delegate leaves it to AppKit, a minimized window comes back.
            let window = makeShownWindow()
            window.miniaturize(nil)
            log.handlesReopen = true
            log.events = []
            try event.sendEvent(options: [.noReply], timeout: 0)
            XCTAssertEqual(log.events.first, "reopen false", "and then the window that came back made the app active")
            XCTAssertFalse(window.isMiniaturized)
            XCTAssertThrowsError(try NSAppleEventDescriptor.null().sendEvent(timeout: 0), "it is no event")
        }
    }

    // MARK: Disks

    func testDisksThatComeAndGoAreToldToTheWorkspacesOwnObservers() {
        onMainActor {
            let (platform, _) = launch()
            nonisolated(unsafe) var heard: [Notification] = []
            nonisolated(unsafe) var elsewhere = 0
            let names = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification]
            let own = names.map { name in
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: nil) { heard.append($0) }
            }
            let others = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in elsewhere += 1 }
            }
            defer {
                own.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
                others.forEach(NotificationCenter.default.removeObserver)
            }
            let disk = FileManager.default.temporaryDirectory
            platform.simulateVolumes(mounted: [disk])
            platform.simulateVolumes(unmounted: [disk])
            XCTAssertEqual(heard.map(\.name), names)
            XCTAssertEqual(heard.map { $0.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL }, [disk, disk])
            XCTAssertNotNil(heard[0].userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String)
            XCTAssertEqual(elsewhere, 0)
        }
    }
}
