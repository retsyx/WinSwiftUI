// MenuTests.cpp: menus, pop-ups (modal too), context menus, and a window's
// menu bar with its shortcuts.
//
// Menus are driven as assistive technology drives them, through
// `wsu_testing_menu`, which invokes and expands WinUI's menu items through
// their automation peers. Keys are messages posted to this process's own
// window, with this thread's keyboard state saying which modifiers are held;
// nothing reaches the user's session.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingMenu = WSUStatus (*)(WSUMenu, int32_t, uint64_t);
using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);

TestingMenu testing_menu()
{
    static auto function = reinterpret_cast<TestingMenu>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_menu"));
    return function;
}

/// How an open view of `menu` shows its item at `position`, as
/// `wsu_testing_menu_item` describes it: "kind|text|enabled|critical".
std::string shown_item(WSUMenu menu, int32_t position)
{
    using TestingMenuItem = int32_t (*)(WSUMenu, int32_t, char *, int32_t);
    static auto function =
        reinterpret_cast<TestingMenuItem>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_menu_item"));
    char buffer[256] = {};
    if (function) function(menu, position, buffer, sizeof buffer);
    return buffer;
}

TestingPointer testing_pointer()
{
    static auto function =
        reinterpret_cast<TestingPointer>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_pointer"));
    return function;
}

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

/// A menu that logs "Name.open", "Name.chosen(tag)" and "Name.closed".
struct LoggedMenu
{
    std::string name;
    WSUMenu menu = nullptr;
    std::function<void()> on_open;
};

std::vector<std::unique_ptr<LoggedMenu>> g_menus;

LoggedMenu *logged_menu(const char *name)
{
    auto m = std::make_unique<LoggedMenu>();
    m->name = name;
    WSUMenuCallbacks callbacks{};
    callbacks.context = m.get();
    callbacks.will_open = [](void *c) {
        auto self = static_cast<LoggedMenu *>(c);
        g_log.push_back(self->name + ".open");
        if (self->on_open) self->on_open();
    };
    callbacks.chosen = [](void *c, uint64_t tag) {
        g_log.push_back(static_cast<LoggedMenu *>(c)->name + ".chosen(" + std::to_string(tag) + ")");
    };
    callbacks.closed = [](void *c) { g_log.push_back(static_cast<LoggedMenu *>(c)->name + ".closed"); };
    m->menu = wsu_menu_create(name, &callbacks);
    g_menus.push_back(std::move(m));
    return g_menus.back().get();
}

WSUMenuItem item(const char *title, uint64_t tag, bool enabled = true)
{
    WSUMenuItem i{};
    i.title = title;
    i.tag = tag;
    i.enabled = enabled;
    return i;
}

WSUMenuItem separator()
{
    WSUMenuItem i{};
    i.is_separator = true;
    return i;
}

/// Waits on the UI loop until `done` or `milliseconds` have passed.
Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 50) co_await Delay{50};
}

HWND input_site(const wchar_t *title)
{
    return own_input_site(find_own_window(nullptr, title));
}

/// Presses a key with Control held, as this thread's keyboard state sees it.
/// The state is put back as it was.
Task press_with_control(HWND input, UINT key, bool shift = false)
{
    BYTE saved[256] = {};
    GetKeyboardState(saved);
    BYTE state[256];
    std::memcpy(state, saved, sizeof state);
    state[VK_CONTROL] = state[VK_LCONTROL] = 0x80;
    if (shift) state[VK_SHIFT] = state[VK_LSHIFT] = 0x80;
    SetKeyboardState(state);
    const LPARAM scan = static_cast<LPARAM>(MapVirtualKeyW(key, MAPVK_VK_TO_VSC)) << 16;
    post_to_own(input, WM_KEYDOWN, key, scan | 1);
    post_to_own(input, WM_KEYUP, key, scan | 0xC0000001);
    co_await Delay{300};
    SetKeyboardState(saved);
}

/// Opens File, then its submenu Recent, and holds Recent's item A as shown.
Task open_recent(LoggedMenu *file, LoggedMenu *recent)
{
    check(testing_menu()(file->menu, 1, 0) == 0, "File opens: %s", wsu_last_error_message());
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    co_await Delay{200};
    check(testing_menu()(recent->menu, 1, 0) == 0, "Recent opens: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 2; }, 2000);
    // Past its opening: WinUI makes every item of a menu again when its
    // items change while it opens, closing and opening it and its submenus.
    co_await Delay{1500};
    const std::string opened = take_log();
    check(opened == "File.open,Recent.open", "File, then Recent, open: %s", opened.c_str());
    check(testing_menu()(recent->menu, 3, 11) == 0, "A is on screen to be clicked: %s", wsu_last_error_message());
}

/// A menu bar's File menu, holding Save, whose items change while it and
/// a submenu are open; then the bar is replaced while File is open.
Task changes_while_open(WSUWindow window, LoggedMenu *bar, LoggedMenu *file, WSUMenuItem save)
{
    // Items change while a submenu is open, after it and at its end, as a
    // recent list's do: what the user sees stays on screen and can be
    // chosen, the submenu stays open, and new items show at once and can be
    // chosen.
    LoggedMenu *recent = logged_menu("Recent");
    WSUMenuItem recent_items[] = {item("A", 11), item("B", 12)};
    wsu_menu_set_items(recent->menu, recent_items, 2);
    WSUMenuItem recent_item = item("Recent", 7);
    recent_item.submenu = recent->menu;
    WSUMenuItem with_recent[] = {save, recent_item};
    wsu_menu_set_items(file->menu, with_recent, 2);
    co_await open_recent(file, recent);
    WSUMenuItem file_grown[] = {save, recent_item, item("Revert", 9)};
    wsu_menu_set_items(file->menu, file_grown, 3);
    WSUMenuItem recent_grown[] = {item("A", 11), item("B", 12), item("C", 13)};
    wsu_menu_set_items(recent->menu, recent_grown, 3);
    co_await Delay{300};
    std::string changed = take_log();
    check(changed.empty(), "no menu closes as the items change: %s", changed.c_str());
    check(testing_menu()(file->menu, 5, 9) == 0, "File's new item is on screen at once");
    check(testing_menu()(recent->menu, 5, 13) == 0, "and so is Recent's, in the submenu still open");
    check(testing_menu()(nullptr, 6, 0) == 0, "the A the user saw is still on screen");
    check(testing_menu()(nullptr, 4, 0) == 0, "and is clicked: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 3; }, 2000);
    std::string chose = take_log();
    check(chose == "Recent.chosen(11),Recent.closed,File.closed", "it chooses A: %s", chose.c_str());
    co_await open_recent(file, recent);
    check(testing_menu()(recent->menu, 0, 13) == 0, "the new item is clicked: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 3; }, 2000);
    chose = take_log();
    check(chose == "Recent.chosen(13),Recent.closed,File.closed", "it chooses C: %s", chose.c_str());

    // A change before an open submenu leaves it open. A submenu open in an
    // item that is replaced closes, on screen and with `closed`, on a later
    // turn, and its menu stays open. WinUI would leave the submenu on screen,
    // cut off: nothing in it could be chosen, and it would stay when File
    // closed.
    co_await open_recent(file, recent);
    WSUMenuItem file_moved[] = {item("New", 4), save, recent_item, item("Revert", 9)};
    wsu_menu_set_items(file->menu, file_moved, 4);
    co_await Delay{300};
    changed = take_log();
    check(changed.empty(), "a change before the open submenu closes nothing: %s", changed.c_str());
    check(testing_menu()(file->menu, 5, 4) == 0, "File's new item is on screen");
    check(testing_menu()(nullptr, 6, 0) == 0, "and the submenu is still open");
    LoggedMenu *other = logged_menu("Other");
    WSUMenuItem other_items[] = {item("X", 21)};
    wsu_menu_set_items(other->menu, other_items, 1);
    WSUMenuItem other_item = item("Other", 8);
    other_item.submenu = other->menu;
    WSUMenuItem swapped[] = {item("New", 4), save, other_item, item("Revert", 9)};
    wsu_menu_set_items(file->menu, swapped, 4);
    check(take_log().empty(), "the replaced submenu does not hear closed inside wsu_menu_set_items");
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    co_await Delay{300};
    changed = take_log();
    check(changed == "Recent.closed", "a replaced submenu closes: %s", changed.c_str());
    check(testing_menu()(nullptr, 6, 0) == S_FALSE, "and it is no longer on screen");
    check(testing_menu()(file->menu, 5, 4) == 0, "File stays open");
    testing_menu()(nullptr, 2, 0);
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    const std::string escaped = take_log();
    check(escaped == "File.closed", "then File closes alone: %s", escaped.c_str());

    // A bar replaced while one of its menus is open closes that menu.
    LoggedMenu *other_bar = logged_menu("OtherBar");
    WSUMenuItem other_bar_item = item("Other", 101);
    other_bar_item.submenu = other->menu;
    wsu_menu_set_items(other_bar->menu, &other_bar_item, 1);
    check(testing_menu()(file->menu, 1, 0) == 0, "File opens: %s", wsu_last_error_message());
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    co_await Delay{200};
    take_log();
    wsu_window_set_menu_bar(window, other_bar->menu);
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    co_await Delay{300};
    const std::string bar_log = take_log();
    check(bar_log == "File.closed", "the open menu of the bar replaced hears closed: %s", bar_log.c_str());
    check(testing_menu()(file->menu, 5, 4) == S_FALSE, "and is no longer on screen");
    wsu_window_set_menu_bar(window, bar->menu);
    co_await Delay{300};
}

} // namespace

Task scenario_menus()
{
    check(testing_menu() != nullptr, "the bridge exports its test-only menu entry");
    if (!testing_menu()) co_return;
    const wchar_t *title = L"WSU bridge menu test";
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, "WSU bridge menu test");
    wsu_window_set_content_size(window, {300, 200});
    wsu_window_set_frame(window, {80, 80, wsu_window_frame(window).width, wsu_window_frame(window).height});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, white);
    WSUElement anchor = container({20, 20, 100, 60}, {0.9f, 0.9f, 0.9f, 1});
    wsu_element_insert_child(root, anchor, -1);
    wsu_window_show(window, false);
    co_await Delay{400};

    // Items: an empty title is refused; a menu cannot contain itself.
    LoggedMenu *context = logged_menu("Context");
    LoggedMenu *sub = logged_menu("Sub");
    WSUMenuItem sub_items[] = {item("Deep", 9)};
    wsu_menu_set_items(sub->menu, sub_items, 1);
    WSUMenuItem bad = item("", 1);
    wsu_menu_set_items(context->menu, &bad, 1);
    check(std::strstr(wsu_last_error_message(), "no title") != nullptr, "an item without a title is refused: %s",
          wsu_last_error_message());
    WSUMenuItem into_self = item("Self", 2);
    into_self.submenu = context->menu;
    wsu_menu_set_items(context->menu, &into_self, 1);
    check(std::strstr(wsu_last_error_message(), "contains the menu itself") != nullptr, "a cycle is refused: %s",
          wsu_last_error_message());
    WSUMenuItem more = item("More", 3);
    more.submenu = sub->menu;
    WSUMenuItem paste = item("Paste", 4, false);
    paste.shortcut_key = 'V';
    paste.shortcut_modifiers = WSUModifierControl;
    WSUMenuItem toggle = item("Ruler", 5);
    toggle.is_toggle = true;
    WSUMenuItem context_items[] = {item("Copy", 1), separator(), item("Off", 2, false), more, paste, toggle};
    wsu_menu_set_items(context->menu, context_items, 6);
    WSUMenuItem unknown = item("Nothing", 77);
    wsu_menu_update_item(context->menu, 77, &unknown);
    check(std::strstr(wsu_last_error_message(), "no item with tag 77") != nullptr, "updating an unknown tag fails: %s",
          wsu_last_error_message());

    // A pop-up calls will_open before it returns; choosing calls chosen,
    // then closed.
    wsu_menu_popup(context->menu, anchor, {10, 10});
    check(take_log() == "Context.open", "wsu_menu_popup calls will_open before returning");
    co_await Delay{300};
    check(testing_menu()(context->menu, 0, 1) == 0, "the item is on screen and chosen: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 2; }, 2000);
    check(take_log() == "Context.chosen(1),Context.closed", "choosing calls chosen, then closed");

    // A submenu opens when it is shown, and closes before its parent.
    wsu_menu_popup(context->menu, anchor, {10, 10});
    co_await Delay{300};
    check(testing_menu()(sub->menu, 1, 0) == 0, "the submenu's item expands: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 2; }, 2000);
    check(testing_menu()(sub->menu, 0, 9) == 0, "the submenu's item is chosen: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 5; }, 2000);
    check(take_log() == "Context.open,Sub.open,Sub.chosen(9),Sub.closed,Context.closed",
          "the submenu opens when shown and closes first, innermost first");

    // A toggle item chosen; a dismissed menu only closes.
    wsu_menu_popup(context->menu, anchor, {10, 10});
    co_await Delay{300};
    testing_menu()(context->menu, 0, 5);
    co_await wait_until([] { return g_log.size() >= 3; }, 2000);
    check(take_log() == "Context.open,Context.chosen(5),Context.closed", "a toggle item is chosen");
    wsu_menu_popup(context->menu, anchor, {10, 10});
    co_await Delay{300};
    testing_menu()(nullptr, 2, 0);
    co_await wait_until([] { return g_log.size() >= 2; }, 2000);
    check(take_log() == "Context.open,Context.closed", "a dismissed menu calls closed and nothing else");
    check(testing_menu()(context->menu, 0, 2) != 0, "no item is on screen once the menu has closed");

    // A modal pop-up runs the loop until the menu closes; posted functions
    // keep running inside it, and one of them chooses.
    static bool posted_ran = false;
    std::thread([menu = context->menu] {
        Sleep(400);
        wsu_post(
            [](void *m) {
                posted_ran = true;
                testing_menu()(static_cast<WSUMenu>(m), 0, 1);
            },
            menu);
    }).detach();
    const bool chosen = wsu_menu_popup_modal(context->menu, anchor, {10, 10});
    check(chosen && posted_ran, "wsu_menu_popup_modal returns true once an item is chosen (%d, posted %d)", chosen,
          posted_ran);
    check(take_log() == "Context.open,Context.chosen(1),Context.closed",
          "the modal pop-up returns after closed: chosen, then closed");
    std::thread([] {
        Sleep(400);
        wsu_post([](void *) { testing_menu()(nullptr, 2, 0); }, nullptr);
    }).detach();
    check(!wsu_menu_popup_modal(context->menu, anchor, {10, 10}), "a dismissed modal pop-up returns false");
    check(take_log() == "Context.open,Context.closed", "dismissed: open, then closed");
    // will_open may enable an item before it is chosen.
    context->on_open = [menu = context->menu] {
        WSUMenuItem on = item("Off", 2, true);
        wsu_menu_update_item(menu, 2, &on);
    };
    std::thread([menu = context->menu] {
        Sleep(400);
        wsu_post([](void *m) { testing_menu()(static_cast<WSUMenu>(m), 0, 2); }, menu);
    }).detach();
    check(wsu_menu_popup_modal(context->menu, anchor, {10, 10}), "an item will_open enabled can be chosen");
    check(take_log() == "Context.open,Context.chosen(2),Context.closed", "chosen after will_open enabled it");
    context->on_open = nullptr;
    WSUMenuItem off = item("Off", 2, false);
    wsu_menu_update_item(context->menu, 2, &off);

    // Context menus: a secondary click that no callback handled shows the
    // nearest one, at the point in that element's coordinates.
    if (testing_pointer())
    {
        LoggedMenu *outer_menu = logged_menu("Outer");
        LoggedMenu *inner_menu = logged_menu("Inner");
        WSUMenuItem a = item("A", 1);
        wsu_menu_set_items(outer_menu->menu, &a, 1);
        wsu_menu_set_items(inner_menu->menu, &a, 1);
        WSUElement outer = container({140, 20, 140, 160}, {0, 0, 0, 0});
        WSUElement inner = container({10, 10, 40, 40}, {0, 0, 0, 0});
        WSUElement plain = container({10, 80, 40, 40}, {0, 0, 0, 0});
        wsu_element_insert_child(root, outer, -1);
        wsu_element_insert_child(outer, inner, -1);
        wsu_element_insert_child(outer, plain, -1);
        wsu_element_set_context_menu(outer, outer_menu->menu);
        wsu_element_set_context_menu(inner, inner_menu->menu);
        auto right_click = [window](double x, double y) {
            testing_pointer()(window, 0, {x, y}, WSUPointerButtonSecondary);
            testing_pointer()(window, 2, {x, y}, WSUPointerButtonSecondary);
        };
        right_click(160, 40);
        check(take_log() == "Inner.open", "an element's own context menu wins");
        co_await Delay{300};
        testing_menu()(nullptr, 2, 0);
        co_await wait_until([] { return !g_log.empty(); }, 2000);
        take_log();
        right_click(160, 110);
        check(take_log() == "Outer.open", "a child without a menu shows its ancestor's");
        co_await Delay{300};
        testing_menu()(nullptr, 2, 0);
        co_await wait_until([] { return !g_log.empty(); }, 2000);
        take_log();
        testing_pointer()(window, 0, {160, 110}, WSUPointerButtonPrimary);
        testing_pointer()(window, 2, {160, 110}, WSUPointerButtonPrimary);
        check(take_log().empty(), "the primary button never shows a context menu");
        static bool handle_secondary = true;
        WSUInputCallbacks handles{};
        handles.pointer_down = [](void *, const WSUPointerEvent *e) {
            return handle_secondary && e->button == WSUPointerButtonSecondary;
        };
        wsu_element_set_input_callbacks(plain, &handles);
        right_click(160, 110);
        check(take_log().empty(), "a handled press shows no context menu");
        handle_secondary = false;
        handles.pointer_down = nullptr;
        handles.pointer_up = [](void *, const WSUPointerEvent *e) { return e->button == WSUPointerButtonSecondary; };
        wsu_element_set_input_callbacks(plain, &handles);
        right_click(160, 110);
        check(take_log().empty(), "a handled release shows no context menu");
        wsu_element_set_input_callbacks(plain, nullptr);
        // An element with only a context menu takes pointer input.
        static int behind_downs = 0;
        WSUInputCallbacks behind_callbacks{};
        behind_callbacks.pointer_down = [](void *, const WSUPointerEvent *) {
            ++behind_downs;
            return true;
        };
        wsu_element_set_input_callbacks(root, &behind_callbacks);
        testing_pointer()(window, 0, {150, 30}, WSUPointerButtonPrimary);
        testing_pointer()(window, 2, {150, 30}, WSUPointerButtonPrimary);
        check(behind_downs == 1, "a press on an element with a context menu goes on to its parent (%d)", behind_downs);
        wsu_element_set_input_callbacks(root, nullptr);
        wsu_element_set_context_menu(outer, nullptr);
        right_click(160, 110);
        check(take_log().empty(), "a removed context menu is not shown");
        wsu_element_remove_from_parent(outer);
        wsu_release(outer);
        wsu_release(inner);
        wsu_release(plain);
    }

    // A button with a menu shows it, from its bottom-left corner, instead of
    // activating.
    using TestingControl = WSUStatus (*)(WSUElement, int32_t, double);
    auto testing_control =
        reinterpret_cast<TestingControl>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_control"));
    if (testing_control)
    {
        LoggedMenu *options = logged_menu("Options");
        WSUMenuItem one = item("One", 1);
        wsu_menu_set_items(options->menu, &one, 1);
        WSUElement button = wsu_element_create(WSUElementButton);
        wsu_element_set_frame(button, {20, 120, 80, 30});
        wsu_control_set_title(button, "Options");
        static int activations = 0;
        WSUControlCallbacks control{};
        control.activated = [](void *) { ++activations; };
        wsu_control_set_callbacks(button, &control);
        wsu_element_insert_child(root, button, -1);
        wsu_button_set_menu(anchor, options->menu);
        check(std::strstr(wsu_last_error_message(), "not a button") != nullptr, "only a button takes a menu");
        wsu_button_set_menu(button, options->menu);
        co_await Delay{200};
        testing_control(button, 0, 0);
        check(take_log() == "Options.open" && activations == 0, "pressing the button opens its menu instead of activating");
        co_await Delay{300};
        testing_menu()(options->menu, 0, 1);
        co_await wait_until([] { return g_log.size() >= 2; }, 2000);
        check(take_log() == "Options.chosen(1),Options.closed", "its item is chosen");
        wsu_button_set_menu(button, nullptr);
        testing_control(button, 0, 0);
        check(take_log().empty() && activations == 1, "without the menu the button activates again");
        wsu_element_remove_from_parent(button);
        wsu_release(button);
    }

    // The menu bar: the content area keeps its size, and the window grows.
    LoggedMenu *file = logged_menu("File");
    LoggedMenu *bar = logged_menu("Bar");
    WSUMenuItem save = item("Save", 5);
    save.shortcut_key = 'S';
    save.shortcut_modifiers = WSUModifierControl;
    WSUMenuItem print = item("Print", 6, false);
    print.shortcut_key = 'P';
    print.shortcut_modifiers = WSUModifierControl;
    WSUMenuItem file_items[] = {save, print};
    wsu_menu_set_items(file->menu, file_items, 2);
    WSUMenuItem file_item = item("File", 100);
    file_item.submenu = file->menu;
    wsu_menu_set_items(bar->menu, &file_item, 1);
    const WSUSize before = wsu_window_content_size(window);
    const WSURect frame_before = wsu_window_frame(window);
    wsu_window_set_menu_bar(window, bar->menu);
    co_await Delay{300};
    const WSUSize with_bar = wsu_window_content_size(window);
    const WSURect frame_with_bar = wsu_window_frame(window);
    check(std::abs(with_bar.width - before.width) < 0.5 && std::abs(with_bar.height - before.height) < 0.5,
          "the content size stays %.1fx%.1f with a menu bar (%.1fx%.1f)", before.width, before.height, with_bar.width,
          with_bar.height);
    check(frame_with_bar.height > frame_before.height + 20, "the window grows by the bar (%.1f to %.1f)",
          frame_before.height, frame_with_bar.height);
    check(take_log().empty(), "showing a menu bar opens none of its menus");
    {
        Render render{root, 300};
        Pixels pixels = co_await render;
        check(pixels.ok && pixels.height == static_cast<int>(std::lround(200 * pixels.scale)),
              "the root renders at the content size (%d pixels high)", pixels.height);
    }

    // Shortcuts come after the key preview and before the focused element.
    HWND input = input_site(title);
    check(input != nullptr, "the window's input site is found");
    static int root_keys = 0;
    WSUInputCallbacks root_callbacks{};
    root_callbacks.key_down = [](void *, const WSUKeyEvent *e) {
        g_log.push_back("root.key(" + std::to_string(e->virtual_key) + ")");
        ++root_keys;
        return false;
    };
    wsu_element_set_input_callbacks(root, &root_callbacks);
    co_await press_with_control(input, 'S');
    std::string keys = take_log();
    check(keys == "File.open,File.chosen(5),File.closed", "a shortcut chooses its item: %s", keys.c_str());
    co_await press_with_control(input, 'P');
    keys = take_log();
    // Version 2 (note 116): a disabled item's shortcut matches; its menus
    // hear will_open, which leaves it disabled, so it is not chosen and the
    // key goes on.
    check(keys == "File.open,File.closed,root.key(80)",
          "a disabled item's shortcut opens its menus, chooses nothing, and the key goes on: %s", keys.c_str());
    file->on_open = [menu = file->menu] {
        WSUMenuItem disabled = item("Save", 5, false);
        disabled.shortcut_key = 'S';
        disabled.shortcut_modifiers = WSUModifierControl;
        wsu_menu_update_item(menu, 5, &disabled);
    };
    co_await press_with_control(input, 'S');
    check(take_log() == "File.open,File.closed,root.key(83)", "will_open disabled the item, so the key goes on");
    file->on_open = nullptr;
    wsu_menu_update_item(file->menu, 5, &save);
    co_await press_with_control(input, 'S', true);
    check(take_log() == "root.key(83)", "the modifiers must match");
    wsu_window_set_key_preview(window, [](void *, const WSUKeyEvent *, bool) { return true; }, nullptr);
    co_await press_with_control(input, 'S');
    check(take_log().empty(), "the key preview comes first");
    wsu_window_set_key_preview(window, nullptr, nullptr);
    wsu_element_set_input_callbacks(root, nullptr);

    // The bar's menu opens on screen and an item is chosen there.
    check(testing_menu()(file->menu, 1, 0) == 0, "the menu bar's File menu opens: %s", wsu_last_error_message());
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    check(take_log() == "File.open", "a menu of the menu bar calls will_open when it opens");
    co_await Delay{200};
    check(testing_menu()(file->menu, 0, 5) == 0, "Save is on screen: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 2; }, 2000);
    check(take_log() == "File.chosen(5),File.closed", "choosing in the menu bar: chosen, then closed");

    // An owner sets an open menu's items again (SwiftUI's commands and
    // AppKit's menus do as a menu opens). What the menu showed when it opened
    // takes the new record, and a click on it chooses.
    check(testing_menu()(file->menu, 1, 0) == 0, "the File menu opens again: %s", wsu_last_error_message());
    co_await wait_until([] { return !g_log.empty(); }, 2000);
    co_await Delay{200};
    check(testing_menu()(file->menu, 3, 5) == 0, "Save is on screen to be clicked: %s", wsu_last_error_message());
    WSUMenuItem save_all = item("Save All", 5);
    save_all.shortcut_key = 'S';
    save_all.shortcut_modifiers = WSUModifierControl;
    WSUMenuItem renewed[] = {save_all, item("Print", 6)};
    wsu_menu_set_items(file->menu, renewed, 2);
    const std::string shown = shown_item(file->menu, 0);
    check(shown == "item|Save All|1|0", "the open menu shows the new record: %s", shown.c_str());
    check(testing_menu()(nullptr, 4, 0) == 0, "the item the menu showed is clicked: %s", wsu_last_error_message());
    co_await wait_until([] { return g_log.size() >= 3; }, 2000);
    const std::string clicked = take_log();
    check(clicked == "File.open,File.chosen(5),File.closed", "and it chooses its item: %s", clicked.c_str());

    co_await changes_while_open(window, bar, file, save);
    wsu_menu_set_items(file->menu, file_items, 2);

    // Taking the bar away gives the window its size back.
    wsu_window_set_menu_bar(window, nullptr);
    co_await Delay{300};
    const WSUSize after = wsu_window_content_size(window);
    check(std::abs(after.height - before.height) < 0.5 && std::abs(wsu_window_frame(window).height - frame_before.height) < 1.5,
          "without the bar the window is as it was (%.1f, frame %.1f)", after.height, wsu_window_frame(window).height);

    wsu_window_close(window);
    wsu_release(window);
    wsu_release(anchor);
    for (auto &m : g_menus) wsu_release(m->menu);
    g_menus.clear();
    g_log.clear();
}

} // namespace bridge_tests
