// ForegroundTests.cpp: only `wsu_window_show(window, true)` and the user
// activate a window, and `occlusion_changed` reports hiding and minimizing.
//
// Nothing here activates anything or acts on any window but the test's own,
// found by handle. The foreground window is only read, before, during and
// after each step, to see that the bridge took it from no one. The run-wide
// guard (BridgeTests.cpp, main) refuses and counts any activation of a test
// window, or focus in one that is not active, that reaches it past the
// bridge's own guard: a fault in the bridge shows here as a failure without
// costing the user the foreground.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingAlert = int32_t (*)(WSUAlertSession, int32_t, uint32_t, uint32_t, char *, int32_t);

TestingAlert testing_alert()
{
    static auto function =
        reinterpret_cast<TestingAlert>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_alert"));
    return function;
}

/// What a window's callbacks heard, in order: "active," and "inactive,",
/// "min(on)," and "min(off),", "visible," and "hidden,".
struct Watch
{
    WSUWindow window = nullptr;
    std::string heard;
    int activations = 0;
    /// `occlusion_changed` calls, and what the window answered meanwhile.
    std::string seen_during;
};

WSUWindowCallbacks watching(Watch *watch)
{
    WSUWindowCallbacks c{};
    c.context = watch;
    c.activation_changed = [](void *context, bool active) {
        auto w = static_cast<Watch *>(context);
        w->heard += active ? "active," : "inactive,";
        if (active) ++w->activations;
    };
    c.minimized_changed = [](void *context, bool on) {
        static_cast<Watch *>(context)->heard += on ? "min(on)," : "min(off),";
    };
    c.occlusion_changed = [](void *context, bool visible) {
        auto w = static_cast<Watch *>(context);
        w->heard += visible ? "visible," : "hidden,";
        char text[64];
        std::snprintf(text, sizeof text, "%s(shown %d, minimized %d),", visible ? "visible" : "hidden",
                      wsu_window_is_visible(w->window), wsu_window_is_minimized(w->window));
        w->seen_during += text;
    };
    return c;
}

/// A window at the bottom right of the primary screen's work area, out of
/// the way. Not shown.
WSUWindow make_window(Watch &watch, uint32_t style, const char *title, WSUSize content)
{
    const WSUWindowCallbacks callbacks = watching(&watch);
    WSUWindow window = wsu_window_create(style, &callbacks);
    watch.window = window;
    wsu_window_set_title(window, title);
    wsu_window_set_content_size(window, content);
    WSUScreenInfo screen{};
    for (int32_t i = 0; i < wsu_screen_count(); ++i)
        if (wsu_screen_info(i, &screen) == 0 && screen.is_primary) break;
    const WSURect frame = wsu_window_frame(window);
    wsu_window_set_frame(window, {screen.work_area.x + screen.work_area.width - frame.width - 60,
                                  screen.work_area.y + screen.work_area.height - frame.height - 60, frame.width,
                                  frame.height});
    return window;
}

bool is_own(HWND hwnd)
{
    DWORD process = 0;
    return hwnd && GetWindowThreadProcessId(hwnd, &process) && process == GetCurrentProcessId();
}

/// The system's foreground window, read and compared: never asked anything,
/// never sent anything.
struct Foreground
{
    HWND last = GetForegroundWindow();
    /// Moves to a window of this process, or to none: what a fault in the
    /// bridge would do.
    int taken = 0;
    /// Moves to another process's window: the user's own doing, not counted.
    int elsewhere = 0;

    void look(const char *after)
    {
        const HWND now = GetForegroundWindow();
        if (now == last) return;
        if (!now || is_own(now))
        {
            ++taken;
            log("  the foreground moved to %s after %s\n", now ? "a window of the test" : "no window", after);
        }
        else
        {
            ++elsewhere;
            log("  the foreground moved to another program's window after %s (the user's doing; not counted)\n", after);
        }
        last = now;
    }
};

/// One step: something the bridge is asked to do to a window that is not
/// active. Afterwards (and after `settle`, for what WinUI does on a later
/// turn) the foreground is where it was, the window was not activated, and
/// nothing reached the run-wide guard.
struct Steps
{
    Watch *watch;
    Foreground foreground;
    int refused = g_unasked_activations;

    void check_step(const char *name)
    {
        const int taken_before = foreground.taken;
        foreground.look(name);
        const int refused_now = g_unasked_activations;
        check(watch->activations == 0 && !wsu_window_is_active(watch->window) && foreground.taken == taken_before &&
                  refused_now == refused,
              "%s: the window is not activated, keeps no focus it was refused, and the foreground stays (%d activations, "
              "%d refused)",
              name, watch->activations, refused_now - refused);
        refused = refused_now;
    }
};

Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 50) co_await Delay{50};
}

using XamlFocus = WSUElement (*)(WSUWindow);
using TestingMessage = intptr_t (*)(WSUWindow, uint32_t, uintptr_t, intptr_t);

/// Where XAML's focus is in a window (`wsu_testing_xaml_focus`).
XamlFocus xaml_focus()
{
    static auto function =
        reinterpret_cast<XamlFocus>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_xaml_focus"));
    return function;
}

/// The bridge's own handling of a window message, without Windows.
TestingMessage testing_message()
{
    static auto function = reinterpret_cast<TestingMessage>(
        GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_window_message"));
    return function;
}

/// The input site of the test's own window with the title: keys posted
/// there are the window's, not the system's input.
HWND input_of(const wchar_t *title)
{
    return own_input_site(find_own_window(nullptr, title));
}

void post_key(HWND input, UINT key)
{
    const UINT scan = MapVirtualKeyW(key, MAPVK_VK_TO_VSC);
    const LPARAM down = 1 | (static_cast<LPARAM>(scan) << 16);
    post_to_own(input, WM_KEYDOWN, key, down);
    post_to_own(input, WM_KEYUP, key, down | (1LL << 30) | (1LL << 31));
}

std::string read_text(WSUElement field)
{
    std::string text;
    wsu_field_read_text(field, [](void *c, const char *t) { *static_cast<std::string *>(c) = t; }, &text);
    return text;
}

/// Whether the background mode is on for this run (WSU_BACKGROUND=1, which
/// the bridge reads at launch as this does).
bool background_on()
{
    wchar_t value[8] = {};
    return GetEnvironmentVariableW(L"WSU_BACKGROUND", value, 8) == 1 && value[0] == L'1';
}

} // namespace

// MARK: Only `activate` and the user activate a window

Task scenario_foreground()
{
    constexpr uint32_t style =
        WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleMinimizable | WSUWindowStyleResizable;
    static Watch w;
    w = Watch{};
    WSUWindow window = make_window(w, style, "WSU foreground test", {260, 180});
    Steps steps{&w};
    log("  the foreground window is %s\n", steps.foreground.last ? (is_own(steps.foreground.last) ? "the test's" : "another program's") : "none");
    check(!is_own(steps.foreground.last), "the test starts with none of its windows in the foreground");

    WSUElement root = wsu_window_root(window);
    WSUElement target = container({10, 10, 80, 40}, {0.8f, 0.8f, 0.8f, 1});
    wsu_element_set_focusable(target, true);
    wsu_element_insert_child(root, target, -1);
    WSUElement field = wsu_element_create(WSUElementTextField);
    wsu_element_set_frame(field, {100, 10, 140, 32});
    wsu_element_insert_child(root, field, -1);

    // Shown without activation; hidden and shown again (3.19 found the
    // focus the bridge syncs a turn after a show activating the window).
    wsu_window_show(window, false);
    co_await Delay{400};
    steps.check_step("shown without activation");
    wsu_window_hide(window);
    co_await Delay{150};
    wsu_window_show(window, false);
    co_await Delay{400};
    steps.check_step("hidden and shown again");

    // Focus calls on a window that is not active: the interface's focus
    // moves at once, the window's activation stays.
    const bool focused = wsu_element_focus(target);
    co_await Delay{250};
    check(focused && wsu_window_focused_element(window) == target, "an element takes focus in the window that is not active");
    steps.check_step("focusing an element");
    wsu_element_focus(field);
    co_await Delay{250};
    check(wsu_window_focused_element(window) == field, "and a field does");
    steps.check_step("focusing a field");
    // The field is where typing goes: XAML's focus is in it, which is what
    // the window gives Win32 focus to when the user activates it, and keys
    // the window gets meanwhile reach it.
    check(xaml_focus() && xaml_focus()(window) == field, "XAML's focus is in the field, for when the window is activated");
    post_key(input_of(L"WSU foreground test"), 'K');
    co_await Delay{300};
    check(read_text(field) == "k", "a key the window gets is typed into the field (\"%s\")", read_text(field).c_str());
    steps.check_step("typing into the field");
    wsu_window_clear_focus(window);
    co_await Delay{250};
    steps.check_step("clearing the focus");
    check(xaml_focus() && xaml_focus()(window) == nullptr, "cleared, XAML's focus is in no element");

    // A focused element taken out of the window, and put back.
    wsu_element_focus(target);
    wsu_element_remove_from_parent(target);
    co_await Delay{200};
    wsu_element_insert_child(root, target, -1);
    co_await Delay{200};
    steps.check_step("a focused element leaving the window");

    // A menu bar set on the shown window (its content is moved into a frame
    // with the bar), and taken away.
    WSUMenu bar = wsu_menu_create("Bar", nullptr);
    WSUMenuItem file{};
    file.title = "File";
    file.enabled = true;
    file.tag = 1;
    wsu_menu_set_items(bar, &file, 1);
    wsu_element_focus(target);
    wsu_window_set_menu_bar(window, bar);
    co_await Delay{400};
    steps.check_step("a menu bar set on the shown window");
    wsu_window_set_menu_bar(window, nullptr);
    co_await Delay{250};
    steps.check_step("the menu bar taken away");

    // A new style: a presenter change.
    wsu_window_set_style(window, WSUWindowStyleTitled | WSUWindowStyleClosable);
    co_await Delay{200};
    wsu_window_set_style(window, style);
    co_await Delay{250};
    steps.check_step("a new style (a new presenter)");

    // Moving and sizing, always on top and back.
    const WSURect frame = wsu_window_frame(window);
    wsu_window_set_frame(window, {frame.x - 10, frame.y - 10, frame.width, frame.height});
    wsu_window_set_content_size(window, {260, 180});
    wsu_window_set_always_on_top(window, true);
    wsu_window_set_always_on_top(window, false);
    co_await Delay{200};
    steps.check_step("moving, sizing, always on top");

    // Maximizing and restoring.
    wsu_window_toggle_maximize(window);
    co_await Delay{300};
    const bool maximized = wsu_window_is_maximized(window);
    steps.check_step("maximizing");
    wsu_window_toggle_maximize(window);
    co_await Delay{300};
    const bool unmaximized = !wsu_window_is_maximized(window);
    steps.check_step("restoring from maximized");
    check(maximized && unmaximized, "the window was maximized and restored (%d, %d)", maximized, unmaximized);

    // Minimizing and restoring, and a maximized window minimized and
    // restored, which comes back maximized.
    wsu_window_minimize(window);
    co_await Delay{250};
    const bool minimized = wsu_window_is_minimized(window);
    steps.check_step("minimizing");
    wsu_window_restore(window);
    co_await Delay{300};
    const bool restored = !wsu_window_is_minimized(window) && wsu_window_is_visible(window);
    steps.check_step("restoring from minimized");
    check(minimized && restored, "the window was minimized and restored (%d, %d)", minimized, restored);
    wsu_window_toggle_maximize(window);
    co_await Delay{300};
    wsu_window_minimize(window);
    co_await Delay{250};
    wsu_window_restore(window);
    co_await Delay{300};
    const bool back_maximized = wsu_window_is_maximized(window) && !wsu_window_is_minimized(window);
    steps.check_step("a maximized window minimized and restored");
    check(back_maximized, "a maximized window restored from minimized is maximized again");
    wsu_window_toggle_maximize(window);
    co_await Delay{300};
    // Hidden while maximized, and shown again.
    wsu_window_toggle_maximize(window);
    co_await Delay{300};
    wsu_window_hide(window);
    co_await Delay{150};
    wsu_window_show(window, false);
    co_await Delay{400};
    steps.check_step("a maximized window hidden and shown again");
    wsu_window_toggle_maximize(window);
    co_await Delay{300};

    // A popover and a sheet, each with the focus in it when it goes.
    WSUElement popover = container({0, 0, 120, 60}, {0.9f, 0.9f, 1, 1});
    WSUElement inside = container({10, 10, 40, 20}, {0.5f, 0.5f, 1, 1});
    wsu_element_set_focusable(inside, true);
    wsu_element_insert_child(popover, inside, -1);
    static int dismissed = 0;
    dismissed = 0;
    const bool popover_shown = wsu_popover_show(popover, {120, 60}, target, {0, 0, 80, 40}, WSUEdgeBottom,
                                                [](void *) { ++dismissed; }, nullptr) == 0;
    co_await Delay{250};
    wsu_element_focus(inside);
    co_await Delay{200};
    steps.check_step("a popover shown, with the focus in it");
    wsu_popover_dismiss(popover);
    co_await Delay{250};
    steps.check_step("the popover dismissed");
    check(popover_shown && dismissed == 1, "the popover was shown and dismissed (%d)", dismissed);
    WSUElement sheet = container({0, 0, 160, 80}, {1, 0.9f, 0.9f, 1});
    WSUElement in_sheet = container({10, 10, 40, 20}, {1, 0.5f, 0.5f, 1});
    wsu_element_set_focusable(in_sheet, true);
    wsu_element_insert_child(sheet, in_sheet, -1);
    const bool sheet_shown = wsu_sheet_show(window, sheet, {160, 80}) == 0;
    co_await Delay{250};
    wsu_element_focus(in_sheet);
    co_await Delay{200};
    steps.check_step("a sheet shown, with the focus in it");
    wsu_sheet_dismiss(sheet);
    co_await Delay{250};
    steps.check_step("the sheet dismissed");
    check(sheet_shown, "the sheet was shown");

    // An alert over the window, closed by the test.
    static int answered = 0;
    answered = 0;
    WSUAlertButton ok[] = {{"OK", WSUAlertButtonDefault}};
    WSUAlert alert{};
    alert.title = "The test closes this";
    alert.buttons = ok;
    alert.button_count = 1;
    WSUAlertSession session = wsu_alert_present(window, &alert, [](void *, int32_t, bool) { ++answered; }, nullptr);
    char name[64] = {};
    for (int waited = 0; waited < 3000 && testing_alert() && testing_alert()(session, 2, 0, 0, name, sizeof name) == -2;
         waited += 50)
        co_await Delay{50};
    const bool alert_shown = testing_alert() && testing_alert()(session, 2, 0, 0, name, sizeof name) != -2;
    co_await Delay{400};
    steps.check_step("an alert shown over the window");
    wsu_alert_dismiss(session, 0);
    co_await wait_until([] { return answered > 0; }, 3000);
    co_await Delay{200};
    steps.check_step("the alert closed");
    check(alert_shown && answered == 1, "the alert was shown and closed (%d)", answered);
    wsu_release(session);

    // A pop-up menu over the window, closed by the test.
    WSUMenu menu = wsu_menu_create("Pop-up", nullptr);
    WSUMenuItem item{};
    item.title = "Item";
    item.enabled = true;
    item.tag = 7;
    wsu_menu_set_items(menu, &item, 1);
    wsu_menu_popup(menu, target, {10, 10});
    co_await Delay{400};
    steps.check_step("a pop-up menu shown");
    wsu_menu_dismiss(menu);
    co_await Delay{300};
    steps.check_step("the pop-up menu dismissed");

    // The colour panel, shown and hidden.
    wsu_color_panel_show(red, false, nullptr, nullptr);
    co_await Delay{400};
    steps.check_step("the colour panel shown");
    wsu_color_panel_hide();
    co_await Delay{200};
    steps.check_step("the colour panel hidden");

    check(w.activations == 0, "the window was never activated (%s)", w.heard.c_str());
    check(steps.foreground.taken == 0, "the foreground never moved to a window of the test, or to none (%d moves elsewhere)",
          steps.foreground.elsewhere);

    // The user activates the window, played through the bridge's own
    // handling of WM_ACTIVATE (nothing is activated): the focus set while it
    // was not active is still where the keys go, and the bridge moves
    // XAML's focus there again for the activated window.
    if (testing_message())
    {
        wsu_element_focus(field);
        co_await Delay{200};
        testing_message()(window, WM_ACTIVATE, WA_ACTIVE, 0);
        co_await Delay{300};
        const bool kept = xaml_focus()(window) == field && wsu_window_focused_element(window) == field;
        post_key(input_of(L"WSU foreground test"), 'J');
        co_await Delay{300};
        const std::string typed = read_text(field);
        testing_message()(window, WM_ACTIVATE, WA_INACTIVE, reinterpret_cast<intptr_t>(GetDesktopWindow()));
        testing_message()(window, WM_ACTIVATEAPP, FALSE, 0);
        check(kept && typed == "kj", "activated, the window keeps the focus set while it was not active, and typing goes "
                                     "there (\"%s\")", typed.c_str());
        steps.foreground.look("the activation played");
        check(steps.foreground.taken == 0 && g_unasked_activations == steps.refused,
              "and the activation played took nothing from anyone");
    }
    wsu_window_close(window);
    wsu_release(window);
    wsu_release(target);
    wsu_release(field);
    wsu_release(popover);
    wsu_release(inside);
    wsu_release(sheet);
    wsu_release(in_sheet);
    wsu_release(bar);
    wsu_release(menu);
}

// MARK: The background mode (WSU_BACKGROUND=1)

Task scenario_background()
{
    // Without the mode, activating a window would be real: not here.
    if (!background_on())
    {
        log("  skipped: WSU_BACKGROUND is not 1 for this run (run-tests.ps1 sets it)\n");
        co_return;
    }
    constexpr uint32_t style = WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleMinimizable;
    static Watch a, b;
    a = Watch{};
    b = Watch{};
    WSUWindow first = make_window(a, style, "WSU background first", {240, 140});
    WSUWindow second = make_window(b, style, "WSU background second", {200, 120});
    const WSURect frame = wsu_window_frame(second);
    wsu_window_set_frame(second, {frame.x - 280, frame.y, frame.width, frame.height});
    Foreground foreground;
    const int refused = g_unasked_activations;
    g_app_activity.clear();
    auto seen = [&](const char *after) {
        foreground.look(after);
        const HWND now = GetForegroundWindow();
        return foreground.taken == 0 && g_unasked_activations == refused && !is_own(now);
    };

    WSUElement field = wsu_element_create(WSUElementTextField);
    wsu_element_set_frame(field, {10, 10, 160, 32});
    wsu_element_insert_child(wsu_window_root(first), field, -1);

    // Activated: reported active, the app with it, and nothing activated.
    wsu_window_show(first, true);
    co_await Delay{400};
    check(a.heard == "active,visible," && g_app_activity == "app(on)," && wsu_window_is_active(first) && seen("activating"),
          "a window asked to activate is reported active, the app first, and the foreground stays (%s; %s)",
          a.heard.c_str(), g_app_activity.c_str());

    // Focus and keys work in it.
    wsu_element_focus(field);
    co_await Delay{250};
    post_key(input_of(L"WSU background first"), 'Q');
    co_await Delay{300};
    check(read_text(field) == "q" && wsu_window_focused_element(first) == field && seen("focusing and typing"),
          "focus and keys work in it (\"%s\")", read_text(field).c_str());

    // A second window asked to activate takes it from the first; the app
    // stays active.
    a.heard.clear();
    g_app_activity.clear();
    wsu_window_show(second, true);
    co_await Delay{400};
    check(a.heard == "inactive," && b.heard == "active,visible," && g_app_activity.empty() && wsu_window_is_active(second) &&
              !wsu_window_is_active(first) && seen("activating a second window"),
          "a second window asked to activate takes activation from the first (%s; %s; %s)", a.heard.c_str(),
          b.heard.c_str(), g_app_activity.c_str());

    // A popover and an alert in it, closed by the test.
    WSUElement anchor = container({10, 10, 60, 24}, {0.8f, 0.8f, 0.8f, 1});
    wsu_element_insert_child(wsu_window_root(second), anchor, -1);
    WSUElement content = container({0, 0, 100, 50}, {0.9f, 0.9f, 1, 1});
    static int dismissed = 0;
    dismissed = 0;
    const bool popover = wsu_popover_show(content, {100, 50}, anchor, {0, 0, 60, 24}, WSUEdgeBottom,
                                          [](void *) { ++dismissed; }, nullptr) == 0;
    co_await Delay{300};
    const bool still_active = wsu_window_is_active(second);
    wsu_popover_dismiss(content);
    co_await Delay{200};
    static int answered = 0;
    answered = 0;
    WSUAlertButton ok[] = {{"OK", WSUAlertButtonDefault}};
    WSUAlert alert{};
    alert.title = "The test closes this";
    alert.buttons = ok;
    alert.button_count = 1;
    WSUAlertSession session = wsu_alert_present(second, &alert, [](void *, int32_t, bool) { ++answered; }, nullptr);
    char name[64] = {};
    for (int waited = 0; waited < 3000 && testing_alert() && testing_alert()(session, 2, 0, 0, name, sizeof name) == -2;
         waited += 50)
        co_await Delay{50};
    const bool alert_shown = testing_alert() && testing_alert()(session, 2, 0, 0, name, sizeof name) != -2;
    co_await Delay{300};
    wsu_alert_dismiss(session, 0);
    co_await wait_until([] { return answered > 0; }, 3000);
    wsu_release(session);
    check(popover && still_active && dismissed == 1 && alert_shown && answered == 1 && wsu_window_is_active(second) &&
              seen("a popover and an alert"),
          "a popover and an alert are shown in the active window, and the foreground stays (%d, %d)", dismissed, answered);

    // Back to the first; then hidden, the app is no longer active.
    a.heard.clear();
    b.heard.clear();
    wsu_window_show(first, true);
    co_await Delay{300};
    const std::string back = b.heard + "|" + a.heard;
    g_app_activity.clear();
    a.heard.clear();
    wsu_window_hide(first);
    co_await Delay{200};
    check(back == "inactive,|active," && a.heard == "inactive,hidden," && g_app_activity == "app(off)," &&
              !wsu_window_is_active(first) && seen("hiding"),
          "activation moves back to the first window, and hiding it ends the app's (%s; %s; %s)", back.c_str(),
          a.heard.c_str(), g_app_activity.c_str());

    check(foreground.taken == 0 && g_unasked_activations == refused,
          "the system's foreground window never changed, nor was any window activated (%d moves elsewhere)",
          foreground.elsewhere);
    wsu_window_close(first);
    wsu_window_close(second);
    wsu_release(first);
    wsu_release(second);
    wsu_release(field);
    wsu_release(anchor);
    wsu_release(content);
}

// MARK: occlusion_changed

Task scenario_occlusion()
{
    constexpr uint32_t style =
        WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleMinimizable | WSUWindowStyleResizable;
    static Watch w;
    w = Watch{};
    WSUWindow window = make_window(w, style, "WSU occlusion test", {200, 120});
    Foreground foreground;

    // Shown: reported before the call returns, the window visible by then.
    wsu_window_show(window, false);
    const std::string shown = w.heard;
    co_await Delay{300};
    check(shown == "visible," && w.heard == "visible,", "showing reports it visible, once, before the call returns (%s, then %s)",
          shown.c_str(), w.heard.c_str());
    // Shown again: nothing.
    wsu_window_show(window, false);
    co_await Delay{100};
    check(w.heard == "visible,", "showing a shown window reports nothing (%s)", w.heard.c_str());

    // Hidden: reported before the call returns.
    w.heard.clear();
    w.seen_during.clear();
    wsu_window_hide(window);
    const std::string hidden = w.heard;
    co_await Delay{200};
    check(hidden == "hidden," && w.heard == "hidden," && w.seen_during == "hidden(shown 0, minimized 0),",
          "hiding reports it hidden, once, before the call returns, the window hidden by then (%s, then %s; %s)",
          hidden.c_str(), w.heard.c_str(), w.seen_during.c_str());
    wsu_window_hide(window);
    co_await Delay{100};
    check(w.heard == "hidden,", "hiding a hidden window reports nothing (%s)", w.heard.c_str());

    // Minimized and restored: after `minimized_changed`, before the call
    // returns.
    w.heard.clear();
    w.seen_during.clear();
    wsu_window_show(window, false);
    co_await Delay{300};
    w.heard.clear();
    wsu_window_minimize(window);
    const std::string minimized = w.heard;
    co_await Delay{250};
    check(minimized == "min(on),hidden," && w.heard == minimized,
          "minimizing reports it minimized, then hidden, before the call returns (%s, then %s)", minimized.c_str(),
          w.heard.c_str());
    w.heard.clear();
    wsu_window_restore(window);
    const std::string restored = w.heard;
    co_await Delay{300};
    check(restored == "min(off),visible," && w.heard == restored,
          "restoring reports it restored, then visible, before the call returns (%s, then %s)", restored.c_str(),
          w.heard.c_str());
    check(w.seen_during == "visible(shown 1, minimized 0),hidden(shown 1, minimized 1),visible(shown 1, minimized 0),",
          "the window answers as reported during each report (%s)", w.seen_during.c_str());

    // Hidden while minimized: no longer visible already, so nothing; shown
    // again it is still minimized, so nothing until it is restored.
    wsu_window_minimize(window);
    co_await Delay{250};
    w.heard.clear();
    wsu_window_hide(window);
    co_await Delay{150};
    wsu_window_show(window, false);
    co_await Delay{300};
    const std::string while_minimized = w.heard;
    wsu_window_restore(window);
    co_await Delay{300};
    check(while_minimized.find("visible") == std::string::npos && while_minimized.find("hidden") == std::string::npos &&
              w.heard.size() >= 8 && w.heard.substr(w.heard.size() - 8) == "visible,",
          "hiding and showing a minimized window reports nothing; restoring it, visible (%s, then %s)",
          while_minimized.c_str(), w.heard.c_str());

    // Closed: no report after `closed`.
    w.heard.clear();
    static bool closed = false;
    closed = false;
    WSUWindowCallbacks callbacks = watching(&w);
    callbacks.closed = [](void *context) {
        static_cast<Watch *>(context)->heard += "closed,";
        closed = true;
    };
    wsu_window_set_callbacks(window, &callbacks);
    wsu_window_close(window);
    co_await Delay{200};
    check(closed && w.heard.find("closed,") != std::string::npos &&
              w.heard.substr(w.heard.find("closed,")) == "closed,",
          "nothing is reported after the window closed (%s)", w.heard.c_str());
    foreground.look("the occlusion steps");
    check(foreground.taken == 0 && w.activations == 0, "nothing was activated, and the foreground stayed");
    wsu_release(window);
}

} // namespace bridge_tests
