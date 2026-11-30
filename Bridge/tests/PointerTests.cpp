// PointerTests.cpp: pointer routing, the hit-testing rules, hover order,
// capture, cancelled presses, click counting and focus.
//
// Real pointer input would move the user's pointer, so these drive the
// bridge's pointer handling through `wsu_testing_pointer`, a test-only
// export that enters it where WinUI's pointer events do, with WinUI's own
// hit testing. What WinUI itself delivers is left to ManualInput.exe.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);

TestingPointer testing_pointer()
{
    static auto function = reinterpret_cast<TestingPointer>(
        GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_pointer"));
    return function;
}

WSUWindow g_window = nullptr;
std::vector<std::string> g_log;

void press(double x, double y, uint32_t button = WSUPointerButtonPrimary) { testing_pointer()(g_window, 0, {x, y}, button); }
void move(double x, double y) { testing_pointer()(g_window, 1, {x, y}, 0); }
void release(double x, double y, uint32_t button = WSUPointerButtonPrimary) { testing_pointer()(g_window, 2, {x, y}, button); }
void leave() { testing_pointer()(g_window, 3, {}, 0); }
void system_cancel() { testing_pointer()(g_window, 4, {}, 0); }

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

/// An element that logs its pointer callbacks as "name:event".
struct Probe
{
    std::string name;
    bool handles = true;
    WSUElement element = nullptr;
    std::function<void()> on_down;
    bool in_down = false;
    bool canceled_inside_down = false;
    WSUPointerEvent last{};
};

std::vector<std::unique_ptr<Probe>> g_probes;

WSUInputCallbacks callbacks_for(Probe *probe)
{
    WSUInputCallbacks callbacks{};
    callbacks.context = probe;
    callbacks.pointer_down = [](void *c, const WSUPointerEvent *e) {
        auto p = static_cast<Probe *>(c);
        p->last = *e;
        g_log.push_back(p->name + ":down");
        p->in_down = true;
        if (p->on_down) p->on_down();
        p->in_down = false;
        return p->handles;
    };
    callbacks.pointer_up = [](void *c, const WSUPointerEvent *e) {
        auto p = static_cast<Probe *>(c);
        p->last = *e;
        g_log.push_back(p->name + ":up");
        return p->handles;
    };
    callbacks.pointer_moved = [](void *c, const WSUPointerEvent *e) {
        auto p = static_cast<Probe *>(c);
        p->last = *e;
        g_log.push_back(p->name + ":move");
        return p->handles;
    };
    callbacks.pointer_entered = [](void *c, const WSUPointerEvent *) { g_log.push_back(static_cast<Probe *>(c)->name + ":enter"); };
    callbacks.pointer_exited = [](void *c, const WSUPointerEvent *) { g_log.push_back(static_cast<Probe *>(c)->name + ":exit"); };
    callbacks.pointer_canceled = [](void *c) {
        auto p = static_cast<Probe *>(c);
        if (p->in_down) p->canceled_inside_down = true;
        g_log.push_back(p->name + ":cancel");
    };
    callbacks.focus_changed = [](void *c, bool has) {
        g_log.push_back(static_cast<Probe *>(c)->name + (has ? ":focus" : ":blur"));
    };
    return callbacks;
}

/// A container in `parent` at `frame` that logs as `name`.
Probe *probe(WSUElement parent, const char *name, WSURect frame, bool handles = true, WSUColor color = {0, 0, 0, 0})
{
    auto p = std::make_unique<Probe>();
    p->name = name;
    p->handles = handles;
    p->element = container(frame, color);
    WSUInputCallbacks callbacks = callbacks_for(p.get());
    wsu_element_set_input_callbacks(p->element, &callbacks);
    wsu_element_insert_child(parent, p->element, -1);
    wsu_release(p->element);
    g_probes.push_back(std::move(p));
    return g_probes.back().get();
}

/// Starts each test on an empty root.
WSUElement fresh_root()
{
    WSUElement root = wsu_window_root(g_window);
    while (true)
    {
        // Remove every child the previous test left.
        WSUElement any = nullptr;
        for (auto const &p : g_probes)
            if (wsu_element_window(p->element) == g_window) any = p->element;
        if (!any) break;
        wsu_retain(any);
        wsu_element_remove_from_parent(any);
        wsu_release(any);
    }
    g_probes.clear();
    g_log.clear();
    return root;
}

} // namespace

Task scenario_pointer()
{
    check(testing_pointer() != nullptr, "the bridge exports its test-only pointer entry");
    if (!testing_pointer()) co_return;
    // A window that is never shown: WinUI hit-tests its content all the same.
    g_window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_content_size(g_window, {300, 200});
    co_await NextTurn{};

    // Routing: a press goes to the deepest element and up until one handles it.
    WSUElement root = fresh_root();
    Probe *parent = probe(root, "P", {10, 10, 200, 150});
    Probe *child = probe(parent->element, "C", {20, 20, 50, 50}, false);
    press(40, 40);
    release(40, 40);
    check(take_log() == "C:down,P:down,C:up,P:up", "an unhandled press goes on to the parent");
    check(child->last.location.x == 10 && child->last.location.y == 10 && parent->last.location.x == 30 &&
              parent->last.window_location.x == 40,
          "each element gets the point in its own coordinates (child %.0f,%.0f; parent %.0f,%.0f)",
          child->last.location.x, child->last.location.y, parent->last.location.x, parent->last.location.y);
    child->handles = true;
    press(40, 40);
    release(40, 40);
    check(take_log() == "C:down,C:up", "a handled press stops at the child");

    // Click counting: a second press at once is a double press; its release
    // carries the count, a move carries 0. A press far away starts afresh.
    press(290, 190);
    release(290, 190);
    press(40, 40);
    release(40, 40);
    const int first = child->last.click_count;
    press(40, 40);
    const int second_down = child->last.click_count;
    release(40, 40);
    const int second_up = child->last.click_count;
    check(first == 1 && second_down == 2 && second_up == 2, "click counts: %d, then %d down and %d up", first, second_down,
          second_up);
    take_log();

    // Hit testing.
    root = fresh_root();
    Probe *back = probe(root, "back", {0, 0, 300, 200});
    // A coloured container with no callbacks is transparent to the pointer.
    WSUElement cover = container({0, 0, 100, 100}, red);
    wsu_element_insert_child(root, cover, -1);
    press(50, 50);
    release(50, 50);
    check(take_log() == "back:down,back:up", "a coloured container with no callbacks lets the press through");
    wsu_element_remove_from_parent(cover);
    wsu_release(cover);
    // Topmost child first.
    probe(root, "low", {100, 0, 100, 100});
    Probe *high = probe(root, "high", {150, 0, 100, 100});
    press(160, 50);
    release(160, 50);
    check(take_log() == "high:down,high:up", "overlapping children: the later one is hit");
    // Disabled, hidden and non-hit-testable elements are skipped with their subtrees.
    WSUElement holder = container({150, 0, 100, 100}, {0, 0, 0, 0});
    wsu_element_insert_child(root, holder, -1);
    wsu_release(holder);
    Probe *inside = probe(holder, "inside", {0, 0, 100, 100});
    wsu_element_set_enabled(holder, false);
    press(160, 50);
    release(160, 50);
    check(take_log() == "high:down,high:up", "a disabled container's subtree is skipped");
    wsu_element_set_enabled(holder, true);
    wsu_element_set_hidden(holder, true);
    press(160, 50);
    release(160, 50);
    check(take_log() == "high:down,high:up", "a hidden container's subtree is skipped");
    wsu_element_set_hidden(holder, false);
    wsu_element_set_hit_testable(holder, false);
    press(160, 50);
    release(160, 50);
    check(take_log() == "high:down,high:up", "a non-hit-testable container's subtree is skipped");
    wsu_element_set_hit_testable(holder, true);
    press(160, 50);
    release(160, 50);
    check(take_log() == "inside:down,inside:up", "and restored, it is hit again");
    (void)inside;
    // Children outside their parent's frame are still hit.
    Probe *little = probe(root, "small", {20, 120, 20, 20});
    Probe *outside = probe(little->element, "outside", {40, 0, 30, 20});
    press(70, 130);
    release(70, 130);
    check(take_log() == "outside:down,outside:up", "a child outside its parent's frame is hit");
    (void)outside;
    // A shape is hit over its whole frame, not only its path.
    WSUElement shape = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(shape, {200, 120, 80, 60});
    WSUPath dot = wsu_path_create();
    wsu_path_add_ellipse(dot, {30, 20, 20, 20});
    WSUPaint fill = solid(blue);
    wsu_shape_set(shape, dot, &fill, false, nullptr, nullptr);
    wsu_release(dot);
    auto shape_probe = std::make_unique<Probe>();
    shape_probe->name = "shape";
    shape_probe->element = shape;
    WSUInputCallbacks shape_callbacks = callbacks_for(shape_probe.get());
    wsu_element_set_input_callbacks(shape, &shape_callbacks);
    wsu_element_insert_child(root, shape, -1);
    wsu_release(shape);
    g_probes.push_back(std::move(shape_probe));
    press(205, 125);
    release(205, 125);
    check(take_log() == "shape:down,shape:up", "a shape is hit at its frame's corner, off its path");

    // Moves: with no button held only elements that track the pointer hear them.
    root = fresh_root();
    Probe *outer = probe(root, "O", {10, 10, 200, 150}, false);
    Probe *inner = probe(outer->element, "I", {50, 50, 50, 50}, false);
    move(5, 5);
    take_log();
    move(70, 70);
    check(take_log().empty(), "with no button held, elements that do not track get no moves");
    wsu_element_set_tracks_pointer(outer->element, true);
    wsu_element_set_tracks_pointer(inner->element, true);
    move(5, 5);
    take_log();
    // Into the inner element at once: enters outermost first, then the move.
    move(70, 70);
    check(take_log() == "O:enter,I:enter,I:move,O:move", "entering: outer, inner, then the move up the chain");
    // Out of both at once: exits innermost first.
    move(250, 180);
    check(take_log() == "I:exit,O:exit", "leaving: inner first, then outer");
    move(70, 70);
    take_log();
    leave();
    check(take_log() == "I:exit,O:exit", "the pointer leaving the window exits innermost first");

    // Capture: moves and the release go to the capturing element, hover is
    // frozen, and it catches up after the release.
    root = fresh_root();
    Probe *grabber = probe(root, "G", {10, 10, 50, 50});
    Probe *other = probe(root, "B", {100, 10, 50, 50});
    wsu_element_set_tracks_pointer(other->element, true);
    grabber->on_down = [&] { wsu_element_capture_pointer(grabber->element); };
    move(20, 20);
    press(20, 20);
    move(120, 20);
    release(120, 20);
    check(take_log() == "G:down,G:move,G:up,B:enter", "a captured pointer's moves and release go to the capturer");
    grabber->on_down = nullptr;
    wsu_element_capture_pointer(grabber->element);
    check(std::strstr(wsu_last_error_message(), "no pointer button") != nullptr, "capture with no button held fails: %s",
          wsu_last_error_message());

    // Cancelling a press: the element that handled it hears pointer_canceled
    // once, and the release reaches no element.
    struct Cause
    {
        const char *name;
        std::function<void(Probe *)> act;
        std::function<void(Probe *)> undo;
    };
    std::vector<Cause> causes = {
        {"removed from its parent",
         [](Probe *p) { wsu_retain(p->element); wsu_element_remove_from_parent(p->element); },
         [](Probe *p) { wsu_element_insert_child(wsu_window_root(g_window), p->element, -1); wsu_release(p->element); }},
        {"hidden", [](Probe *p) { wsu_element_set_hidden(p->element, true); },
         [](Probe *p) { wsu_element_set_hidden(p->element, false); }},
        {"disabled", [](Probe *p) { wsu_element_set_enabled(p->element, false); },
         [](Probe *p) { wsu_element_set_enabled(p->element, true); }},
        {"its parent hidden", [](Probe *p) { wsu_element_set_hidden(wsu_window_root(g_window), true); },
         [](Probe *p) { wsu_element_set_hidden(wsu_window_root(g_window), false); }},
        {"the window hidden", [](Probe *) { wsu_window_hide(g_window); }, [](Probe *) {}},
        {"the pointer taken by the system", [](Probe *) { system_cancel(); }, [](Probe *) {}},
    };
    for (auto const &cause : causes)
    {
        root = fresh_root();
        Probe *target = probe(root, "T", {10, 10, 80, 80});
        Probe *behind = probe(root, "U", {0, 0, 5, 5});
        (void)behind;
        press(30, 30);
        cause.act(target);
        release(30, 30);
        const std::string log = take_log();
        check(log == "T:down,T:cancel", "%s: the handler hears pointer_canceled once, and not the release (%s)",
              cause.name, log.c_str());
        cause.undo(target);
    }

    // The capturing element hears it too, when it is not the handler.
    root = fresh_root();
    Probe *handler = probe(root, "H", {0, 0, 200, 200});
    Probe *capturer = probe(handler->element, "K", {10, 10, 50, 50}, false);
    capturer->on_down = [&] { wsu_element_capture_pointer(capturer->element); };
    press(20, 20);
    wsu_element_set_enabled(handler->element, false);
    release(20, 20);
    std::string log = take_log();
    check(log == "K:down,H:down,H:cancel,K:cancel" || log == "K:down,H:down,K:cancel,H:cancel",
          "the handler and the capturer each hear it once (%s)", log.c_str());
    wsu_element_set_enabled(handler->element, true);

    // A cancel a callback causes arrives after that callback returns.
    root = fresh_root();
    Probe *self_hiding = probe(root, "S", {10, 10, 50, 50});
    self_hiding->on_down = [&] { wsu_element_set_hidden(self_hiding->element, true); };
    press(20, 20);
    release(20, 20);
    check(take_log() == "S:down,S:cancel" && !self_hiding->canceled_inside_down,
          "a cancel caused inside pointer_down is delivered after it returns");

    // A minimized and a closed window cancel their press too. These need a
    // window on screen: a little one, never activated.
    for (int closing = 0; closing < 2; ++closing)
    {
        WSUWindow shown = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleMinimizable, nullptr);
        wsu_window_set_title(shown, "WSU pointer cancel test");
        wsu_window_set_content_size(shown, {120, 80});
        wsu_window_show(shown, false);
        co_await Delay{250};
        WSUWindow saved = g_window;
        g_window = shown;
        g_probes.clear();
        Probe *target = probe(wsu_window_root(shown), "W", {0, 0, 120, 80});
        press(20, 20);
        if (closing) wsu_window_close(shown);
        else wsu_window_minimize(shown);
        co_await Delay{250};
        log = take_log();
        check(log == "W:down,W:cancel", "the window %s: the press is cancelled (%s)", closing ? "closed" : "minimized",
              log.c_str());
        (void)target;
        g_probes.clear();
        if (!closing) release(20, 20);
        wsu_window_close(shown);
        release(20, 20);
        wsu_release(shown);
        g_window = saved;
    }

    // Focus: taken at once, in a window that is not shown, and lost when the
    // element can no longer hold it, with nothing focused in its place.
    root = fresh_root();
    Probe *first_field = probe(root, "F1", {0, 0, 50, 20});
    Probe *second_field = probe(root, "F2", {0, 30, 50, 20});
    wsu_element_set_focusable(first_field->element, true);
    wsu_element_set_focusable(second_field->element, true);
    const bool took = wsu_element_focus(first_field->element);
    check(took && wsu_window_focused_element(g_window) == first_field->element,
          "focus in a window never shown succeeds and is reported at once");
    co_await NextTurn{};
    check(take_log() == "F1:focus", "focus_changed(true) arrives");
    wsu_element_focus(second_field->element);
    check(wsu_window_focused_element(g_window) == second_field->element && take_log() == "F1:blur,F2:focus",
          "moving focus: the old element hears false, then the new one true");
    wsu_element_set_hidden(second_field->element, true);
    check(wsu_window_focused_element(g_window) == nullptr && take_log() == "F2:blur",
          "a focused element that is hidden loses focus, and nothing else takes it");
    wsu_element_set_hidden(second_field->element, false);
    check(!wsu_element_focus(wsu_window_root(g_window)), "an element that is not focusable is refused");
    wsu_element_set_enabled(first_field->element, false);
    check(!wsu_element_focus(first_field->element), "a disabled element is refused");
    wsu_element_set_enabled(first_field->element, true);
    wsu_element_focus(first_field->element);
    take_log();
    wsu_element_set_focusable(first_field->element, false);
    check(wsu_window_focused_element(g_window) == nullptr && take_log() == "F1:blur",
          "an element made unfocusable loses focus");

    fresh_root();
    wsu_window_close(g_window);
    wsu_release(g_window);
    g_window = nullptr;
}

} // namespace bridge_tests
