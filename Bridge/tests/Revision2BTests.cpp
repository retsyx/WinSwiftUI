// Revision2BTests.cpp: version 2 of the header for controls, fields, text,
// menus, alerts, accessibility and rendering (work package 3.16B).
//
// As everywhere in the bridge's tests: windows are the test's own, shown
// without activation; controls are operated through `wsu_testing_control`
// (their UI Automation patterns), presses through `wsu_testing_pointer`,
// keys are messages posted to the test window's own input window (with
// this thread's keyboard state saying which modifiers are held, put back
// after), and UI Automation searches start at the test's own windows. The
// clipboard is saved and put back (ClipboardTests.cpp).
#include "TestSupport.h"

namespace bridge_tests {

namespace {

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingControl = WSUStatus (*)(WSUElement, int32_t, double);
using TestingScrollBars = int32_t (*)(WSUElement);
using TestingFieldOffset = WSUStatus (*)(WSUElement, WSUPoint *);
using TestingMenu = WSUStatus (*)(WSUMenu, int32_t, uint64_t);
using TestingMenuItem = int32_t (*)(WSUMenu, int32_t, char *, int32_t);
using TestingAlert = int32_t (*)(WSUAlertSession, int32_t, uint32_t, uint32_t, char *, int32_t);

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

/// Control callbacks logging "name:event".
WSUControlCallbacks logging(const char *name)
{
    WSUControlCallbacks c{};
    c.context = const_cast<char *>(name);
    c.activated = [](void *x) { g_events.push_back(std::string(static_cast<const char *>(x)) + ":activated"); };
    c.value_changed = [](void *x, double v) {
        g_events.push_back(std::string(static_cast<const char *>(x)) + ":value=" + number(v));
    };
    return c;
}

WSUElement make(WSUElement parent, WSUElementKind kind, WSURect frame, const char *name = nullptr)
{
    WSUElement element = wsu_element_create(kind);
    wsu_element_set_frame(element, frame);
    if (name)
    {
        WSUControlCallbacks callbacks = logging(name);
        wsu_control_set_callbacks(element, &callbacks);
    }
    wsu_element_insert_child(parent, element, -1);
    wsu_release(element);
    return element;
}

WSUWindow own_window(const char *title, WSUSize size)
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, title);
    wsu_window_set_content_size(window, size);
    wsu_window_set_frame(window, {80, 80, wsu_window_frame(window).width, wsu_window_frame(window).height});
    wsu_window_show(window, false);
    return window;
}

HWND input_site(const wchar_t *title)
{
    return own_input_site(find_own_window(nullptr, title));
}

/// Posts a key to this process's own input window: not system input. The
/// modifiers are this thread's keyboard state while it is handled, put back
/// after.
Task post_key(HWND input, UINT key, uint32_t modifiers = 0)
{
    BYTE saved[256] = {};
    GetKeyboardState(saved);
    if (modifiers)
    {
        BYTE state[256];
        std::memcpy(state, saved, sizeof state);
        if (modifiers & WSUModifierControl) state[VK_CONTROL] = state[VK_LCONTROL] = 0x80;
        if (modifiers & WSUModifierShift) state[VK_SHIFT] = state[VK_LSHIFT] = 0x80;
        SetKeyboardState(state);
    }
    const LPARAM scan = static_cast<LPARAM>(MapVirtualKeyW(key, MAPVK_VK_TO_VSC)) << 16;
    post_to_own(input, WM_KEYDOWN, key, scan | 1);
    post_to_own(input, WM_KEYUP, key, scan | 0xC0000001);
    co_await Delay{300};
    if (modifiers) SetKeyboardState(saved);
}

Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 50) co_await Delay{50};
}

/// An image's pixels, BGRA8 premultiplied.
Pixels image_pixels(WSUImage image)
{
    Pixels result;
    if (!image) return result;
    wsu_image_read_pixels(
        image,
        [](void *c, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride) {
            auto r = static_cast<Pixels *>(c);
            r->ok = true;
            r->width = width;
            r->height = height;
            r->stride = stride;
            r->data.assign(pixels, pixels + static_cast<size_t>(stride) * height);
        },
        &result);
    const WSUSize size = wsu_image_size(image);
    result.scale = size.width > 0 ? result.width / size.width : 1;
    dump(result);
    return result;
}

std::string text_of(WSURect r)
{
    char buffer[96];
    std::snprintf(buffer, sizeof buffer, "(%.2f, %.2f, %.2f, %.2f)", r.x, r.y, r.width, r.height);
    return buffer;
}

std::string text_of(WSUInsets i)
{
    char buffer[96];
    std::snprintf(buffer, sizeof buffer, "(top %.2f, leading %.2f, bottom %.2f, trailing %.2f)", i.top, i.leading, i.bottom,
                  i.trailing);
    return buffer;
}

bool same(WSUInsets a, WSUInsets b, double tolerance = 1e-6)
{
    return std::abs(a.top - b.top) <= tolerance && std::abs(a.leading - b.leading) <= tolerance &&
           std::abs(a.bottom - b.bottom) <= tolerance && std::abs(a.trailing - b.trailing) <= tolerance;
}

WSUTextRun run_of(std::string const &text, WSUFont font, WSUColor color = black)
{
    WSUTextRun run{};
    run.length = text.size();
    run.font = font;
    run.color = color;
    return run;
}

WSUFont font_of(double size)
{
    WSUFontDescription description{};
    description.size = size;
    description.weight = 400;
    return wsu_font_create(&description);
}

} // namespace

// MARK: Controls (B7)

Task scenario_controls_v2()
{
    const wchar_t *title = L"WSU bridge controls 2 test";
    WSUWindow window = own_window("WSU bridge controls 2 test", {460, 420});
    WSUElement root = wsu_window_root(window);
    co_await Delay{400};
    HWND input = input_site(title);
    check(input != nullptr, "the window's input site is found");

    // A radio button only turns on, and groups nothing.
    WSUElement radio = make(root, WSUElementRadioButton, {10, 10, 140, 32}, "radio");
    WSUElement other = make(root, WSUElementRadioButton, {10, 50, 140, 32}, "other");
    check(radio && wsu_element_kind(radio) == WSUElementRadioButton, "a radio button is created and reports its kind");
    wsu_control_set_title(radio, "Large");
    wsu_control_set_title(other, "Small");
    wsu_control_set_value(other, 1);
    check(take().empty(), "values set through the interface call nothing");
    check(operate(radio, 0) == 0 && take() == "radio:value=1", "the user turns a radio button on");
    check(wsu_control_value(other) == 1, "turning one on turns no other off: grouping is the shim's");
    check(operate(radio, 0) == 0 && take().empty() && wsu_control_value(radio) == 1, "a second press leaves it on, reporting nothing");
    wsu_control_set_value(radio, 0);
    check(wsu_control_value(radio) == 0 && take().empty(), "a call turns it off");
    check(wsu_element_focus(radio), "a radio button takes focus");
    co_await Delay{150};
    co_await post_key(input, VK_SPACE);
    std::string events = take();
    check(events == "radio:value=1", "Space turns a focused radio button on (%s)", events.c_str());
    const WSUSize radio_size = wsu_control_measure(radio, {INFINITY, INFINITY});
    check(radio_size.width > 30 && radio_size.height > 10, "a radio button measures (%.1f x %.1f)", radio_size.width,
          radio_size.height);

    // A toggle button flips, reporting value_changed, never activated.
    WSUElement toggle = make(root, WSUElementToggleButton, {160, 10, 120, 32}, "toggle");
    wsu_control_set_title(toggle, "Bold");
    check(operate(toggle, 0) == 0 && take() == "toggle:value=1", "pressing a toggle button turns it on");
    check(operate(toggle, 0) == 0 && take() == "toggle:value=0", "and off again");
    check(wsu_element_focus(toggle), "a toggle button takes focus");
    co_await Delay{150};
    co_await post_key(input, VK_SPACE);
    co_await post_key(input, VK_RETURN);
    events = take();
    check(events == "toggle:value=1,toggle:value=0", "Space and Enter flip a focused toggle button (%s)", events.c_str());
    const WSUSize toggle_size = wsu_control_measure(toggle, {INFINITY, INFINITY});
    check(toggle_size.width > 30 && toggle_size.height > 20, "a toggle button measures as a button (%.1f x %.1f)",
          toggle_size.width, toggle_size.height);
    wsu_control_set_value(toggle, 1);
    co_await Delay{200};
    auto pressed = co_await Render{toggle, 120};
    wsu_control_set_value(toggle, 0);
    co_await Delay{200};
    auto released = co_await Render{toggle, 120};
    auto a = pressed.at(6, 16), b = released.at(6, 16);
    check(std::abs(a.r - b.r) + std::abs(a.g - b.g) + std::abs(a.b - b.b) > 60, "a toggle button that is on looks pressed (%s, %s)",
          describe(a).c_str(), describe(b).c_str());

    // A check box's mixed state: set by calls only; a click turns it on.
    WSUElement box = make(root, WSUElementCheckBox, {10, 90, 160, 32}, "check");
    wsu_control_set_title(box, "Select all");
    wsu_control_set_value(box, -1);
    check(wsu_control_value(box) == -1 && take().empty(), "a mixed value is kept as set (%g)", wsu_control_value(box));
    co_await Delay{150};
    auto mixed = co_await Render{box, 160};
    wsu_control_set_value(box, 0);
    co_await Delay{150};
    auto off = co_await Render{box, 160};
    int differing = 0;
    for (double y = 0; y < 32; y += 1)
        for (double x = 0; x < 30; x += 1)
            if (std::abs(mixed.at(x, y).b - off.at(x, y).b) > 40) ++differing;
    check(differing > 10, "a mixed check box is drawn differently from an unchecked one (%d)", differing);
    wsu_control_set_value(box, -1);
    check(operate(box, 0) == 0 && take() == "check:value=1" && wsu_control_value(box) == 1,
          "the user's click on a mixed check box turns it on (%g)", wsu_control_value(box));
    check(operate(box, 0) == 0 && take() == "check:value=0", "the next one turns it off");

    // Items a user cannot choose.
    WSUElement picker = make(root, WSUElementPicker, {200, 90, 150, 32}, "picker");
    const char *four[] = {"a", "b", "c", "d"};
    wsu_control_set_items(picker, four, 4);
    const bool enabled[] = {true, false, false, true};
    wsu_control_set_items_enabled(picker, enabled, 4);
    check(take().empty(), "disabling items calls nothing");
    operate(picker, 1, 1);
    check(take().empty() && wsu_control_value(picker) == 0, "a user's choice of a disabled item is undone (%g)",
          wsu_control_value(picker));
    operate(picker, 4, 2);
    check(take().empty() && wsu_control_value(picker) == 0, "nor can assistive technology (%g)", wsu_control_value(picker));
    check(wsu_element_focus(picker), "the picker takes focus");
    co_await Delay{150};
    co_await post_key(input, VK_DOWN);
    events = take();
    check(events == "picker:value=3", "the arrow passes the disabled items by (%s)", events.c_str());
    co_await post_key(input, VK_DOWN);
    co_await post_key(input, VK_UP);
    events = take();
    check(events == "picker:value=0", "past the last, nothing; back up, the first (%s)", events.c_str());
    wsu_control_set_value(picker, 2);
    check(wsu_control_value(picker) == 2 && take().empty(), "a call may select a disabled item");
    const char *two[] = {"x", "y"};
    wsu_control_set_items(picker, two, 2);
    operate(picker, 1, 0);
    check(take() == "picker:value=0", "new items are all enabled");
    // One flag, for the first item: the second has none, so is enabled.
    wsu_control_set_items_enabled(picker, enabled, 1);
    operate(picker, 1, 1);
    check(take() == "picker:value=1", "fewer flags than items leave the rest enabled");

    WSUElement segmented = make(root, WSUElementSegmented, {10, 130, 300, 40}, "segmented");
    const char *three[] = {"One", "Two", "Three"};
    wsu_control_set_items(segmented, three, 3);
    const bool last_off[] = {true, true, false};
    wsu_control_set_items_enabled(segmented, last_off, 3);
    co_await Delay{200};
    operate(segmented, 4, 2);
    check(take().empty() && wsu_control_value(segmented) == 0, "a disabled segment cannot be chosen (%g)",
          wsu_control_value(segmented));
    check(operate(segmented, 4, 1) == 0 && take() == "segmented:value=1", "an enabled one can");
    operate(segmented, 1, 2);
    check(take().empty() && wsu_control_value(segmented) == 1, "a choice of the disabled one is undone (%g)",
          wsu_control_value(segmented));
    wsu_control_set_items_enabled(root, last_off, 3);
    check(std::strstr(wsu_last_error_message(), "wsu_control_set_items_enabled") != nullptr,
          "only pickers and segmented controls have items: %s", wsu_last_error_message());

    // Content insets, from the template, as measurement is: independent of
    // where the control is.
    WSUElement button = make(root, WSUElementButton, {10, 180, 100, 32});
    wsu_control_set_title(button, "OK");
    const WSUInsets button_insets = wsu_control_content_insets(button);
    log("  button insets %s\n", text_of(button_insets).c_str());
    check(button_insets.leading > 4 && button_insets.trailing > 4 && button_insets.top > 2 && button_insets.bottom > 2 &&
              std::abs(button_insets.leading - button_insets.trailing) < 0.5,
          "a button's label has padding around it %s", text_of(button_insets).c_str());
    const WSUInsets box_insets = wsu_control_content_insets(box);
    log("  check box insets %s\n", text_of(box_insets).c_str());
    check(box_insets.leading >= 20 && box_insets.leading > box_insets.trailing,
          "a check box's label comes after its box %s", text_of(box_insets).c_str());
    const WSUInsets radio_insets = wsu_control_content_insets(radio);
    log("  radio button insets %s\n", text_of(radio_insets).c_str());
    check(radio_insets.leading >= 20, "a radio button's label comes after its circle %s", text_of(radio_insets).c_str());
    wsu_control_set_items(picker, four, 4);
    const WSUInsets picker_insets = wsu_control_content_insets(picker);
    log("  picker insets %s\n", text_of(picker_insets).c_str());
    check(picker_insets.trailing > picker_insets.leading + 10, "a picker's glyph is in its trailing inset %s",
          text_of(picker_insets).c_str());
    WSUElement switch_control = make(root, WSUElementToggle, {200, 180, 200, 32});
    wsu_control_set_title(switch_control, "Wi-Fi");
    const WSUInsets switch_insets = wsu_control_content_insets(switch_control);
    log("  toggle insets %s\n", text_of(switch_insets).c_str());
    check(switch_insets.leading > 30, "a toggle's title comes after its switch %s", text_of(switch_insets).c_str());
    const WSUInsets segment_insets = wsu_control_content_insets(segmented);
    log("  segmented insets %s\n", text_of(segment_insets).c_str());
    check(segment_insets.top > 0 && segment_insets.bottom >= 0, "a segmented control's titles are inside it %s",
          text_of(segment_insets).c_str());
    WSUElement slider = make(root, WSUElementSlider, {10, 220, 200, 32});
    WSUElement stepper = make(root, WSUElementStepper, {220, 220, 20, 32});
    check(same(wsu_control_content_insets(slider), {}) && same(wsu_control_content_insets(stepper), {}),
          "a slider and a stepper have no label: zero insets");
    WSUElement detached = wsu_element_create(WSUElementButton);
    wsu_element_set_frame(detached, {0, 0, 100, 32});
    wsu_control_set_title(detached, "OK");
    check(same(wsu_control_content_insets(detached), button_insets, 0.01),
          "a button in no window has the same insets as one in a window %s", text_of(wsu_control_content_insets(detached)).c_str());
    wsu_release(detached);
    WSUElement field = make(root, WSUElementTextField, {10, 260, 200, 32});
    const WSUInsets field_insets = wsu_control_content_insets(field);
    log("  field insets %s\n", text_of(field_insets).c_str());
    check(field_insets.leading > 2 && field_insets.top > 2, "a field's text has the template's padding %s",
          text_of(field_insets).c_str());
    const WSUInsets wanted{8, 5, 8, 5};
    wsu_field_set_text_insets(field, &wanted);
    check(same(wsu_control_content_insets(field), wanted), "its text insets, when set, are its content insets %s",
          text_of(wsu_control_content_insets(field)).c_str());
    wsu_field_set_text_insets(field, nullptr);
    check(same(wsu_control_content_insets(field), field_insets, 0.01), "unset, the template's again %s",
          text_of(wsu_control_content_insets(field)).c_str());

    // Scroll indicators per axis.
    static auto scroll_bars = testing<TestingScrollBars>("wsu_testing_scroll_bars");
    WSUElement scroll = make(root, WSUElementScroll, {260, 260, 100, 100});
    WSUElement content = make(scroll, WSUElementContainer, {0, 0, 300, 300});
    (void)content;
    wsu_scroll_set_axes(scroll, true, true);
    check(scroll_bars(scroll) == 3, "both indicators are shown by default (%d)", scroll_bars(scroll));
    wsu_scroll_set_indicators(scroll, false, true);
    check(scroll_bars(scroll) == 2, "the horizontal one hidden (%d)", scroll_bars(scroll));
    wsu_scroll_set_indicators(scroll, true, false);
    check(scroll_bars(scroll) == 1, "the vertical one hidden (%d)", scroll_bars(scroll));
    wsu_scroll_set_offset(scroll, {0, 50}, false);
    check(wsu_scroll_offset(scroll).y == 50, "a hidden indicator does not stop scrolling");
    wsu_scroll_set_indicators_visible(scroll, true);
    check(scroll_bars(scroll) == 3, "both at once (%d)", scroll_bars(scroll));

    wsu_window_close(window);
    wsu_release(window);
    take();
    co_await Delay{100};
}

// MARK: Fields (B8)

Task scenario_fields_v2()
{
    const wchar_t *title = L"WSU bridge fields 2 test";
    WSUWindow window = own_window("WSU bridge fields 2 test", {440, 400});
    WSUElement root = wsu_window_root(window);
    co_await Delay{400};
    static auto scroll_bars = testing<TestingScrollBars>("wsu_testing_scroll_bars");
    static auto field_offset = testing<TestingFieldOffset>("wsu_testing_field_offset");

    // Wrapping and an editor's own scroll bars.
    WSUElement editor = make(root, WSUElementTextEditor, {10, 10, 200, 120});
    check((scroll_bars(editor) & 4) != 0 && (scroll_bars(editor) & 2) != 0 && (scroll_bars(editor) & 1) == 0,
          "an editor wraps, with a vertical scroll bar and no horizontal one, by default (%d)", scroll_bars(editor));
    std::string long_line(60, 'x');
    wsu_field_set_text(editor, long_line.c_str());
    const double wrapped = wsu_field_content_height(editor, 100);
    wsu_field_set_wraps(editor, false);
    const double unwrapped = wsu_field_content_height(editor, 100);
    check((scroll_bars(editor) & 4) == 0, "wrapping turns off (%d)", scroll_bars(editor));
    check(wrapped > unwrapped * 2 && unwrapped > 10, "without wrapping the text is one line high (%.1f, wrapped %.1f)",
          unwrapped, wrapped);
    wsu_field_set_scrollers(editor, true, false);
    check(scroll_bars(editor) == 1, "a horizontal scroll bar, no vertical one (%d)", scroll_bars(editor));
    wsu_field_set_scrollers(editor, false, true);
    wsu_field_set_wraps(editor, true);
    check(scroll_bars(editor) == 6, "back to the default (%d)", scroll_bars(editor));
    WSUElement field = make(root, WSUElementTextField, {220, 10, 200, 32});
    wsu_field_set_wraps(field, false);
    check(std::strstr(wsu_last_error_message(), "wsu_field_set_wraps") == nullptr, "a single-line field ignores wrapping");

    // Line rectangles, in the text's own coordinates.
    wsu_field_set_text(editor, "abcdefghij\nxy\n");
    co_await Delay{200};
    const WSURect first = wsu_field_line_rect(editor, 3);
    const WSURect second = wsu_field_line_rect(editor, 12);
    const WSURect line_break = wsu_field_line_rect(editor, 10);
    const WSURect end = wsu_field_line_rect(editor, 14);
    log("  editor lines: %s %s, break %s, end %s\n", text_of(first).c_str(), text_of(second).c_str(),
        text_of(line_break).c_str(), text_of(end).c_str());
    check(std::abs(first.x) < 0.5 && first.y == 0 && first.width > 40 && first.height > 10,
          "the first line is at the top left of the text %s", text_of(first).c_str());
    check(std::abs(second.y - first.height) < 0.5 && second.width < first.width && second.width > 5,
          "the second line is below it, as wide as its text %s", text_of(second).c_str());
    check(line_break.y == first.y, "a line break is on the line it ends %s", text_of(line_break).c_str());
    check(std::abs(end.y - 2 * first.height) < 1 && end.width == 0, "the end after a final break is on an empty last line %s",
          text_of(end).c_str());
    std::string words;
    for (int i = 0; i < 12; ++i) words += "word ";
    wsu_field_set_text(editor, words.c_str());
    co_await Delay{150};
    const WSURect late = wsu_field_line_rect(editor, 55);
    check(late.y > 10, "wrapped text puts a late character on a later line %s", text_of(late).c_str());
    wsu_field_set_wraps(editor, false);
    co_await Delay{150};
    check(wsu_field_line_rect(editor, 55).y == 0, "without wrapping, on the first %s",
          text_of(wsu_field_line_rect(editor, 55)).c_str());
    wsu_field_set_wraps(editor, true);
    wsu_field_set_text(field, "abc");
    wsu_field_set_alignment(field, WSUTextAlignmentCenter);
    co_await Delay{150};
    const WSURect centred = wsu_field_line_rect(field, 1);
    log("  centred field line %s\n", text_of(centred).c_str());
    check(centred.y == 0 && centred.x > 40 && centred.width > 5, "a centred field's line sits in the middle %s",
          text_of(centred).c_str());
    WSUElement secure = make(root, WSUElementSecureField, {220, 50, 200, 32});
    wsu_field_set_text(secure, "secret");
    const WSURect masked = wsu_field_line_rect(secure, 2);
    check(masked.x == 0 && masked.y == 0 && masked.width > 20 && masked.height > 10, "a secure field's one line %s",
          text_of(masked).c_str());

    // A range scrolled into view: the least scrolling that shows it.
    WSUElement tall = make(root, WSUElementTextEditor, {10, 150, 200, 70});
    std::string lines;
    for (int i = 1; i <= 30; ++i) lines += "line " + std::to_string(i) + "\n";
    wsu_field_set_text(tall, lines.c_str());
    co_await Delay{300};
    WSUPoint offset{-1, -1};
    field_offset(tall, &offset);
    check(offset.y == 0, "an editor starts at the top (%.1f)", offset.y);
    const int32_t line20 = static_cast<int32_t>(lines.find("line 20"));
    wsu_field_scroll_range_to_visible(tall, line20, 7);
    co_await Delay{300};
    field_offset(tall, &offset);
    const WSURect target = wsu_field_line_rect(tall, line20);
    log("  scrolled to %.1f; line 20 at %s\n", offset.y, text_of(target).c_str());
    check(offset.y > 0 && target.y >= offset.y - 1 && target.y + target.height <= offset.y + 70,
          "the range is scrolled into view (%.1f)", offset.y);
    const double scrolled = offset.y;
    wsu_field_scroll_range_to_visible(tall, line20 + 2, 2);
    co_await Delay{200};
    field_offset(tall, &offset);
    check(std::abs(offset.y - scrolled) < 0.5, "a range already in view scrolls nothing (%.1f)", offset.y);
    wsu_field_scroll_range_to_visible(tall, 0, 0);
    co_await Delay{300};
    field_offset(tall, &offset);
    check(offset.y == 0, "and back to the start (%.1f)", offset.y);
    wsu_field_scroll_range_to_visible(field, 0, 2);
    check(std::strstr(wsu_last_error_message(), "wsu_field_scroll_range_to_visible") == nullptr, "a field does nothing");

    // A secure field's insert replaces its selection (note 91); a boundary
    // inside a surrogate pair moves to the pair's start (note 88).
    wsu_field_set_selection(secure, 1, 3);
    wsu_field_insert(secure, "XY");
    std::string read;
    wsu_field_read_text(secure, [](void *c, const char *t) { *static_cast<std::string *>(c) = t; }, &read);
    int32_t location = -1, length = -1;
    wsu_field_selection(secure, &location, &length);
    check(read == "sXYet" && location == 3 && length == 0, "a secure field's insert replaces its selection (%s, %d+%d)",
          read.c_str(), location, length);
    wsu_field_set_text(secure, "a\xF0\x9F\x98\x80" "b");
    wsu_field_set_selection(secure, 2, 0);
    wsu_field_selection(secure, &location, &length);
    check(location == 1 && length == 0, "a secure field's selection never splits a pair (%d+%d)", location, length);

    wsu_window_close(window);
    wsu_release(window);
    (void)title;
    co_await Delay{100};
}

// MARK: Text (B8, B9)

Task scenario_text_v2()
{
    WSUFont font = font_of(20);
    const std::string text = "ab\xF0\x9F\x98\x80" "d\nxyz";
    WSUTextRun runs[] = {run_of(text, font)};
    WSUTextLayoutOptions options{};
    options.alignment = WSUTextAlignmentCenter;
    options.line_spacing = 4;
    options.minimum_scale_factor = 1;
    const WSUSize proposed{300, INFINITY};
    WSURect r3{}, r6{}, r_end{};
    check(wsu_text_line_rect(text.c_str(), runs, 1, &options, proposed, 3, &r3) == 0, "a line's rectangle is found");
    wsu_text_line_rect(text.c_str(), runs, 1, &options, proposed, 6, &r6);
    wsu_text_line_rect(text.c_str(), runs, 1, &options, proposed, 99, &r_end);
    log("  lines %s %s, end %s\n", text_of(r3).c_str(), text_of(r6).c_str(), text_of(r_end).c_str());
    check(r3.y == 0 && r3.height > 15 && r3.width > 30 && std::abs(2 * r3.x + r3.width - 300) < 0.01,
          "inside a surrogate pair: the first line, centred in the proposed width %s", text_of(r3).c_str());
    check(std::abs(r6.y - (r3.height + 4)) < 0.01 && std::abs(r6.height - r3.height) < 0.01 &&
              std::abs(2 * r6.x + r6.width - 300) < 0.01,
          "the second line is a line and the spacing below %s", text_of(r6).c_str());
    check(r_end.y == r6.y, "past the end: the last line %s", text_of(r_end).c_str());
    const WSUSize measured = wsu_text_measure(text.c_str(), runs, 1, &options, proposed);
    check(std::abs(r6.y + r6.height - measured.height) < 0.5, "the last line ends where the text measures (%.2f, %.2f)",
          r6.y + r6.height, measured.height);
    WSUTextLayoutOptions limited = options;
    limited.line_limit = 1;
    WSURect cut{};
    wsu_text_line_rect(text.c_str(), runs, 1, &limited, proposed, 6, &cut);
    check(cut.y == 0, "past the line limit: the last line kept %s", text_of(cut).c_str());
    const std::string ending = "abc\n";
    WSUTextRun ending_runs[] = {run_of(ending, font)};
    WSURect after{};
    wsu_text_line_rect(ending.c_str(), ending_runs, 1, &options, proposed, 4, &after);
    check(std::abs(after.y - (r3.height + 4)) < 0.01 && after.width == 0 && after.x == 150,
          "after a final line break, an empty last line %s", text_of(after).c_str());
    WSURect wide{}, narrow{};
    wsu_text_line_rect(text.c_str(), runs, 1, &options, {INFINITY, INFINITY}, 0, &wide);
    wsu_text_line_rect(text.c_str(), runs, 1, &options, {INFINITY, INFINITY}, 6, &narrow);
    check(wide.x == 0 && std::abs(2 * narrow.x + narrow.width - wide.width) < 0.01,
          "unconstrained, the text is as wide as its widest line %s %s", text_of(wide).c_str(), text_of(narrow).c_str());
    WSURect none{1, 1, 1, 1};
    check(wsu_text_line_rect("", nullptr, 0, &options, proposed, 0, &none) == 0 && none.width == 0 && none.height == 0,
          "no text: a zero rectangle");

    // Clipping truncation measures as tail truncation, and is cut at the
    // frame's edge with no ellipsis.
    WSUFont body_font = font_of(14);
    const std::string clipped = "Clipped text that is much too long";
    WSUTextRun clipped_runs[] = {run_of(clipped, body_font)};
    WSUTextLayoutOptions tail{};
    tail.line_limit = 1;
    tail.minimum_scale_factor = 1;
    WSUTextLayoutOptions clip = tail;
    clip.truncation = WSUTruncationClip;
    const WSUSize tail_size = wsu_text_measure(clipped.c_str(), clipped_runs, 1, &tail, {80, 30});
    const WSUSize clip_size = wsu_text_measure(clipped.c_str(), clipped_runs, 1, &clip, {80, 30});
    check(tail_size.width == clip_size.width && tail_size.height == clip_size.height,
          "clipping measures as tail truncation (%.2f x %.2f)", clip_size.width, clip_size.height);
    auto text_element = [&](WSURect frame, WSUTextLayoutOptions const &o) {
        WSUElement element = wsu_element_create(WSUElementText);
        wsu_element_set_frame(element, frame);
        wsu_text_set(element, clipped.c_str(), clipped_runs, 1, &o);
        return element;
    };
    // A: the text clipped by its own frame. B: the whole text, in a frame
    // that fits it, cut by its parent's clip at the same width.
    WSUElement holder_a = container({0, 0, 80, 30}, white);
    WSUElement a = text_element({0, 0, 80, 30}, clip);
    wsu_element_insert_child(holder_a, a, -1);
    WSUElement holder_b = container({0, 40, 80, 30}, white);
    WSUPath cut_path = rect_path({0, 0, 80, 30});
    wsu_element_set_clip(holder_b, cut_path);
    WSUElement b = text_element({0, 0, 400, 30}, tail);
    wsu_element_insert_child(holder_b, b, -1);
    WSUElement holder_c = container({0, 80, 80, 30}, white);
    WSUElement c = text_element({0, 0, 80, 30}, tail);
    wsu_element_insert_child(holder_c, c, -1);
    stage_add(holder_a);
    stage_add(holder_b);
    stage_add(holder_c);
    co_await Delay{200};
    Pixels pa = co_await Render{holder_a, 80};
    Pixels pb = co_await Render{holder_b, 80};
    Pixels pc = co_await Render{holder_c, 80};
    int clip_vs_cut = 0, clip_vs_tail = 0;
    for (int y = 0; y < pa.height; ++y)
        for (int x = 0; x < pa.width; ++x)
        {
            auto p = pa.at_pixel(x, y), q = pb.at_pixel(x, y), r = pc.at_pixel(x, y);
            if (std::abs(p.r - q.r) > 60) ++clip_vs_cut;
            if (std::abs(p.r - r.r) > 60) ++clip_vs_tail;
        }
    check(clip_vs_cut < 20 && clip_vs_tail > clip_vs_cut + 20,
          "clipped text is the whole text cut at the frame (%d pixels apart), not an ellipsis (%d)", clip_vs_cut, clip_vs_tail);
    // A canvas draws clipped text the same way.
    WSUElement canvas = wsu_element_create(WSUElementCanvas);
    wsu_element_set_frame(canvas, {0, 0, 80, 30});
    WSUPath backdrop = rect_path({0, 0, 80, 30});
    WSUPaint paper = solid(white);
    wsu_canvas_begin(canvas, {80, 30});
    wsu_canvas_fill(canvas, backdrop, &paper, false);
    wsu_canvas_draw_text(canvas, clipped.c_str(), clipped_runs, 1, &clip, {0, 0, 80, 30});
    wsu_canvas_end(canvas);
    stage_add(canvas);
    co_await Delay{150};
    Pixels pd = co_await Render{canvas, 80};
    int canvas_vs_clip = 0;
    for (int y = 0; y < pa.height; ++y)
        for (int x = 0; x < pa.width; ++x)
            if (std::abs(pa.at_pixel(x, y).r - pd.at_pixel(x, y).r) > 60) ++canvas_vs_clip;
    check(canvas_vs_clip < 30, "a canvas clips text as a text element does (%d pixels apart)", canvas_vs_clip);
    stage_clear(holder_a);
    stage_clear(holder_b);
    stage_clear(holder_c);
    stage_clear(canvas);
    wsu_release(cut_path);
    wsu_release(backdrop);
    wsu_release(a);
    wsu_release(b);
    wsu_release(c);
    wsu_release(font);
    wsu_release(body_font);
}

// MARK: Drawing: miter limits and angular gradients (notes 108 and 109)

namespace {

/// How far above the apex of a sharp join (its half-angle's sine is 1/4, so
/// Core Graphics's miter ratio is 4) the stroke reaches, in points, drawn
/// with a line width of 8 and `limit`; and the same for a shape element.
double miter_reach(Pixels const &p, double apex_x, double apex_y)
{
    // The topmost inked pixel in the apex's column.
    double top = apex_y;
    for (double y = apex_y; y > 0; y -= 0.125)
        if (p.at(apex_x, y).a > 128) top = y;
    return apex_y - top;
}

WSUPath sharp_join()
{
    // Apex at (50, 40), arms 60 long at a half-angle whose sine is 1/4.
    const double s = 0.25, c = std::sqrt(1 - s * s);
    WSUPath path = wsu_path_create();
    wsu_path_move_to(path, {50 - 60 * s, 40 + 60 * c});
    wsu_path_line_to(path, {50, 40});
    wsu_path_line_to(path, {50 + 60 * s, 40 + 60 * c});
    return path;
}

} // namespace

Task scenario_drawing_v2()
{
    // A join whose miter ratio (Core Graphics's: miter length over line
    // width, 1 / sin of the half-angle) is 4: the full miter reaches 16
    // points above the apex with a line width of 8.
    WSUPath path = sharp_join();
    WSUPaint ink = solid(black);
    struct Case
    {
        double limit;
        const char *what;
    } cases[] = {{4.4, "just inside the limit"}, {3.6, "just outside"}, {2.0, "well outside"}};
    double reach[3] = {};
    for (int i = 0; i < 3; ++i)
    {
        WSUElement canvas = wsu_element_create(WSUElementCanvas);
        wsu_element_set_frame(canvas, {0, 0, 100, 110});
        WSUStrokeStyle style{8, WSULineCapButt, WSULineJoinMiter, cases[i].limit, nullptr, 0, 0};
        wsu_canvas_begin(canvas, {100, 110});
        wsu_canvas_stroke(canvas, path, &ink, &style);
        wsu_canvas_end(canvas);
        WSUImage image = wsu_canvas_snapshot(canvas, 4);
        Pixels p = image_pixels(image);
        reach[i] = miter_reach(p, 50, 40);
        log("  miter limit %.1f (%s): the join reaches %.2f points above the apex\n", cases[i].limit, cases[i].what, reach[i]);
        wsu_release(image);
        wsu_release(canvas);
    }
    check(std::abs(reach[0] - 16) < 0.75, "just inside Core Graphics's limit, the whole miter is drawn (%.2f of 16)", reach[0]);
    check(reach[1] < 16 - 0.75, "just outside it, the join is cut off (%.2f of 16)", reach[1]);
    check(reach[2] < 9, "well outside, it is cut off well short of the tip (%.2f)", reach[2]);

    // A shape element cuts the same join at the same place: the two drawn
    // alike, at the window's scale.
    for (int i = 0; i < 3; ++i)
    {
        WSUStrokeStyle style{8, WSULineCapButt, WSULineJoinMiter, cases[i].limit, nullptr, 0, 0};
        WSUElement shape = wsu_element_create(WSUElementShape);
        wsu_element_set_frame(shape, {0, 0, 100, 110});
        WSUPaint none{};
        wsu_shape_set(shape, path, &none, false, &ink, &style);
        WSUElement canvas = wsu_element_create(WSUElementCanvas);
        wsu_element_set_frame(canvas, {0, 0, 100, 110});
        wsu_canvas_begin(canvas, {100, 110});
        wsu_canvas_stroke(canvas, path, &ink, &style);
        wsu_canvas_end(canvas);
        stage_add(shape);
        stage_add(canvas);
        co_await Delay{100};
        Pixels from_shape = co_await Render{shape, 100};
        Pixels from_canvas = co_await Render{canvas, 100};
        const double shape_reach = miter_reach(from_shape, 50, 40), canvas_reach = miter_reach(from_canvas, 50, 40);
        check(std::abs(shape_reach - canvas_reach) < 0.75, "a shape element %s reaches as far as a canvas (%.2f, %.2f)",
              cases[i].what, shape_reach, canvas_reach);
        stage_clear(shape);
        stage_clear(canvas);
    }
    wsu_release(path);

    // An angular gradient interpolates with straight alpha: half way from a
    // transparent red to an opaque blue is a half-transparent purple.
    WSUGradientStop stops[] = {{{1, 0, 0, 0}, 0}, {{0, 0, 1, 1}, 1}};
    WSUPaint angular{};
    angular.kind = WSUPaintAngularGradient;
    angular.stops = stops;
    angular.stop_count = 2;
    angular.start = {0.5, 0.5};
    WSUElement canvas = wsu_element_create(WSUElementCanvas);
    WSUPath square = rect_path({0, 0, 100, 100});
    wsu_canvas_begin(canvas, {100, 100});
    wsu_canvas_fill(canvas, square, &angular, false);
    wsu_canvas_end(canvas);
    WSUImage image = wsu_canvas_snapshot(canvas, 1);
    Pixels p = image_pixels(image);
    // Half a turn from +x: straight down the left of the centre... the point
    // at angle pi (left of the centre) is half way along the stops.
    auto mid = p.at(10, 50.5);
    check(std::abs(mid.a - 128) < 12 && mid.r > 40 && std::abs(mid.r - mid.b) < 16,
          "half way, a transparent red still tints the blue: %s", describe(mid).c_str());
    wsu_release(image);
    wsu_release(canvas);
    wsu_release(square);
}

} // namespace bridge_tests
