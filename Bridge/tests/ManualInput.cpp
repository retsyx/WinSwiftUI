// ManualInput.cpp: a manual test for the input paths the automated tests
// cannot reach without synthesizing real input. Run it, follow the prompts in
// the console, and compare what it prints with what you did.
//
//   Bridge\build\Release\ManualInput.exe
//
// The window shows:
//   * a red box that handles presses (it does not pass them on),
//   * a green box that does not handle them (its parent, the grey panel,
//     receives them too),
//   * a transparent box with tracking on (enter, exit and moves with no
//     button held are printed),
//   * a blue box that is focusable (click it, then type).
// Scroll the wheel or pinch over any box; hold modifiers; close the window
// to see should_close (it asks once, then allows).
#include <windows.h>

#include <cstdio>
#include <cstring>

#include "WSUBridge.h"

namespace {

const char *name_of(void *context)
{
    return static_cast<const char *>(context);
}

void print_pointer(const char *what, void *context, const WSUPointerEvent *e)
{
    std::printf("%-8s %-12s at (%.1f, %.1f) window (%.1f, %.1f) button %u buttons %u modifiers 0x%x clicks %d device %d\n",
                name_of(context), what, e->location.x, e->location.y, e->window_location.x, e->window_location.y, e->button,
                e->buttons, e->modifiers, e->click_count, static_cast<int>(e->device));
    std::fflush(stdout);
}

WSUInputCallbacks callbacks_for(const char *name, bool handles)
{
    WSUInputCallbacks callbacks{};
    callbacks.context = const_cast<char *>(name);
    if (handles)
    {
        callbacks.pointer_down = [](void *c, const WSUPointerEvent *e) { print_pointer("down", c, e); return true; };
        callbacks.pointer_up = [](void *c, const WSUPointerEvent *e) { print_pointer("up", c, e); return true; };
        callbacks.pointer_moved = [](void *c, const WSUPointerEvent *e) { print_pointer("moved", c, e); return true; };
        callbacks.scrolled = [](void *c, const WSUScrollEvent *e) {
            std::printf("%-8s scrolled     dx %.1f dy %.1f precise %d modifiers 0x%x\n", name_of(c), e->delta_x, e->delta_y,
                        e->is_precise, e->modifiers);
            std::fflush(stdout);
            return true;
        };
        callbacks.key_down = [](void *c, const WSUKeyEvent *e) {
            std::printf("%-8s key down     vk 0x%02x scan 0x%02x chars \"%s\" unmodified \"%s\" modifiers 0x%x repeat %d\n",
                        name_of(c), e->virtual_key, e->scan_code, e->characters, e->characters_ignoring_modifiers,
                        e->modifiers, e->is_repeat);
            std::fflush(stdout);
            return true;
        };
        callbacks.key_up = [](void *c, const WSUKeyEvent *e) {
            std::printf("%-8s key up       vk 0x%02x\n", name_of(c), e->virtual_key);
            std::fflush(stdout);
            return true;
        };
    }
    else
    {
        callbacks.pointer_down = [](void *c, const WSUPointerEvent *e) { print_pointer("down (pass)", c, e); return false; };
        callbacks.pointer_up = [](void *c, const WSUPointerEvent *e) { print_pointer("up (pass)", c, e); return false; };
        callbacks.scrolled = [](void *c, const WSUScrollEvent *e) {
            std::printf("%-8s scrolled     dx %.1f dy %.1f (pass)\n", name_of(c), e->delta_x, e->delta_y);
            std::fflush(stdout);
            return false;
        };
    }
    callbacks.pointer_entered = [](void *c, const WSUPointerEvent *e) { print_pointer("entered", c, e); };
    callbacks.pointer_exited = [](void *c, const WSUPointerEvent *e) { print_pointer("exited", c, e); };
    callbacks.pointer_canceled = [](void *c) {
        std::printf("%-8s canceled\n", name_of(c));
        std::fflush(stdout);
    };
    callbacks.magnified = [](void *c, const WSUMagnifyEvent *e) {
        std::printf("%-8s magnified    %.3f at (%.1f, %.1f)\n", name_of(c), e->magnification, e->location.x, e->location.y);
        std::fflush(stdout);
        return true;
    };
    callbacks.modifiers_changed = [](void *c, uint32_t modifiers) {
        std::printf("%-8s modifiers    0x%x\n", name_of(c), modifiers);
        std::fflush(stdout);
    };
    callbacks.focus_changed = [](void *c, bool focused) {
        std::printf("%-8s focus        %s\n", name_of(c), focused ? "gained" : "lost");
        std::fflush(stdout);
    };
    return callbacks;
}

WSUElement box(WSUElement parent, WSURect frame, WSUColor color, const char *name, bool handles)
{
    WSUElement element = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(element, frame);
    wsu_element_set_background(element, color);
    WSUInputCallbacks callbacks = callbacks_for(name, handles);
    wsu_element_set_input_callbacks(element, &callbacks);
    wsu_element_insert_child(parent, element, -1);
    return element;
}

int g_close_requests = 0;

void launched(void *)
{
    WSUWindowCallbacks window_callbacks{};
    window_callbacks.should_close = [](void *) {
        std::printf("window   should_close (%s)\n", g_close_requests == 0 ? "refusing once" : "allowing");
        std::fflush(stdout);
        return g_close_requests++ > 0;
    };
    window_callbacks.closed = [](void *) {
        std::printf("window   closed\n");
        std::fflush(stdout);
        ExitProcess(0);
    };
    window_callbacks.activation_changed = [](void *, bool active) {
        std::printf("window   %s\n", active ? "activated" : "deactivated");
        std::fflush(stdout);
    };
    window_callbacks.resized = [](void *, WSUSize size) {
        std::printf("window   resized to %.1f x %.1f\n", size.width, size.height);
        std::fflush(stdout);
    };
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleMinimizable |
                                             WSUWindowStyleResizable,
                                         &window_callbacks);
    wsu_window_set_title(window, "WSU bridge manual input test");
    wsu_window_set_content_size(window, {480, 320});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, {1, 1, 1, 1});

    WSUElement panel = box(root, {20, 20, 440, 280}, {0.85f, 0.85f, 0.85f, 1}, "panel", true);
    box(panel, {20, 20, 120, 80}, {0.9f, 0.2f, 0.2f, 1}, "red", true);
    box(panel, {160, 20, 120, 80}, {0.2f, 0.7f, 0.3f, 1}, "green", false);
    WSUElement tracked = box(panel, {300, 20, 120, 80}, {0, 0, 0, 0}, "tracked", true);
    wsu_element_set_tracks_pointer(tracked, true);
    WSUElement focusable = box(panel, {20, 140, 400, 60}, {0.2f, 0.4f, 0.9f, 1}, "blue", true);
    wsu_element_set_focusable(focusable, true);
    wsu_element_set_cursor(focusable, WSUCursorIBeam);
    wsu_element_set_tooltip(focusable, "Click, then type");
    wsu_window_set_key_preview(
        window,
        [](void *, const WSUKeyEvent *e, bool down) {
            std::printf("preview  key %s vk 0x%02x\n", down ? "down" : "up", e->virtual_key);
            std::fflush(stdout);
            return false;
        },
        nullptr);

    std::printf("Manual input test. Press, drag, scroll and type over the boxes; close the window twice to end.\n");
    std::fflush(stdout);
    wsu_window_show(window, true);
    wsu_element_focus(focusable);
}

} // namespace

int main()
{
    WSUApplicationOptions options{};
    options.display_name = "WSU manual input";
    WSUApplicationCallbacks callbacks{};
    callbacks.launched = launched;
    const WSUStatus status = wsu_application_run(&options, &callbacks);
    std::printf("wsu_application_run failed: 0x%08X %s\n", static_cast<unsigned>(status), wsu_last_error_message());
    return 1;
}
