// WindowRevisionTests.cpp: version 2 of the seam for windows, input and the
// application (work package 3.16A): the press and hover hit tests, a
// window's content insets and size limits, live resize, activation (the
// window's, the press that caused it, and the app's), popovers closing with
// their window's activation, clearing focus, the context-menu key, gesture
// phases, a window's own theme, the app's icon and badge, and replaceable
// window callbacks.
//
// Nothing here acts outside the test's own windows, and no window is
// activated, maximized or moved by the user's means. Activation and a resize
// by the border are played through `wsu_testing_window_message`, which runs
// the bridge's own handling of WM_ACTIVATE, WM_ACTIVATEAPP, WM_ENTERSIZEMOVE,
// WM_SIZING, WM_EXITSIZEMOVE and WM_GETMINMAXINFO without passing them on;
// pointer input goes through `wsu_testing_pointer`, the wheel through
// `wsu_testing_wheel`, pinches through `wsu_testing_magnify`; keys are
// messages posted to the test window's own input window, with this thread's
// keyboard state saying which modifiers are held, put back afterwards.
#include "TestSupport.h"

#include <shellapi.h>

// Reading icons back: the bitmaps of an HICON, and the executable's own icon.
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "shell32.lib")

namespace bridge_tests {

namespace {

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingWheel = WSUStatus (*)(WSUWindow, WSUPoint, double, double);
using TestingMagnify = WSUStatus (*)(WSUWindow, WSUPoint, double, int32_t);
using TestingMessage = intptr_t (*)(WSUWindow, uint32_t, uintptr_t, intptr_t);
using TestingMenu = WSUStatus (*)(WSUMenu, int32_t, uint64_t);
using TestingBadge = WSUImage (*)(const char *, int32_t, char *, int32_t);
using TestingTitleBar = bool (*)(WSUWindow, WSUColor *, WSUColor *);

TestingPointer pointer_entry() { return testing<TestingPointer>("wsu_testing_pointer"); }
TestingMessage message_entry() { return testing<TestingMessage>("wsu_testing_window_message"); }

intptr_t message(WSUWindow window, UINT message, uintptr_t wparam = 0, intptr_t lparam = 0)
{
    return message_entry()(window, message, wparam, lparam);
}

void press(WSUWindow w, double x, double y, uint32_t button = WSUPointerButtonPrimary) { pointer_entry()(w, 0, {x, y}, button); }
void move(WSUWindow w, double x, double y) { pointer_entry()(w, 1, {x, y}, 0); }
void release(WSUWindow w, double x, double y, uint32_t button = WSUPointerButtonPrimary) { pointer_entry()(w, 2, {x, y}, button); }
void click(WSUWindow w, double x, double y)
{
    press(w, x, y);
    release(w, x, y);
}

/// What happened, in order, across windows, elements, menus and the app.
std::vector<std::string> g_log;

std::string take_log()
{
    std::string text;
    for (auto const &entry : g_log)
    {
        if (!text.empty()) text += ",";
        text += entry;
    }
    g_log.clear();
    return text;
}

/// Runs `body` and reports whether it set no error (success does not clear
/// the message, so a sentinel failure goes first).
bool quietly(std::function<void()> const &body)
{
    wsu_path_move_to(nullptr, {0, 0});
    const std::string sentinel = wsu_last_error_message();
    body();
    return sentinel == wsu_last_error_message();
}

bool about(double a, double b, double tolerance = 0.02) { return std::abs(a - b) <= tolerance; }

// MARK: Windows that log

struct WindowLog
{
    std::string name;
};

WSUWindowCallbacks logging(WindowLog *log)
{
    WSUWindowCallbacks c{};
    c.context = log;
    c.activation_changed = [](void *context, bool active) {
        g_log.push_back(static_cast<WindowLog *>(context)->name + (active ? ".active" : ".inactive"));
    };
    c.resized = [](void *context, WSUSize) { g_log.push_back(static_cast<WindowLog *>(context)->name + ".resized"); };
    c.live_resize_changed = [](void *context, bool resizing) {
        g_log.push_back(static_cast<WindowLog *>(context)->name + (resizing ? ".live" : ".unlive"));
    };
    c.closed = [](void *context) { g_log.push_back(static_cast<WindowLog *>(context)->name + ".closed"); };
    return c;
}

/// A window with a title to find it by, at the bottom right of the primary
/// screen's work area, where a shown one is out of the way. Not shown.
WSUWindow make_window(uint32_t style, const char *title, WSUSize content, const WSUWindowCallbacks *callbacks = nullptr)
{
    WSUWindow window = wsu_window_create(style, callbacks);
    wsu_window_set_title(window, title);
    wsu_window_set_content_size(window, content);
    WSUScreenInfo screen{};
    wsu_screen_info(0, &screen);
    const WSURect frame = wsu_window_frame(window);
    wsu_window_set_frame(window, {screen.work_area.x + screen.work_area.width - frame.width - 40,
                                  screen.work_area.y + screen.work_area.height - frame.height - 40, frame.width, frame.height});
    return window;
}

HWND hwnd_of(const char *title)
{
    std::wstring wide(title, title + std::strlen(title));
    return find_own_window(nullptr, wide.c_str());
}

// MARK: Elements that log

enum : uint32_t
{
    Presses = 1 << 0, // down and up
    Moves = 1 << 1,
    Hover = 1 << 2, // entered and exited
    Scrolls = 1 << 3,
    Pinches = 1 << 4,
    Keys = 1 << 5,
    Focus = 1 << 6,
    Access = 1 << 7,
};

struct Probe
{
    std::string name;
    WSUElement element = nullptr;
    WSUPointerEvent last{};
    std::vector<WSUScrollEvent> scrolls;
    std::vector<WSUMagnifyEvent> pinches;
    bool handles = true;
    UINT handled_key = 0;
};

std::vector<std::unique_ptr<Probe>> g_probes;

void listen(Probe *p, uint32_t what)
{
    WSUInputCallbacks c{};
    c.context = p;
    if (what & Presses)
    {
        c.pointer_down = [](void *context, const WSUPointerEvent *e) {
            auto p = static_cast<Probe *>(context);
            p->last = *e;
            g_log.push_back(p->name + ".down");
            return p->handles;
        };
        c.pointer_up = [](void *context, const WSUPointerEvent *e) {
            auto p = static_cast<Probe *>(context);
            p->last = *e;
            g_log.push_back(p->name + ".up");
            return p->handles;
        };
    }
    if (what & Moves)
        c.pointer_moved = [](void *context, const WSUPointerEvent *) {
            g_log.push_back(static_cast<Probe *>(context)->name + ".move");
            return true;
        };
    if (what & Hover)
    {
        c.pointer_entered = [](void *context, const WSUPointerEvent *) {
            g_log.push_back(static_cast<Probe *>(context)->name + ".enter");
        };
        c.pointer_exited = [](void *context, const WSUPointerEvent *) {
            g_log.push_back(static_cast<Probe *>(context)->name + ".exit");
        };
    }
    if (what & Scrolls)
        c.scrolled = [](void *context, const WSUScrollEvent *e) {
            auto p = static_cast<Probe *>(context);
            p->scrolls.push_back(*e);
            g_log.push_back(p->name + ".scroll");
            return true;
        };
    if (what & Pinches)
        c.magnified = [](void *context, const WSUMagnifyEvent *e) {
            static_cast<Probe *>(context)->pinches.push_back(*e);
            return true;
        };
    if (what & Keys)
    {
        c.key_down = [](void *context, const WSUKeyEvent *e) {
            auto p = static_cast<Probe *>(context);
            g_log.push_back(p->name + ".key");
            return p->handled_key != 0 && e->virtual_key == p->handled_key;
        };
        c.key_up = [](void *, const WSUKeyEvent *) { return false; };
        c.modifiers_changed = [](void *, uint32_t) {};
    }
    if (what & Focus)
        c.focus_changed = [](void *context, bool has) {
            g_log.push_back(static_cast<Probe *>(context)->name + (has ? ".focus" : ".blur"));
        };
    if (what & Access)
    {
        c.accessibility_activated = [](void *) {};
        c.accessibility_action = [](void *, int32_t) {};
    }
    wsu_element_set_input_callbacks(p->element, what ? &c : nullptr);
}

Probe *probe(WSUElement parent, const char *name, WSURect frame, uint32_t what)
{
    auto p = std::make_unique<Probe>();
    p->name = name;
    p->element = container(frame, {0, 0, 0, 0});
    listen(p.get(), what);
    wsu_element_insert_child(parent, p->element, -1);
    wsu_release(p->element);
    g_probes.push_back(std::move(p));
    return g_probes.back().get();
}

/// Empties a window's root of the probes the last check left.
void clear_probes()
{
    for (auto const &p : g_probes)
    {
        if (!wsu_element_window(p->element)) continue;
        wsu_retain(p->element);
        wsu_element_remove_from_parent(p->element);
        wsu_release(p->element);
    }
    g_probes.clear();
    g_log.clear();
}

/// The mean of the red, green and blue of a region of a render, in points.
double brightness(Pixels const &p, double x0, double y0, double x1, double y1)
{
    double sum = 0;
    int count = 0;
    for (double y = y0; y < y1; y += 1)
        for (double x = x0; x < x1; x += 1)
        {
            auto c = p.at(x, y);
            if (c.a < 0) continue;
            sum += (c.r + c.g + c.b) / 3.0;
            ++count;
        }
    return count ? sum / count : -1;
}

} // namespace

/// The app's `active_changed`, which main (BridgeTests.cpp) installs.
void application_active_changed(void *, bool active)
{
    g_log.push_back(active ? "app.active" : "app.inactive");
    g_app_activity += active ? "app(on)," : "app(off),";
}

// MARK: A1, what takes a press

Task scenario_hit_tests()
{
    check(pointer_entry() != nullptr, "the bridge exports its test-only pointer entry");
    if (!pointer_entry()) co_return;
    // Never shown: the bridge's hit tests are its own model's.
    WSUWindow w = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_content_size(w, {300, 200});
    co_await NextTurn{};
    WSUElement root = wsu_window_root(w);

    // A hover-only element in front of one that takes presses lets the press
    // through and still gets the hover.
    Probe *back = probe(root, "back", {0, 0, 200, 100}, Presses | Moves);
    Probe *front = probe(root, "front", {0, 0, 200, 100}, Hover);
    wsu_element_set_tracks_pointer(front->element, true);
    move(w, 250, 150);
    take_log();
    move(w, 10, 10);
    check(take_log() == "front.enter", "with no button held, the hover hit test stops at the hover-only element");
    click(w, 10, 10);
    check(take_log() == "back.down,back.up", "the press hit test passes it: the press reaches what is behind");
    press(w, 10, 10);
    move(w, 30, 30);
    release(w, 30, 30);
    check(take_log() == "back.down,back.move,back.up", "moves with a button held go where the press went");
    move(w, 250, 150);
    check(take_log() == "front.exit", "and leaving it exits it");

    // A context menu makes it take presses.
    WSUMenu context = wsu_menu_create("Context", nullptr);
    wsu_element_set_context_menu(front->element, context);
    move(w, 10, 10);
    take_log();
    click(w, 10, 10);
    check(take_log().empty(), "with a context menu it stops the press, which reaches nothing behind it");
    wsu_element_set_context_menu(front->element, nullptr);
    wsu_release(context);

    // A move callback on an element that tracks the pointer is hover; on one
    // that does not, it takes presses.
    clear_probes();
    back = probe(root, "back", {0, 0, 200, 100}, Presses | Moves);
    front = probe(root, "front", {0, 0, 200, 100}, Hover | Moves);
    wsu_element_set_tracks_pointer(front->element, true);
    move(w, 250, 150);
    take_log();
    move(w, 20, 20);
    check(take_log() == "front.enter,front.move", "a tracking element's move callback hears moves with no button");
    press(w, 20, 20);
    move(w, 25, 25);
    release(w, 25, 25);
    check(take_log() == "back.down,back.move,back.up", "and does not take presses or the moves while pressed");
    wsu_element_set_tracks_pointer(front->element, false);
    move(w, 26, 26);
    check(take_log() == "front.exit", "no longer tracking, it is exited");
    click(w, 26, 26);
    check(take_log().empty(), "and its move callback now takes presses: nothing behind hears them");

    // Key, focus, modifier and accessibility callbacks take no presses, and
    // enters and exits count only on an element that tracks the pointer.
    clear_probes();
    back = probe(root, "back", {0, 0, 200, 100}, Presses);
    front = probe(root, "front", {0, 0, 200, 100}, Keys | Focus | Access | Hover);
    click(w, 10, 10);
    check(take_log() == "back.down,back.up", "key, focus and accessibility callbacks take no presses");
    move(w, 12, 12);
    check(take_log().empty(), "hover callbacks without tracking count for neither hit test");

    // Scrolls go where presses go.
    clear_probes();
    back = probe(root, "back", {0, 0, 200, 100}, Scrolls);
    front = probe(root, "front", {0, 0, 200, 100}, Hover);
    wsu_element_set_tracks_pointer(front->element, true);
    auto wheel = testing<TestingWheel>("wsu_testing_wheel");
    move(w, 10, 10);
    take_log();
    wheel(w, {10, 10}, 0, 48);
    check(take_log() == "back.scroll", "a wheel goes where a press would, past a hover-only element");

    // An element that takes presses is the hover target where it is in
    // front; a hover element behind it is hovered only where it is not.
    clear_probes();
    Probe *hover = probe(root, "hover", {0, 0, 200, 100}, Hover);
    wsu_element_set_tracks_pointer(hover->element, true);
    probe(root, "button", {0, 0, 100, 40}, Presses);
    move(w, 250, 150);
    take_log();
    move(w, 10, 10);
    check(take_log().empty(), "an element that takes presses in front is the hover target; behind, nothing is entered");
    move(w, 150, 50);
    check(take_log() == "hover.enter", "where nothing covers it, the hover element is entered");

    // A hover element that is an ancestor of the press target is entered
    // over it.
    clear_probes();
    hover = probe(root, "outer", {0, 0, 200, 100}, Hover);
    wsu_element_set_tracks_pointer(hover->element, true);
    probe(hover->element, "inner", {10, 10, 100, 40}, Presses);
    move(w, 250, 150);
    take_log();
    move(w, 20, 20);
    click(w, 20, 20);
    check(take_log() == "outer.enter,inner.down,inner.up", "an ancestor that tracks hover is entered over the press target");

    clear_probes();
    wsu_window_close(w);
    wsu_release(w);
}

// MARK: A2, a window's content inside its frame, and its limits

Task scenario_window_geometry()
{
    static WindowLog log{"w"};
    WSUWindowCallbacks callbacks = logging(&log);
    const uint32_t style = WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleResizable;
    WSUWindow w = make_window(style, "WSU insets test", {300, 200}, &callbacks);
    co_await NextTurn{};
    HWND hwnd = hwnd_of("WSU insets test");
    const double scale = wsu_window_scale(w);

    // Insets of a hidden window.
    WSUInsets insets = wsu_window_content_insets(w);
    check(insets.top > 20 && insets.top < 60 && insets.leading >= 0 && insets.leading < 4 && insets.bottom >= 0 &&
              insets.bottom < 4 && insets.trailing >= 0 && insets.trailing < 4,
          "a hidden titled window's insets: top %.2f (the title bar), leading %.2f, bottom %.2f, trailing %.2f", insets.top,
          insets.leading, insets.bottom, insets.trailing);
    check(wsu_window_title_bar_height(w) == insets.top, "the title bar height is the insets' top (%.2f)",
          wsu_window_title_bar_height(w));
    WSURect frame = wsu_window_frame(w);
    WSUSize content = wsu_window_content_size(w);
    check(about(frame.width, content.width + insets.leading + insets.trailing) &&
              about(frame.height, content.height + insets.top + insets.bottom),
          "the frame is the content size plus the insets: %.2f x %.2f = %.2f x %.2f + insets", frame.width, frame.height,
          content.width, content.height);
    POINT origin{0, 0};
    ClientToScreen(hwnd, &origin);
    check(about(origin.x / scale, frame.x + insets.leading, 0.01) && about(origin.y / scale, frame.y + insets.top, 0.01),
          "the content's top-left on screen is the frame's origin plus (leading, top)");

    // The same for a style, without a window.
    const WSUInsets of_style = wsu_window_style_content_insets(style, false);
    check(about(of_style.top, insets.top, 0.01) && about(of_style.leading, insets.leading, 0.01) &&
              about(of_style.bottom, insets.bottom, 0.01) && about(of_style.trailing, insets.trailing, 0.01),
          "a style's insets are a window's: top %.2f, sides %.2f %.2f %.2f", of_style.top, of_style.leading,
          of_style.bottom, of_style.trailing);
    const WSUInsets with_bar = wsu_window_style_content_insets(style, true);
    const double bar_height = with_bar.top - of_style.top;
    check(bar_height >= 30 && bar_height <= 50 && with_bar.leading == of_style.leading,
          "with a menu bar the top grows by the bar's height (%.2f)", bar_height);
    const WSUInsets borderless = wsu_window_style_content_insets(WSUWindowStyleBorderless, false);
    check(borderless.top == 0 && borderless.leading == 0 && borderless.bottom == 0 && borderless.trailing == 0,
          "a borderless window has no insets");
    const WSUInsets full = wsu_window_style_content_insets(WSUWindowStyleTitled | WSUWindowStyleFullSizeContent, false);
    const WSUInsets full_bar = wsu_window_style_content_insets(WSUWindowStyleTitled | WSUWindowStyleFullSizeContent, true);
    check(full.top < 2 && about(full_bar.top - full.top, bar_height, 0.01),
          "full-size content runs under the title bar (top %.2f), not under the menu bar (%.2f)", full.top, full_bar.top);
    const WSUInsets untitled = wsu_window_style_content_insets(0, false);
    check(untitled.top < 4, "a window with no title bar has only its border above the content (%.2f)", untitled.top);

    // A menu bar grows the frame and keeps the content size.
    WSUMenu bar = wsu_menu_create("Bar", nullptr);
    WSUMenuItem file{};
    file.title = "File";
    file.enabled = true;
    file.tag = 1;
    wsu_menu_set_items(bar, &file, 1);
    co_await NextTurn{};
    take_log();
    frame = wsu_window_frame(w);
    wsu_window_set_menu_bar(w, bar);
    const WSURect grown = wsu_window_frame(w);
    const WSUInsets barred = wsu_window_content_insets(w);
    content = wsu_window_content_size(w);
    check(about(content.width, 300) && about(content.height, 200), "with a menu bar the content size stays: %.2f x %.2f",
          content.width, content.height);
    check(about(grown.height - frame.height, bar_height, 0.02) && about(barred.top - insets.top, bar_height, 0.02) &&
              about(grown.x, frame.x) && about(grown.y, frame.y),
          "the frame grew by the bar (%.2f) as the call returned, and the insets' top with it (%.2f)",
          grown.height - frame.height, barred.top);
    check(wsu_window_title_bar_height(w) == barred.top, "the title bar height counts the menu bar");
    co_await Delay{150};
    check(take_log().find("w.resized") == std::string::npos, "and no resize is reported");
    wsu_window_set_menu_bar(w, nullptr);
    check(about(wsu_window_frame(w).height, frame.height), "taking it away shrinks the frame back");

    // A full-size-content window's title area is its menu bar.
    WSUWindow under = make_window(WSUWindowStyleTitled | WSUWindowStyleFullSizeContent, "WSU full-size insets", {200, 120});
    wsu_window_set_menu_bar(under, bar);
    check(about(wsu_window_title_bar_height(under), full.top + bar_height, 0.02),
          "a full-size-content window with a menu bar has the bar's height as its title area (%.2f)",
          wsu_window_title_bar_height(under));
    wsu_window_close(under);
    wsu_release(under);
    wsu_release(bar);

    // The limits bind the user only: setting one resizes nothing, and a
    // size set by a call is applied as given.
    wsu_window_set_min_content_size(w, {400, 300});
    content = wsu_window_content_size(w);
    check(about(content.width, 300) && about(content.height, 200), "setting a minimum larger than the content resizes nothing");
    wsu_window_set_content_size(w, {120, 60});
    content = wsu_window_content_size(w);
    check(about(content.width, 120) && about(content.height, 60), "a size below the minimum, set by a call, is applied: %.2f x %.2f",
          content.width, content.height);
    wsu_window_set_max_content_size(w, {500, 400});
    wsu_window_set_content_size(w, {640, 480});
    content = wsu_window_content_size(w);
    check(about(content.width, 640) && about(content.height, 480), "so is one above the maximum: %.2f x %.2f", content.width,
          content.height);
    wsu_window_set_frame(w, {frame.x, frame.y, 90, 60});
    const WSURect small_frame = wsu_window_frame(w);
    check(about(small_frame.width, 90, 1) && about(small_frame.height, 60, 1),
          "a frame set by a call is applied even below the system's smallest window: %.1f x %.1f", small_frame.width,
          small_frame.height);

    // What the user is held to, as Windows asks for it.
    wsu_window_set_min_content_size(w, {200, 100});
    wsu_window_set_content_size(w, {300, 200});
    RECT outer{}, client{};
    GetWindowRect(hwnd, &outer);
    GetClientRect(hwnd, &client);
    const LONG extra_w = (outer.right - outer.left) - client.right;
    const LONG extra_h = (outer.bottom - outer.top) - client.bottom;
    MINMAXINFO limits{};
    limits.ptMinTrackSize = {50, 30};
    limits.ptMaxTrackSize = {8000, 6000};
    limits.ptMaxSize = {4000, 3000};
    limits.ptMaxPosition = {-8, -8};
    message(w, WM_GETMINMAXINFO, 0, reinterpret_cast<intptr_t>(&limits));
    check(limits.ptMinTrackSize.x == static_cast<LONG>(std::ceil(200 * scale)) + extra_w &&
              limits.ptMinTrackSize.y == static_cast<LONG>(std::ceil(100 * scale)) + extra_h,
          "the minimum content size is the smallest the user can drag to: %ld x %ld", limits.ptMinTrackSize.x,
          limits.ptMinTrackSize.y);
    check(limits.ptMaxTrackSize.x == static_cast<LONG>(std::floor(500 * scale)) + extra_w &&
              limits.ptMaxTrackSize.y == static_cast<LONG>(std::floor(400 * scale)) + extra_h,
          "the maximum the largest (B4): %ld x %ld", limits.ptMaxTrackSize.x, limits.ptMaxTrackSize.y);
    MONITORINFO monitor{sizeof monitor};
    GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor);
    check(limits.ptMaxSize.x == limits.ptMaxTrackSize.x && limits.ptMaxSize.y == limits.ptMaxTrackSize.y &&
              limits.ptMaxPosition.y == monitor.rcWork.top - monitor.rcMonitor.top,
          "and the size of the window maximized, from the work area's top (%ld x %ld at %ld, %ld)", limits.ptMaxSize.x,
          limits.ptMaxSize.y, limits.ptMaxPosition.x, limits.ptMaxPosition.y);
    wsu_window_set_max_content_size(w, {INFINITY, INFINITY});
    limits.ptMaxTrackSize = {8000, 6000};
    limits.ptMaxSize = {4000, 3000};
    limits.ptMaxPosition = {-8, -8};
    message(w, WM_GETMINMAXINFO, 0, reinterpret_cast<intptr_t>(&limits));
    check(limits.ptMaxTrackSize.x == 8000 && limits.ptMaxSize.x == 4000 && limits.ptMaxPosition.x == -8,
          "an infinite maximum is no limit");
    wsu_window_set_max_content_size(w, {-1, 10});
    check(std::strstr(wsu_last_error_message(), "wsu_window_set_max_content_size") != nullptr, "a negative maximum is refused: %s",
          wsu_last_error_message());

    wsu_window_close(w);
    wsu_release(w);
    g_log.clear();
}

// MARK: B4, live resize

Task scenario_live_resize()
{
    static WindowLog log{"w"};
    WSUWindowCallbacks callbacks = logging(&log);
    WSUWindow w = make_window(WSUWindowStyleTitled | WSUWindowStyleResizable, "WSU live resize test", {200, 150}, &callbacks);
    co_await NextTurn{};
    take_log();
    // The user drags the border: Windows' sizing loop, with a sizing in it.
    RECT sizing{0, 0, 300, 200};
    message(w, WM_ENTERSIZEMOVE);
    message(w, WM_SIZING, WMSZ_RIGHT, reinterpret_cast<intptr_t>(&sizing));
    wsu_window_set_content_size(w, {260, 150});
    message(w, WM_SIZING, WMSZ_RIGHT, reinterpret_cast<intptr_t>(&sizing));
    wsu_window_set_content_size(w, {280, 150});
    message(w, WM_EXITSIZEMOVE);
    co_await NextTurn{};
    check(take_log() == "w.live,w.resized,w.resized,w.unlive", "a drag of the border is one live resize around its resizes");
    // The user moves the window: the same loop with no sizing.
    message(w, WM_ENTERSIZEMOVE);
    message(w, WM_MOVING, 0, reinterpret_cast<intptr_t>(&sizing));
    message(w, WM_EXITSIZEMOVE);
    check(take_log().empty(), "moving the window is no live resize");
    wsu_window_set_content_size(w, {220, 150});
    co_await NextTurn{};
    check(take_log() == "w.resized", "a size set by a call is no live resize");
    wsu_window_close(w);
    wsu_release(w);
    g_log.clear();
}

// MARK: B5, B13, note 124: activation

Task scenario_activation()
{
    check(message_entry() != nullptr, "the bridge exports its test-only window message entry");
    if (!message_entry()) co_return;
    check(wsu_bridge_version() == WSU_BRIDGE_VERSION, "the bridge says it implements version %d, the header's (%d)",
          wsu_bridge_version(), WSU_BRIDGE_VERSION);
    static WindowLog log_a{"a"}, log_b{"b"};
    WSUWindowCallbacks callbacks_a = logging(&log_a), callbacks_b = logging(&log_b);
    WSUWindow a = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable, "WSU activation A", {200, 120}, &callbacks_a);
    WSUWindow b = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable, "WSU activation B", {200, 120}, &callbacks_b);
    // Shown, never activated: a popover needs a visible window.
    wsu_window_show(a, false);
    co_await Delay{300};
    HWND hwnd_a = hwnd_of("WSU activation A"), hwnd_b = hwnd_of("WSU activation B");
    // A window of another process, named only as where activation went; it
    // is not touched.
    const intptr_t elsewhere = reinterpret_cast<intptr_t>(GetDesktopWindow());
    take_log();

    message(a, WM_ACTIVATE, WA_ACTIVE, 0);
    check(take_log() == "app.active,a.active", "a window activated while none of the app's was: the app first, then the window");
    check(wsu_window_is_active(a), "the window is active");
    message(a, WM_ACTIVATE, WA_INACTIVE, reinterpret_cast<intptr_t>(hwnd_b));
    message(b, WM_ACTIVATE, WA_ACTIVE, reinterpret_cast<intptr_t>(hwnd_a));
    check(take_log() == "a.inactive,b.active", "between the app's own windows the app's activation does not change");
    message(b, WM_ACTIVATE, WA_INACTIVE, elsewhere);
    check(take_log() == "b.inactive,app.inactive", "to another app's window: the window first, then the app");
    message(b, WM_ACTIVATEAPP, FALSE, 0);
    check(take_log().empty(), "the app's own deactivation message then changes nothing");

    // The app's activation can arrive before its window's.
    message(b, WM_ACTIVATEAPP, TRUE, 0);
    message(b, WM_ACTIVATE, WA_CLICKACTIVE, elsewhere);
    check(take_log() == "app.active,b.active", "activated by WM_ACTIVATEAPP first: the same order");

    // B5: the press that activated the window says so.
    Probe *target = probe(wsu_window_root(b), "t", {0, 0, 200, 120}, Presses);
    press(b, 10, 10);
    const bool first = target->last.activated_window;
    release(b, 10, 10);
    const bool on_release = target->last.activated_window;
    press(b, 10, 10);
    const bool second = target->last.activated_window;
    release(b, 10, 10);
    check(first && !on_release && !second, "the click's press says it activated the window, not its release or the next press");
    take_log();

    // Deactivated by WM_ACTIVATEAPP first: the window still hears it first.
    message(b, WM_ACTIVATEAPP, FALSE, 0);
    message(b, WM_ACTIVATE, WA_INACTIVE, 0);
    check(take_log() == "b.inactive,app.inactive", "deactivated with the app first: the window, then the app, once");

    // A click on the title bar brings no press to mark.
    message(a, WM_ACTIVATE, WA_CLICKACTIVE, elsewhere);
    message(a, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    Probe *other = probe(wsu_window_root(a), "o", {0, 0, 200, 120}, Presses);
    click(a, 10, 10);
    check(!other->last.activated_window, "a click that activated the window on its title bar marks no later press");
    // Activation by code marks nothing either.
    message(a, WM_ACTIVATE, WA_INACTIVE, reinterpret_cast<intptr_t>(hwnd_b));
    message(a, WM_ACTIVATE, WA_ACTIVE, reinterpret_cast<intptr_t>(hwnd_b));
    click(a, 10, 10);
    check(!other->last.activated_window, "nor does an activation that no click caused");
    take_log();

    // Note 124: a popover closes when its window is deactivated, during the
    // event, before the window hears it.
    WSUElement anchor = container({10, 10, 20, 20}, {0, 0, 0, 0});
    wsu_element_insert_child(wsu_window_root(a), anchor, -1);
    WSUElement content = container({0, 0, 60, 40}, white);
    static int dismissed = 0;
    const WSUStatus shown = wsu_popover_show(content, {60, 40}, anchor, {0, 0, 20, 20}, WSUEdgeBottom, [](void *) {
        dismissed++;
        g_log.push_back("popover.dismissed");
    }, nullptr);
    check(shown == 0, "a popover is shown: %s", shown == 0 ? "" : wsu_last_error_message());
    message(a, WM_ACTIVATE, WA_INACTIVE, elsewhere);
    check(take_log() == "popover.dismissed,a.inactive,app.inactive" && dismissed == 1,
          "deactivating its window dismisses the popover first, at once");

    // A closing window that is active is deactivated before it closes.
    message(b, WM_ACTIVATEAPP, TRUE, 0);
    message(b, WM_ACTIVATE, WA_ACTIVE, 0);
    take_log();
    wsu_window_close(b);
    check(take_log() == "b.inactive,b.closed", "closing the active window deactivates it, then closes it");
    message(a, WM_ACTIVATEAPP, FALSE, 0);
    check(take_log() == "app.inactive", "and the app stops being active when activation leaves it");

    clear_probes();
    wsu_release(anchor);
    wsu_release(content);
    wsu_window_close(a);
    wsu_release(a);
    wsu_release(b);
    g_log.clear();
}

// MARK: B6, clearing focus

Task scenario_clear_focus()
{
    WSUWindow w = make_window(WSUWindowStyleTitled, "WSU clear focus test", {240, 120});
    wsu_window_show(w, false);
    co_await Delay{300};
    WSUElement root = wsu_window_root(w);
    static int root_keys = 0;
    WSUInputCallbacks root_callbacks{};
    root_callbacks.key_down = [](void *, const WSUKeyEvent *) {
        root_keys++;
        return true;
    };
    wsu_element_set_input_callbacks(root, &root_callbacks);

    Probe *element = probe(root, "e", {0, 0, 100, 40}, Focus);
    wsu_element_set_focusable(element->element, true);
    wsu_element_focus(element->element);
    co_await NextTurn{};
    take_log();
    wsu_window_clear_focus(w);
    check(wsu_window_focused_element(w) == nullptr, "clearing focus leaves nothing focused, at once");
    check(take_log() == "e.blur", "and the focused element hears focus_changed(false)");
    check(quietly([&] { wsu_window_clear_focus(w); }) && take_log().empty(), "with nothing focused it does nothing");

    // A field's edit ends with its focus.
    WSUElement field = wsu_element_create(WSUElementTextField);
    wsu_element_set_frame(field, {0, 50, 200, 32});
    WSUControlCallbacks field_callbacks{};
    field_callbacks.editing_changed = [](void *, bool editing) { g_log.push_back(editing ? "field.editing" : "field.ended"); };
    wsu_control_set_callbacks(field, &field_callbacks);
    wsu_element_insert_child(root, field, -1);
    co_await Delay{200};
    wsu_element_focus(field);
    co_await Delay{300};
    HWND input = own_input_site(hwnd_of("WSU clear focus test"));
    const LPARAM scan = static_cast<LPARAM>(MapVirtualKeyW('A', MAPVK_VK_TO_VSC)) << 16;
    post_to_own(input, WM_KEYDOWN, 'A', scan | 1);
    post_to_own(input, WM_KEYUP, 'A', scan | 0xC0000001);
    co_await Delay{300};
    check(take_log() == "field.editing", "typing into the field begins its edit");
    wsu_window_clear_focus(w);
    check(wsu_window_focused_element(w) == nullptr, "clearing focus takes it from the field");
    co_await Delay{300};
    check(take_log() == "field.ended", "and the field's edit ends");
    const int before = root_keys;
    post_to_own(input, WM_KEYDOWN, 'B', scan | 1);
    post_to_own(input, WM_KEYUP, 'B', scan | 0xC0000001);
    co_await Delay{300};
    check(root_keys == before + 1, "keys go to the root, as with nothing focused (%d)", root_keys - before);
    static std::string text;
    wsu_field_read_text(field, [](void *, const char *t) { text = t ? t : ""; }, nullptr);
    check(text == "a" || text == "A", "and do not reach the field (\"%s\")", text.c_str());

    wsu_window_close(w);
    wsu_release(w);
    wsu_release(field);
    clear_probes();
}

// MARK: Note 120, the context-menu key

Task scenario_context_menu_key()
{
    TestingMenu testing_menu = testing<TestingMenu>("wsu_testing_menu");
    WSUWindow w = make_window(WSUWindowStyleTitled, "WSU context key test", {240, 160});
    wsu_window_show(w, false);
    co_await Delay{300};
    WSUElement root = wsu_window_root(w);
    Probe *owner = probe(root, "owner", {20, 20, 150, 100}, Keys);
    WSUMenuCallbacks menu_callbacks{};
    menu_callbacks.will_open = [](void *) { g_log.push_back("menu.open"); };
    menu_callbacks.closed = [](void *) { g_log.push_back("menu.closed"); };
    WSUMenu menu = wsu_menu_create("Owner", &menu_callbacks);
    WSUMenuItem cut{};
    cut.title = "Cut";
    cut.enabled = true;
    cut.tag = 1;
    wsu_menu_set_items(menu, &cut, 1);
    wsu_element_set_context_menu(owner->element, menu);
    Probe *child = probe(owner->element, "child", {10, 10, 50, 30}, Focus);
    wsu_element_set_focusable(child->element, true);
    wsu_element_focus(child->element);
    co_await Delay{300};
    take_log();
    HWND input = own_input_site(hwnd_of("WSU context key test"));
    auto key = [&](UINT vk, bool shift) -> Task {
        BYTE saved[256] = {};
        GetKeyboardState(saved);
        BYTE state[256];
        std::memcpy(state, saved, sizeof state);
        if (shift) state[VK_SHIFT] = state[VK_LSHIFT] = 0x80;
        SetKeyboardState(state);
        const LPARAM scan = static_cast<LPARAM>(MapVirtualKeyW(vk, MAPVK_VK_TO_VSC)) << 16;
        post_to_own(input, WM_KEYDOWN, vk, scan | 1);
        post_to_own(input, WM_KEYUP, vk, scan | 0xC0000001);
        co_await Delay{400};
        SetKeyboardState(saved);
    };
    co_await key(VK_APPS, false);
    std::string seen = take_log();
    check(seen == "owner.key,menu.open", "the context-menu key shows the context menu of the focused element's nearest ancestor (%s)",
          seen.c_str());
    testing_menu(nullptr, 2, 0);
    co_await Delay{300};
    take_log();
    co_await key(VK_F10, true);
    seen = take_log();
    check(seen == "owner.key,menu.open", "so does Shift+F10 (%s)", seen.c_str());
    testing_menu(nullptr, 2, 0);
    co_await Delay{300};
    take_log();
    co_await key(VK_F10, false);
    check(take_log() == "owner.key", "F10 alone does not");
    owner->handled_key = VK_APPS;
    co_await key(VK_APPS, false);
    check(take_log() == "owner.key", "a context-menu key a callback handles shows nothing");
    testing_menu(nullptr, 2, 0);
    co_await Delay{200};
    owner->handled_key = 0;

    // In a text field, WinUI's text box has a context menu of its own for
    // the key (cut, copy, paste); which one shows is noted, not checked.
    WSUElement field = wsu_element_create(WSUElementTextField);
    wsu_element_set_frame(field, {10, 50, 120, 32});
    wsu_element_insert_child(owner->element, field, -1);
    co_await Delay{200};
    wsu_element_focus(field);
    co_await Delay{300};
    take_log();
    co_await key(VK_APPS, false);
    seen = take_log();
    bridge_tests::log("  note in a focused text field the context-menu key gives \"%s\"%s\n", seen.c_str(),
        seen.find("menu.open") != std::string::npos ? ": the owner's menu" : ": the text box's own handling");
    testing_menu(nullptr, 2, 0);
    co_await Delay{200};
    wsu_release(field);

    wsu_element_set_context_menu(owner->element, nullptr);
    wsu_release(menu);
    wsu_window_close(w);
    wsu_release(w);
    clear_probes();
}

// MARK: B3, gesture phases

Task scenario_gesture_phases()
{
    auto wheel = testing<TestingWheel>("wsu_testing_wheel");
    auto magnify = testing<TestingMagnify>("wsu_testing_magnify");
    check(magnify != nullptr, "the bridge exports its test-only pinch entry");
    if (!magnify || !wheel) co_return;
    WSUWindow w = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_content_size(w, {200, 150});
    co_await NextTurn{};
    Probe *target = probe(wsu_window_root(w), "t", {0, 0, 200, 150}, Scrolls | Pinches);
    wheel(w, {10, 10}, 0, 48);
    check(target->scrolls.size() == 1 && target->scrolls[0].phase == WSUGesturePhaseNone &&
              target->scrolls[0].momentum_phase == WSUGesturePhaseNone,
          "a wheel's notch has no phase");
    magnify(w, {10, 10}, 1.1, 1);
    magnify(w, {10, 10}, 1.05, 1);
    magnify(w, {10, 10}, 1, 2);
    auto const &p = target->pinches;
    check(p.size() == 4 && p[0].phase == WSUGesturePhaseBegan && p[1].phase == WSUGesturePhaseChanged &&
              p[2].phase == WSUGesturePhaseChanged && p[3].phase == WSUGesturePhaseEnded,
          "a pinch: began, changed, changed, ended (%d events)", static_cast<int>(p.size()));
    check(p.size() == 4 && p[0].magnification == 0 && about(p[1].magnification, 0.1, 1e-9) &&
              about(p[2].magnification, 0.05, 1e-9) && p[3].magnification == 0,
          "its beginning and end carry no magnification, each change its own");
    clear_probes();
    wsu_window_close(w);
    wsu_release(w);
}

// MARK: B15, a window's own theme

Task scenario_window_theme()
{
    auto title_bar = testing<TestingTitleBar>("wsu_testing_title_bar");
    WSUWindow w = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable, "WSU theme test", {200, 120});
    WSUWindow follower = make_window(WSUWindowStyleTitled, "WSU theme follower", {200, 120});
    wsu_window_show(w, false);
    co_await Delay{300};
    HWND hwnd = hwnd_of("WSU theme test"), follower_hwnd = hwnd_of("WSU theme follower");
    auto dark_frame = [](HWND h) {
        BOOL dark = FALSE;
        DwmGetWindowAttribute(h, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof dark);
        return dark != FALSE;
    };
    WSUElement button = wsu_element_create(WSUElementButton);
    wsu_element_set_frame(button, {10, 10, 120, 32});
    wsu_control_set_title(button, "OK");
    wsu_element_insert_child(wsu_window_root(w), button, -1);
    co_await Delay{200};
    WSUColor background{}, glyphs{};
    // The tests' app runs in the light theme. Windows draws an ordinary
    // window's caption: WinUI's title bar has no colours of the bridge's.
    check(!dark_frame(hwnd) && !title_bar(w, &background, &glyphs),
          "a window with no theme of its own follows the app's light theme: a light frame, the caption Windows draws");
    Pixels light = co_await Render{button, 120};
    wsu_window_set_theme(w, WSUThemeDark);
    check(dark_frame(hwnd), "its own dark theme makes the frame dark (DWMWA_USE_IMMERSIVE_DARK_MODE)");
    // A window whose content runs under its title bar has the caption WinUI
    // draws over the content, coloured in its theme; made ordinary, Windows'.
    WSUWindow under = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleFullSizeContent,
                                  "WSU theme under", {200, 120});
    wsu_window_set_theme(under, WSUThemeDark);
    check(title_bar(under, &background, &glyphs) && background.red < 0.2f && glyphs.red > 0.9f,
          "a window whose content runs under its title bar has WinUI's caption in its theme (%.2f, %.2f)",
          background.red, glyphs.red);
    wsu_window_set_style(under, WSUWindowStyleTitled | WSUWindowStyleClosable);
    check(!title_bar(under, &background, &glyphs) && dark_frame(hwnd_of("WSU theme under")),
          "made ordinary, it has Windows' caption, still in its theme");
    wsu_window_close(under);
    wsu_release(under);
    co_await Delay{100};
    Pixels dark = co_await Render{button, 120};
    const double light_level = brightness(light, 3, 6, 9, 26), dark_level = brightness(dark, 3, 6, 9, 26);
    check(light.ok && dark.ok && dark_level < light_level - 60,
          "and its content: a button is drawn dark (%.0f, was %.0f)", dark_level, light_level);
    check(!dark_frame(follower_hwnd), "another window keeps the app's theme");

    // A popover in the window takes its theme.
    WSUElement content = container({0, 0, 140, 50}, {0, 0, 0, 0});
    WSUElement inner = wsu_element_create(WSUElementButton);
    wsu_element_set_frame(inner, {10, 10, 120, 32});
    wsu_control_set_title(inner, "Pop");
    wsu_element_insert_child(content, inner, -1);
    const WSUStatus shown = wsu_popover_show(content, {140, 50}, button, {0, 0, 120, 32}, WSUEdgeBottom, nullptr, nullptr);
    co_await Delay{200};
    Pixels popover = co_await Render{inner, 120};
    check(shown == 0 && popover.ok && brightness(popover, 3, 6, 9, 26) < light_level - 60,
          "a popover in it is drawn in its theme (%.0f)", brightness(popover, 3, 6, 9, 26));
    wsu_popover_dismiss(content);
    co_await NextTurn{};

    // The app's theme changes: a window with a theme of its own keeps it, one
    // without follows.
    wsu_application_set_theme(WSUThemeDark);
    check(dark_frame(follower_hwnd) && dark_frame(hwnd), "the app's dark theme reaches the window that follows it");
    wsu_application_set_theme(WSUThemeLight);
    check(!dark_frame(follower_hwnd) && dark_frame(hwnd), "back to light, the window with its own dark theme keeps it");
    wsu_window_set_theme(w, WSUThemeSystem);
    check(!dark_frame(hwnd), "System follows the app's theme again");
    wsu_window_set_theme(w, static_cast<WSUTheme>(7));
    check(std::strstr(wsu_last_error_message(), "unknown theme 7") != nullptr, "an unknown theme is refused: %s",
          wsu_last_error_message());

    wsu_release(inner);
    wsu_release(content);
    wsu_release(button);
    wsu_window_close(w);
    wsu_window_close(follower);
    wsu_release(w);
    wsu_release(follower);
}

// MARK: Version 3, V10: a material follows its window's theme

Task scenario_material_theme()
{
    WSUWindow w = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable, "WSU material theme test", {200, 120});
    wsu_window_set_theme(w, WSUThemeDark);
    wsu_window_show(w, false);
    co_await Delay{300};
    // A shape and a canvas filled with a material, made in no window, in
    // the app's light theme, then put in the dark window.
    WSUElement swatches = container({10, 10, 50, 20}, white);
    WSUElement shape = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(shape, {0, 0, 20, 20});
    WSUPath square = rect_path({0, 0, 20, 20});
    WSUPaint thick{};
    thick.kind = WSUPaintMaterial;
    thick.material_thickness = 4;
    wsu_shape_set(shape, square, &thick, false, nullptr, nullptr);
    WSUElement canvas = wsu_element_create(WSUElementCanvas);
    wsu_element_set_frame(canvas, {25, 0, 20, 20});
    wsu_canvas_begin(canvas, {20, 20});
    wsu_canvas_fill(canvas, square, &thick, false);
    wsu_canvas_end(canvas);
    wsu_element_insert_child(swatches, shape, -1);
    wsu_element_insert_child(swatches, canvas, -1);
    wsu_element_insert_child(wsu_window_root(w), swatches, -1);
    co_await Delay{150};
    Pixels p = co_await Render{swatches, 50};
    check(p.ok && p.at(10, 10).r < 100 && p.at(35, 10).r < 100,
          "put in a dark window, a shape's and a canvas's material are dark: %s, %s", describe(p.at(10, 10)).c_str(),
          describe(p.at(35, 10)).c_str());
    // The window's theme changes: they follow it, both ways.
    wsu_window_set_theme(w, WSUThemeLight);
    co_await Delay{150};
    p = co_await Render{swatches, 50};
    check(p.ok && p.at(10, 10).r > 200 && p.at(35, 10).r > 200,
          "the window's theme turned light, the material is light: %s, %s", describe(p.at(10, 10)).c_str(),
          describe(p.at(35, 10)).c_str());
    wsu_window_set_theme(w, WSUThemeDark);
    co_await Delay{150};
    p = co_await Render{swatches, 50};
    check(p.ok && p.at(10, 10).r < 100 && p.at(35, 10).r < 100, "and dark again: %s, %s",
          describe(p.at(10, 10)).c_str(), describe(p.at(35, 10)).c_str());
    // A window following the app's theme follows its changes too.
    wsu_window_set_theme(w, WSUThemeSystem);
    wsu_application_set_theme(WSUThemeDark);
    co_await Delay{150};
    p = co_await Render{swatches, 50};
    const bool dark_with_app = p.ok && p.at(10, 10).r < 100 && p.at(35, 10).r < 100;
    wsu_application_set_theme(WSUThemeLight);
    co_await Delay{150};
    p = co_await Render{swatches, 50};
    check(dark_with_app && p.ok && p.at(10, 10).r > 200 && p.at(35, 10).r > 200,
          "a window that follows the app's theme takes the app's changes: %s, %s", describe(p.at(10, 10)).c_str(),
          describe(p.at(35, 10)).c_str());
    wsu_release(square);
    wsu_release(shape);
    wsu_release(canvas);
    wsu_release(swatches);
    wsu_window_close(w);
    wsu_release(w);
}

// MARK: B13, the app's icon and badge

namespace {

struct IconLook
{
    int width = 0;
    Pixels::Color centre{-1, -1, -1, -1}, top{-1, -1, -1, -1};
};

/// The size of an icon, and the colours at its centre and the middle of its
/// top row, straight alpha.
IconLook look(HICON icon)
{
    IconLook result;
    ICONINFO info{};
    if (!icon || !GetIconInfo(icon, &info)) return result;
    BITMAP bitmap{};
    GetObjectW(info.hbmColor, sizeof bitmap, &bitmap);
    result.width = bitmap.bmWidth;
    BITMAPINFO format{};
    format.bmiHeader.biSize = sizeof format.bmiHeader;
    format.bmiHeader.biWidth = bitmap.bmWidth;
    format.bmiHeader.biHeight = -bitmap.bmHeight;
    format.bmiHeader.biPlanes = 1;
    format.bmiHeader.biBitCount = 32;
    format.bmiHeader.biCompression = BI_RGB;
    std::vector<uint8_t> pixels(static_cast<size_t>(bitmap.bmWidth) * bitmap.bmHeight * 4);
    HDC dc = GetDC(nullptr);
    GetDIBits(dc, info.hbmColor, 0, bitmap.bmHeight, pixels.data(), &format, DIB_RGB_COLORS);
    ReleaseDC(nullptr, dc);
    auto at = [&](int x, int y) {
        const uint8_t *p = pixels.data() + (static_cast<size_t>(y) * bitmap.bmWidth + x) * 4;
        return Pixels::Color{p[0], p[1], p[2], p[3]};
    };
    result.centre = at(bitmap.bmWidth / 2, bitmap.bmHeight / 2);
    result.top = at(bitmap.bmWidth / 2, 0);
    DeleteObject(info.hbmColor);
    DeleteObject(info.hbmMask);
    return result;
}

WSUImage solid_image(int width, int height, uint8_t b, uint8_t g, uint8_t r)
{
    std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
    for (size_t i = 0; i < pixels.size(); i += 4)
    {
        pixels[i] = b;
        pixels[i + 1] = g;
        pixels[i + 2] = r;
        pixels[i + 3] = 255;
    }
    return wsu_image_create_pixels(pixels.data(), width, height, width * 4, WSUPixelFormatBGRA8Premultiplied, 1);
}

} // namespace

Task scenario_app_icon()
{
    WSUWindow w = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable, "WSU icon test", {200, 100});
    wsu_window_show(w, false);
    co_await Delay{300};
    HWND hwnd = hwnd_of("WSU icon test");
    const UINT dpi = GetDpiForWindow(hwnd);
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    const UINT own_icons = ExtractIconExW(path, -1, nullptr, nullptr, 0);
    const HICON before = reinterpret_cast<HICON>(send_to_own(hwnd, WM_GETICON, ICON_BIG, 0));
    check(own_icons > 0 ? before != nullptr : before == nullptr,
          "until the app sets an icon, a window shows the executable's own (%s)", own_icons > 0 ? "its first icon" : "it has none");

    WSUImage red = solid_image(64, 64, 0, 0, 255);
    check(quietly([&] { wsu_application_set_icon(red); }), "the app's icon is set");
    IconLook big = look(reinterpret_cast<HICON>(send_to_own(hwnd, WM_GETICON, ICON_BIG, 0)));
    IconLook small_icon = look(reinterpret_cast<HICON>(send_to_own(hwnd, WM_GETICON, ICON_SMALL, 0)));
    check(big.width == GetSystemMetricsForDpi(SM_CXICON, dpi) && big.centre.r == 255 && big.centre.g == 0 && big.centre.a == 255,
          "the window's big icon is the image at the system's size (%d pixels, centre %s)", big.width,
          describe(big.centre).c_str());
    check(small_icon.width == GetSystemMetricsForDpi(SM_CXSMICON, dpi) && small_icon.centre.r == 255,
          "and its small icon is drawn at its own size (%d pixels)", small_icon.width);
    WSUWindow later = make_window(WSUWindowStyleTitled, "WSU icon later", {120, 80});
    IconLook later_look = look(reinterpret_cast<HICON>(send_to_own(hwnd_of("WSU icon later"), WM_GETICON, ICON_BIG, 0)));
    check(later_look.centre.r == 255 && later_look.centre.a == 255, "a window made later shows it too");
    wsu_window_close(later);
    wsu_release(later);

    WSUImage wide = solid_image(64, 32, 255, 0, 0);
    wsu_application_set_icon(wide);
    big = look(reinterpret_cast<HICON>(send_to_own(hwnd, WM_GETICON, ICON_BIG, 0)));
    check(big.centre.b == 255 && big.centre.a == 255 && big.top.a == 0,
          "an image that is not square keeps its proportions, centred in the square (%s at the top)", describe(big.top).c_str());
    WSUPath not_an_image = wsu_path_create();
    wsu_application_set_icon(reinterpret_cast<WSUImage>(not_an_image));
    check(std::strstr(wsu_last_error_message(), "not a live image") != nullptr, "the icon must be an image: %s",
          wsu_last_error_message());
    wsu_release(not_an_image);
    wsu_application_set_icon(nullptr);
    const HICON after = reinterpret_cast<HICON>(send_to_own(hwnd, WM_GETICON, ICON_BIG, 0));
    big = look(after);
    check(own_icons > 0 ? (after && !(big.centre.b == 255 && big.centre.r == 0)) : (after == nullptr && before == nullptr),
          "NULL goes back to the executable's own icon (%s)", own_icons > 0 ? "its first icon" : "it has none");
    wsu_release(red);
    wsu_release(wide);

    // The badge, as the taskbar is given it.
    auto badge = testing<TestingBadge>("wsu_testing_badge");
    check(badge != nullptr, "the bridge exports its test-only badge entry");
    if (badge)
    {
        char shown[64] = {};
        WSUImage three = badge("3", 32, shown, sizeof shown);
        static Pixels drawn;
        drawn = Pixels{};
        wsu_image_read_pixels(three, [](void *, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride) {
            drawn.data.assign(pixels, pixels + static_cast<size_t>(stride) * height);
            drawn.width = width;
            drawn.height = height;
            drawn.stride = stride;
            drawn.ok = true;
        }, nullptr);
        int white_pixels = 0;
        for (int y = 0; y < drawn.height; ++y)
            for (int x = 0; x < drawn.width; ++x)
                if (close_to(drawn.at_pixel(x, y), 255, 255, 255, 255, 30)) ++white_pixels;
        const auto edge = drawn.at_pixel(16, 2), corner = drawn.at_pixel(0, 0);
        check(std::string(shown) == "3" && edge.r > 150 && edge.g < 90 && corner.a == 0 && white_pixels > 10,
              "the badge is a red disc (%s) holding the label in white (%d pixels), clear outside it", describe(edge).c_str(),
              white_pixels);
        wsu_release(three);
        WSUImage long_label = badge("123456", 16, shown, sizeof shown);
        const std::string cut = shown;
        check(!cut.empty() && cut.size() < 6 && std::string("123456").rfind(cut, 0) == 0,
              "a label too long for the overlay is cut to fit (\"%s\")", cut.c_str());
        wsu_release(long_label);
    }
    check(quietly([&] { wsu_application_set_badge("2"); }), "the badge is put on the app's taskbar buttons");
    check(quietly([&] { wsu_application_set_badge(nullptr); }), "and taken off again");

    wsu_window_close(w);
    wsu_release(w);
}

// MARK: Replaceable window callbacks

Task scenario_window_callbacks()
{
    static WindowLog first{"first"}, second{"second"};
    WSUWindowCallbacks first_callbacks = logging(&first), second_callbacks = logging(&second);
    WSUWindow w = wsu_window_create(WSUWindowStyleTitled, &first_callbacks);
    g_log.clear();
    wsu_window_set_content_size(w, {200, 100});
    co_await NextTurn{};
    check(take_log() == "first.resized", "the callbacks given at creation hear a resize");
    wsu_window_set_callbacks(w, &second_callbacks);
    wsu_window_set_content_size(w, {220, 100});
    co_await NextTurn{};
    check(take_log() == "second.resized", "replaced, only the new ones are called");
    wsu_window_set_callbacks(w, nullptr);
    wsu_window_set_content_size(w, {240, 100});
    co_await NextTurn{};
    check(take_log().empty(), "removed, none is");
    wsu_window_set_callbacks(w, &first_callbacks);
    wsu_window_close(w);
    check(take_log() == "first.closed", "closing calls the callbacks of the moment");
    check(quietly([&] { wsu_window_set_callbacks(w, &second_callbacks); }) &&
              quietly([&] { wsu_window_set_callbacks(w, nullptr); }),
          "a closed window's callbacks can be replaced and removed");
    wsu_release(w);
    g_log.clear();
}

} // namespace bridge_tests
