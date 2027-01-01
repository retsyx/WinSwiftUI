// ControlTests.cpp: stock controls, fields and scroll elements (work
// package 3.14A).
//
// A user's actions are made without touching the user's session: controls
// are operated through `wsu_testing_control` (their UI Automation patterns,
// as assistive technology operates them), presses through
// `wsu_testing_pointer`, the wheel through `wsu_testing_wheel`, and keys are
// messages posted to the test window's own input window.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingWheel = WSUStatus (*)(WSUWindow, WSUPoint, double, double);
using TestingControl = WSUStatus (*)(WSUElement, int32_t, double);
using TestingUnhandledPress = WSUElement (*)(WSUWindow, WSUPoint);

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

WSUStatus operate(WSUElement element, int32_t action, double value = 0)
{
    static auto function = testing<TestingControl>("wsu_testing_control");
    return function(element, action, value);
}

void pointer(WSUWindow window, int32_t action, WSUPoint point, uint32_t button = WSUPointerButtonPrimary)
{
    static auto function = testing<TestingPointer>("wsu_testing_pointer");
    function(window, action, point, button);
}

void wheel(WSUWindow window, WSUPoint point, double dy, double dx = 0)
{
    static auto function = testing<TestingWheel>("wsu_testing_wheel");
    function(window, point, dx, dy);
}

std::vector<std::string> g_events;

std::string take()
{
    std::string text;
    for (auto const &entry : g_events) text += (text.empty() ? "" : ",") + entry;
    g_events.clear();
    return text;
}

std::string number(double value)
{
    char buffer[32];
    std::snprintf(buffer, sizeof buffer, "%g", value);
    return buffer;
}

/// Control callbacks that log as "name:event".
struct Logger
{
    std::string name;
    bool consume_commands = false;
};

WSUControlCallbacks logging(Logger *logger)
{
    WSUControlCallbacks c{};
    c.context = logger;
    c.activated = [](void *x) { g_events.push_back(static_cast<Logger *>(x)->name + ":activated"); };
    c.value_changed = [](void *x, double v) { g_events.push_back(static_cast<Logger *>(x)->name + ":value=" + number(v)); };
    c.text_changed = [](void *x, const char *t) { g_events.push_back(static_cast<Logger *>(x)->name + ":text=" + t); };
    c.editing_changed = [](void *x, bool e) {
        g_events.push_back(static_cast<Logger *>(x)->name + (e ? ":editing" : ":ended"));
    };
    c.color_changed = [](void *x, WSUColor k) {
        g_events.push_back(static_cast<Logger *>(x)->name + ":color=" + number(k.red) + "/" + number(k.green) + "/" +
                           number(k.blue) + "/" + number(k.alpha));
    };
    c.command = [](void *x, const WSUKeyEvent *event) {
        auto logger = static_cast<Logger *>(x);
        g_events.push_back(logger->name + ":command=" + std::to_string(event->virtual_key));
        return logger->consume_commands;
    };
    c.selection_changed = [](void *x, int32_t location, int32_t length) {
        g_events.push_back(static_cast<Logger *>(x)->name + ":selection=" + std::to_string(location) + "+" +
                           std::to_string(length));
    };
    return c;
}

WSUElement make(WSUElement parent, WSUElementKind kind, WSURect frame, Logger *logger = nullptr)
{
    WSUElement element = wsu_element_create(kind);
    wsu_element_set_frame(element, frame);
    if (logger)
    {
        WSUControlCallbacks callbacks = logging(logger);
        wsu_control_set_callbacks(element, &callbacks);
    }
    wsu_element_insert_child(parent, element, -1);
    wsu_release(element);
    return element;
}

/// The test window's own input window, which keys can be posted to.
HWND input_site(const wchar_t *title)
{
    return own_input_site(find_own_window(nullptr, title));
}

/// Posts a key press to this process's own window: not system input. The
/// loop translates it into the characters it types, with no modifiers held.
void post_key(HWND input, UINT key)
{
    const UINT scan = MapVirtualKeyW(key, MAPVK_VK_TO_VSC);
    const LPARAM down = 1 | (static_cast<LPARAM>(scan) << 16);
    const LPARAM up = down | (1LL << 30) | (1LL << 31);
    post_to_own(input, WM_KEYDOWN, key, down);
    post_to_own(input, WM_KEYUP, key, up);
}

/// Pixels within `points` of the backdrop colour's opposite: what was drawn
/// over a red backdrop in a region (in points).
int ink(Pixels const &p, double x0, double y0, double x1, double y1)
{
    int count = 0;
    for (double y = y0; y < y1; y += 0.5)
        for (double x = x0; x < x1; x += 0.5)
            if (!close_to(p.at(x, y), 255, 0, 0, 255, 60)) ++count;
    return count;
}

int differing(Pixels const &a, Pixels const &b)
{
    int count = 0;
    for (int y = 0; y < std::min(a.height, b.height); ++y)
        for (int x = 0; x < std::min(a.width, b.width); ++x)
        {
            auto p = a.at_pixel(x, y), q = b.at_pixel(x, y);
            if (p.r != q.r || p.g != q.g || p.b != q.b || p.a != q.a) ++count;
        }
    return count;
}

std::string read_text(WSUElement field)
{
    std::string text;
    wsu_field_read_text(
        field, [](void *c, const char *t) { *static_cast<std::string *>(c) = t; }, &text);
    return text;
}

} // namespace

// MARK: Stock controls

Task scenario_controls()
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge controls test");
    wsu_window_set_content_size(window, {420, 360});
    WSUElement root = wsu_window_root(window);
    wsu_window_show(window, false);
    co_await Delay{400};

    Logger lb{"button"}, lt{"toggle"}, lc{"check"}, ls{"slider"}, lst{"stepper"}, lp{"picker"}, lg{"segmented"},
        lw{"well"};
    WSUElement button = make(root, WSUElementButton, {10, 10, 100, 32}, &lb);
    WSUElement toggle = make(root, WSUElementToggle, {10, 50, 160, 32}, &lt);
    WSUElement check_box = make(root, WSUElementCheckBox, {10, 90, 160, 32}, &lc);
    WSUElement slider = make(root, WSUElementSlider, {200, 10, 200, 32}, &ls);
    WSUElement stepper = make(root, WSUElementStepper, {200, 50, 20, 32}, &lst);
    WSUElement picker = make(root, WSUElementPicker, {200, 90, 150, 32}, &lp);
    WSUElement segmented = make(root, WSUElementSegmented, {10, 130, 300, 40}, &lg);
    WSUElement progress = make(root, WSUElementProgress, {10, 180, 200, 8});
    WSUElement well = make(root, WSUElementColorWell, {230, 50, 60, 32}, &lw);
    check(button && toggle && check_box && slider && stepper && picker && segmented && progress && well,
          "every stock control kind is created");
    check(wsu_element_kind(stepper) == WSUElementStepper, "an element reports its control kind");

    // Changes made through the interface call nothing.
    wsu_control_set_title(button, "Accept");
    wsu_control_set_prominence(button, WSUControlProminenceProminent);
    wsu_control_set_size(button, WSUControlSizeLarge);
    wsu_control_set_title(toggle, "Wi-Fi");
    wsu_control_set_value(toggle, 1);
    wsu_control_set_title(check_box, "Remember");
    wsu_control_set_range(slider, 0, 10, 1);
    wsu_control_set_value(slider, 15);
    wsu_control_set_range(stepper, 0, 10, 2);
    wsu_control_set_value(stepper, 4);
    const char *items[] = {"Red", "Green", "Blue"};
    wsu_control_set_items(picker, items, 3);
    wsu_control_set_value(picker, 1);
    wsu_control_set_items(segmented, items, 3);
    wsu_control_set_value(segmented, 1);
    wsu_control_set_range(progress, 0, 100, 0);
    wsu_control_set_value(progress, 40);
    wsu_color_well_set(well, {1, 0, 0, 1}, false);
    co_await Delay{200};
    check(take().empty(), "changes made through the interface call no callbacks");
    check(wsu_control_value(slider) == 15, "a value set is kept as given, outside the range (%g)", wsu_control_value(slider));
    check(wsu_control_value(toggle) == 1 && wsu_control_value(picker) == 1, "values read back as set");

    // A user's actions call them.
    check(operate(button, 0) == 0, "a button can be pressed");
    check(take() == "button:activated", "pressing a button calls activated");
    operate(toggle, 0);
    check(take() == "toggle:value=0" && wsu_control_value(toggle) == 0, "flipping a toggle calls value_changed(0)");
    operate(check_box, 0);
    check(take() == "check:value=1", "checking a check box calls value_changed(1)");
    operate(slider, 1, 3.4);
    check(take() == "slider:value=3", "a user's slider value is snapped to the step");
    operate(slider, 2, 7);
    std::string drag = take();
    check(drag == "slider:editing,slider:value=7,slider:ended", "a slider drag: editing, value, ended (%s)", drag.c_str());
    operate(stepper, 0, 1);
    operate(stepper, 0, -1);
    operate(stepper, 0, -1);
    check(take() == "stepper:value=6,stepper:value=4,stepper:value=2", "a stepper steps by its step");
    wsu_control_set_value(stepper, 10);
    operate(stepper, 0, 1);
    check(take().empty(), "a stepper at its maximum does not change");
    operate(picker, 1, 2);
    check(take() == "picker:value=2" && wsu_control_value(picker) == 2, "choosing an item calls value_changed(index)");
    operate(segmented, 1, 0);
    check(take() == "segmented:value=0", "selecting a segment calls value_changed(index)");
    wsu_control_set_value(segmented, -1);
    wsu_control_set_value(picker, -1);
    check(take().empty() && wsu_control_value(segmented) == -1, "a call can leave no segment selected");
    operate(segmented, 1, 0);
    operate(picker, 1, 0);
    check(take() == "segmented:value=0,picker:value=0", "from none selected, the first is a change");
    // A real click on a segment: WinUI's item leaves the press unhandled and
    // selects on the release, which it hears only if the root did not capture
    // the pointer on the press. So the root leaves that press to the control.
    if (auto unhandled = testing<TestingUnhandledPress>("wsu_testing_unhandled_press"))
    {
        check(unhandled(window, {30, 150}) == segmented,
              "a press WinUI leaves unhandled on a segment is the segmented control's, and the root does not capture it");
        check(unhandled(window, {60, 26}) == nullptr, "a button's is not: a button marks its own presses handled");
        check(unhandled(window, {380, 300}) == nullptr, "nor is one on the window's empty root");
    }
    else
    {
        check(false, "the bridge exports its test-only entry for unhandled presses");
    }
    operate(well, 3, static_cast<double>(0xFF00FF00u));
    check(take() == "well:color=0/1/0/1", "choosing a colour calls color_changed");

    // A disabled control cannot be operated, and is dimmed by WinUI.
    wsu_element_set_enabled(button, false);
    check(operate(button, 0) != 0 && take().empty(), "a disabled button cannot be pressed");
    wsu_element_set_enabled(button, true);
    wsu_element_set_enabled(root, false);
    check(operate(button, 0) != 0, "a button in a disabled container cannot be pressed");
    wsu_element_set_enabled(root, true);
    check(operate(button, 0) == 0 && take() == "button:activated", "enabled again, it can");

    // Progress styles.
    wsu_progress_set_style(progress, true, false);
    wsu_progress_set_style(progress, false, true);
    WSUSize ring = wsu_control_measure(progress, {INFINITY, INFINITY});
    check(ring.width > 0 && ring.width == ring.height, "a circular progress measures square (%.1f x %.1f)", ring.width, ring.height);
    wsu_control_set_size(progress, WSUControlSizeSmall);
    WSUSize small_ring = wsu_control_measure(progress, {INFINITY, INFINITY});
    check(small_ring.width == 16 && small_ring.height == 16, "a small one is 16 points (%.1f x %.1f)", small_ring.width, small_ring.height);
    wsu_control_set_size(progress, WSUControlSizeRegular);
    check(wsu_control_value(progress) == 40, "restyling keeps the value");
    wsu_progress_set_style(progress, true, false);

    // Measurement, as the WinUI templates measure.
    wsu_control_set_size(button, WSUControlSizeRegular);
    wsu_control_set_prominence(button, WSUControlProminenceStandard);
    wsu_control_set_title(button, "OK");
    WSUSize short_title = wsu_control_measure(button, {INFINITY, INFINITY});
    wsu_control_set_title(button, "A much longer title");
    WSUSize large = wsu_control_measure(button, {INFINITY, INFINITY});
    check(short_title.width > 20 && short_title.height >= 28 && short_title.height <= 40, "a button measures as WinUI's (%.1f x %.1f)", short_title.width,
          short_title.height);
    check(large.width > short_title.width + 40 && large.height == short_title.height, "a longer title is wider (%.1f)", large.width);
    wsu_control_set_size(button, WSUControlSizeSmall);
    WSUSize smaller = wsu_control_measure(button, {INFINITY, INFINITY});
    check(smaller.width < large.width && smaller.height < large.height, "a short_title button is smaller (%.1f x %.1f)", smaller.width,
          smaller.height);
    WSUSize wide = wsu_control_measure(slider, {240, INFINITY});
    check(wide.width == 240 && wide.height > 0, "a slider takes the width proposed (%.1f x %.1f)", wide.width, wide.height);
    WSUSize toggle_size = wsu_control_measure(toggle, {INFINITY, INFINITY});
    check(toggle_size.width > 40 && toggle_size.height > 20, "a toggle measures (%.1f x %.1f)", toggle_size.width,
          toggle_size.height);
    wsu_control_set_title(toggle, "");
    WSUSize bare = wsu_control_measure(toggle, {INFINITY, INFINITY});
    check(bare.width == 40 && bare.height == toggle_size.height, "without a title it is as wide as its switch (%.1f x %.1f)", bare.width,
          bare.height);
    WSUElement untitled = make(root, WSUElementToggle, {10, 460, 40, 40});
    WSUSize never = wsu_control_measure(untitled, {INFINITY, INFINITY});
    check(never.width == 40, "and one that never had a title has no words of WinUI's (%.1f)", never.width);
    wsu_element_remove_from_parent(untitled);
    for (WSUElementKind kind : {WSUElementCheckBox, WSUElementRadioButton})
    {
        WSUElement box = make(root, kind, {10, 460, 40, 40});
        WSUSize box_size = wsu_control_measure(box, {INFINITY, INFINITY});
        check(box_size.width == 20, "nor does %s keep room for a title it has not (%.1f)",
              kind == WSUElementCheckBox ? "a check box" : "a radio button", box_size.width);
        wsu_element_remove_from_parent(box);
    }
    wsu_control_set_title(toggle, "Wi-Fi");

    // An image beside the title widens a button; prominence changes its look.
    std::vector<uint8_t> square(16 * 16 * 4, 255);
    WSUImage image = wsu_image_create_pixels(square.data(), 16, 16, 64, WSUPixelFormatBGRA8Premultiplied, 1);
    wsu_control_set_size(button, WSUControlSizeRegular);
    wsu_control_set_title(button, "OK");
    const double text_only = wsu_control_measure(button, {INFINITY, INFINITY}).width;
    wsu_control_set_image(button, image);
    const double with_image = wsu_control_measure(button, {INFINITY, INFINITY}).width;
    check(with_image >= text_only + 16, "an image beside the title widens the button (%.1f to %.1f)", text_only, with_image);
    wsu_control_set_image(button, nullptr);
    wsu_release(image);
    co_await Delay{150};
    auto standard = co_await Render{button, 100};
    wsu_control_set_prominence(button, WSUControlProminenceProminent);
    co_await Delay{250};
    auto accent = co_await Render{button, 100};
    auto s1 = standard.at(6, 16), s2 = accent.at(6, 16);
    check(std::abs(s1.r - s2.r) + std::abs(s1.g - s2.g) + std::abs(s1.b - s2.b) > 60 && s2.b > s2.r,
          "a prominent button is drawn in the accent colour (%s, then %s)", describe(s1).c_str(), describe(s2).c_str());
    wsu_control_set_prominence(button, WSUControlProminenceBorderless);
    co_await Delay{250};
    auto borderless = co_await Render{button, 100};
    check(borderless.at(6, 16).a < 30, "a borderless button has no background until hovered (%s)",
          describe(borderless.at(6, 16)).c_str());
    wsu_control_set_prominence(button, WSUControlProminenceStandard);

    // The wrong kind of element is refused.
    wsu_control_set_items(button, items, 3);
    check(std::strstr(wsu_last_error_message(), "wsu_control_set_items") != nullptr, "items on a button are refused: %s",
          wsu_last_error_message());
    WSUElement plain = make(root, WSUElementContainer, {0, 0, 1, 1});
    wsu_control_set_title(plain, "x");
    check(std::strstr(wsu_last_error_message(), "kind 0") != nullptr, "a container is not a control: %s",
          wsu_last_error_message());

    // Presses: a control operates on its own presses; the bridge keeps the
    // press, hover and cancel state, and the element under it hears nothing.
    WSUElement holder = make(root, WSUElementContainer, {10, 220, 200, 100});
    static int holder_downs = 0, holder_ups = 0, holder_enters = 0, holder_cancels = 0;
    holder_downs = holder_ups = holder_enters = holder_cancels = 0;
    WSUInputCallbacks input{};
    input.pointer_down = [](void *, const WSUPointerEvent *) { holder_downs++; return true; };
    input.pointer_up = [](void *, const WSUPointerEvent *) { holder_ups++; return true; };
    input.pointer_entered = [](void *, const WSUPointerEvent *) { holder_enters++; };
    input.pointer_canceled = [](void *) { holder_cancels++; };
    wsu_element_set_input_callbacks(holder, &input);
    wsu_element_set_tracks_pointer(holder, true);
    Logger lh{"held"};
    WSUElement held = make(holder, WSUElementButton, {10, 10, 80, 32}, &lh);
    pointer(window, 1, {30, 240});
    check(holder_enters == 1, "hovering a control inside an element enters the element (%d)", holder_enters);
    pointer(window, 0, {30, 240});
    pointer(window, 1, {150, 300});
    pointer(window, 2, {150, 300});
    check(holder_downs == 0 && holder_ups == 0, "a press the control takes does not reach the element under it");
    pointer(window, 0, {150, 300});
    pointer(window, 2, {150, 300});
    check(holder_downs == 1 && holder_ups == 1, "the next press elsewhere is the bridge's again");
    pointer(window, 0, {30, 240}, WSUPointerButtonSecondary);
    pointer(window, 2, {30, 240}, WSUPointerButtonSecondary);
    check(holder_downs == 2, "only the primary button operates a control: a secondary press goes on (%d)", holder_downs);
    pointer(window, 0, {30, 240});
    wsu_element_set_hidden(held, true);
    pointer(window, 2, {30, 240});
    check(holder_ups == 2, "a press whose control was hidden is cancelled: its release reaches nothing (%d)", holder_ups);
    wsu_element_set_hidden(held, false);
    pointer(window, 0, {150, 300});
    pointer(window, 2, {150, 300});
    check(holder_downs == 3, "and the press after that is delivered (%d)", holder_downs);
    take();

    // A click focuses a field, and not a button.
    WSUElement field = make(holder, WSUElementTextField, {100, 50, 90, 32});
    pointer(window, 0, {30, 240});
    pointer(window, 2, {30, 240});
    check(wsu_window_focused_element(window) == nullptr, "clicking a button does not focus it");
    pointer(window, 0, {140, 285});
    pointer(window, 2, {140, 285});
    check(wsu_window_focused_element(window) == field, "clicking a field focuses it");
    check(wsu_element_focus(held), "a button takes focus when asked");

    // A focused control handles its keys before the element's key_down.
    HWND input_window = input_site(L"WSU bridge controls test");
    check(input_window != nullptr, "the window's input site is found");
    static int toggle_keys = 0;
    toggle_keys = 0;
    WSUInputCallbacks keys{};
    keys.key_down = [](void *, const WSUKeyEvent *) { toggle_keys++; return false; };
    wsu_element_set_input_callbacks(toggle, &keys);
    check(wsu_element_focus(toggle), "a toggle takes focus");
    co_await Delay{200};
    post_key(input_window, VK_SPACE);
    co_await Delay{300};
    std::string spaced = take();
    check(spaced == "toggle:value=1", "Space flips a focused toggle (%s)", spaced.c_str());
    check(toggle_keys == 0, "the toggle's own handling comes before key_down (%d)", toggle_keys);
    post_key(input_window, 'Q');
    co_await Delay{300};
    check(toggle_keys == 1, "a key the toggle leaves goes to key_down (%d)", toggle_keys);

    wsu_window_close(window);
    wsu_release(window);
    co_await Delay{100};
}

// MARK: Fields

Task scenario_fields()
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge fields test");
    wsu_window_set_content_size(window, {420, 300});
    WSUElement root = wsu_window_root(window);
    wsu_window_show(window, false);
    co_await Delay{400};

    Logger lf{"field"}, le{"editor"}, lsec{"secure"};
    WSUElement field = make(root, WSUElementTextField, {10, 10, 200, 32}, &lf);
    WSUElement editor = make(root, WSUElementTextEditor, {10, 60, 200, 120}, &le);
    WSUElement secure = make(root, WSUElementSecureField, {220, 10, 180, 32}, &lsec);

    // Through the interface: no callbacks.
    wsu_field_set_text(field, "a\xF0\x9F\x98\x80" "b");
    wsu_field_set_placeholder(field, "Name");
    wsu_field_set_selection(field, 1, 2);
    co_await Delay{100};
    int32_t location = -1, length = -1;
    wsu_field_selection(field, &location, &length);
    check(location == 1 && length == 2, "the selection is in UTF-16 units: an emoji is two (%d+%d)", location, length);
    check(read_text(field) == "a\xF0\x9F\x98\x80" "b", "the text reads back");
    wsu_field_set_selection(field, 3, 100);
    wsu_field_selection(field, &location, &length);
    check(location == 3 && length == 1, "a selection is clamped to the text (%d+%d)", location, length);
    wsu_field_set_text(field, "hello");
    wsu_field_set_selection(field, 5, 0);
    wsu_field_set_font(field, nullptr, {0.2f, 0.2f, 0.8f, 1});
    wsu_field_set_alignment(field, WSUTextAlignmentCenter);
    wsu_field_set_plain(field, true);
    wsu_field_set_plain(field, false);
    wsu_field_insert(field, " world");
    co_await Delay{150};
    check(read_text(field) == "hello world", "insert replaces the selection: \"%s\"", read_text(field).c_str());
    wsu_field_selection(field, &location, &length);
    check(location == 11 && length == 0, "and leaves the insertion point after it (%d+%d)", location, length);
    wsu_field_scroll_selection_to_visible(field);
    check(take().empty(), "changes made through the interface call no callbacks");

    // Drawing, over a red backdrop: background, placeholder, colour, alignment.
    WSUElement backdrop = make(root, WSUElementContainer, {10, 200, 200, 40});
    wsu_element_set_background(backdrop, red);
    WSUElement drawn = make(backdrop, WSUElementTextField, {0, 4, 200, 32});
    co_await Delay{150};
    auto framed = co_await Render{backdrop, 200};
    check(!close_to(framed.at(100, 20), 255, 0, 0), "a field draws its own background (%s)", describe(framed.at(100, 20)).c_str());
    wsu_field_set_plain(drawn, true);
    co_await Delay{150};
    auto bare = co_await Render{backdrop, 200};
    check(close_to(bare.at(100, 20), 255, 0, 0) && ink(bare, 0, 4, 200, 36) == 0, "a plain field draws none (%d)",
          ink(bare, 0, 4, 200, 36));
    wsu_field_set_placeholder(drawn, "Name");
    co_await Delay{150};
    auto placeholder = co_await Render{backdrop, 200};
    check(ink(placeholder, 0, 4, 200, 36) > 20, "the placeholder is drawn (%d)", ink(placeholder, 0, 4, 200, 36));
    wsu_field_set_placeholder(drawn, nullptr);
    WSUFontDescription description{};
    description.size = 20;
    description.weight = 700;
    WSUFont font = wsu_font_create(&description);
    wsu_field_set_font(drawn, font, {0, 0, 1, 1});
    wsu_release(font);
    wsu_field_set_text(drawn, "MM");
    co_await Delay{150};
    auto coloured = co_await Render{backdrop, 200};
    int blue_ink = 0;
    for (double y = 4; y < 36; y += 0.5)
        for (double x = 0; x < 60; x += 0.5)
            if (close_to(coloured.at(x, y), 0, 0, 255, 255, 40)) ++blue_ink;
    check(blue_ink > 20, "the text is drawn in the field's colour (%d)", blue_ink);
    check(ink(coloured, 100, 4, 200, 36) == 0, "leading: nothing in the right half (%d)", ink(coloured, 100, 4, 200, 36));
    wsu_field_set_alignment(drawn, WSUTextAlignmentTrailing);
    co_await Delay{150};
    auto trailing = co_await Render{backdrop, 200};
    check(ink(trailing, 0, 4, 100, 36) == 0 && ink(trailing, 100, 4, 200, 36) > 20, "trailing: the text moves right (%d, %d)",
          ink(trailing, 0, 4, 100, 36), ink(trailing, 100, 4, 200, 36));
    wsu_element_remove_from_parent(backdrop);

    // Scrolling an editor's selection into view moves its text.
    WSUElement tall = make(root, WSUElementTextEditor, {220, 200, 180, 60});
    std::string lines;
    for (int i = 1; i <= 20; ++i) lines += "line " + std::to_string(i) + "\n";
    wsu_field_set_text(tall, lines.c_str());
    co_await Delay{200};
    auto unscrolled = co_await Render{tall, 180};
    wsu_field_set_selection(tall, static_cast<int32_t>(lines.size()), 0);
    wsu_field_scroll_selection_to_visible(tall);
    co_await Delay{300};
    auto scrolled = co_await Render{tall, 180};
    check(differing(unscrolled, scrolled) > 50, "the editor shows its end (%d pixels changed)", differing(unscrolled, scrolled));
    wsu_element_remove_from_parent(tall);

    // Typing, through the window's own input window.
    HWND input_window = input_site(L"WSU bridge fields test");
    check(input_window != nullptr, "the window's input site is found");
    static int field_keys = 0;
    field_keys = 0;
    WSUInputCallbacks keys{};
    keys.key_down = [](void *, const WSUKeyEvent *) { field_keys++; return false; };
    wsu_element_set_input_callbacks(field, &keys);
    check(wsu_element_focus(field), "the field takes focus");
    co_await Delay{200};
    take();
    post_key(input_window, 'X');
    co_await Delay{300};
    std::string typed = take();
    check(typed == "field:editing,field:text=hello worldx,field:selection=12+0",
          "typing: editing, text, selection, in order (%s)", typed.c_str());
    check(field_keys == 0, "a typed key is the field's, not key_down's (%d)", field_keys);
    post_key(input_window, 'Y');
    co_await Delay{300};
    typed = take();
    check(typed == "field:text=hello worldxy,field:selection=13+0", "the edit stays open (%s)", typed.c_str());

    // Command keys go to `command` first; a consumed one goes no further.
    lf.consume_commands = true;
    post_key(input_window, VK_LEFT);
    co_await Delay{300};
    typed = take();
    check(typed == "field:command=37", "Left goes to command, which consumes it (%s)", typed.c_str());
    lf.consume_commands = false;
    post_key(input_window, VK_LEFT);
    co_await Delay{300};
    typed = take();
    check(typed == "field:command=37,field:selection=12+0", "unconsumed, the field moves its insertion point (%s)",
          typed.c_str());
    post_key(input_window, VK_ESCAPE);
    co_await Delay{300};
    check(take() == "field:command=27" && field_keys == 1, "Escape: command, then key_down (%d)", field_keys);

    // Enter commits: the edit ends, then activated.
    post_key(input_window, VK_RETURN);
    co_await Delay{300};
    typed = take();
    check(typed == "field:command=13,field:ended,field:activated", "Enter: command, ended, activated (%s)", typed.c_str());


    // Leaving the field ends an open edit.
    post_key(input_window, 'Q');
    co_await Delay{300};
    take();
    check(wsu_element_focus(editor), "the editor takes focus");
    co_await Delay{300};
    typed = take();
    check(typed == "field:ended", "losing focus ends the edit (%s)", typed.c_str());

    // An editor: Enter is a line break.
    post_key(input_window, 'A');
    co_await Delay{200};
    post_key(input_window, VK_RETURN);
    co_await Delay{200};
    post_key(input_window, 'B');
    co_await Delay{300};
    check(read_text(editor) == "a\nb", "an editor's line break reads as \\n: \"%s\"", read_text(editor).c_str());
    typed = take();
    check(typed.rfind("editor:editing,editor:text=a,editor:selection=1+0,editor:command=13,", 0) == 0,
          "an editor: editing, text, selection, then Enter's command (%s)", typed.c_str());
    const double one = wsu_field_content_height(field, 200);
    wsu_field_set_text(editor, "one\ntwo\nthree");
    const double three = wsu_field_content_height(editor, 200);
    check(one > 10 && three > one * 2.5 && three < one * 3.5, "content height grows by lines (%.1f, %.1f)", one, three);

    // Not editable: typing changes nothing.
    wsu_field_set_editable(editor, false);
    wsu_field_set_selection(editor, 0, 0);
    post_key(input_window, 'Z');
    co_await Delay{300};
    check(read_text(editor) == "one\ntwo\nthree", "a field that is not editable keeps its text");
    take();

    // A secure field.
    wsu_field_set_text(secure, "secret");
    check(read_text(secure) == "secret", "a secure field's text reads back");
    check(wsu_element_focus(secure), "the secure field takes focus");
    co_await Delay{300};
    take();
    post_key(input_window, 'K');
    co_await Delay{300};
    typed = take();
    check(typed == "secure:editing,secure:text=ksecret,secure:selection=1+0", "typing in a secure field (%s)", typed.c_str());
    WSUSize measured = wsu_control_measure(field, {200, INFINITY});
    check(measured.width == 200 && measured.height >= 28, "a field measures (%.1f x %.1f)", measured.width, measured.height);

    wsu_window_close(window);
    wsu_release(window);
    co_await Delay{100};
}

// MARK: Scroll elements

Task scenario_scroll()
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_content_size(window, {300, 300});
    WSUElement root = wsu_window_root(window);
    wsu_window_show(window, false);
    co_await Delay{400};

    struct ScrollLog
    {
        static void offset(void *, WSUPoint p) { g_events.push_back("offset=" + number(p.x) + "," + number(p.y)); }
        static void interaction(void *, bool on) { g_events.push_back(on ? "began" : "ended"); }
    };
    WSUElement scroll = make(root, WSUElementScroll, {20, 20, 100, 100});
    WSUScrollCallbacks callbacks{nullptr, ScrollLog::offset, ScrollLog::interaction};
    wsu_scroll_set_callbacks(scroll, &callbacks);
    WSUElement content = make(scroll, WSUElementContainer, {0, 0, 300, 400});
    WSUElement top = container({0, 0, 300, 150}, red);
    WSUElement bottom = container({0, 150, 300, 250}, blue);
    wsu_element_insert_child(content, top, -1);
    wsu_element_insert_child(content, bottom, -1);
    wsu_release(top);
    wsu_release(bottom);
    co_await Delay{200};

    // Offsets set through the interface: clamped, reported after the call.
    wsu_scroll_set_offset(scroll, {0, 150}, false);
    WSUPoint offset = wsu_scroll_offset(scroll);
    check(offset.x == 0 && offset.y == 150, "an offset set is the offset at once (%.0f, %.0f)", offset.x, offset.y);
    check(take().empty(), "offset_changed does not come inside the call");
    co_await Delay{150};
    check(take() == "offset=0,150", "it comes after, without interaction_changed");
    wsu_scroll_set_offset(scroll, {50, 1000}, false);
    offset = wsu_scroll_offset(scroll);
    check(offset.x == 0 && offset.y == 300, "the offset is limited to the content and the axes (%.0f, %.0f)", offset.x, offset.y);
    wsu_scroll_set_axes(scroll, true, true);
    wsu_scroll_set_offset(scroll, {50, 300}, false);
    check(wsu_scroll_offset(scroll).x == 50, "with both axes, x scrolls too");
    wsu_scroll_set_axes(scroll, false, true);
    check(wsu_scroll_offset(scroll).x == 0, "losing an axis limits the offset again");
    wsu_scroll_set_indicators_visible(scroll, false);
    check(std::strstr(wsu_last_error_message(), "wsu_scroll") == nullptr, "axes and indicators are set without error");
    wsu_scroll_set_offset(scroll, {0, 120}, false);
    wsu_scroll_set_offset(scroll, {0, 160}, false);
    co_await Delay{150};
    std::string reported = take();
    check(reported == "offset=0,160", "only the latest offset is reported once the calls return (%s)", reported.c_str());

    // Drawing follows the offset; the content is clipped to the viewport.
    auto pixels = co_await Render{root, 300};
    check(close_to(pixels.at(70, 30), 0, 0, 255), "the content shows scrolled: blue at the top (%s)", describe(pixels.at(70, 30)).c_str());
    check(!close_to(pixels.at(70, 130), 0, 0, 255), "and nothing below the viewport (%s)", describe(pixels.at(70, 130)).c_str());

    // Hit testing and coordinates follow the offset and stop at the viewport.
    static int hits = 0;
    hits = 0;
    WSUElement target = container({0, 160, 300, 40}, {0, 0, 0, 0});
    WSUInputCallbacks input{};
    input.pointer_down = [](void *, const WSUPointerEvent *) { hits++; return true; };
    wsu_element_set_input_callbacks(target, &input);
    wsu_element_insert_child(content, target, -1);
    wsu_release(target);
    WSUPoint at = wsu_element_convert_to_window(target, {0, 0});
    check(at.x == 20 && at.y == 20, "a point in the content converts with the offset (%.0f, %.0f)", at.x, at.y);
    pointer(window, 0, {40, 40});
    pointer(window, 2, {40, 40});
    check(hits == 1, "a press at the scrolled content reaches it");
    wsu_scroll_set_offset(scroll, {0, 0}, false);
    pointer(window, 0, {40, 190});
    pointer(window, 2, {40, 190});
    check(hits == 1, "content outside the viewport is not hit");
    co_await Delay{150};
    take();

    // The wheel: elements under the pointer first, then the scroll element.
    wheel(window, {60, 60}, -48);
    check(take() == "began,offset=0,48,ended", "a wheel scroll: began, offset, ended");
    check(wsu_scroll_offset(scroll).y == 48, "the wheel moved the offset");
    wsu_scroll_set_offset(scroll, {0, 0}, false);
    co_await Delay{150};
    take();
    static int parent_wheels = 0;
    parent_wheels = 0;
    WSUInputCallbacks root_input{};
    root_input.scrolled = [](void *, const WSUScrollEvent *) { parent_wheels++; return true; };
    wsu_element_set_input_callbacks(root, &root_input);
    wheel(window, {60, 60}, 48);
    check(take().empty() && parent_wheels == 1, "at its limit, the scroll element leaves the wheel to its parent (%d)",
          parent_wheels);
    WSUInputCallbacks inner{};
    inner.scrolled = [](void *, const WSUScrollEvent *) { return true; };
    wsu_element_set_input_callbacks(content, &inner);
    wheel(window, {60, 60}, -48);
    check(take().empty() && wsu_scroll_offset(scroll).y == 0, "content that handles the wheel keeps it");

    // Animated: the offset arrives in steps, reported as it moves.
    wsu_scroll_set_offset(scroll, {0, 200}, true);
    co_await Delay{1200};
    std::string animated = take();
    check(wsu_scroll_offset(scroll).y == 200, "an animated offset arrives (%.0f)", wsu_scroll_offset(scroll).y);
    check(animated.find("offset=0,200") != std::string::npos && animated.find("began") == std::string::npos,
          "it is reported, without interaction_changed (%s)", animated.c_str());

    // Content smaller than the viewport is drawn at the viewport's top left,
    // where the model (hit testing, coordinates) has it, as a scroll view's
    // document sits on a Mac. WinUI centres content of a fixed size in a
    // ScrollViewer that is larger: LAD's Parts list showed its one row in
    // the middle of the list.
    WSUElement roomy = make(root, WSUElementScroll, {150, 20, 100, 100});
    WSUElement shorter = make(roomy, WSUElementContainer, {0, 0, 60, 30});
    WSUElement band = container({0, 0, 60, 30}, red);
    wsu_element_insert_child(shorter, band, -1);
    wsu_release(band);
    co_await Delay{200};
    pixels = co_await Render{root, 300};
    check(close_to(pixels.at(170, 30), 255, 0, 0), "small content is at the viewport's top (%s)", describe(pixels.at(170, 30)).c_str());
    check(!close_to(pixels.at(170, 75), 255, 0, 0), "not in its middle (%s)", describe(pixels.at(170, 75)).c_str());
    check(!close_to(pixels.at(225, 30), 255, 0, 0), "and at its left (%s)", describe(pixels.at(225, 30)).c_str());

    wsu_window_close(window);
    wsu_release(window);
    co_await Delay{100};
}

// MARK: Version 3, V5: a cursor or a tooltip never stops a press

namespace {

using TestingHover = bool (*)(WSUWindow, int32_t *, char *, int32_t);

/// What the window's hover path shows: the cursor (-2 for none) and the
/// open tooltip's text, empty for none.
std::pair<int32_t, std::string> shown(WSUWindow window)
{
    static auto function = testing<TestingHover>("wsu_testing_hover");
    int32_t cursor = -3;
    char text[128] = {};
    if (function) function(window, &cursor, text, sizeof text);
    return {cursor, text};
}

int g_holder_presses = 0;

} // namespace

Task scenario_cursor_tooltip()
{
    if (!check(testing<TestingHover>("wsu_testing_hover") != nullptr, "the bridge exports its test-only hover entry"))
        co_return;
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge cursor and tooltip test");
    wsu_window_set_content_size(window, {320, 200});
    WSUElement root = wsu_window_root(window);
    wsu_window_show(window, false);
    co_await Delay{400};

    // Two buttons in an element that hears presses: a press a button does
    // not take reaches it. Over the first, an element with only a cursor;
    // over the second, one with only a tooltip.
    g_holder_presses = 0;
    WSUElement holder = make(root, WSUElementContainer, {0, 0, 320, 200});
    WSUInputCallbacks input{};
    input.pointer_down = [](void *, const WSUPointerEvent *) { g_holder_presses++; return true; };
    input.pointer_up = [](void *, const WSUPointerEvent *) { return true; };
    wsu_element_set_input_callbacks(holder, &input);
    Logger la{"a"}, lb{"b"};
    make(holder, WSUElementButton, {20, 20, 120, 40}, &la);
    make(holder, WSUElementButton, {20, 100, 120, 40}, &lb);
    WSUElement cursor_only = make(holder, WSUElementContainer, {10, 10, 140, 60});
    wsu_element_set_cursor(cursor_only, WSUCursorIBeam);
    WSUElement tooltip_only = make(holder, WSUElementContainer, {10, 90, 140, 60});
    wsu_element_set_tooltip(tooltip_only, "Only a tooltip");
    co_await Delay{200};
    take();

    // The test's pointer finds a stock control by XAML's own hit test, as a
    // real press does: through the element with only a cursor, the button.
    pointer(window, 1, {80, 40});
    check(shown(window).first == WSUCursorIBeam, "over the cursor-only element its cursor shows (%d)", shown(window).first);
    pointer(window, 0, {80, 40});
    pointer(window, 2, {80, 40});
    check(g_holder_presses == 0, "a press there is the button's, behind the cursor-only element (%d reached the holder)",
          g_holder_presses);
    pointer(window, 0, {250, 180});
    pointer(window, 2, {250, 180});
    check(g_holder_presses == 1, "a press beside the buttons reaches the holder (%d)", g_holder_presses);

    // Through the element with only a tooltip, the second button; its
    // tooltip opens after the hover time, and a press closes it.
    pointer(window, 1, {80, 120});
    check(shown(window).first == -2, "over the tooltip-only element no cursor of the shim's shows (%d)", shown(window).first);
    check(shown(window).second.empty(), "and its tooltip waits for the hover time");
    UINT hover = 400;
    SystemParametersInfoW(SPI_GETMOUSEHOVERTIME, 0, &hover, 0);
    co_await Delay{static_cast<int>(hover) + 400};
    check(shown(window).second == "Only a tooltip", "then it opens (%s)", shown(window).second.c_str());
    g_holder_presses = 0;
    pointer(window, 0, {80, 120});
    const bool closed_by_press = shown(window).second.empty();
    pointer(window, 2, {80, 120});
    check(g_holder_presses == 0, "a press there is the button's, behind the tooltip-only element (%d reached the holder)",
          g_holder_presses);
    check(closed_by_press, "the press closes the tooltip");
    pointer(window, 1, {82, 121});
    co_await Delay{static_cast<int>(hover) + 200};
    check(shown(window).second.empty(), "which stays closed while the pointer stays on it");
    pointer(window, 1, {250, 180});
    pointer(window, 1, {80, 120});
    co_await Delay{static_cast<int>(hover) + 400};
    check(shown(window).second == "Only a tooltip", "back on it from elsewhere, it opens again");
    pointer(window, 3, {});
    check(shown(window).second.empty(), "the pointer leaving the window closes it");
    check(take().empty(), "no control was operated by hovering");

    wsu_window_close(window);
    wsu_release(window);
    co_await Delay{100};
}

} // namespace bridge_tests
