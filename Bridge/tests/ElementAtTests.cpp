// ElementAtTests.cpp: `wsu_window_element_at`, the amendment to version 2
// (work package 3.18C): the element a press at a point would reach.
//
// The window is never shown, and no input of any kind is sent: the function
// is asked, and its answers are compared with the press hit test's rules
// (A1, at `wsu_element_set_hit_testable`). Every element here records any
// callback it hears, and the scenario checks that asking called none.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

/// Every callback any element heard, as "name.callback".
std::vector<std::string> g_heard;

struct Listener
{
    std::string name;
};

std::vector<std::unique_ptr<Listener>> g_listeners;

enum : uint32_t
{
    Presses = 1 << 0, // down, up and cancel
    Hover = 1 << 1,   // entered, exited and moved, on an element that tracks the pointer
    Focus = 1 << 2,
};

/// Gives `element` callbacks that record themselves under `name`.
void listen(WSUElement element, const char *name, uint32_t what)
{
    auto listener = std::make_unique<Listener>();
    listener->name = name;
    WSUInputCallbacks c{};
    c.context = listener.get();
    if (what & Presses)
    {
        c.pointer_down = [](void *context, const WSUPointerEvent *) {
            g_heard.push_back(static_cast<Listener *>(context)->name + ".down");
            return true;
        };
        c.pointer_up = [](void *context, const WSUPointerEvent *) {
            g_heard.push_back(static_cast<Listener *>(context)->name + ".up");
            return true;
        };
        c.pointer_canceled = [](void *context) { g_heard.push_back(static_cast<Listener *>(context)->name + ".cancel"); };
    }
    if (what & Hover)
    {
        c.pointer_entered = [](void *context, const WSUPointerEvent *) {
            g_heard.push_back(static_cast<Listener *>(context)->name + ".enter");
        };
        c.pointer_exited = [](void *context, const WSUPointerEvent *) {
            g_heard.push_back(static_cast<Listener *>(context)->name + ".exit");
        };
        c.pointer_moved = [](void *context, const WSUPointerEvent *) {
            g_heard.push_back(static_cast<Listener *>(context)->name + ".move");
            return true;
        };
        wsu_element_set_tracks_pointer(element, true);
    }
    if (what & Focus)
        c.focus_changed = [](void *context, bool) { g_heard.push_back(static_cast<Listener *>(context)->name + ".focus"); };
    wsu_element_set_input_callbacks(element, &c);
    g_listeners.push_back(std::move(listener));
}

/// A container in `parent` at `frame`, held by its parent.
WSUElement box(WSUElement parent, WSURect frame, const char *name = nullptr, uint32_t what = 0)
{
    WSUElement element = container(frame, {0, 0, 0, 0});
    if (name) listen(element, name, what);
    wsu_element_insert_child(parent, element, -1);
    wsu_release(element);
    return element;
}

/// The answer at a point, with what it was expected to be, for the message.
bool answers(WSUWindow window, WSUPoint point, WSUElement expected, const char *what)
{
    WSUElement found = wsu_window_element_at(window, point);
    return check(found == expected, "at (%.0f, %.0f): %s (%p, expected %p)", point.x, point.y, what,
                 static_cast<void *>(found), static_cast<void *>(expected));
}

} // namespace

Task scenario_element_at()
{
    WSUWindow w = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(w, "WSU element-at test");
    wsu_window_set_content_size(w, {300, 200});
    co_await NextTurn{};
    WSUElement root = wsu_window_root(w);
    g_heard.clear();

    answers(w, {10, 10}, nullptr, "over a root with no callbacks and nothing on it, nothing");

    // The deepest element that takes presses, and no deeper.
    WSUElement back = box(root, {0, 0, 200, 100}, "back", Presses);
    WSUElement inner = box(back, {20, 20, 50, 50}, "inner", Presses);
    WSUElement plain = box(inner, {5, 5, 10, 10});
    (void)plain;
    answers(w, {10, 10}, back, "an element with press callbacks, the same handle as made");
    answers(w, {30, 30}, inner, "the deepest that takes presses: a child over its parent");
    answers(w, {27, 27}, inner, "an element with no callbacks inside it is passed over for it");
    answers(w, {250, 150}, nullptr, "where nothing takes presses, nothing");

    // Hover-only and focus-only elements in front are passed over; a context
    // menu makes the element in front take presses.
    WSUElement hover = box(root, {0, 0, 200, 100}, "hover", Hover | Focus);
    answers(w, {10, 10}, back, "a hover- and focus-only element in front is transparent to presses");
    WSUMenu menu = wsu_menu_create("Context", nullptr);
    wsu_element_set_context_menu(hover, menu);
    answers(w, {10, 10}, hover, "with a context menu, the element in front takes the press");
    wsu_element_set_context_menu(hover, nullptr);
    wsu_release(menu);
    wsu_element_set_tracks_pointer(hover, false);
    answers(w, {10, 10}, hover, "a move callback on an element that does not track the pointer takes presses");
    wsu_element_remove_from_parent(hover);

    // Hidden, disabled and non-hit-testable subtrees are skipped; restored, hit again.
    WSUElement holder = box(root, {0, 0, 200, 100});
    WSUElement covered = box(holder, {0, 0, 200, 100}, "covered", Presses);
    wsu_element_set_hidden(holder, true);
    answers(w, {10, 10}, back, "a hidden container's subtree is skipped");
    wsu_element_set_hidden(holder, false);
    wsu_element_set_enabled(holder, false);
    answers(w, {10, 10}, back, "a disabled container's subtree is skipped");
    wsu_element_set_enabled(holder, true);
    wsu_element_set_hit_testable(holder, false);
    answers(w, {10, 10}, back, "a non-hit-testable container's subtree is skipped");
    wsu_element_set_hit_testable(holder, true);
    answers(w, {10, 10}, covered, "and restored, the subtree is hit again");
    wsu_element_remove_from_parent(holder);

    // A clip: a point outside it misses the element and its subtree.
    WSUElement clipped = box(root, {0, 0, 200, 100}, "clipped", Presses);
    WSUPath clip = rect_path({0, 0, 100, 100});
    wsu_element_set_clip(clipped, clip);
    wsu_release(clip);
    answers(w, {50, 50}, clipped, "inside its clip, the clipped element");
    answers(w, {150, 50}, back, "outside its clip, what is behind");
    wsu_element_remove_from_parent(clipped);

    // A child outside its parent's frame is still hit.
    // ("small" is a macro in the Windows headers.)
    WSUElement little = box(root, {220, 120, 20, 20});
    WSUElement outside = box(little, {40, 0, 30, 20}, "outside", Presses);
    answers(w, {270, 130}, outside, "a child outside its parent's frame");

    // A stock control takes presses with no callbacks of its own.
    WSUElement button = wsu_element_create(WSUElementButton);
    wsu_element_set_frame(button, {210, 10, 80, 30});
    wsu_element_insert_child(root, button, -1);
    wsu_release(button);
    answers(w, {220, 20}, button, "a control");

    // Inside a scroll element: its content only within it, scrolled.
    WSUElement scroll = wsu_element_create(WSUElementScroll);
    wsu_element_set_frame(scroll, {0, 110, 100, 80});
    wsu_element_insert_child(root, scroll, -1);
    wsu_release(scroll);
    wsu_scroll_set_axes(scroll, false, true);
    WSUElement content = box(scroll, {0, 0, 100, 400});
    WSUElement row = box(content, {0, 150, 100, 20}, "row", Presses);
    answers(w, {10, 130}, scroll, "the scroll element itself where its content has nothing that takes presses");
    wsu_scroll_set_offset(scroll, {0, 140}, false);
    answers(w, {10, 130}, row, "scrolled by 140, the row 150 down the content is 10 down the viewport");
    answers(w, {10, 195}, nullptr, "below the scroll element, nothing, although its content goes on");

    // The root, once it takes presses, where nothing else does.
    listen(root, "root", Presses);
    answers(w, {250, 150}, root, "the root, which has press callbacks now, is the root's handle");

    // A sheet: inside, its content; outside, nothing, even over what takes presses.
    WSUElement sheet = container({0, 0, 100, 60}, white);
    listen(sheet, "sheet", Presses);
    if (check(wsu_sheet_show(w, sheet, {100, 60}) == 0, "a sheet is shown in the window that is never shown"))
    {
        WSUPoint origin = wsu_element_convert_to_window(sheet, {0, 0});
        answers(w, {origin.x + 10, origin.y + 10}, sheet, "inside the sheet, its content");
        answers(w, {origin.x - 10 > 0 ? origin.x - 10 : 5, 80}, nullptr, "outside the sheet, nothing");
        wsu_sheet_dismiss(sheet);
        answers(w, {30, 30}, inner, "the sheet dismissed, the root's elements again");
    }
    wsu_release(sheet);

    check(g_heard.empty(), "asking called no callback (%zu heard%s%s)", g_heard.size(), g_heard.empty() ? "" : ", first ",
          g_heard.empty() ? "" : g_heard.front().c_str());

    // A borrowed handle: the caller's references are as they were. The
    // element outlives the question while its parent holds it.
    wsu_retain(inner);
    WSUElement again = wsu_window_element_at(w, {30, 30});
    wsu_release(inner);
    check(again == inner && wsu_element_window(inner) == w, "the answer is borrowed; the tree keeps the element");

    // A closed window answers nothing; a NULL window is an error.
    wsu_element_set_input_callbacks(root, nullptr);
    wsu_window_close(w);
    answers(w, {30, 30}, nullptr, "a closed window, nothing");
    wsu_release(w);
    const bool none = wsu_window_element_at(nullptr, {0, 0}) == nullptr;
    const std::string error = wsu_last_error_message();
    check(none && error.find("NULL") != std::string::npos, "a NULL window is refused: %s", error.c_str());
    g_listeners.clear();
    g_heard.clear();
}

} // namespace bridge_tests
