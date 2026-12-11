// DragDropTests.cpp: drop targets, drags from another app, and drags the app
// starts, in the headless platform's order of callbacks.
//
// A real drag follows the real pointer, so these move drags through
// `wsu_testing_drag`, which enters the bridge's drag handling where WinUI's
// drag events do. Another app's data comes through a WinRT DataPackage, as
// WinUI delivers it, and is read when the drag comes in. The system's own
// drag loop is left to a person.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingDrag = int32_t (*)(WSUWindow, int32_t, WSUPoint, const WSUDataItem *, int32_t, uint32_t);
using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);

TestingDrag testing_drag()
{
    static auto function = reinterpret_cast<TestingDrag>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_drag"));
    return function;
}

TestingPointer testing_pointer()
{
    static auto function =
        reinterpret_cast<TestingPointer>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_pointer"));
    return function;
}

std::vector<std::string> g_log;
WSUWindow g_window = nullptr;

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

Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 50) co_await Delay{50};
}

struct Target
{
    std::string name;
    uint32_t operation = WSUDragOperationCopy;
    bool accepts = true;
    WSUElement element = nullptr;
    /// What `entered` could read of the text.
    WSUStatus read_in_entered = 0;
};

std::vector<std::unique_ptr<Target>> g_targets;

std::string read_text(WSUDragSession session, const char *type = "public.utf8-plain-text")
{
    std::string text;
    wsu_drag_read(session, type,
                  [](void *c, const uint8_t *b, size_t n) {
                      if (b) static_cast<std::string *>(c)->assign(reinterpret_cast<const char *>(b), n);
                  },
                  &text);
    return text;
}

std::string at(const char *what, WSUPoint p)
{
    char text[64];
    std::snprintf(text, sizeof text, "%s(%.0f, %.0f)", what, p.x, p.y);
    return text;
}

Target *drop_target(const char *name, WSURect frame, WSUElement parent = nullptr, uint32_t operation = WSUDragOperationCopy,
                    bool accepts = true)
{
    auto t = std::make_unique<Target>();
    t->name = name;
    t->operation = operation;
    t->accepts = accepts;
    t->element = container(frame, {0, 0, 0, 0});
    WSUDropCallbacks callbacks{};
    callbacks.context = t.get();
    callbacks.entered = [](void *c, WSUDragSession s, WSUPoint p, uint32_t) {
        auto self = static_cast<Target *>(c);
        g_log.push_back(self->name + "." + at("entered", p));
        std::string ignored;
        self->read_in_entered = wsu_drag_read(s, "public.utf8-plain-text", [](void *, const uint8_t *, size_t) {}, nullptr);
        return self->operation;
    };
    callbacks.updated = [](void *c, WSUDragSession, WSUPoint p, uint32_t) {
        auto self = static_cast<Target *>(c);
        g_log.push_back(self->name + "." + at("updated", p));
        return self->operation;
    };
    callbacks.exited = [](void *c, WSUDragSession) { g_log.push_back(static_cast<Target *>(c)->name + ".exited"); };
    callbacks.dropped = [](void *c, WSUDragSession s, WSUPoint p, uint32_t operation) {
        auto self = static_cast<Target *>(c);
        g_log.push_back(self->name + "." + at("dropped", p) + " " + std::to_string(operation) + " " + read_text(s));
        return self->accepts;
    };
    callbacks.ended = [](void *c) { g_log.push_back(static_cast<Target *>(c)->name + ".ended"); };
    wsu_element_set_drop_callbacks(t->element, &callbacks);
    wsu_element_insert_child(parent ? parent : wsu_window_root(g_window), t->element, -1);
    wsu_release(t->element);
    g_targets.push_back(std::move(t));
    return g_targets.back().get();
}

void clear_targets()
{
    for (auto const &t : g_targets)
    {
        if (wsu_element_window(t->element) != g_window) continue;
        wsu_retain(t->element);
        wsu_element_remove_from_parent(t->element);
        wsu_release(t->element);
    }
    g_targets.clear();
    g_log.clear();
}

WSUDataItem text_item(const char *text)
{
    return {"public.utf8-plain-text", reinterpret_cast<const uint8_t *>(text), std::strlen(text)};
}

/// Another app's drag comes in. Its data is read first, so its target hears
/// `entered` a turn or two later.
Task begin(WSUPoint p, const WSUDataItem *items, int32_t count, uint32_t allowed = WSUDragOperationCopy)
{
    testing_drag()(g_window, 0, p, items, count, allowed);
    co_await Delay{150};
}
int32_t move(WSUPoint p) { return testing_drag()(g_window, 1, p, nullptr, 0, 0); }
int32_t drop(WSUPoint p) { return testing_drag()(g_window, 2, p, nullptr, 0, 0); }
int32_t cancel() { return testing_drag()(g_window, 3, {}, nullptr, 0, 0); }

/// Another app's drop completes once its data is read: a turn or two later.
Task dropped(WSUPoint p)
{
    drop(p);
    co_await wait_until([] { return !g_log.empty() && g_log.back().find(".ended") != std::string::npos; }, 2000);
}

} // namespace

Task scenario_drag_and_drop()
{
    if (!check(testing_drag() != nullptr && testing_pointer() != nullptr, "the bridge exports its test-only drag entry"))
        co_return;
    g_window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(g_window, "WSU bridge drag test");
    wsu_window_set_content_size(g_window, {400, 300});
    wsu_window_set_frame(g_window, {140, 140, wsu_window_frame(g_window).width, wsu_window_frame(g_window).height});
    wsu_window_show(g_window, false);
    co_await Delay{300};
    WSUDataItem hello = text_item("hello");

    // Entered, updated, dropped, ended, in order; the data is read at the drop.
    Target *t = drop_target("t", {100, 100, 100, 100});
    co_await begin({10, 10}, &hello, 1, WSUDragOperationCopy | WSUDragOperationMove);
    check(g_log.empty(), "a drag outside any target reaches none");
    check(move({150, 150}) == WSUDragOperationCopy, "over the target: its operation");
    co_await dropped({160, 160});
    check(take_log() == "t.entered(50, 50),t.updated(60, 60),t.updated(60, 60),t.dropped(60, 60) 1 hello,t.ended",
          "entered, updated at the last move and at the drop, dropped with the data, ended");
    check(t->read_in_entered == 0, "another app's data can be read when the drag comes in");
    clear_targets();

    // Between targets: one is exited, the other entered.
    drop_target("a", {0, 0, 100, 100});
    drop_target("b", {200, 0, 100, 100});
    co_await begin({10, 10}, &hello, 1);
    move({210, 10});
    move({300, 290});
    co_await dropped({220, 20});
    check(take_log() == "a.entered(10, 10),a.exited,b.entered(10, 10),b.exited,b.entered(20, 20),b.updated(20, 20),"
                        "b.dropped(20, 20) 1 hello,a.ended,b.ended",
          "moving between targets exits one and enters the other; every target entered hears ended");
    clear_targets();

    // A target that refuses gets no drop, as the system's drag gives it none:
    // it is exited. One that declines the drop performs nothing.
    drop_target("none", {0, 0, 100, 100}, nullptr, WSUDragOperationNone);
    co_await begin({10, 10}, &hello, 1);
    co_await dropped({10, 10});
    check(take_log() == "none.entered(10, 10),none.updated(10, 10),none.exited,none.ended",
          "a refusing target is exited, with no drop");
    drop_target("declines", {200, 0, 100, 100}, nullptr, WSUDragOperationCopy, false);
    co_await begin({210, 10}, &hello, 1);
    co_await dropped({210, 10});
    check(take_log() == "declines.entered(10, 10),declines.updated(10, 10),declines.updated(10, 10),"
                        "declines.dropped(10, 10) 1 hello,declines.ended",
          "a declined drop still ends");
    clear_targets();

    // The operation is limited to the allowed ones; cancelling exits and ends.
    drop_target("t", {0, 0, 100, 100}, nullptr, WSUDragOperationCopy | WSUDragOperationMove);
    co_await begin({10, 10}, &hello, 1, WSUDragOperationMove);
    check(move({10, 10}) == WSUDragOperationMove, "limited to the allowed operations");
    cancel();
    check(take_log() == "t.entered(10, 10),t.updated(10, 10),t.exited,t.ended",
          "cancelling exits the target and ends the drag");
    clear_targets();

    // Targets are found by hit testing among elements with drop callbacks.
    Target *outer = drop_target("outer", {0, 0, 200, 200});
    drop_target("inner", {50, 50, 50, 50}, outer->element);
    Target *hidden = drop_target("hidden", {0, 0, 200, 200});
    wsu_element_set_hidden(hidden->element, true);
    WSUElement clicks = container({0, 0, 400, 300}, {0, 0, 0, 0});
    WSUInputCallbacks pointer{};
    pointer.pointer_down = [](void *, const WSUPointerEvent *) { return true; };
    wsu_element_set_input_callbacks(clicks, &pointer);
    wsu_element_insert_child(wsu_window_root(g_window), clicks, -1);
    co_await begin({60, 60}, &hello, 1);
    move({10, 10});
    cancel();
    check(take_log() == "inner.entered(10, 10),inner.exited,outer.entered(10, 10),outer.exited,inner.ended,outer.ended",
          "the deepest target under the point, skipping hidden ones and elements without drop callbacks");
    wsu_element_remove_from_parent(clicks);
    wsu_release(clicks);
    clear_targets();

    // Types and data: text, an image and a type of the app's own.
    uint8_t pixels[16] = {0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255};
    WSUImage image = wsu_image_create_pixels(pixels, 2, 2, 8, WSUPixelFormatBGRA8Premultiplied, 1);
    static std::vector<uint8_t> png;
    wsu_image_encode(image, "public.png", 1,
                     [](void *, const uint8_t *b, size_t n) { png.assign(b, b + n); }, nullptr);
    const char thing[] = "\x01\x02\x00\x03";
    WSUDataItem items[] = {hello, {"public.png", png.data(), png.size()}, {"com.example.thing", reinterpret_cast<const uint8_t *>(thing), 4}};
    static std::vector<std::string> types;
    static std::string thing_read;
    static size_t png_read = 0;
    types.clear();
    WSUElement reader = container({0, 0, 100, 100}, {0, 0, 0, 0});
    WSUDropCallbacks reading{};
    reading.entered = [](void *, WSUDragSession s, WSUPoint, uint32_t) -> uint32_t {
        for (int32_t i = 0; i < wsu_drag_type_count(s); ++i) types.push_back(wsu_drag_type(s, i));
        return WSUDragOperationCopy;
    };
    reading.dropped = [](void *, WSUDragSession s, WSUPoint, uint32_t) {
        thing_read = read_text(s, "com.example.thing");
        std::string image_bytes = read_text(s, "public.png");
        png_read = image_bytes.size();
        g_log.push_back("reader.ended");
        return true;
    };
    wsu_element_set_drop_callbacks(reader, &reading);
    wsu_element_insert_child(wsu_window_root(g_window), reader, -1);
    co_await begin({10, 10}, items, 3);
    co_await dropped({10, 10});
    check(types.size() >= 3 && std::find(types.begin(), types.end(), "public.utf8-plain-text") != types.end() &&
              std::find(types.begin(), types.end(), "public.png") != types.end() &&
              std::find(types.begin(), types.end(), "com.example.thing") != types.end(),
          "the session offers each type (%zu)", types.size());
    check(thing_read == std::string(thing, 4), "a type of the app's own arrives byte for byte (%zu bytes)", thing_read.size());
    check(png_read > 8, "the image arrives as PNG (%zu bytes)", png_read);
    wsu_element_remove_from_parent(reader);
    wsu_release(reader);
    wsu_release(image);
    g_log.clear();

    // A drag the app starts: from a pointer callback, it cancels the press;
    // over the app's own targets its data can be read at once.
    Target *target = drop_target("t", {200, 0, 100, 100});
    static WSUElement source = nullptr;
    static int started = -1;
    static std::vector<uint32_t> completions;
    source = container({0, 0, 100, 100}, {0, 0, 0, 0});
    WSUInputCallbacks source_callbacks{};
    source_callbacks.pointer_down = [](void *, const WSUPointerEvent *) {
        g_log.push_back("source.down");
        WSUDataItem item = text_item("hello");
        started = wsu_drag_begin(source, &item, 1, nullptr, nullptr, WSUDragOperationCopy,
                                 [](void *, uint32_t operation) {
                                     completions.push_back(operation);
                                     g_log.push_back("completed(" + std::to_string(operation) + ")");
                                 },
                                 nullptr);
        return true;
    };
    source_callbacks.pointer_up = [](void *, const WSUPointerEvent *) {
        g_log.push_back("source.up");
        return true;
    };
    source_callbacks.pointer_canceled = [](void *) { g_log.push_back("source.canceled"); };
    wsu_element_set_input_callbacks(source, &source_callbacks);
    wsu_element_insert_child(wsu_window_root(g_window), source, -1);
    WSUDataItem item = hello;
    // (Without a button held wsu_drag_begin refuses, since the system would
    // drop at once wherever the pointer is. Not checked here: if the user
    // happened to hold a button, a real drag would start.)
    testing_drag()(nullptr, 4, {}, nullptr, 0, 0);
    testing_pointer()(g_window, 0, {10, 10}, WSUPointerButtonPrimary);
    check(started == 0, "wsu_drag_begin succeeds in a pointer callback");
    check(take_log() == "source.down,source.canceled", "the drag cancels the press once the callback returns");
    check(wsu_drag_begin(source, &item, 1, nullptr, nullptr, WSUDragOperationCopy, nullptr, nullptr) != 0,
          "no second drag while one is in progress");
    move({250, 50});
    check(target->read_in_entered == 0, "the app's own data can be read before the drop");
    drop({260, 50});
    testing_pointer()(g_window, 2, {260, 50}, WSUPointerButtonPrimary);
    check(take_log() == "t.entered(50, 50),t.updated(60, 50),t.updated(60, 50),t.dropped(60, 50) 1 hello,t.ended,"
                        "completed(1)",
          "dropped, ended, then the source's completion; no pointer_up reaches the source");
    WSUElement detached = container({0, 0, 10, 10}, red);
    check(wsu_drag_begin(detached, &item, 1, nullptr, nullptr, WSUDragOperationCopy, nullptr, nullptr) != 0,
          "an element in no window starts no drag");
    check(wsu_drag_begin(source, nullptr, 0, nullptr, nullptr, WSUDragOperationCopy, nullptr, nullptr) != 0,
          "there must be something to drag");
    wsu_release(detached);
    clear_targets();

    wsu_window_close(g_window);
    wsu_release(g_window);
    wsu_release(source);
    g_window = nullptr;
}

} // namespace bridge_tests
