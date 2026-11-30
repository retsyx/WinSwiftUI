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
//
// A second window holds stock controls, fields and a scroll element over a
// panel that prints its presses: click and drag them with the mouse, with
// touch and with a touchpad, type into the fields and undo (Ctrl+Z), and
// check that the panel hears nothing of what a control takes, that only the
// primary button operates a control, and that what is printed matches.
//
// The program waits for the automated tests' lock (Global\WSUBridgeTests),
// since it activates its windows.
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

// MARK: Controls

WSUControlCallbacks control_callbacks(const char *name)
{
    WSUControlCallbacks c{};
    c.context = const_cast<char *>(name);
    c.activated = [](void *x) { std::printf("%-8s activated\n", name_of(x)); std::fflush(stdout); };
    c.value_changed = [](void *x, double v) { std::printf("%-8s value %g\n", name_of(x), v); std::fflush(stdout); };
    c.text_changed = [](void *x, const char *t) { std::printf("%-8s text \"%s\"\n", name_of(x), t); std::fflush(stdout); };
    c.editing_changed = [](void *x, bool e) { std::printf("%-8s editing %s\n", name_of(x), e ? "began" : "ended"); std::fflush(stdout); };
    c.color_changed = [](void *x, WSUColor k) {
        std::printf("%-8s colour %.2f %.2f %.2f %.2f\n", name_of(x), k.red, k.green, k.blue, k.alpha);
        std::fflush(stdout);
    };
    c.command = [](void *x, const WSUKeyEvent *e) {
        std::printf("%-8s command vk 0x%02x\n", name_of(x), e->virtual_key);
        std::fflush(stdout);
        return false;
    };
    c.selection_changed = [](void *x, int32_t location, int32_t length) {
        std::printf("%-8s selection %d+%d\n", name_of(x), location, length);
        std::fflush(stdout);
    };
    return c;
}

WSUElement control(WSUElement parent, WSUElementKind kind, WSURect frame, const char *name)
{
    WSUElement element = wsu_element_create(kind);
    wsu_element_set_frame(element, frame);
    WSUControlCallbacks callbacks = control_callbacks(name);
    wsu_control_set_callbacks(element, &callbacks);
    wsu_element_insert_child(parent, element, -1);
    return element;
}

void show_controls()
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleMinimizable | WSUWindowStyleResizable, nullptr);
    wsu_window_set_title(window, "WSU bridge manual controls test");
    wsu_window_set_content_size(window, {480, 420});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, {1, 1, 1, 1});
    WSUElement panel = box(root, {10, 10, 460, 400}, {0.93f, 0.93f, 0.93f, 1}, "panel", true);
    WSUElement button = control(panel, WSUElementButton, {10, 10, 100, 32}, "button");
    wsu_control_set_title(button, "Press");
    WSUElement toggle = control(panel, WSUElementToggle, {120, 10, 160, 40}, "toggle");
    wsu_control_set_title(toggle, "Toggle");
    WSUElement check_box = control(panel, WSUElementCheckBox, {290, 10, 150, 32}, "check");
    wsu_control_set_title(check_box, "Check");
    WSUElement slider = control(panel, WSUElementSlider, {10, 60, 200, 32}, "slider");
    wsu_control_set_range(slider, 0, 10, 1);
    WSUElement stepper = control(panel, WSUElementStepper, {220, 60, 20, 32}, "stepper");
    wsu_control_set_range(stepper, 0, 10, 1);
    WSUElement picker = control(panel, WSUElementPicker, {250, 60, 140, 32}, "picker");
    const char *items[] = {"One", "Two", "Three"};
    wsu_control_set_items(picker, items, 3);
    WSUElement segmented = control(panel, WSUElementSegmented, {10, 100, 300, 40}, "segment");
    wsu_control_set_items(segmented, items, 3);
    control(panel, WSUElementColorWell, {320, 100, 60, 32}, "well");
    WSUElement field = control(panel, WSUElementTextField, {10, 150, 200, 32}, "field");
    wsu_field_set_placeholder(field, "Type, then Enter");
    control(panel, WSUElementSecureField, {220, 150, 200, 32}, "secure");
    control(panel, WSUElementTextEditor, {10, 190, 200, 90}, "editor");
    WSUElement scroll = wsu_element_create(WSUElementScroll);
    wsu_element_set_frame(scroll, {220, 190, 200, 190});
    WSUScrollCallbacks scroll_callbacks{};
    scroll_callbacks.offset_changed = [](void *, WSUPoint p) { std::printf("scroll   offset %.1f, %.1f\n", p.x, p.y); std::fflush(stdout); };
    scroll_callbacks.interaction_changed = [](void *, bool on) { std::printf("scroll   %s\n", on ? "began" : "ended"); std::fflush(stdout); };
    wsu_scroll_set_callbacks(scroll, &scroll_callbacks);
    wsu_scroll_set_axes(scroll, true, true);
    wsu_element_insert_child(panel, scroll, -1);
    WSUElement content = box(scroll, {0, 0, 400, 600}, {0.8f, 0.9f, 1, 1}, "content", false);
    for (int i = 0; i < 5; ++i)
        box(content, {20.0 + i * 40, 20.0 + i * 110, 120, 60}, {0.2f + i * 0.15f, 0.5f, 0.8f - i * 0.15f, 1}, "item", true);
    wsu_element_set_frame(content, {0, 0, 400, 600});
    WSUElement progress = control(panel, WSUElementProgress, {10, 300, 200, 8}, "progress");
    wsu_progress_set_style(progress, true, false);
    wsu_window_show(window, false);
}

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
    show_controls();
}

} // namespace

int main()
{
    // One run at a time with the automated tests, which also activate windows.
    HANDLE lock = CreateMutexW(nullptr, FALSE, L"Global\\WSUBridgeTests");
    if (lock && WaitForSingleObject(lock, 0) == WAIT_TIMEOUT)
    {
        std::printf("Waiting for the automated tests to finish...\n");
        std::fflush(stdout);
        WaitForSingleObject(lock, INFINITE);
    }
    WSUApplicationOptions options{};
    options.display_name = "WSU manual input";
    WSUApplicationCallbacks callbacks{};
    callbacks.launched = launched;
    const WSUStatus status = wsu_application_run(&options, &callbacks);
    std::printf("wsu_application_run failed: 0x%08X %s\n", static_cast<unsigned>(status), wsu_last_error_message());
    return 1;
}
