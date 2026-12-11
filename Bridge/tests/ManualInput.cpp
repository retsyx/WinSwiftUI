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
// A third window has a menu bar, a context menu, a popover, a sheet, an
// alert, a drop target and a drag source: use the menus with the mouse, the
// keyboard and their shortcuts, right-click, dismiss the popover by clicking
// outside it and by Escape, drop files, text and images from File Explorer
// or a browser, drag the orange box out to another app and onto the blue
// box, and check that will_open comes before each menu opens and that what
// is printed matches. Dropped on a File Explorer window or the desktop, the
// orange box's drag also leaves a promised file (version 9), written half a
// second after the release; the drop waits for it.
//
// Version 2 (work package 3.16A): the first window prints its activation, the
// app's, live resizes, and which press activated it (click it from another
// app); it can be resized between 300 x 200 and 900 x 600, and maximized to
// 900 x 600; the panel has a context menu for the context-menu key and
// Shift+F10; the app has a blue icon and a "7" badge on the taskbar; a
// hover-only box over the second window's button and toggle prints enters
// and exits while they keep working; scroll and pinch events print their
// phases.
//
// Version 2 (work package 3.16B): a fourth window holds radio buttons, a
// toggle button, a mixed check box, a picker and segments with disabled
// items, an editor that does not wrap and one with wide text insets, a
// button whose menu has a section header and a destructive item, an alert
// with disabled buttons and a shortcut, and a row with custom actions for a
// screen reader.
//
// The program waits for the automated tests' lock (Global\WSUBridgeTests),
// since it activates its windows.
#include <windows.h>

#include <cstdarg>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#include "WSUBridge.h"

namespace {

const char *name_of(void *context)
{
    return static_cast<const char *>(context);
}

void print_pointer(const char *what, void *context, const WSUPointerEvent *e)
{
    std::printf("%-8s %-12s at (%.1f, %.1f) window (%.1f, %.1f) button %u buttons %u modifiers 0x%x clicks %d device %d%s\n",
                name_of(context), what, e->location.x, e->location.y, e->window_location.x, e->window_location.y, e->button,
                e->buttons, e->modifiers, e->click_count, static_cast<int>(e->device),
                e->activated_window ? " ACTIVATED THE WINDOW" : "");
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
            std::printf("%-8s scrolled     dx %.1f dy %.1f precise %d modifiers 0x%x phase %d momentum %d\n", name_of(c),
                        e->delta_x, e->delta_y, e->is_precise, e->modifiers, static_cast<int>(e->phase),
                        static_cast<int>(e->momentum_phase));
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
        std::printf("%-8s magnified    %.3f at (%.1f, %.1f) phase %d\n", name_of(c), e->magnification, e->location.x,
                    e->location.y, static_cast<int>(e->phase));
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
    // Version 2 (A1): a hover-only box over the button and the toggle. It
    // prints enters and exits, and the button and toggle still work under it.
    WSUElement hover = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(hover, {5, 5, 280, 50});
    WSUInputCallbacks hover_callbacks{};
    hover_callbacks.context = const_cast<char *>("hover");
    hover_callbacks.pointer_entered = [](void *c, const WSUPointerEvent *e) { print_pointer("entered", c, e); };
    hover_callbacks.pointer_exited = [](void *c, const WSUPointerEvent *e) { print_pointer("exited", c, e); };
    wsu_element_set_input_callbacks(hover, &hover_callbacks);
    wsu_element_set_tracks_pointer(hover, true);
    wsu_element_insert_child(panel, hover, -1);
    wsu_release(hover);
    wsu_window_show(window, false);
}

// MARK: Menus, presentations and drags (work package 3.14B)

void say(const char *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    std::vprintf(format, arguments);
    va_end(arguments);
    std::printf("\n");
    std::fflush(stdout);
}

WSUMenu logged_menu(const char *name)
{
    WSUMenuCallbacks callbacks{};
    callbacks.context = const_cast<char *>(name);
    callbacks.will_open = [](void *c) { say("menu     %s will_open", name_of(c)); };
    callbacks.chosen = [](void *c, uint64_t tag) { say("menu     %s chosen %llu", name_of(c), static_cast<unsigned long long>(tag)); };
    callbacks.closed = [](void *c) { say("menu     %s closed", name_of(c)); };
    return wsu_menu_create(name, &callbacks);
}

WSUMenuItem menu_item(const char *title, uint64_t tag, uint32_t key = 0, uint32_t modifiers = WSUModifierControl)
{
    WSUMenuItem item{};
    item.title = title;
    item.tag = tag;
    item.enabled = true;
    item.shortcut_key = key;
    item.shortcut_modifiers = key ? modifiers : 0;
    return item;
}

WSUElement g_menus_root = nullptr, g_popover_content = nullptr, g_sheet_content = nullptr;
WSUWindow g_menus_window = nullptr;
WSUPoint g_drag_start{};
bool g_drag_armed = false;

/// A coloured box whose press runs `action`.
WSUElement action_box(WSUElement parent, WSURect frame, WSUColor color, void (*action)(void *), const char *name)
{
    WSUElement element = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(element, frame);
    wsu_element_set_background(element, color);
    wsu_element_set_tooltip(element, name);
    WSUInputCallbacks callbacks{};
    callbacks.context = reinterpret_cast<void *>(action);
    callbacks.pointer_down = [](void *c, const WSUPointerEvent *e) {
        if (e->button != WSUPointerButtonPrimary) return false;
        reinterpret_cast<void (*)(void *)>(c)(nullptr);
        return true;
    };
    wsu_element_set_input_callbacks(element, &callbacks);
    wsu_element_insert_child(parent, element, -1);
    return element;
}

void show_menus_and_drags()
{
    g_menus_window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleMinimizable | WSUWindowStyleResizable, nullptr);
    wsu_window_set_title(g_menus_window, "WSU bridge manual menus and drags");
    wsu_window_set_content_size(g_menus_window, {480, 360});
    g_menus_root = wsu_window_root(g_menus_window);
    wsu_element_set_background(g_menus_root, {1, 1, 1, 1});

    // The menu bar: File (shortcuts, a toggle, a submenu) and Edit.
    WSUMenu recent = logged_menu("Recent");
    WSUMenuItem recent_items[] = {menu_item("design.lad", 31), menu_item("old.lad", 32)};
    wsu_menu_set_items(recent, recent_items, 2);
    WSUMenu file = logged_menu("File");
    WSUMenuItem grid = menu_item("Show grid", 13, 'G');
    grid.is_toggle = true;
    WSUMenuItem open_recent = menu_item("Open Recent", 14);
    open_recent.submenu = recent;
    WSUMenuItem separator{};
    separator.is_separator = true;
    WSUMenuItem file_items[] = {menu_item("New", 11, 'N'), menu_item("Open...", 12, 'O'), open_recent, separator, grid,
                                menu_item("Save As...", 15, 'S', WSUModifierControl | WSUModifierShift)};
    wsu_menu_set_items(file, file_items, 6);
    WSUMenu edit = logged_menu("Edit");
    WSUMenuItem copy = menu_item("Copy", 21, 'C');
    copy.enabled = false;
    copy.tooltip = "Disabled: the test never enables it";
    WSUMenuItem edit_items[] = {copy, menu_item("Select All", 22, 'A')};
    wsu_menu_set_items(edit, edit_items, 2);
    WSUMenu bar = logged_menu("Bar");
    WSUMenuItem file_entry = menu_item("File", 1), edit_entry = menu_item("Edit", 2);
    file_entry.submenu = file;
    edit_entry.submenu = edit;
    WSUMenuItem bar_items[] = {file_entry, edit_entry};
    wsu_menu_set_items(bar, bar_items, 2);
    wsu_window_set_menu_bar(g_menus_window, bar);

    // A right-click on the yellow box shows its context menu.
    WSUElement context_box = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(context_box, {20, 20, 140, 80});
    wsu_element_set_background(context_box, {1, 0.9f, 0.3f, 1});
    wsu_element_set_tooltip(context_box, "Right-click for a context menu");
    WSUMenu context = logged_menu("Context");
    WSUMenuItem context_items[] = {menu_item("Cut", 41, 'X'), menu_item("Paste", 42, 'V'), open_recent};
    wsu_menu_set_items(context, context_items, 3);
    wsu_element_set_context_menu(context_box, context);
    wsu_element_insert_child(g_menus_root, context_box, -1);

    // Presses on these show a popover, a sheet and an alert.
    g_popover_content = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(g_popover_content, {0, 0, 160, 90});
    wsu_element_set_background(g_popover_content, {0.7f, 0.85f, 1, 1});
    action_box(g_menus_root, {180, 20, 80, 80}, {0.4f, 0.6f, 1, 1},
               [](void *) {
                   WSUElement anchor = nullptr;
                   (void)anchor;
                   const WSUStatus status = wsu_popover_show(
                       g_popover_content, {160, 90}, g_menus_root, {180, 20, 80, 80}, WSUEdgeBottom,
                       [](void *) { say("popover  dismissed"); }, nullptr);
                   say("popover  shown (0x%08X): click outside it or press Escape", static_cast<unsigned>(status));
               },
               "Show a popover");
    g_sheet_content = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(g_sheet_content, {0, 0, 240, 120});
    wsu_element_set_background(g_sheet_content, {0.95f, 0.95f, 0.8f, 1});
    action_box(g_sheet_content, {80, 40, 80, 40}, {0.3f, 0.7f, 0.3f, 1},
               [](void *) {
                   wsu_sheet_dismiss(g_sheet_content);
                   say("sheet    dismissed");
               },
               "Dismiss the sheet");
    action_box(g_menus_root, {280, 20, 80, 80}, {0.6f, 0.9f, 0.6f, 1},
               [](void *) {
                   wsu_sheet_show(g_menus_window, g_sheet_content, {240, 120});
                   say("sheet    shown: the window behind it takes no input; press its green box");
               },
               "Show a sheet");
    action_box(g_menus_root, {380, 20, 80, 80}, {1, 0.6f, 0.6f, 1},
               [](void *) {
                   static const WSUAlertButton buttons[] = {{"Save", WSUAlertButtonDefault}, {"Cancel", WSUAlertButtonCancel},
                                                            {"Discard", WSUAlertButtonDestructive}};
                   WSUAlert alert{};
                   alert.style = WSUAlertStyleWarning;
                   alert.title = "Save changes?";
                   alert.message = "Choose any button; Escape cancels.";
                   alert.buttons = buttons;
                   alert.button_count = 3;
                   alert.suppression_title = "Don't ask again";
                   wsu_alert_show(g_menus_window, &alert,
                                  [](void *, int32_t index, bool suppressed) {
                                      say("alert    button %d suppressed %d", index, suppressed);
                                  },
                                  nullptr);
               },
               "Show an alert");

    // Drop files, text or an image from another app on the blue box; drag
    // the orange box out to another app (it offers text), or onto the blue box.
    WSUElement target = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(target, {20, 140, 200, 160});
    wsu_element_set_background(target, {0.6f, 0.75f, 1, 1});
    wsu_element_set_tooltip(target, "Drop here");
    WSUDropCallbacks drop{};
    drop.entered = [](void *, WSUDragSession s, WSUPoint p, uint32_t allowed) -> uint32_t {
        std::string types;
        for (int32_t i = 0; i < wsu_drag_type_count(s); ++i) types += std::string(i ? ", " : "") + wsu_drag_type(s, i);
        say("drop     entered at (%.0f, %.0f), allowed %u, types: %s", p.x, p.y, allowed, types.c_str());
        return allowed & WSUDragOperationCopy ? WSUDragOperationCopy : allowed & (0u - allowed);
    };
    drop.updated = [](void *, WSUDragSession, WSUPoint, uint32_t allowed) -> uint32_t {
        return allowed & WSUDragOperationCopy ? WSUDragOperationCopy : allowed & (0u - allowed);
    };
    drop.exited = [](void *, WSUDragSession) { say("drop     exited"); };
    drop.dropped = [](void *, WSUDragSession s, WSUPoint p, uint32_t operation) {
        say("drop     dropped at (%.0f, %.0f), operation %u", p.x, p.y, operation);
        for (const char *type : {"public.utf8-plain-text", "public.file-url", "public.png"})
            wsu_drag_read(s, type,
                          [](void *t, const uint8_t *b, size_t n) {
                              if (!b) return;
                              const bool text = std::strcmp(static_cast<const char *>(t), "public.png") != 0;
                              if (text) say("         %s: %.*s", static_cast<const char *>(t), static_cast<int>(n), b);
                              else say("         %s: %zu bytes", static_cast<const char *>(t), n);
                          },
                          const_cast<char *>(type));
        return true;
    };
    drop.ended = [](void *) { say("drop     ended"); };
    wsu_element_set_drop_callbacks(target, &drop);
    wsu_element_insert_child(g_menus_root, target, -1);

    WSUElement source = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(source, {260, 140, 200, 160});
    wsu_element_set_background(source, {1, 0.7f, 0.4f, 1});
    wsu_element_set_tooltip(source, "Drag me out");
    WSUInputCallbacks source_callbacks{};
    source_callbacks.context = source;
    source_callbacks.pointer_down = [](void *, const WSUPointerEvent *e) {
        g_drag_start = e->location;
        g_drag_armed = e->button == WSUPointerButtonPrimary;
        return true;
    };
    source_callbacks.pointer_moved = [](void *c, const WSUPointerEvent *e) {
        if (!g_drag_armed || std::abs(e->location.x - g_drag_start.x) + std::abs(e->location.y - g_drag_start.y) < 6) return true;
        g_drag_armed = false;
        static const char text[] = "Hello from the WSU bridge";
        WSUDataItem item{"public.utf8-plain-text", reinterpret_cast<const uint8_t *>(text), sizeof text - 1};
        WSUImage preview = wsu_image_create_symbol("Document", 32, 400);
        static const char *const names[] = {"Promised by the WSU bridge.txt"};
        WSUFilePromises promises{names, 1, nullptr,
                                 [](void *, int32_t, const char *path, void (*done)(void *, bool), void *done_context) {
                                     say("drag     writing the promised file at %s", path);
                                     wchar_t wide[MAX_PATH * 4];
                                     const bool named = MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, MAX_PATH * 4) > 0;
                                     std::thread([file = std::wstring(named ? wide : L""), done, done_context] {
                                         Sleep(500);
                                         static const char text[] = "Hello from the WSU bridge, promised.\r\n";
                                         HANDLE handle = CreateFileW(file.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW, 0, nullptr);
                                         DWORD written = 0;
                                         const bool ok = handle != INVALID_HANDLE_VALUE &&
                                                         WriteFile(handle, text, sizeof text - 1, &written, nullptr);
                                         if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
                                         done(done_context, ok);
                                     }).detach();
                                 }};
        const WSUStatus status = wsu_drag_begin(static_cast<WSUElement>(c), &item, 1, &promises, preview,
                                                WSUDragOperationCopy | WSUDragOperationMove,
                                                [](void *, uint32_t operation) { say("drag     completed, operation %u", operation); },
                                                nullptr);
        wsu_release(preview);
        say("drag     begun (0x%08X)", static_cast<unsigned>(status));
        return true;
    };
    source_callbacks.pointer_up = [](void *, const WSUPointerEvent *) {
        say("drag     source pointer_up (expected only when no drag started)");
        return true;
    };
    source_callbacks.pointer_canceled = [](void *) { say("drag     source pointer_canceled"); };
    wsu_element_set_input_callbacks(source, &source_callbacks);
    wsu_element_insert_child(g_menus_root, source, -1);

    say("Menus and drags: use the menu bar with the mouse and its shortcuts (Ctrl+N, Ctrl+O, Ctrl+G, Ctrl+Shift+S;");
    say("Ctrl+C is disabled), right-click the yellow box, press the blue, green and red boxes, drop things on the");
    say("blue box and drag the orange one out.");
    wsu_window_show(g_menus_window, false);
}

// MARK: Version 2's controls, fields, menus and alerts (work package 3.16B)

WSUElement g_v2_button = nullptr;
WSUMenu g_v2_menu = nullptr;

void show_revision_two_controls()
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleMinimizable | WSUWindowStyleResizable, nullptr);
    wsu_window_set_title(window, "WSU bridge manual version 2 controls");
    wsu_window_set_content_size(window, {480, 330});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, {1, 1, 1, 1});
    WSUElement first = control(root, WSUElementRadioButton, {10, 10, 140, 32}, "radio 1");
    wsu_control_set_title(first, "Radio one");
    WSUElement second = control(root, WSUElementRadioButton, {10, 45, 140, 32}, "radio 2");
    wsu_control_set_title(second, "Radio two");
    WSUElement toggle = control(root, WSUElementToggleButton, {160, 10, 120, 32}, "toggleb");
    wsu_control_set_title(toggle, "Bold");
    WSUElement mixed = control(root, WSUElementCheckBox, {290, 10, 170, 32}, "mixed");
    wsu_control_set_title(mixed, "Mixed, click me");
    wsu_control_set_value(mixed, -1);
    WSUElement picker = control(root, WSUElementPicker, {160, 50, 140, 32}, "picker2");
    const char *items[] = {"One", "Two (off)", "Three (off)", "Four"};
    wsu_control_set_items(picker, items, 4);
    const bool enabled[] = {true, false, false, true};
    wsu_control_set_items_enabled(picker, enabled, 4);
    WSUElement segmented = control(root, WSUElementSegmented, {10, 90, 300, 40}, "segment2");
    wsu_control_set_items(segmented, items, 4);
    wsu_control_set_items_enabled(segmented, enabled, 4);
    WSUElement editor = control(root, WSUElementTextEditor, {10, 140, 220, 90}, "nowrap");
    wsu_field_set_text(editor, "This editor does not wrap its lines, so this one runs on past the edge and scrolls sideways.\n"
                               "It shows a horizontal scroll bar and no vertical one.");
    wsu_field_set_wraps(editor, false);
    wsu_field_set_scrollers(editor, true, false);
    WSUElement inset = control(root, WSUElementTextEditor, {240, 140, 220, 90}, "insets");
    const WSUInsets wide{16, 24, 16, 24};
    wsu_field_set_text_insets(inset, &wide);
    wsu_field_set_text(inset, "This editor's text is 24 points in from each side and 16 from the top.");
    // A button with a menu: a section header and a destructive item.
    g_v2_button = control(root, WSUElementButton, {10, 245, 140, 32}, "menu2");
    wsu_control_set_title(g_v2_button, "Menu");
    g_v2_menu = logged_menu("v2");
    WSUMenuItem header{};
    header.is_separator = true;
    header.title = "Section";
    WSUMenuItem separator{};
    separator.is_separator = true;
    WSUMenuItem items_v2[] = {header, menu_item("Keep", 1), menu_item("Delete", 2), separator, menu_item("Other", 3)};
    wsu_menu_set_items(g_v2_menu, items_v2, 5);
    wsu_menu_set_item_destructive(g_v2_menu, 2, true);
    wsu_button_set_menu(g_v2_button, g_v2_menu);
    // An alert with a disabled default, a Ctrl+D shortcut and a disabled cancel.
    action_box(root, {160, 245, 140, 32}, {0.6f, 0.8f, 1, 1}, [](void *) {
        static WSUAlertButton buttons[] = {{"Save", WSUAlertButtonDefault},
                                           {"Don't Save", WSUAlertButtonDestructive},
                                           {"Cancel", WSUAlertButtonCancel}};
        static const bool enabled[] = {false, true, false};
        static WSUKeyShortcut shortcuts[] = {{0, 0}, {'D', WSUModifierControl}, {0, 0}};
        WSUAlert alert{};
        alert.title = "Save changes?";
        alert.message = "Save and Cancel are disabled; Enter and Escape do nothing; Ctrl+D chooses Don't Save.";
        alert.buttons = buttons;
        alert.button_count = 3;
        alert.button_enabled = enabled;
        alert.button_shortcuts = shortcuts;
        alert.suppression_title = "Starts checked";
        alert.suppression_checked = true;
        alert.window_title = "Manual alert";
        wsu_alert_show(nullptr, &alert, [](void *, int32_t index, bool suppressed) {
            say("alert    button %d, suppressed %d", index, suppressed);
        }, nullptr);
    }, "Alert");
    // A row with custom actions and the selected state, for a screen reader.
    WSUElement row = box(root, {310, 245, 150, 32}, {0.95f, 0.85f, 0.6f, 1}, "row", true);
    WSUAccessibility info{};
    info.role = WSUAccessibilityRoleListItem;
    info.label = "A message row";
    info.is_selected = true;
    const char *actions[] = {"Reply", "Delete"};
    info.action_names = actions;
    info.action_count = 2;
    wsu_element_set_accessibility(row, &info);
    WSUInputCallbacks row_callbacks = callbacks_for("row", true);
    row_callbacks.accessibility_action = [](void *, int32_t index) { say("row      accessibility action %d", index); };
    wsu_element_set_input_callbacks(row, &row_callbacks);
    say("Version 2 controls: click the radio buttons (each stays on; the other does not turn off), the toggle button,");
    say("the mixed check box (a click turns it on), the picker's and the segments' disabled items (cannot be chosen, by");
    say("click or arrows); scroll the editors; open the Menu button's menu (a heading, Delete in red); press the blue box");
    say("for an alert; with Narrator, find the row's Reply and Delete actions.");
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
    window_callbacks.live_resize_changed = [](void *, bool resizing) {
        std::printf("window   live resize %s\n", resizing ? "began" : "ended");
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

    // Version 2: the user's limits (300 x 200 to 900 x 600: drag the border,
    // and maximize), the app's icon (a blue square) and badge ("7") on the
    // taskbar, and the panel's context menu for the context-menu key and
    // Shift+F10 (with the blue box focused).
    wsu_window_set_min_content_size(window, {300, 200});
    wsu_window_set_max_content_size(window, {900, 600});
    std::vector<uint8_t> blue(64 * 64 * 4);
    for (size_t i = 0; i < blue.size(); i += 4)
    {
        blue[i] = 220;
        blue[i + 1] = 110;
        blue[i + 2] = 30;
        blue[i + 3] = 255;
    }
    WSUImage icon = wsu_image_create_pixels(blue.data(), 64, 64, 64 * 4, WSUPixelFormatBGRA8Premultiplied, 1);
    wsu_application_set_icon(icon);
    wsu_release(icon);
    wsu_application_set_badge("7");
    WSUMenu panel_menu = logged_menu("panel-menu");
    WSUMenuItem panel_items[] = {menu_item("Panel item", 1)};
    wsu_menu_set_items(panel_menu, panel_items, 1);
    wsu_element_set_context_menu(panel, panel_menu);

    std::printf("Manual input test. Press, drag, scroll and type over the boxes; close the window twice to end.\n");
    std::printf("Version 2: click this window from another app (the press says ACTIVATED THE WINDOW), drag its border\n"
                "(live resize began, resizes, ended; 300 x 200 to 900 x 600), maximize it (900 x 600 at the work area's\n"
                "top-left), press the context-menu key or Shift+F10 (the panel's menu), switch apps (app inactive).\n");
    std::fflush(stdout);
    wsu_window_show(window, true);
    wsu_element_focus(focusable);
    show_controls();
    show_menus_and_drags();
    show_revision_two_controls();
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
    callbacks.active_changed = [](void *, bool active) {
        std::printf("app      %s\n", active ? "active" : "inactive");
        std::fflush(stdout);
    };
    const WSUStatus status = wsu_application_run(&options, &callbacks);
    std::printf("wsu_application_run failed: 0x%08X %s\n", static_cast<unsigned>(status), wsu_last_error_message());
    return 1;
}
