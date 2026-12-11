// AutomationExportTests.cpp: the test-only exports the automation channel
// enters the bridge through (Docs/automation.md): held modifiers, a precise
// scroll, keys and typing sent to the window's own input site, and a
// slider's press by point. The window is the test's own, shown without being
// activated; the keyboard, the pointer and other processes are not touched.
#include "TestSupport.h"

#include <algorithm>

namespace bridge_tests {

namespace {

using TestingModifiers = void (*)(int32_t);
using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingScroll = WSUStatus (*)(WSUWindow, WSUPoint, double, double, bool);
using TestingKey = WSUStatus (*)(WSUWindow, uint32_t, int32_t);
using TestingType = WSUStatus (*)(WSUWindow, const char *);
using TestingControl = WSUStatus (*)(WSUElement, int32_t, double);

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

struct Heard
{
    std::vector<WSUPointerEvent> pointers;
    std::vector<WSUScrollEvent> scrolls;
    std::vector<WSUKeyEvent> keys;
    std::vector<std::string> characters;
    int key_ups = 0;
    std::vector<std::string> control;
    std::string text;
};
Heard g_heard;

std::string field_text(WSUElement field)
{
    std::string text;
    wsu_field_read_text(field, [](void *context, const char *t) { *static_cast<std::string *>(context) = t; }, &text);
    return text;
}

} // namespace

Task scenario_automation_exports()
{
    auto hold = testing<TestingModifiers>("wsu_testing_modifiers");
    auto pointer = testing<TestingPointer>("wsu_testing_pointer");
    auto scroll = testing<TestingScroll>("wsu_testing_scroll");
    auto key = testing<TestingKey>("wsu_testing_key");
    auto type = testing<TestingType>("wsu_testing_type");
    auto control = testing<TestingControl>("wsu_testing_control");
    if (!check(hold && pointer && scroll && key && type && control, "the bridge exports what the channel needs")) co_return;
    g_heard = {};

    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge automation exports test");
    wsu_window_set_content_size(window, {300, 200});
    WSUElement root = wsu_window_root(window);
    WSUElement pad = container({0, 0, 120, 100}, {0.9f, 0.9f, 0.9f, 1});
    WSUInputCallbacks callbacks{};
    callbacks.pointer_down = [](void *, const WSUPointerEvent *e) { g_heard.pointers.push_back(*e); return true; };
    callbacks.pointer_up = [](void *, const WSUPointerEvent *e) { g_heard.pointers.push_back(*e); return true; };
    callbacks.scrolled = [](void *, const WSUScrollEvent *e) { g_heard.scrolls.push_back(*e); return true; };
    callbacks.key_down = [](void *, const WSUKeyEvent *e) {
        // The event's strings live only as long as the call.
        g_heard.keys.push_back(*e);
        g_heard.characters.push_back(std::string(e->characters ? e->characters : "") + "|" +
                                     (e->characters_ignoring_modifiers ? e->characters_ignoring_modifiers : ""));
        return true;
    };
    callbacks.key_up = [](void *, const WSUKeyEvent *) { g_heard.key_ups++; return true; };
    wsu_element_set_input_callbacks(pad, &callbacks);
    wsu_element_set_focusable(pad, true);
    wsu_element_insert_child(root, pad, -1);
    wsu_release(pad);

    WSUElement field = wsu_element_create(WSUElementTextField);
    wsu_element_set_frame(field, {130, 10, 160, 32});
    WSUControlCallbacks field_callbacks{};
    field_callbacks.text_changed = [](void *, const char *t) { g_heard.text = t; };
    wsu_control_set_callbacks(field, &field_callbacks);
    wsu_element_insert_child(root, field, -1);
    wsu_release(field);

    WSUElement slider = wsu_element_create(WSUElementSlider);
    wsu_element_set_frame(slider, {130, 60, 160, 32});
    wsu_control_set_range(slider, 0, 100, 0);
    WSUControlCallbacks slider_callbacks{};
    slider_callbacks.value_changed = [](void *, double v) {
        char text[32];
        std::snprintf(text, sizeof text, "value=%.0f", v);
        g_heard.control.push_back(text);
    };
    slider_callbacks.editing_changed = [](void *, bool e) { g_heard.control.push_back(e ? "editing" : "ended"); };
    wsu_control_set_callbacks(slider, &slider_callbacks);
    wsu_element_insert_child(root, slider, -1);
    wsu_release(slider);

    wsu_window_show(window, false);
    co_await Delay{400};

    // Held modifiers: the bridge's own reading, and the events it makes.
    hold(WSUModifierShift | WSUModifierControl);
    check(wsu_current_modifiers() == (WSUModifierShift | WSUModifierControl), "held modifiers are the current ones (%u)",
          wsu_current_modifiers());
    pointer(window, 0, {20, 20}, WSUPointerButtonPrimary);
    pointer(window, 2, {20, 20}, WSUPointerButtonPrimary);
    hold(-1);
    check(g_heard.pointers.size() == 2 && g_heard.pointers[0].modifiers == (WSUModifierShift | WSUModifierControl),
          "a press made while they are held carries them (%zu events)", g_heard.pointers.size());

    // A precise scroll.
    hold(0);
    scroll(window, {30, 30}, 2, -5, true);
    scroll(window, {30, 30}, 0, 48, false);
    hold(-1);
    check(g_heard.scrolls.size() == 2 && g_heard.scrolls[0].is_precise && g_heard.scrolls[0].delta_y == -5 &&
              !g_heard.scrolls[1].is_precise && g_heard.scrolls[1].delta_y == 48,
          "a precise scroll says so, and a wheel's does not (%zu)", g_heard.scrolls.size());

    // Keys through the window's own input site, delivered before the call returns.
    check(wsu_element_focus(pad), "the pad takes focus");
    co_await Delay{300};
    hold(0);
    check(key(window, 'A', 2) == 0, "a key is pressed");
    const size_t after_a = g_heard.keys.size();
    hold(WSUModifierShift);
    key(window, 'B', 2);
    hold(WSUModifierControl);
    key(window, 'S', 0);
    key(window, 'S', 1);
    hold(-1);
    check(after_a == 1, "the focused element hears the key before the call returns (%zu)", after_a);
    std::string characters;
    for (auto const &entry : g_heard.characters) characters += entry + ",";
    check(g_heard.keys.size() == 3 && g_heard.characters[0] == "a|a" && g_heard.characters[1] == "B|B" &&
              g_heard.characters[2] == "\x13|s" && g_heard.keys[1].modifiers == WSUModifierShift &&
              g_heard.keys[2].modifiers == WSUModifierControl,
          "with the characters the layout types and the modifiers held (%s)", characters.c_str());
    check(g_heard.key_ups == 3, "and each key's release (%d)", g_heard.key_ups);

    // Typing into a field: a key the layout has, and a character it may not.
    check(wsu_element_focus(field), "the field takes focus");
    co_await Delay{300};
    hold(0);
    key(window, 'X', 2);
    type(window, "\xC3\xA9");
    hold(-1);
    co_await Delay{300};
    check(field_text(field) == "x\xC3\xA9" && g_heard.text == "x\xC3\xA9", "typed into the field as the user's edit: \"%s\"",
          field_text(field).c_str());
    // The keys beside P type too (`[` and `]` on most layouts). WinUI's text
    // box drops the character of one of these when its key going down was
    // marked handled, which the bridge once did for every key that types.
    // The field's own element hears none of the keys that type into it.
    wsu_element_set_input_callbacks(field, &callbacks);
    const size_t heard_before = g_heard.keys.size();
    hold(0);
    key(window, VK_OEM_4, 2);
    key(window, VK_OEM_6, 2);
    key(window, 'Y', 2);
    hold(-1);
    co_await Delay{300};
    {
        BYTE none[256] = {};
        wchar_t open[8] = {}, close[8] = {};
        const int opened = ToUnicodeEx(VK_OEM_4, MapVirtualKeyW(VK_OEM_4, MAPVK_VK_TO_VSC), none, open, 8, 4, GetKeyboardLayout(0));
        const int closed = ToUnicodeEx(VK_OEM_6, MapVirtualKeyW(VK_OEM_6, MAPVK_VK_TO_VSC), none, close, 8, 4, GetKeyboardLayout(0));
        std::wstring expected = L"x";
        expected.push_back(static_cast<wchar_t>(0xE9));
        if (opened > 0) expected.append(open, static_cast<size_t>(opened));
        if (closed > 0) expected.append(close, static_cast<size_t>(closed));
        expected.push_back(L'y');
        char narrow_expected[64] = {};
        WideCharToMultiByte(CP_UTF8, 0, expected.c_str(), -1, narrow_expected, sizeof narrow_expected, nullptr, nullptr);
        check(field_text(field) == narrow_expected, "the keys beside P type what the layout gives them: \"%s\" (expected \"%s\")",
              field_text(field).c_str(), narrow_expected);
        check(g_heard.keys.size() == heard_before, "and no element's key_down hears a key that types into a field (%zu more)",
              g_heard.keys.size() - heard_before);
    }
    // Backspace and Delete edit the field themselves, so they are the field's
    // too: an element's key_down that heard them would delete again (AppKit's
    // text view did, and Backspace went back two characters).
    {
        wsu_field_set_text(field, "abcd");
        wsu_field_set_selection(field, 4, 0);
        const size_t heard = g_heard.keys.size();
        hold(0);
        key(window, VK_BACK, 2);
        hold(WSUModifierShift);
        key(window, VK_BACK, 2);
        hold(-1);
        co_await Delay{300};
        wsu_field_set_selection(field, 0, 0);
        hold(0);
        key(window, VK_DELETE, 2);
        hold(-1);
        co_await Delay{300};
        check(field_text(field) == "b", "Backspace and Shift-Backspace delete one character each, and Delete one: \"%s\"",
              field_text(field).c_str());
        std::string keys;
        for (size_t i = heard; i < g_heard.keys.size(); ++i) keys += std::to_string(g_heard.keys[i].virtual_key) + ",";
        check(g_heard.keys.size() == heard, "and no element's key_down hears them (%s)", keys.c_str());
    }
    // Home, End, Page Up and Page Down go to the field's `command` first, as
    // the arrows do, and every handler one press reaches is given one event:
    // a key the field offered, and then left unhandled, is known as the same
    // press when it reaches key_down (AppKit delivered it again, and LAD's
    // text view halted on Home with the insertion point at the start).
    {
        static std::vector<WSUKeyEvent> previewed, offered;
        previewed.clear();
        offered.clear();
        wsu_window_set_key_preview(
            window,
            [](void *, const WSUKeyEvent *e, bool down) {
                if (down) previewed.push_back(*e);
                return false;
            },
            nullptr);
        field_callbacks.command = [](void *, const WSUKeyEvent *e) {
            offered.push_back(*e);
            return false;
        };
        wsu_control_set_callbacks(field, &field_callbacks);
        wsu_field_set_text(field, "abc");
        wsu_field_set_selection(field, 3, 0);
        const size_t heard = g_heard.keys.size();
        hold(0);
        key(window, VK_HOME, 2);
        hold(-1);
        co_await Delay{100};
        int32_t location = -1, length = -1;
        wsu_field_selection(field, &location, &length);
        check(location == 0 && length == 0, "Home, offered and not taken, is the field's to carry out (%d, %d)", location,
              length);
        hold(0);
        key(window, VK_HOME, 2);
        key(window, VK_END, 2);
        key(window, VK_PRIOR, 2);
        key(window, VK_NEXT, 2);
        hold(-1);
        co_await Delay{300};
        std::string order;
        for (auto const &e : offered) order += std::to_string(e.virtual_key) + ",";
        check(order == "36,36,35,33,34,", "Home, End, Page Up and Page Down go to command first (%s)", order.c_str());
        // The second Home, with the insertion point at the start already, is
        // one the field has nothing to do with: it goes on to key_down.
        size_t matched = 0, others = 0;
        for (size_t i = heard; i < g_heard.keys.size(); ++i)
        {
            auto const &e = g_heard.keys[i];
            auto same = [&](WSUKeyEvent const &o) { return o.virtual_key == e.virtual_key && o.timestamp == e.timestamp; };
            if (std::any_of(offered.begin(), offered.end(), same) && std::any_of(previewed.begin(), previewed.end(), same))
                ++matched;
            else
                ++others;
        }
        check(matched >= 1 && others == 0,
              "a press key_down hears is the event its preview and command were given (%zu the same, %zu not)", matched,
              others);
        check(offered.size() >= 2 && offered[0].timestamp != offered[1].timestamp, "and two presses are two events");
        wsu_window_set_key_preview(window, nullptr, nullptr);
        field_callbacks.command = nullptr;
        wsu_control_set_callbacks(field, &field_callbacks);
    }

    // A slider's press by point: the value under it, one edit.
    control(slider, 5, 159);
    control(slider, 5, 80);
    control(slider, 6, 0);
    std::string heard;
    for (auto const &entry : g_heard.control) heard += entry + ",";
    check(g_heard.control.size() >= 3 && g_heard.control.front() == "editing" && g_heard.control.back() == "ended" &&
              std::find(g_heard.control.begin(), g_heard.control.end(), "value=100") != g_heard.control.end() &&
              std::find(g_heard.control.begin(), g_heard.control.end(), "value=50") != g_heard.control.end(),
          "a slider takes the values under the points, in one edit (%s)", heard.c_str());
    check(control(field, 5, 10) != 0, "a press by point is a slider's only");

    wsu_window_close(window);
    wsu_release(window);
    co_return;
}

} // namespace bridge_tests
