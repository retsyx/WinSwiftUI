import CSpikeBridge
import Foundation

// libdispatch's hooks for a foreign run loop: an event that is signalled when
// the main queue has work, and the function that drains it. CoreFoundation
// uses the same pair.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
func _dispatch_get_main_queue_handle_4CF() -> UnsafeMutableRawPointer?
@_silgen_name("_dispatch_main_queue_callback_4CF")
func _dispatch_main_queue_callback_4CF(_ message: UnsafeMutableRawPointer?)

final class Results {
    var launched = false
    var clicks = 0
    var menuItems: [String] = []
    var texts: [String] = []
    var closed = false
    var mainQueueRan = false
    var mainActorTaskRan = false
    var hopFromBackgroundLandedOnMain = false
    var postedFromBackground = false
}

let results = Results()
func resultsFrom(_ context: UnsafeMutableRawPointer?) -> Results {
    Unmanaged<Results>.fromOpaque(context!).takeUnretainedValue()
}

var callbacks = WSUSpikeCallbacks()
callbacks.context = Unmanaged.passUnretained(results).toOpaque()
callbacks.launched = { context in
    let results = resultsFrom(context)
    results.launched = true
    // From here on, WinUI's loop drains Swift's main queue.
    wsu_spike_watch_event(_dispatch_get_main_queue_handle_4CF(), { _ in _dispatch_main_queue_callback_4CF(nil) }, nil)
    DispatchQueue.main.async { results.mainQueueRan = true }
    Task { @MainActor in results.mainActorTaskRan = true }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
        DispatchQueue.main.async { results.hopFromBackgroundLandedOnMain = Thread.isMainThread }
        wsu_spike_post({ context in resultsFrom(context).postedFromBackground = Thread.isMainThread },
                       Unmanaged.passUnretained(results).toOpaque())
    }
}
callbacks.button_clicked = { context in resultsFrom(context).clicks += 1 }
callbacks.menu_chosen = { context, item in resultsFrom(context).menuItems.append(String(cString: item!)) }
callbacks.text_changed = { context, text in resultsFrom(context).texts.append(String(cString: text!)) }
callbacks.closed = { context in
    // WinUI ends the process when its loop finishes, so `wsu_spike_run` does
    // not return to its caller. Report from here, the last callback.
    let results = resultsFrom(context)
    results.closed = true
    report(results)
}

let autotest = CommandLine.arguments.contains("--autotest")

func report(_ results: Results) {
    let frames = wsu_spike_frames_presented()
    let checks: [(String, Bool)] = [
        ("launched callback reached Swift", results.launched),
        ("button click reached Swift (\(results.clicks))", !autotest || results.clicks == 1),
        ("menu choice reached Swift \(results.menuItems)", !autotest || results.menuItems == ["Open Design"]),
        ("text change reached Swift \(results.texts)", !autotest || results.texts.last == "a bracket with two holes"),
        ("closed callback reached Swift", results.closed),
        ("swap chain presented frames (\(frames))", frames > 30),
        ("DispatchQueue.main ran under WinUI's loop", results.mainQueueRan),
        ("Task { @MainActor } ran under WinUI's loop", results.mainActorTaskRan),
        ("background -> DispatchQueue.main landed on the main thread", results.hopFromBackgroundLandedOnMain),
        ("background -> wsu_spike_post landed on the main thread", results.postedFromBackground),
    ]
    for (name, passed) in checks { print(passed ? "PASS" : "FAIL", name) }
    fflush(stdout)
    exit(checks.allSatisfy(\.1) ? 0 : 1)
}

let status = wsu_spike_run(&callbacks, autotest ? 1 : 0)
print("wsu_spike_run returned HRESULT \(String(UInt32(bitPattern: status), radix: 16))")
exit(status == 0 ? 0 : 2)
