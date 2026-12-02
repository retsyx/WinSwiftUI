// FullScreenTests.cpp: `wsu_window_set_full_screen` and the window callback
// `full_screen_changed`, the second amendment to version 2 (work package
// 3.19), with version 3's rulings V2 to V4: `wsu_window_is_full_screen` and
// the state during the change, the system's minimizing, and leaving always.
//
// Full screen covers the user's screen, so the scenario keeps it as short as
// it can: only the test's own windows (by handle, their HWNDs checked to be
// this process's) ever enter it, none is activated, and each leaves at once,
// in the same turn, once the checks that need it in full screen are made;
// nothing waits for the UI loop while a window is in full screen. A window
// still in full screen after leaving (a failure) is closed at once.
#include "TestSupport.h"

#include <algorithm>

namespace bridge_tests {

namespace {

bool about(double a, double b, double tolerance = 0.51) { return std::abs(a - b) <= tolerance; }

bool same_rect(WSURect a, WSURect b, double tolerance = 0.51)
{
    return about(a.x, b.x, tolerance) && about(a.y, b.y, tolerance) && about(a.width, b.width, tolerance) &&
           about(a.height, b.height, tolerance);
}

std::string describe(WSURect r)
{
    char text[128];
    std::snprintf(text, sizeof text, "(%.1f, %.1f) %.1f x %.1f", r.x, r.y, r.width, r.height);
    return text;
}

std::string describe(WSUInsets i)
{
    char text[128];
    std::snprintf(text, sizeof text, "top %.2f, leading %.2f, bottom %.2f, trailing %.2f", i.top, i.leading, i.bottom,
                  i.trailing);
    return text;
}

/// What one window's callbacks heard, and what the window looked like when
/// `full_screen_changed` came.
struct Probe
{
    WSUWindow window = nullptr;
    std::string heard;
    /// `wsu_window_set_full_screen` is running.
    bool in_call = false;
    /// `full_screen_changed` calls made while it ran.
    int calls_in_call = 0;
    WSURect frame_seen{};
    WSUInsets insets_seen{};
    WSUSize content_seen{};
    bool maximized_seen = false;
    /// `activation_changed(true)` calls: none is expected, ever.
    int activations = 0;
    /// `occlusion_changed` calls, as "visible," and "hidden,".
    std::string occlusion;
    /// `moved` and `resized` calls made while `wsu_window_set_full_screen`
    /// ran, each with the state `wsu_window_is_full_screen` gave during it,
    /// as "moved(full)," or "resized(not),"; and those that came after
    /// `full_screen_changed` (V2: it is the last report of the change).
    std::string reports;
    int reports_after_change = 0;
};

void note_report(Probe &p, const char *what)
{
    if (!p.in_call) return;
    p.reports += std::string(what) + (wsu_window_is_full_screen(p.window) ? "(full)," : "(not),");
    if (p.calls_in_call > 0) ++p.reports_after_change;
}

WSUWindowCallbacks probing(Probe *probe)
{
    WSUWindowCallbacks c{};
    c.context = probe;
    c.activation_changed = [](void *context, bool active) {
        if (!active) return;
        ++static_cast<Probe *>(context)->activations;
        log("  the window was activated\n");
    };
    c.occlusion_changed = [](void *context, bool visible) {
        static_cast<Probe *>(context)->occlusion += visible ? "visible," : "hidden,";
    };
    c.full_screen_changed = [](void *context, bool on) {
        auto p = static_cast<Probe *>(context);
        p->heard += on ? "full(on)," : "full(off),";
        if (p->in_call) ++p->calls_in_call;
        p->frame_seen = wsu_window_frame(p->window);
        p->insets_seen = wsu_window_content_insets(p->window);
        p->content_seen = wsu_window_content_size(p->window);
        p->maximized_seen = wsu_window_is_maximized(p->window);
    };
    c.minimized_changed = [](void *context, bool on) { static_cast<Probe *>(context)->heard += on ? "min(on)," : "min(off),"; };
    c.closed = [](void *context) { static_cast<Probe *>(context)->heard += "closed,"; };
    // The window's state during the change's moves and resizes (V2).
    c.moved = [](void *context, WSUPoint) { note_report(*static_cast<Probe *>(context), "moved"); };
    c.resized = [](void *context, WSUSize) { note_report(*static_cast<Probe *>(context), "resized"); };
    return c;
}

/// Asks for full screen, noting the call so that the callback can say it
/// came during it. Returns how many reports the call made.
int set_full(Probe &p, bool on)
{
    p.calls_in_call = 0;
    p.reports.clear();
    p.reports_after_change = 0;
    p.in_call = true;
    wsu_window_set_full_screen(p.window, on);
    p.in_call = false;
    return p.calls_in_call;
}

/// Checks that every move and resize the last change reported saw the window
/// in the state `full` already, that at least one came, that none came after
/// the change was reported, and that the window is in that state (V2).
void check_reports(Probe const &p, bool full)
{
    const std::string other = full ? "(not)" : "(full)";
    check(!p.reports.empty() && p.reports.find(other) == std::string::npos && p.reports_after_change == 0 &&
              wsu_window_is_full_screen(p.window) == full,
          "the moves and resizes of %s see the window %s full screen already, and come before the report (%s)",
          full ? "entering" : "leaving", full ? "in" : "out of", p.reports.c_str());
}

/// A window of this process by its title; never another process's.
HWND own_hwnd(const char *title)
{
    std::wstring wide(title, title + std::strlen(title));
    return find_own_window(nullptr, wide.c_str());
}

/// A window at the bottom right of the primary screen's work area, out of
/// the way, with the probe's callbacks. Not shown.
WSUWindow make_window(Probe &probe, uint32_t style, const char *title, WSUSize content)
{
    const WSUWindowCallbacks callbacks = probing(&probe);
    WSUWindow window = wsu_window_create(style, &callbacks);
    probe.window = window;
    wsu_window_set_title(window, title);
    wsu_window_set_content_size(window, content);
    WSUScreenInfo screen{};
    for (int32_t i = 0; i < wsu_screen_count(); ++i)
        if (wsu_screen_info(i, &screen) == 0 && screen.is_primary) break;
    const WSURect frame = wsu_window_frame(window);
    wsu_window_set_frame(window, {screen.work_area.x + screen.work_area.width - frame.width - 40,
                                  screen.work_area.y + screen.work_area.height - frame.height - 40, frame.width, frame.height});
    return window;
}

/// The monitor most of the window is on, in points at the window's scale.
WSURect monitor_of(HWND hwnd, double scale)
{
    MONITORINFO info{sizeof info};
    if (!owned(hwnd) || !GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &info)) return {};
    const RECT &r = info.rcMonitor;
    return {r.left / scale, r.top / scale, (r.right - r.left) / scale, (r.bottom - r.top) / scale};
}

/// A failure left the window in full screen: it is closed at once, so that
/// nothing covers the user's screen.
void make_sure_it_left(Probe &p, WSURect monitor)
{
    const bool still = p.heard.rfind("full(on),") != std::string::npos &&
                       p.heard.rfind("full(on),") + 9 == p.heard.size();
    if (still || (same_rect(wsu_window_frame(p.window), monitor) && !wsu_window_is_maximized(p.window)))
    {
        log("  closing a window that did not leave full screen\n");
        wsu_window_close(p.window);
    }
}

/// Puts a marker error in place, so that a call that sets none can be told.
void mark_error()
{
    wsu_window_set_content_size(nullptr, {0, 0});
}

// MARK: Keeping the test's windows from the foreground
//
// Two things the bridge did before full screen existed activate a window
// the test shows without activation, and so take the foreground from the
// user's window: maximizing and restoring by WinUI's overlapped presenter
// (ShowWindow), and the XAML focus the bridge syncs a turn after a window is
// shown (input_window_shown), which sets focus in a window that is not
// active. While the scenario runs, a CBT hook on this thread alone refuses
// focus in the test's own windows (the scenario needs none), and around a
// maximize or restore their activation. Entering and leaving full screen
// are not guarded here: the bridge must keep them from activating.

/// The test's own top-level windows.
std::vector<HWND> g_guarded;
bool g_refusing_activation = false;
HHOOK g_guard = nullptr;

LRESULT CALLBACK guard_hook(int code, WPARAM wparam, LPARAM lparam)
{
    if (code == HCBT_SETFOCUS || (code == HCBT_ACTIVATE && g_refusing_activation))
    {
        // A window of this thread: the hook sees no other.
        HWND root = GetAncestor(reinterpret_cast<HWND>(wparam), GA_ROOT);
        if (root && std::find(g_guarded.begin(), g_guarded.end(), root) != g_guarded.end()) return 1;
    }
    return CallNextHookEx(nullptr, code, wparam, lparam);
}

void guard(HWND hwnd)
{
    if (!owned(hwnd)) return;
    g_guarded.push_back(hwnd);
    if (!g_guard) g_guard = SetWindowsHookExW(WH_CBT, guard_hook, nullptr, GetCurrentThreadId());
}

void end_guard()
{
    if (g_guard) UnhookWindowsHookEx(g_guard);
    g_guard = nullptr;
    g_guarded.clear();
}

/// Runs a maximize or a restore with the window's activation refused.
template <typename Action> void without_activation(Action &&action)
{
    g_refusing_activation = true;
    action();
    g_refusing_activation = false;
}

/// The window has no WS_EX_NOACTIVATE left from a change.
bool activatable(HWND hwnd)
{
    return owned(hwnd) && !(GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_NOACTIVATE);
}

/// The system minimizes a window in full screen, as showing the desktop
/// does (here the test minimizes its own window by its handle, without
/// activating anything): reported as for any window, and restored by a call,
/// in full screen throughout (V3). Minimized, it can still leave (V4), and
/// restored afterwards it has the frame it had before. The window, shown and
/// out of full screen, is left so.
void check_system_minimizing(Probe &p, HWND hwnd, WSURect monitor, WSURect before)
{
    WSUWindow w = p.window;
    p.heard.clear();
    set_full(p, true);
    ShowWindow(owned(hwnd), SW_SHOWMINNOACTIVE);
    const std::string heard_minimized = p.heard;
    const bool minimized = wsu_window_is_minimized(w);
    const bool full_minimized_state = wsu_window_is_full_screen(w);
    // Restoring in full screen takes no activation.
    wsu_window_restore(w);
    const std::string heard_restored = p.heard;
    const bool restored = !wsu_window_is_minimized(w) && !IsIconic(hwnd);
    const bool full_restored_state = wsu_window_is_full_screen(w);
    const WSURect restored_frame = wsu_window_frame(w);
    ShowWindow(owned(hwnd), SW_SHOWMINNOACTIVE);
    p.heard.clear();
    const int left_minimized = set_full(p, false);
    make_sure_it_left(p, monitor);
    const std::string heard_left = p.heard;
    const bool full_after_leaving = wsu_window_is_full_screen(w);
    const bool minimized_after_leaving = wsu_window_is_minimized(w) && IsIconic(hwnd);
    // Restored as the system restores a window, without activation
    // (`wsu_window_restore` would activate it now that it has left).
    p.heard.clear();
    ShowWindow(owned(hwnd), SW_SHOWNOACTIVATE);
    const std::string heard_back = p.heard;
    const WSURect back_after_minimized = wsu_window_frame(w);
    check(minimized && full_minimized_state && heard_minimized == "full(on),min(on),",
          "a window in full screen the system minimizes is reported minimized, still in full screen (%s)",
          heard_minimized.c_str());
    check(restored && full_restored_state && heard_restored == "full(on),min(on),min(off)," &&
              same_rect(restored_frame, monitor),
          "wsu_window_restore brings it back in full screen, over the monitor (%s, %s)", heard_restored.c_str(),
          describe(restored_frame).c_str());
    check(left_minimized == 1 && !full_after_leaving && heard_left == "full(off),",
          "minimized, it leaves full screen (%d, %s)", left_minimized, heard_left.c_str());
    check(minimized_after_leaving, "and stays minimized");
    check(heard_back == "min(off)," && same_rect(back_after_minimized, before) && !wsu_window_is_maximized(w),
          "restored, it has the frame it had before full screen (%s, %s)", heard_back.c_str(),
          describe(back_after_minimized).c_str());
}

} // namespace

Task scenario_full_screen()
{
    constexpr uint32_t style =
        WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleMinimizable | WSUWindowStyleResizable;
    const char *title = "WSU full screen test";
    static Probe p;
    p = Probe{};
    WSUWindow w = make_window(p, style, title, {240, 160});
    HWND hwnd = owned(own_hwnd(title));
    check(hwnd != nullptr, "the test's own window is found by its title, in this process");
    guard(hwnd);

    // A hidden window cannot enter, and nothing changes.
    {
        const WSURect before = wsu_window_frame(w);
        const int calls = set_full(p, true);
        const std::string error = wsu_last_error_message();
        check(calls == 0 && p.heard.empty() && error.find("8007139F") != std::string::npos &&
                  same_rect(wsu_window_frame(w), before) && !wsu_window_is_visible(w),
              "a hidden window cannot enter full screen (E_NOT_VALID_STATE): %s", error.c_str());
    }

    wsu_window_show(w, false);
    co_await Delay{200};
    const double scale = wsu_window_scale(w);
    const WSURect monitor = monitor_of(hwnd, scale);
    const WSURect before = wsu_window_frame(w);
    const WSUInsets insets_before = wsu_window_content_insets(w);
    const WSUSize content_before = wsu_window_content_size(w);
    const bool active_before = wsu_window_is_active(w);
    // Only compared, to see that the test took the foreground from no one:
    // nothing is asked of that window or sent to it.
    const HWND foreground_before = GetForegroundWindow();
    p.heard.clear();

    // Entering: reported once, during the call, with the monitor's frame
    // and no insets already in effect. Every check that needs the window in
    // full screen is made before it leaves, in this same turn.
    const int entered = set_full(p, true);
    check_reports(p, true);
    const WSURect full_frame = wsu_window_frame(w);
    const WSUInsets full_insets = wsu_window_content_insets(w);
    const WSUSize full_content = wsu_window_content_size(w);
    const bool full_minimized = wsu_window_is_minimized(w);
    const bool full_maximized = wsu_window_is_maximized(w);
    const bool active_full = wsu_window_is_active(w);
    const bool foreground_kept = GetForegroundWindow() == foreground_before;
    const std::string heard_entering = p.heard;
    const WSURect seen_entering = p.frame_seen;
    const WSUInsets insets_entering = p.insets_seen;
    // Asking again does nothing.
    const int again = set_full(p, true);
    // Nothing moves, resizes, minimizes, maximizes or restores it.
    wsu_window_minimize(w);
    const bool minimized_after = wsu_window_is_minimized(w);
    wsu_window_set_frame(w, {100, 100, 300, 200});
    wsu_window_set_content_size(w, {300, 200});
    wsu_window_toggle_maximize(w);
    const bool maximized_after = wsu_window_is_maximized(w);
    wsu_window_restore(w);
    const WSURect frame_after_calls = wsu_window_frame(w);
    // Nor do the system's commands (the taskbar's, the keyboard's), sent to
    // the test's own window. (Not SC_MOVE or SC_SIZE: were they let through,
    // they would wait for the user in a modal loop.)
    without_activation([&] {
        send_to_own(hwnd, WM_SYSCOMMAND, SC_MINIMIZE, 0);
        send_to_own(hwnd, WM_SYSCOMMAND, SC_MAXIMIZE, 0);
        send_to_own(hwnd, WM_SYSCOMMAND, SC_RESTORE, 0);
    });
    const WSURect frame_after_commands = wsu_window_frame(w);
    const bool minimized_by_command = wsu_window_is_minimized(w) || IsIconic(hwnd);
    const bool maximized_by_command = IsZoomed(hwnd) != FALSE;
    // Always-on-top is not refused.
    mark_error();
    const std::string marker = wsu_last_error_message();
    wsu_window_set_always_on_top(w, false);
    const std::string after_on_top = wsu_last_error_message();
    // Leaving, at once.
    const int left = set_full(p, false);
    make_sure_it_left(p, monitor);
    check_reports(p, false);
    const WSURect back = wsu_window_frame(w);
    const WSUInsets insets_back = wsu_window_content_insets(w);
    const WSUSize content_back = wsu_window_content_size(w);
    const int again_left = set_full(p, false);

    check(entered == 1 && heard_entering == "full(on),", "entering is reported once, before the call returns (%d, %s)",
          entered, heard_entering.c_str());
    check(same_rect(seen_entering, monitor) && same_rect(full_frame, monitor),
          "the frame is the monitor's when the callback comes and after: %s, %s; monitor %s", describe(seen_entering).c_str(),
          describe(full_frame).c_str(), describe(monitor).c_str());
    check(about(insets_entering.top, 0, 0.01) && about(insets_entering.leading, 0, 0.01) &&
              about(insets_entering.bottom, 0, 0.01) && about(insets_entering.trailing, 0, 0.01) &&
              about(full_insets.top, 0, 0.01) && about(full_insets.leading, 0, 0.01),
          "no insets without a menu bar: %s", describe(full_insets).c_str());
    check(about(full_content.width, monitor.width) && about(full_content.height, monitor.height),
          "the content is the whole monitor: %.1f x %.1f", full_content.width, full_content.height);
    check(!full_minimized && !full_maximized, "in full screen the window is neither minimized nor maximized");
    check(!active_full || active_before, "entering did not activate the window (active before %d, after %d)",
          active_before, active_full);
    check(foreground_kept, "and the foreground window is the one it was");
    check(again == 0, "asking for full screen again does nothing (%d reports)", again);
    check(!minimized_after && !maximized_after && same_rect(frame_after_calls, monitor),
          "minimize, set_frame, set_content_size, toggle_maximize and restore do nothing: %s",
          describe(frame_after_calls).c_str());
    check(!minimized_by_command && !maximized_by_command && same_rect(frame_after_commands, monitor),
          "nor do the system's minimize, maximize and restore commands: %s", describe(frame_after_commands).c_str());
    check(after_on_top == marker, "always-on-top is taken in full screen without an error (%s)", after_on_top.c_str());
    check(left == 1 && p.heard == "full(on),full(off),", "leaving is reported once, before the call returns (%d, %s)", left,
          p.heard.c_str());
    check(same_rect(p.frame_seen, before) && same_rect(back, before),
          "leaving gives the frame back by the time it is reported: %s, %s; before %s", describe(p.frame_seen).c_str(),
          describe(back).c_str(), describe(before).c_str());
    check(about(insets_back.top, insets_before.top, 0.02) && about(insets_back.leading, insets_before.leading, 0.02) &&
              about(insets_back.bottom, insets_before.bottom, 0.02) &&
              about(insets_back.trailing, insets_before.trailing, 0.02) && about(content_back.width, content_before.width) &&
              about(content_back.height, content_before.height),
          "and the insets and the content size: %s; %.1f x %.1f", describe(insets_back).c_str(), content_back.width,
          content_back.height);
    check(again_left == 0 && p.heard == "full(on),full(off),", "leaving again does nothing");
    co_await Delay{150};
    check(same_rect(wsu_window_frame(w), before) && !wsu_window_is_maximized(w) && !wsu_window_is_minimized(w),
          "a moment later the frame is still the one it had: %s", describe(wsu_window_frame(w)).c_str());
    check(!wsu_window_is_active(w) || active_before, "the window was not activated");
    check(GetForegroundWindow() == foreground_before, "and the foreground window is still the one it was");
    check(activatable(hwnd), "the window kept no WS_EX_NOACTIVATE from the change");

    check_system_minimizing(p, hwnd, monitor, before);
    co_await Delay{150};
    check(same_rect(wsu_window_frame(w), before) && !wsu_window_is_minimized(w),
          "a moment later it is still there: %s", describe(wsu_window_frame(w)).c_str());
    check(GetForegroundWindow() == foreground_before, "the foreground window is still the one it was");
    check(activatable(hwnd), "the window kept no WS_EX_NOACTIVATE from the change");

    // A maximized window: neither maximized in full screen nor after it
    // leaves, it is maximized again, and restoring it gives its frame back.
    without_activation([&] { wsu_window_toggle_maximize(w); });
    co_await Delay{250};
    const bool was_maximized = wsu_window_is_maximized(w);
    const WSURect maximized_frame = wsu_window_frame(w);
    check(was_maximized, "the window is maximized: %s", describe(maximized_frame).c_str());
    p.heard.clear();
    set_full(p, true);
    const WSURect max_full = wsu_window_frame(w);
    const bool max_full_maximized = wsu_window_is_maximized(w);
    set_full(p, false);
    make_sure_it_left(p, monitor);
    const bool maximized_back = wsu_window_is_maximized(w);
    const bool maximized_seen = p.maximized_seen;
    const WSURect max_back = wsu_window_frame(w);
    check(p.heard == "full(on),full(off),", "a maximized window enters and leaves (%s)", p.heard.c_str());
    check(same_rect(max_full, monitor) && !max_full_maximized,
          "in full screen it covers the monitor and is not maximized: %s", describe(max_full).c_str());
    check(maximized_back && maximized_seen && same_rect(max_back, maximized_frame),
          "it leaves maximized, as the callback already saw, with the maximized frame: %s", describe(max_back).c_str());
    co_await Delay{150};
    check(wsu_window_is_maximized(w) && same_rect(wsu_window_frame(w), maximized_frame),
          "and a moment later it is still maximized");
    without_activation([&] { wsu_window_toggle_maximize(w); });
    co_await Delay{250};
    check(!wsu_window_is_maximized(w) && same_rect(wsu_window_frame(w), before),
          "restored, it has the frame it had before it was maximized: %s", describe(wsu_window_frame(w)).c_str());

    // Hidden in full screen, a window can leave hidden: it stays hidden, with
    // its frame back, and shown again it is where it was.
    p.heard.clear();
    p.occlusion.clear();
    set_full(p, true);
    wsu_window_hide(w);
    const bool hidden_in_full = !wsu_window_is_visible(w);
    set_full(p, false);
    make_sure_it_left(p, monitor);
    const bool hidden_after = !wsu_window_is_visible(w);
    const WSURect hidden_back = wsu_window_frame(w);
    co_await Delay{100};
    check(hidden_in_full && hidden_after && !wsu_window_is_visible(w) && p.heard == "full(on),full(off),",
          "a window hidden in full screen leaves it and stays hidden (%s)", p.heard.c_str());
    check(p.occlusion.find("visible") == std::string::npos, "and was never reported visible meanwhile (%s)",
          p.occlusion.c_str());
    check(same_rect(hidden_back, before), "with its frame back: %s", describe(hidden_back).c_str());
    wsu_window_show(w, false);
    co_await Delay{150};
    check(same_rect(wsu_window_frame(w), before) && !wsu_window_is_maximized(w) && wsu_window_is_visible(w),
          "and shown again, it is where it was: %s", describe(wsu_window_frame(w)).c_str());
    check(activatable(hwnd), "the window kept no WS_EX_NOACTIVATE from the change");

    // With a menu bar: the insets are the bar's height at the top alone. A
    // style set meanwhile waits until the window leaves; hiding keeps full
    // screen, and showing again shows it so.
    const double bar_height = wsu_window_style_content_insets(style, true).top - wsu_window_style_content_insets(style, false).top;
    WSUMenu bar = wsu_menu_create("Bar", nullptr);
    WSUMenuItem file{};
    file.title = "File";
    file.enabled = true;
    file.tag = 1;
    wsu_menu_set_items(bar, &file, 1);

    // A menu bar set in full screen cannot grow the frame: the content
    // shrinks. Leaving gives back the frame, the bar now in it.
    p.heard.clear();
    set_full(p, true);
    wsu_window_set_menu_bar(w, bar);
    const WSURect bar_added_frame = wsu_window_frame(w);
    const WSUInsets bar_added_insets = wsu_window_content_insets(w);
    const WSUSize bar_added_content = wsu_window_content_size(w);
    set_full(p, false);
    make_sure_it_left(p, monitor);
    const WSURect bar_added_back = wsu_window_frame(w);
    const WSUSize bar_added_content_back = wsu_window_content_size(w);
    check(same_rect(bar_added_frame, monitor) && about(bar_added_insets.top, bar_height, 0.02) &&
              about(bar_added_content.height, monitor.height - bar_height),
          "a menu bar set in full screen shrinks the content, not the frame: %s, %s", describe(bar_added_frame).c_str(),
          describe(bar_added_insets).c_str());
    check(p.heard == "full(on),full(off)," && same_rect(bar_added_back, before) &&
              about(bar_added_content_back.height, content_before.height - bar_height),
          "leaving gives back the frame, and the content makes room for the bar: %s, %.1f x %.1f",
          describe(bar_added_back).c_str(), bar_added_content_back.width, bar_added_content_back.height);
    wsu_window_set_menu_bar(w, nullptr);
    wsu_window_set_content_size(w, content_before);
    co_await NextTurn{};

    wsu_window_set_menu_bar(w, bar);
    co_await NextTurn{};
    const WSURect barred_before = wsu_window_frame(w);
    p.heard.clear();
    set_full(p, true);
    const WSUInsets bar_seen = p.insets_seen;
    const WSUSize bar_content_seen = p.content_seen;
    const WSURect bar_frame = wsu_window_frame(w);
    constexpr uint32_t borderless = WSUWindowStyleBorderless;
    wsu_window_set_style(w, borderless);
    const WSUInsets insets_after_style = wsu_window_content_insets(w);
    const WSURect frame_after_style = wsu_window_frame(w);
    wsu_window_hide(w);
    const bool hidden_visible = wsu_window_is_visible(w);
    const WSURect hidden_frame = wsu_window_frame(w);
    wsu_window_show(w, false);
    const bool shown_visible = wsu_window_is_visible(w);
    const WSURect shown_frame = wsu_window_frame(w);
    const std::string heard_meanwhile = p.heard;
    set_full(p, false);
    make_sure_it_left(p, monitor);
    const WSUInsets borderless_insets = wsu_window_content_insets(w);
    const WSURect borderless_frame = wsu_window_frame(w);
    check(about(bar_seen.top, bar_height, 0.02) && about(bar_seen.leading, 0, 0.01) && about(bar_seen.bottom, 0, 0.01) &&
              about(bar_seen.trailing, 0, 0.01) && same_rect(bar_frame, monitor),
          "with a menu bar the insets are the bar's height (%.2f) at the top alone: %s", bar_height,
          describe(bar_seen).c_str());
    check(about(bar_content_seen.height, monitor.height - bar_height) && about(bar_content_seen.width, monitor.width),
          "and the content is the monitor less the bar: %.1f x %.1f", bar_content_seen.width, bar_content_seen.height);
    check(about(insets_after_style.top, bar_height, 0.02) && about(insets_after_style.leading, 0, 0.01) &&
              same_rect(frame_after_style, monitor),
          "a style set in full screen changes nothing yet: %s", describe(insets_after_style).c_str());
    check(!hidden_visible && same_rect(hidden_frame, monitor) && shown_visible && same_rect(shown_frame, monitor) &&
              heard_meanwhile == "full(on),",
          "hidden it stays in full screen, and shown again it is shown so (%s)", heard_meanwhile.c_str());
    check(p.heard == "full(on),full(off),", "leaving is reported (%s)", p.heard.c_str());
    check(about(borderless_insets.top, bar_height, 0.02) && about(borderless_insets.leading, 0, 0.01) &&
              about(borderless_insets.bottom, 0, 0.01) && about(borderless_insets.trailing, 0, 0.01),
          "the style set meanwhile applies when it leaves: borderless, the menu bar alone above (%s)",
          describe(borderless_insets).c_str());
    check(same_rect(borderless_frame, barred_before), "and the frame is the one it had: %s, before %s",
          describe(borderless_frame).c_str(), describe(barred_before).c_str());
    wsu_window_set_menu_bar(w, nullptr);
    wsu_release(bar);

    // Closing in full screen ends it without a report.
    wsu_window_set_style(w, style);
    p.heard.clear();
    set_full(p, true);
    wsu_window_close(w);
    check(p.heard == "full(on),closed,", "closing a window in full screen ends it without a report (%s)", p.heard.c_str());
    set_full(p, false);
    check(p.heard == "full(on),closed,", "and a closed window is not reported again");
    check(p.activations == 0, "the window was never activated (%d activations)", p.activations);
    wsu_release(w);

    // A minimized window cannot enter. (Restoring it would activate it: it
    // is closed minimized.)
    static Probe m;
    m = Probe{};
    WSUWindow mini = make_window(m, style, "WSU full screen minimized test", {200, 120});
    guard(own_hwnd("WSU full screen minimized test"));
    wsu_window_show(mini, false);
    co_await Delay{150};
    wsu_window_minimize(mini);
    co_await Delay{200};
    if (check(wsu_window_is_minimized(mini), "the window is minimized"))
    {
        const int calls = set_full(m, true);
        const std::string error = wsu_last_error_message();
        make_sure_it_left(m, monitor);
        check(calls == 0 && m.heard == "min(on)," && error.find("8007139F") != std::string::npos &&
                  wsu_window_is_minimized(mini),
              "a minimized window cannot enter full screen (E_NOT_VALID_STATE): %s", error.c_str());
    }
    wsu_window_close(mini);
    check(m.heard == "min(on),closed," && m.activations == 0, "and nothing else was reported (%s, %d activations)",
          m.heard.c_str(), m.activations);
    wsu_release(mini);
    check(GetForegroundWindow() == foreground_before, "at the end the foreground window is still the one it was");
    end_guard();
}

} // namespace bridge_tests
