// WSUBridgePlatformCheck: scenarios for the platform over the native bridge.
//
//   WSUBridgePlatformCheck [--headless] [scenario ...]
//
// `run` never returns, so these cannot be XCTest cases: the program starts
// the platform, runs the scenarios on the UI thread from
// `applicationDidLaunch`, then asks the app to quit and exits from
// `applicationWillTerminate` with 0 when every check passed. With
// --headless the same scenarios run on the headless platform, which skips
// what needs pixels or bridge handles. Scenarios marked pending run only
// when named. Scripts/test-bridge-platform.ps1 builds the bridge, puts the
// DLL beside this program and runs it both ways. On the bridge, the program
// names an automation pipe of its own in WSU_AUTOMATION unless one is named,
// so that the channel opens at launch as an app's does (the automation
// scenario).
import Foundation
import WinSDK
import WSUBridgePlatform
import WSUPlatform

/// The application delegate that runs the scenarios.
@MainActor
final class Runner: PlatformApplicationDelegate {
    let harness: Harness
    let selected: [String]
    private(set) var launches = 0
    private(set) var willWaits = 0
    private(set) var shouldTerminateCalls = 0
    private(set) var willTerminateCalls = 0
    private var refusesTermination = false
    private var started = Date()

    init(harness: Harness, selected: [String]) {
        self.harness = harness
        self.selected = selected
    }

    func applicationDidLaunch() {
        launches += 1
        Task { @MainActor in await self.runAll() }
    }

    func applicationShouldTerminate() -> Bool {
        shouldTerminateCalls += 1
        return !refusesTermination
    }

    func applicationWillTerminate() {
        willTerminateCalls += 1
        let h = harness
        h.scenario = "termination"
        h.check(shouldTerminateCalls == 2 && willTerminateCalls == 1,
                "applicationWillTerminate is the last call, after the delegate agreed (asked \(shouldTerminateCalls))")
        Harness.log("\n\(h.checks) checks, \(h.failures) failed, \(h.skips) skipped, "
            + String(format: "%.1f s", Date().timeIntervalSince(started)))
        fflush(stdout)
        ExitProcess(h.failures == 0 ? 0 : 1)
    }

    func application(open urls: [URL]) {}
    func applicationAppearanceDidChange() {}

    /// Where a scenario wants the app's activation logged.
    var activityLog: EventLog?

    func applicationDidChangeActive(_ isActive: Bool) {
        activityLog?.add("app.active(\(isActive))")
    }

    func applicationWillWait() {
        willWaits += 1
    }

    func runAll() async {
        started = Date()
        let h = harness
        let names = Set(scenarios.map(\.name))
        for name in selected where !names.contains(name) {
            Harness.log("no scenario is called \(name); there are: \(scenarios.map(\.name).joined(separator: ", "))")
            fflush(stdout)
            ExitProcess(2)
        }
        for scenario in scenarios {
            if selected.isEmpty ? scenario.isPending : !selected.contains(scenario.name) { continue }
            h.scenario = scenario.name
            Harness.log(scenario.name)
            await scenario.run(h, self)
        }
        // The run ends as an app's does: asked to quit, the delegate is
        // consulted, and the process exits after applicationWillTerminate.
        h.scenario = "termination"
        Harness.log("termination")
        refusesTermination = true
        h.platform.terminate(force: false)
        h.check(shouldTerminateCalls == 1 && willTerminateCalls == 0,
                "applicationShouldTerminate can refuse to quit (asked \(shouldTerminateCalls))")
        await h.nextTurn()
        refusesTermination = false
        h.platform.terminate(force: false)
        await h.turns(5)
        h.check(false, "terminate returned and the process went on")
        ExitProcess(1)
    }
}

// A trap (a failed precondition, or a bridge function that is not
// implemented) has printed its message by the time it raises its exception:
// end the process with code 3 instead of a crash report on the user's
// desktop. A vectored handler sees the exception first, wherever it happens,
// including inside WinUI's dispatching, which an unhandled-exception filter
// does not reach.
_ = AddVectoredExceptionHandler(1) { pointers in
    let code = pointers?.pointee.ExceptionRecord?.pointee.ExceptionCode
    // Swift's traps: an illegal instruction (ud2), or a breakpoint.
    guard code == DWORD(bitPattern: -1_073_741_795) || code == DWORD(0x8000_0003) else {
        return EXCEPTION_CONTINUE_SEARCH
    }
    fflush(stdout)
    fflush(stderr)
    ExitProcess(3)
}

MainActor.assumeIsolated {
    let arguments = Array(CommandLine.arguments.dropFirst())
    let isHeadless = arguments.contains("--headless")
    let selected = arguments.filter { !$0.hasPrefix("--") }
    let platform: any PlatformServices
    if isHeadless {
        let headless = HeadlessPlatform()
        Platform.install(headless)
        platform = headless
    } else {
        // The automation scenario's channel, opened at launch as an app's is,
        // on a pipe of this process's own unless the caller named one.
        if ProcessInfo.processInfo.environment[AutomationChannel.environmentVariable] == nil {
            _ = AutomationChannel.environmentVariable.withCString(encodedAs: UTF16.self) { variable in
                "wsu-platform-check-\(GetCurrentProcessId())".withCString(encodedAs: UTF16.self) {
                    SetEnvironmentVariableW(variable, $0)
                }
            }
        }
        // Linking WSUBridgePlatform installed it as the default; making it
        // loads the DLL, or stops with a message saying where it looked.
        platform = Platform.current
    }
    Harness.log("platform: \(type(of: platform))")
    let runner = Runner(harness: Harness(platform: platform, isHeadless: isHeadless), selected: selected)
    platform.run(ApplicationOptions(theme: .light, displayName: "WSU platform check", keepsRunningWithoutWindows: true),
                 delegate: runner)
}
