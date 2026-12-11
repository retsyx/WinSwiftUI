// Input.cpp: pointer, key and focus dispatch.
//
// The rules are the interface's (WSUBridge.h, at WSUInputCallbacks and
// wsu_element_set_hit_testable), which are the headless platform's
// (Sources/WSUPlatform/Headless/HeadlessWindow.swift). To keep them exact,
// XAML routes nothing itself: each window's root host takes every pointer,
// key and focus event; the bridge finds the target with the headless
// platform's hit tests over its own model (frames, transforms, clips and the
// stated rules), delivers to the target and up its ancestors, keeps hover,
// capture and the press, and cancels a press whose element went away. There
// are two hit tests (A1): presses, releases, moves with a button held,
// scrolls and pinches go to elements that take presses; enters, exits and
// moves with no button held also to elements that track hover. Drop targets
// are found by the same walk (DragDrop.cpp).
//
// XAML's own hit testing still decides which stock control a real press
// reaches and what UI Automation finds at a point, so
// element_update_hit_testing gives a transparent background to exactly the
// hosts that take presses; background colours are drawn by a separate
// layer. Cursors and tooltips are shown by the bridge's hover path (V5), so
// that an element with only those takes no press from a control behind it.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

namespace {

// MARK: References

void hold(Element *&slot, Element *value)
{
    if (value) value->retain();
    if (slot) slot->release();
    slot = value;
}

// MARK: The press

/// The pointer press in progress: at most one, in one window.
struct Press
{
    Window *window = nullptr;
    /// Buttons held from presses in `window`.
    uint32_t buttons = 0;
    /// The element whose `pointer_down` handled the press.
    Element *handler = nullptr;
    /// The element that captured the pointer.
    Element *capturer = nullptr;
    /// The press was cancelled: its release reaches no element.
    bool swallowed = false;
    /// A control handled the press itself (it is the handler and the
    /// capturer): the bridge delivers nothing until the release.
    bool by_control = false;
    /// WinUI's pointer, captured by the window's root during the press, so
    /// that its release arrives even outside the window.
    muxi::Pointer pointer{nullptr};
};
Press g_press;
/// The element a drag started from, which hears the cancel too.
Element *g_drag_source = nullptr;
int g_dispatch_depth = 0;
bool g_cancel_pending = false;

struct ClickTracker
{
    Window *window = nullptr;
    double time = -1;
    WSUPoint point{};
    uint32_t button = 0;
    int32_t count = 0;
};
ClickTracker g_clicks;
/// How long after a click activated its window the click's press may come
/// and still say so, in seconds. The press follows at once; the limit only
/// keeps a click on the title bar, which brings no press, from marking a
/// later one.
constexpr double click_activation_window = 1.0;

struct PointerInput
{
    WSUPoint point{};
    /// The button that went down or up; 0 for moves.
    uint32_t button = 0;
    uint32_t buttons = 0;
    uint32_t modifiers = 0;
    WSUPointerDevice device = WSUPointerDeviceMouse;
    int32_t click_count = 0;
    /// A press that activated its window.
    bool activated_window = false;
    muxi::Pointer pointer{nullptr};
};

enum class Phase { Down, Moved, Up };

bool in_window(Element const *element, Window const *window) noexcept
{
    return element && window && !window->closed && element_window(element) == window;
}

/// An event reaches an element's callbacks while it has them and is enabled,
/// whether or not it counts for the hit test that found the target.
bool deliverable(Element const *element) noexcept
{
    return element && element->has_input && element_effectively_enabled(element);
}

/// Whether the element tracks hover: it tracks the pointer and has an
/// enter, exit or move callback.
bool tracks_hover(Element const *element) noexcept
{
    if (!element->tracks_pointer || !element->has_input) return false;
    auto const &i = element->input;
    return i.pointer_entered || i.pointer_exited || i.pointer_moved;
}

bool counts_for(Element const *element, HitTest kind) noexcept
{
    switch (kind)
    {
    case HitTest::Press: return element_takes_pointer_input(element);
    case HitTest::Hover: return element_takes_pointer_input(element) || tracks_hover(element);
    case HitTest::Drop: return element->has_drop;
    case HitTest::Show:
        return element_takes_pointer_input(element) || element->cursor != WSUCursorArrow || element->cursor_image ||
               element->has_tooltip;
    }
    return false;
}

/// The element that handled the press, or the capturing one, left the
/// press's window or was hidden or disabled.
bool press_is_broken() noexcept
{
    for (Element *element : {g_press.handler, g_press.capturer})
    {
        if (!element) continue;
        if (!in_window(element, g_press.window) || !element_effectively_visible(element) ||
            !element_effectively_enabled(element))
            return true;
    }
    return false;
}

void update_hover(Window *window, bool leaving = false);
void update_shows(Window *window, bool leaving);
void move_focus(Window *window, Element *element);
void move_focus_and_sync(Window *window, Element *element, bool sync);
void sync_xaml_focus(Window *window);

/// Ends the press without a release reaching it. While pointer callbacks
/// run, the cancel waits until they return.
void cancel_press()
{
    if (g_dispatch_depth > 0)
    {
        g_cancel_pending = true;
        return;
    }
    g_cancel_pending = false;
    std::vector<Element *> recipients;
    for (Element *element : {g_press.handler, g_press.capturer, g_drag_source})
    {
        if (element && std::find(recipients.begin(), recipients.end(), element) == recipients.end())
        {
            element->retain();
            recipients.push_back(element);
        }
    }
    hold(g_press.handler, nullptr);
    hold(g_press.capturer, nullptr);
    hold(g_drag_source, nullptr);
    g_press.by_control = false;
    if (g_press.buttons) g_press.swallowed = true;
    Window *window = g_press.window;
    for (Element *element : recipients)
    {
        if (element->has_input && element->input.pointer_canceled) element->input.pointer_canceled(element->input.context);
        if (element->control) control_press_canceled(element);
        element->release();
    }
    if (window && !window->closed && window->visible && !window->minimized) update_hover(window);
}

/// Runs pointer callbacks; afterwards carries out a cancel they asked for,
/// or one their changes made necessary.
template <typename F> auto dispatching(F &&body)
{
    ++g_dispatch_depth;
    struct Leave
    {
        ~Leave()
        {
            --g_dispatch_depth;
            if (g_dispatch_depth == 0 && (g_cancel_pending || press_is_broken())) cancel_press();
        }
    } leave;
    return body();
}

// MARK: Hit testing

} // namespace

bool clip_contains(Element *element, WSUPoint p)
{
    auto clip = element->clip.get();
    if (!clip) return true;
    switch (clip->simple)
    {
    case Path::Simple::Empty: return false;
    case Path::Simple::Rect: {
        auto const &r = clip->simple_rect;
        return p.x >= r.x && p.y >= r.y && p.x < r.x + r.width && p.y < r.y + r.height;
    }
    default: {
        if (!element->clip_geometry) element->clip_geometry = make_d2d_geometry(*clip, false);
        BOOL inside = FALSE;
        element->clip_geometry->FillContainsPoint({static_cast<float>(p.x), static_cast<float>(p.y)}, nullptr, &inside);
        return inside != FALSE;
    }
    }
}

namespace {

/// The headless platform's hit test: the deepest element of the subtree
/// under a point (in the parent's coordinates) that counts for the test,
/// children topmost first. Hidden, disabled and non-hit-testable elements
/// are skipped with their subtrees, as are points outside an element's
/// clip. Children outside their parent's frame are still hit. Bounds are
/// half-open.
Element *hit_test_in(Element *element, WSUPoint point, WSUSize root_size, HitTest kind)
{
    if (element->hidden || !element->hit_testable || !element->enabled) return nullptr;
    WSUPoint local = point;
    WSUSize size = root_size;
    if (element->parent)
    {
        local = {point.x - element->frame.x, point.y - element->frame.y};
        if (element->has_transform)
        {
            auto const &t = element->transform;
            const double det = t.a * t.d - t.b * t.c;
            if (det == 0) return nullptr;
            const double x = local.x - t.tx, y = local.y - t.ty;
            local = {(t.d * x - t.c * y) / det, (-t.b * x + t.a * y) / det};
        }
        size = {element->frame.width, element->frame.height};
    }
    if (!clip_contains(element, local)) return nullptr;
    const bool in_bounds = local.x >= 0 && local.y >= 0 && local.x < size.width && local.y < size.height;
    // A scroll element shows its content only inside it, scrolled.
    if (element->kind == WSUElementScroll && !in_bounds) return nullptr;
    const WSUPoint shift = element_child_shift(element);
    const WSUPoint inside{local.x + shift.x, local.y + shift.y};
    for (auto it = element->children.rbegin(); it != element->children.rend(); ++it)
        if (Element *hit = hit_test_in(*it, inside, size, kind)) return hit;
    return in_bounds && counts_for(element, kind) ? element : nullptr;
}

/// The element a pointer event at `point` (content coordinates) goes to:
/// presses, releases, moves with a button held, scrolls and pinches by the
/// press hit test; enters, exits and moves with no button held by the hover
/// hit test. The bridge's own model decides, by the same rules as the
/// headless platform, so the answer does not wait for WinUI's layout.
Element *hit_test(Window *window, WSUPoint point, HitTest kind = HitTest::Press)
{
    if (!window || window->closed || !window->root) return nullptr;
    // Popovers are above a sheet, which is above the root; while a sheet is
    // shown, points outside it reach nothing.
    Element *layer = nullptr;
    WSUPoint origin{};
    WSUSize layer_size{};
    if (layer_at(window, point, &layer, &origin, &layer_size))
        return layer ? hit_test_in(layer, {point.x - origin.x, point.y - origin.y}, layer_size, kind) : nullptr;
    auto client = window->app_window.ClientSize();
    const double scale = window_scale(window);
    return hit_test_in(window->root, point, {client.Width / scale, client.Height / scale - window_menu_bar_height(window)},
                       kind);
}
WSUPointerEvent make_event(Element const *element, PointerInput const &input)
{
    WSUPointerEvent event{};
    event.location = element_from_window(element, input.point);
    event.window_location = input.point;
    event.button = input.button;
    event.buttons = input.buttons;
    event.modifiers = input.modifiers;
    event.click_count = input.click_count;
    event.device = input.device;
    event.timestamp = monotonic_seconds();
    event.activated_window = input.activated_window;
    return event;
}

/// Sends a pointer event to `target` and up its ancestors until one
/// handles it; returns that one.
Element *deliver(Phase phase, Element *target, PointerInput const &input)
{
    for (Element *element = target; element; element = element->parent)
    {
        if (!deliverable(element)) continue;
        bool (*callback)(void *, const WSUPointerEvent *) = nullptr;
        switch (phase)
        {
        case Phase::Down: callback = element->input.pointer_down; break;
        case Phase::Up: callback = element->input.pointer_up; break;
        case Phase::Moved:
            // Moves with no button held go only to elements that track.
            if (input.buttons != 0 || element->tracks_pointer) callback = element->input.pointer_moved;
            break;
        }
        if (!callback) continue;
        Ref<Element> keep(element);
        const WSUPointerEvent event = make_event(element, input);
        if (callback(element->input.context, &event)) return element;
    }
    return nullptr;
}

// MARK: Hover

/// Exits the tracking elements no longer under the pointer (innermost
/// first), then enters the new ones (outermost first): the hover hit test's
/// target and its ancestors that track the pointer. Frozen while the
/// pointer is captured.
void update_hover(Window *window, bool leaving)
{
    if (!window || (g_press.capturer && g_press.window == window)) return;
    std::vector<Element *> chain;
    if (!leaving && window->has_pointer && !window->closed)
    {
        for (Element *element = hit_test(window, window->pointer, HitTest::Hover); element; element = element->parent)
            if (element->tracks_pointer && element_effectively_enabled(element)) chain.push_back(element);
    }
    for (auto element : chain) element->retain();
    std::vector<Element *> previous;
    previous.swap(window->hovered);
    window->hovered = chain;
    PointerInput input;
    input.point = window->pointer;
    input.buttons = g_press.window == window ? g_press.buttons : 0;
    input.modifiers = modifiers_now();
    for (auto element : previous)
    {
        if (std::find(chain.begin(), chain.end(), element) != chain.end()) continue;
        if (deliverable(element) && element->input.pointer_exited)
        {
            const WSUPointerEvent event = make_event(element, input);
            element->input.pointer_exited(element->input.context, &event);
        }
    }
    for (auto it = chain.rbegin(); it != chain.rend(); ++it)
    {
        Element *element = *it;
        if (std::find(previous.begin(), previous.end(), element) != previous.end()) continue;
        if (deliverable(element) && element->input.pointer_entered)
        {
            const WSUPointerEvent event = make_event(element, input);
            element->input.pointer_entered(element->input.context, &event);
        }
    }
    for (auto element : previous) element->release();
    if (!window->closed) update_shows(window, leaving);
}

// MARK: Cursors and tooltips

} // namespace

/// What the hover path shows over a window (V5). XAML shows a cursor or a
/// tooltip only over an element it hits, and an element that has only a
/// cursor or a tooltip must stay transparent to presses, a stock control's
/// included; so the bridge finds them itself, with the hit test whose
/// elements are those that take presses or have a cursor or a tooltip
/// (HitTest::Show): the cursor is that of the target or its nearest
/// ancestor that has one, given to the window's root, which XAML shows
/// wherever the pointer is over no stock control with a cursor of its own;
/// the tooltip, the target's or its nearest ancestor's, opens after the
/// system's hover time on a ToolTip of the window's own, above the pointer.
/// A press closes it until the pointer reaches another element's.
struct PointerShows
{
    /// The element whose cursor the root shows (none: XAML's default), and
    /// that cursor as it was given.
    Ref<Element> cursor_element;
    WSUCursor cursor = WSUCursorArrow;
    HCURSOR cursor_image = nullptr;
    bool cursor_given = false;
    /// The element whose tooltip is pending, open or closed by a press.
    Ref<Element> tooltip_element;
    std::wstring tooltip_text;
    bool tooltip_pressed = false;
    /// A ToolTip owned by a 1 x 1 canvas in the root, which XAML never hits,
    /// so that XAML's own tooltip service never opens it.
    muxc::Canvas anchor{nullptr};
    muxc::ToolTip tooltip{nullptr};
    mud::DispatcherQueueTimer timer{nullptr};

    ~PointerShows()
    {
        try
        {
            if (timer) timer.Stop();
        }
        catch (...)
        {
        }
    }
};

namespace {

PointerShows &shows_of(Window *window)
{
    if (!window->shows) window->shows = std::make_shared<PointerShows>();
    return *window->shows;
}

/// Gives the root the element's cursor, or none.
void show_cursor(Window *window, Element *element)
{
    auto &s = shows_of(window);
    const WSUCursor cursor = element ? element->cursor : WSUCursorArrow;
    HCURSOR image = element ? element->cursor_image : nullptr;
    if (s.cursor_given && s.cursor_element.get() == element && s.cursor == cursor && s.cursor_image == image) return;
    if (!element) window->root->impl->clear_cursor();
    else if (image) window->root->impl->set_cursor(image);
    else window->root->impl->set_cursor(cursor);
    s.cursor_element = Ref<Element>(element);
    s.cursor = cursor;
    s.cursor_image = image;
    s.cursor_given = true;
}

void close_tooltip(PointerShows &s)
{
    if (s.timer) s.timer.Stop();
    if (s.tooltip && s.tooltip.IsOpen()) s.tooltip.IsOpen(false);
}

/// Opens the pending tooltip above the pointer.
void open_tooltip(Window *window)
{
    auto &s = shows_of(window);
    if (!s.tooltip_element || s.tooltip_pressed || !window->has_pointer || window->closed || window->minimized ||
        element_window(s.tooltip_element.get()) != window)
        return;
    if (!s.anchor)
    {
        s.anchor = muxc::Canvas();
        s.anchor.Width(1);
        s.anchor.Height(1);
        s.anchor.IsHitTestVisible(false);
        // Above every element and layer.
        muxc::Canvas::SetZIndex(s.anchor, 999900);
        window->root->host.Children().Append(s.anchor);
        s.tooltip = muxc::ToolTip();
        s.tooltip.Placement(muxc::Primitives::PlacementMode::Top);
        muxc::ToolTipService::SetToolTip(s.anchor, s.tooltip);
    }
    muxc::Canvas::SetLeft(s.anchor, window->pointer.x);
    muxc::Canvas::SetTop(s.anchor, window->pointer.y);
    s.tooltip.Content(box_value(hstring(s.tooltip_text)));
    s.tooltip.IsOpen(true);
}

/// The element whose tooltip is under the pointer: a new one closes the
/// open tooltip and waits the hover time to open its own.
void show_tooltip(Window *window, Element *element)
{
    auto &s = shows_of(window);
    const std::wstring text = element ? element->tooltip : std::wstring();
    if (element == s.tooltip_element.get() && text == s.tooltip_text) return;
    close_tooltip(s);
    s.tooltip_element = Ref<Element>(element);
    s.tooltip_text = text;
    s.tooltip_pressed = false;
    if (!element) return;
    if (!s.timer)
    {
        s.timer = app().queue.CreateTimer();
        s.timer.IsRepeating(false);
        s.timer.Tick([weak = std::weak_ptr<PointerShows>(window->shows), window](auto &&, auto &&) {
            // The window's shows outlive neither the window nor its state.
            if (weak.lock()) guarded_void("opening a tooltip", [&] { open_tooltip(window); });
        });
    }
    UINT hover = 400;
    SystemParametersInfoW(SPI_GETMOUSEHOVERTIME, 0, &hover, 0);
    s.timer.Interval(std::chrono::milliseconds(hover));
    s.timer.Start();
}

void update_shows(Window *window, bool leaving)
{
    if (!window->root) return;
    Element *found = !leaving && window->has_pointer ? hit_test(window, window->pointer, HitTest::Show) : nullptr;
    Element *cursor_owner = nullptr, *tooltip_owner = nullptr;
    for (Element *element = found; element; element = element->parent)
    {
        if (!cursor_owner && (element->cursor != WSUCursorArrow || element->cursor_image)) cursor_owner = element;
        if (!tooltip_owner && element->has_tooltip) tooltip_owner = element;
    }
    guarded_void("showing a cursor and a tooltip", [&] {
        // Outside the window the cursor is not the window's to show.
        if (!leaving) show_cursor(window, cursor_owner);
        show_tooltip(window, tooltip_owner);
    });
}

/// A press closes the tooltip, which stays closed until the pointer reaches
/// another element's.
void shows_pressed(Window *window)
{
    if (!window->shows) return;
    close_tooltip(*window->shows);
    window->shows->tooltip_pressed = true;
}

/// The window lost the pointer for good, or an element shown left it.
void shows_forget(Window *window, bool closed)
{
    if (!window->shows) return;
    auto &s = *window->shows;
    guarded_void("closing a tooltip", [&] {
        close_tooltip(s);
        if (!closed && s.cursor_element) show_cursor(window, nullptr);
    });
    s.tooltip_element = Ref<Element>();
    s.tooltip_text.clear();
    if (closed) s.cursor_element = Ref<Element>();
}

// MARK: Pointer phases

void count_click(Window *window, PointerInput &input)
{
    const double now = monotonic_seconds();
    const double scale = window_scale(window);
    const bool same = g_clicks.window == window && g_clicks.button == input.button &&
                      now - g_clicks.time <= GetDoubleClickTime() / 1000.0 &&
                      std::abs(input.point.x - g_clicks.point.x) * scale <= GetSystemMetrics(SM_CXDOUBLECLK) / 2.0 &&
                      std::abs(input.point.y - g_clicks.point.y) * scale <= GetSystemMetrics(SM_CYDOUBLECLK) / 2.0;
    g_clicks.count = same ? g_clicks.count + 1 : 1;
    g_clicks.window = window;
    g_clicks.time = now;
    g_clicks.point = input.point;
    g_clicks.button = input.button;
    input.click_count = g_clicks.count;
}

/// The pointer is at `point`: hover catches up first when it moved.
void pointer_arrives(Window *window, WSUPoint point)
{
    const bool moved = !window->has_pointer || point.x != window->pointer.x || point.y != window->pointer.y;
    window->pointer = point;
    window->has_pointer = true;
    if (moved) update_hover(window);
}

/// The XAML element topmost at `point` (content coordinates) by XAML's own
/// hit test, which decides where real input goes and is a real press's
/// original source; nullptr when XAML hits nothing of the window's there.
mux::UIElement xaml_topmost(Window *window, WSUPoint point)
{
    try
    {
        auto host = window->root->host;
        if (!host.XamlRoot()) return nullptr;
        // What was just put in the tree is laid out before it is hit.
        host.UpdateLayout();
        const auto at = host.TransformToVisual(nullptr).TransformPoint(
            {static_cast<float>(point.x), static_cast<float>(point.y)});
        for (auto const &hit : muxm::VisualTreeHelper::FindElementsInHostCoordinates(at, host)) return hit;
    }
    catch (...)
    {
    }
    return nullptr;
}

/// The element whose XAML is topmost at `point`.
Element *xaml_hit(Window *window, WSUPoint point)
{
    auto hit = xaml_topmost(window, point);
    return hit ? element_for_xaml(hit) : nullptr;
}

/// The control that operates a press WinUI left unhandled, from the press's
/// original source: a segmented control. Its items (WinUI's ItemContainer)
/// mark no press handled and select on the release, which they hear only if
/// nothing captured the pointer on the press; so the root must not take the
/// press as its own.
Element *control_with_unhandled_press(mux::DependencyObject const &source)
{
    Element *element = source ? element_for_xaml(source) : nullptr;
    return element && element->control && element->kind == WSUElementSegmented ? element : nullptr;
}

/// The control that operates a press itself. From WinUI's events it is the
/// control that marked the press handled, or a control whose press WinUI
/// leaves unhandled (`xaml_handler`); from the test entry, the control
/// XAML's own hit test finds under the pointer, as real input's would (V5).
/// Only the primary button operates a control.
Element *pressed_control(Window *window, PointerInput const &input, bool from_xaml, Element *xaml_handler)
{
    if (input.button != WSUPointerButtonPrimary) return nullptr;
    Element *control = from_xaml ? xaml_handler : xaml_hit(window, input.point);
    while (control && !control->control) control = control->parent;
    if (!control || !element_effectively_enabled(control)) return nullptr;
    if (!from_xaml && (control->kind == WSUElementScroll || control->kind == WSUElementProgress)) return nullptr;
    return control;
}

bool pointer_down(Window *window, PointerInput input, bool from_xaml = false, Element *xaml_handler = nullptr)
{
    pointer_arrives(window, input.point);
    shows_pressed(window);
    if (g_press.window != window || g_press.buttons == 0 || g_press.swallowed)
    {
        // A new press: nothing of an earlier one is awaited.
        g_press.window = window;
        g_press.buttons = 0;
        g_press.swallowed = false;
        g_press.by_control = false;
        hold(g_press.handler, nullptr);
        hold(g_press.capturer, nullptr);
    }
    g_press.buttons |= input.button;
    input.buttons |= input.button;
    count_click(window, input);
    // The press that a click's activation of the window came with (B5).
    // The window's activation was reported when the click activated it,
    // before this press; a click on the title bar leaves no press.
    input.activated_window = window->click_activation_time >= 0 &&
                             monotonic_seconds() - window->click_activation_time < click_activation_window;
    window->click_activation_time = -1;
    // A press outside every popover dismisses them, and goes nowhere.
    if (popovers_dismiss_for_press(window, input.point))
    {
        g_press.swallowed = true;
        return true;
    }
    // A control operates on its own presses and captures them, before the
    // bridge sees them (note 64); the bridge only keeps the press's state.
    if (Element *control = g_press.capturer ? nullptr : pressed_control(window, input, from_xaml, xaml_handler))
    {
        g_press.by_control = true;
        hold(g_press.handler, control);
        hold(g_press.capturer, control);
        // A click focuses a field, and not a button (WinUI's own focus moved
        // already when the press came from WinUI).
        const auto kind = control->kind;
        if ((kind == WSUElementTextField || kind == WSUElementTextEditor || kind == WSUElementSecureField) &&
            element_can_take_focus(control))
            move_focus_and_sync(window, control, !from_xaml);
        return true;
    }
    if (input.pointer)
    {
        g_press.pointer = input.pointer;
        window->root->host.CapturePointer(input.pointer);
    }
    return dispatching([&] {
        Element *target = g_press.capturer ? g_press.capturer : hit_test(window, input.point);
        Element *handler = deliver(Phase::Down, target, input);
        if (handler && !g_press.handler) hold(g_press.handler, handler);
        return handler != nullptr;
    });
}

bool pointer_moved(Window *window, PointerInput input)
{
    pointer_visibility_moved(window, input.point);
    window->pointer = input.point;
    window->has_pointer = true;
    update_hover(window);
    input.button = 0;
    input.click_count = 0;
    if (g_press.by_control && g_press.window == window) return true;
    return dispatching([&] {
        // With no button held a move follows hover; with one, the press.
        Element *target = g_press.capturer && g_press.window == window
                              ? g_press.capturer
                              : hit_test(window, input.point, input.buttons ? HitTest::Press : HitTest::Hover);
        return deliver(Phase::Moved, target, input) != nullptr;
    });
}

void end_press(Window *window)
{
    hold(g_press.handler, nullptr);
    hold(g_press.capturer, nullptr);
    g_press.swallowed = false;
    g_press.by_control = false;
    if (g_press.pointer && window && window->root)
    {
        auto pointer = g_press.pointer;
        g_press.pointer = nullptr;
        window->root->host.ReleasePointerCapture(pointer);
    }
    update_hover(window);
}

bool pointer_up(Window *window, PointerInput input)
{
    pointer_arrives(window, input.point);
    if (g_press.window == window) g_press.buttons &= ~input.button;
    input.buttons &= ~input.button;
    if (g_press.window == window && g_press.swallowed)
    {
        // The release of a cancelled press goes nowhere.
        if (g_press.buttons == 0) end_press(window);
        return true;
    }
    input.click_count = g_clicks.button == input.button ? std::max(1, g_clicks.count) : 1;
    if (g_press.by_control && g_press.window == window)
    {
        // The control has its release; the press is over.
        if (g_press.buttons == 0) end_press(window);
        return true;
    }
    const bool press_handled = g_press.window == window && g_press.handler != nullptr;
    const bool handled = dispatching([&] {
        Element *target = g_press.capturer && g_press.window == window ? g_press.capturer : hit_test(window, input.point);
        const bool result = deliver(Phase::Up, target, input) != nullptr;
        if (g_press.buttons == 0)
        {
            // The release reached the press: it is over, not cancelled.
            hold(g_press.handler, nullptr);
            hold(g_press.capturer, nullptr);
        }
        return result;
    });
    if (g_press.window != window || g_press.buttons == 0) end_press(window);
    // A secondary click no callback handled shows the nearest context menu.
    if (input.button == WSUPointerButtonSecondary && !handled && !press_handled)
        context_menu_after_release(window, hit_test(window, input.point), input.point);
    return handled;
}

void pointer_leaves(Window *window)
{
    if (g_press.capturer && g_press.window == window) return;
    update_hover(window, true);
    window->has_pointer = false;
}

/// A scroll element on the way that its callbacks leave the event to scrolls
/// itself if it can, which handles the event (as in the headless platform).
bool scrolled(Window *window, WSUPoint point, WSUScrollEvent event)
{
    pointer_arrives(window, point);
    return dispatching([&] {
        Element *element = g_press.capturer && g_press.window == window ? g_press.capturer : hit_test(window, point);
        for (; element; element = element->parent)
        {
            if (!element_effectively_enabled(element)) continue;
            Ref<Element> keep(element);
            if (element->has_input && element->input.scrolled)
            {
                event.location = element_from_window(element, point);
                if (element->input.scrolled(element->input.context, &event)) return true;
            }
            if (element->kind == WSUElementScroll && scroll_element_scroll_by(element, event)) return true;
        }
        return false;
    });
}

// MARK: WinUI pointer events

uint32_t pointer_buttons(mui::PointerPointProperties const &properties)
{
    uint32_t result = 0;
    if (properties.IsLeftButtonPressed()) result |= WSUPointerButtonPrimary;
    if (properties.IsRightButtonPressed()) result |= WSUPointerButtonSecondary;
    if (properties.IsMiddleButtonPressed()) result |= WSUPointerButtonMiddle;
    return result;
}

uint32_t changed_button(mui::PointerUpdateKind kind)
{
    using K = mui::PointerUpdateKind;
    switch (kind)
    {
    case K::LeftButtonPressed:
    case K::LeftButtonReleased: return WSUPointerButtonPrimary;
    case K::RightButtonPressed:
    case K::RightButtonReleased: return WSUPointerButtonSecondary;
    case K::MiddleButtonPressed:
    case K::MiddleButtonReleased: return WSUPointerButtonMiddle;
    default: return 0;
    }
}

uint32_t key_modifiers(winrt::Windows::System::VirtualKeyModifiers modifiers)
{
    using M = winrt::Windows::System::VirtualKeyModifiers;
    uint32_t result = 0;
    if ((modifiers & M::Shift) == M::Shift) result |= WSUModifierShift;
    if ((modifiers & M::Control) == M::Control) result |= WSUModifierControl;
    if ((modifiers & M::Menu) == M::Menu) result |= WSUModifierAlt;
    if ((modifiers & M::Windows) == M::Windows) result |= WSUModifierWindows;
    if (GetKeyState(VK_CAPITAL) & 1) result |= WSUModifierCapsLock;
    return result;
}

WSUPointerDevice device_of(mui::PointerDeviceType type)
{
    switch (type)
    {
    case mui::PointerDeviceType::Touch: return WSUPointerDeviceTouch;
    case mui::PointerDeviceType::Pen: return WSUPointerDevicePen;
    case mui::PointerDeviceType::Touchpad: return WSUPointerDeviceTouchpad;
    default: return WSUPointerDeviceMouse;
    }
}

Window *window_of(HostPanel *root)
{
    Element *element = root->element;
    return element && element->window && !element->window->closed ? element->window : nullptr;
}

PointerInput input_from(Window *window, muxi::PointerRoutedEventArgs const &args)
{
    auto point = args.GetCurrentPoint(window->root->host);
    auto properties = point.Properties();
    PointerInput input;
    input.point = {point.Position().X, point.Position().Y};
    input.button = changed_button(properties.PointerUpdateKind());
    input.buttons = pointer_buttons(properties);
    input.modifiers = key_modifiers(args.KeyModifiers());
    input.device = device_of(point.PointerDeviceType());
    input.pointer = args.Pointer();
    return input;
}

// MARK: Keys

bool is_modifier_key(uint32_t key)
{
    switch (key)
    {
    case VK_SHIFT: case VK_LSHIFT: case VK_RSHIFT:
    case VK_CONTROL: case VK_LCONTROL: case VK_RCONTROL:
    case VK_MENU: case VK_LMENU: case VK_RMENU:
    case VK_LWIN: case VK_RWIN: case VK_CAPITAL:
        return true;
    default:
        return false;
    }
}

/// The key WinUI is routing, and when its route began (on_preview_key).
struct KeyRoute
{
    uint32_t virtual_key = 0;
    bool down = false;
    double timestamp = -1;
};
KeyRoute g_key_route;

void fill_key_event(WSUKeyEvent &event, uint32_t virtual_key, uint32_t scan_code, bool down, bool is_repeat,
                    std::string &characters, std::string &unmodified)
{
    event.virtual_key = virtual_key;
    event.scan_code = scan_code;
    event.modifiers = modifiers_now();
    event.is_repeat = is_repeat;
    event.timestamp = input_key_timestamp(virtual_key, down);
    BYTE state[256] = {};
    keyboard_state_now(state);
    HKL layout = GetKeyboardLayout(0);
    wchar_t buffer[8] = {};
    // Flag 4: leave the keyboard's dead-key state alone.
    int count = ToUnicodeEx(virtual_key, scan_code, state, buffer, 8, 4, layout);
    characters = count > 0 ? narrow(std::wstring_view(buffer, static_cast<size_t>(count))) : std::string();
    BYTE shift_only[256] = {};
    shift_only[VK_SHIFT] = state[VK_SHIFT];
    shift_only[VK_LSHIFT] = state[VK_LSHIFT];
    shift_only[VK_RSHIFT] = state[VK_RSHIFT];
    count = ToUnicodeEx(virtual_key, scan_code, shift_only, buffer, 8, 4, layout);
    unmodified = count > 0 ? narrow(std::wstring_view(buffer, static_cast<size_t>(count))) : std::string();
    event.characters = characters.c_str();
    event.characters_ignoring_modifiers = unmodified.c_str();
}

/// Where key events start: the focused element, or the root with nothing
/// focused.
Element *key_target(Window *window)
{
    Element *focused = window->focused && element_can_take_focus(window->focused) ? window->focused : nullptr;
    // A sheet takes the keys unless focus is in it or in a popover.
    if (Element *layer = layer_key_target(window, focused)) return layer;
    if (focused) return focused;
    return window->root;
}

/// An unhandled context-menu key, or Shift+F10, shows the context menu of
/// the key's target or of its nearest ancestor that has one, at that
/// element's top-left corner (note 120). True when a menu was shown.
bool show_context_menu_for_key(Window *window, Element *target, WSUKeyEvent const &event)
{
    const uint32_t modifiers = event.modifiers & ~uint32_t(WSUModifierCapsLock);
    const bool menu_key = event.virtual_key == VK_APPS && modifiers == 0;
    const bool shift_f10 = event.virtual_key == VK_F10 && modifiers == WSUModifierShift;
    if (!menu_key && !shift_f10) return false;
    for (Element *element = target; element; element = element->parent)
    {
        if (!element->context_menu) continue;
        // In content coordinates, as a secondary release gives its point.
        const WSUPoint corner = wsu_element_convert_to_window(to_handle<WSUElement>(element), {0, 0});
        context_menu_after_release(window, element, corner);
        return true;
    }
    return false;
}

/// The key event, on its way up from an editable field, that types or deletes
/// in the field: the field's, not an element's `key_down` (Fields.cpp). Known by
/// the event's own object, which every handler on its route is given, and
/// forgotten when the next key event starts its route (on_preview_key).
const void *g_fields_key = nullptr;

} // namespace

void input_key_is_fields(muxi::KeyRoutedEventArgs const &args)
{
    g_fields_key = winrt::get_abi(args);
}

double input_key_timestamp(uint32_t virtual_key, bool down)
{
    if (g_key_route.timestamp >= 0 && g_key_route.virtual_key == virtual_key && g_key_route.down == down)
        return g_key_route.timestamp;
    return monotonic_seconds();
}

namespace
{

/// After the key preview (the root's tunnelling PreviewKeyDown): the
/// focused element's `key_down`, then its ancestors'.
void on_key(Window *window, muxi::KeyRoutedEventArgs const &args, bool down)
{
    if (down && g_fields_key && g_fields_key == winrt::get_abi(args))
    {
        g_fields_key = nullptr;
        return;
    }
    const auto key = static_cast<uint32_t>(args.Key());
    Ref<Element> target(key_target(window));
    if (is_modifier_key(key))
    {
        // As in AppKit, a modifier key alone changes modifiers; it is not a press.
        const uint32_t modifiers = modifiers_now();
        for (Element *element = target.get(); element; element = element->parent)
            if (deliverable(element) && element->input.modifiers_changed)
                element->input.modifiers_changed(element->input.context, modifiers);
        return;
    }
    auto status = args.KeyStatus();
    WSUKeyEvent event{};
    std::string characters, unmodified;
    fill_key_event(event, key, status.ScanCode, down, down && status.WasKeyDown, characters, unmodified);
    for (Element *element = target.get(); element; element = element->parent)
    {
        if (!deliverable(element)) continue;
        auto callback = down ? element->input.key_down : element->input.key_up;
        if (!callback) continue;
        Ref<Element> keep(element);
        if (callback(element->input.context, &event))
        {
            args.Handled(true);
            return;
        }
    }
    if (down && show_context_menu_for_key(window, target.get(), event)) args.Handled(true);
    // An unhandled Escape dismisses the front popover.
    else if (down && key == VK_ESCAPE && popover_dismiss_front(window)) args.Handled(true);
}

void on_preview_key(Window *window, muxi::KeyRoutedEventArgs const &args, bool down)
{
    // A new key event starts its route here: every key in the window, a
    // popover's and a sheet's too, passes the root's preview first. Each
    // handler on the route reports the press at the time it began, so that
    // it is one event wherever the shim hears of it (the key preview, a
    // field's `command`, `key_down`), and the shim knows a key it has had:
    // a command key a field offered and then left unhandled.
    g_fields_key = nullptr;
    g_key_route = {static_cast<uint32_t>(args.Key()), down, monotonic_seconds()};
    if (!window->key_preview && !(down && window_has_menu_shortcuts(window))) return;
    auto status = args.KeyStatus();
    WSUKeyEvent event{};
    std::string characters, unmodified;
    fill_key_event(event, static_cast<uint32_t>(args.Key()), status.ScanCode, down, down && status.WasKeyDown,
                   characters, unmodified);
    if (window_preview_key(window, &event, down)) args.Handled(true);
    // Then the menu bar's shortcuts, before the focused control's own handling.
    else if (down && menu_bar_perform_shortcut(window, &event)) args.Handled(true);
}

// MARK: Focus

/// Moves the interface's focus, calling `focus_changed` on the element
/// leaving and the element arriving.
void move_focus(Window *window, Element *element)
{
    if (window->focused == element) return;
    Element *previous = window->focused;
    window->focused = element;
    if (element) element->retain();
    if (previous)
    {
        if (previous->has_focus)
        {
            previous->has_focus = false;
            if (previous->has_input && previous->input.focus_changed)
                previous->input.focus_changed(previous->input.context, false);
        }
        previous->release();
        if (window->focused != element) return;
    }
    if (element && !element->has_focus)
    {
        element->has_focus = true;
        if (element->has_input && element->input.focus_changed) element->input.focus_changed(element->input.context, true);
    }
}

/// Moves the interface's focus, then WinUI's (unless `sync` is false: WinUI
/// moved its own). A field the interface's focus left ends its edit, as the
/// header says it does when it loses focus, whether or not WinUI's focus
/// could follow: in a window that is not active XAML moves its focus without
/// raising LostFocus, since the window cannot take Win32 focus (note 156).
void move_focus_and_sync(Window *window, Element *element, bool sync)
{
    Ref<Element> previous(window->focused);
    move_focus(window, element);
    if (sync && window->focused == element) sync_xaml_focus(window);
    if (previous && window->focused != previous.get()) field_focus_left(previous.get());
}

/// WinUI's focus follows the interface's. In a window that is not active,
/// XAML's focus moves (keys posted to the window go to it) but Win32 focus is
/// refused (windows_guard_activation), and the sync is made again once the
/// window is activated, when Win32 focus follows it (Window.cpp).
void sync_xaml_focus(Window *window)
{
    if (!window || window->closed || !window->root || !window->root->host.XamlRoot()) return;
    window->focus_sync_pending = !window_is_active_now(window->hwnd);
    try
    {
        auto control = window->focused ? control_focus_target(window->focused) : muxc::Control{nullptr};
        if (control) control.Focus(mux::FocusState::Programmatic);
        else if (window->focused) window->focused->host.Focus(mux::FocusState::Programmatic);
        else window->root->host.Focus(mux::FocusState::Programmatic);
    }
    catch (...)
    {
    }
}

/// Focus WinUI moved by the user's own action (a click, Tab) becomes the
/// interface's focus. Focus WinUI moves by itself is ignored: nothing is
/// focused but by the shim or the user.
void on_got_focus(Window *window, mux::RoutedEventArgs const &args)
{
    auto source = args.OriginalSource().try_as<mux::UIElement>();
    if (!source) return;
    const auto state = source.FocusState();
    if (state != mux::FocusState::Pointer && state != mux::FocusState::Keyboard) return;
    Element *element = element_for_xaml(source);
    if (element == window->root && !(element && element->focusable)) element = nullptr;
    if (element && !element_can_take_focus(element)) return;
    if (element && element_window(element) != window) return;
    move_focus(window, element);
}

// MARK: Magnify

/// Delivers a pinch's step to `element` and up its ancestors until one
/// handles it. `point` is in content coordinates.
bool deliver_magnify(Element *element, WSUPoint point, double magnification, WSUGesturePhase phase)
{
    WSUMagnifyEvent event{};
    event.window_location = point;
    event.magnification = magnification;
    event.modifiers = modifiers_now();
    event.timestamp = monotonic_seconds();
    event.phase = phase;
    return dispatching([&] {
        for (; element; element = element->parent)
        {
            if (!deliverable(element) || !element->input.magnified) continue;
            Ref<Element> keep(element);
            event.location = element_from_window(element, point);
            if (element->input.magnified(element->input.context, &event)) return true;
        }
        return false;
    });
}

/// A touch pinch, from XAML's manipulation events (B3): its first change of
/// scale is preceded by a step with the phase Began and no magnification;
/// each change is Changed; the manipulation's end is Ended, with none.
/// Manipulations that never change the scale report nothing.
template <typename Args> WSUPoint manipulation_point(Window *window, Args const &args)
{
    WSUPoint point{args.Position().X, args.Position().Y};
    if (auto container = args.Container())
    {
        auto p = container.TransformToVisual(window->root->host).TransformPoint(args.Position());
        point = {p.X, p.Y};
    }
    return point;
}

void on_manipulation(Window *window, muxi::ManipulationDeltaRoutedEventArgs const &args)
{
    const double scale = args.Delta().Scale;
    if (scale == 1.0) return;
    Element *element = element_for_xaml(args.OriginalSource().try_as<mux::DependencyObject>());
    const WSUPoint point = manipulation_point(window, args);
    bool handled = false;
    if (!window->pinching)
    {
        window->pinching = true;
        handled = deliver_magnify(element, point, 0, WSUGesturePhaseBegan);
    }
    if (deliver_magnify(element, point, scale - 1.0, WSUGesturePhaseChanged)) handled = true;
    if (handled) args.Handled(true);
}

void on_manipulation_completed(Window *window, muxi::ManipulationCompletedRoutedEventArgs const &args)
{
    if (!window->pinching) return;
    window->pinching = false;
    Element *element = element_for_xaml(args.OriginalSource().try_as<mux::DependencyObject>());
    if (deliver_magnify(element, manipulation_point(window, args), 0, WSUGesturePhaseEnded)) args.Handled(true);
}

} // namespace

// MARK: Shared with the other sources

bool element_takes_pointer_input(Element const *element) noexcept
{
    // Controls and scroll elements always do.
    if (element->control) return true;
    if (element->context_menu) return true;
    if (!element->has_input) return false;
    // As in the headless platform (HeadlessElement.takesPresses): hover,
    // key, modifier, focus and accessibility callbacks take no presses, and
    // a move callback counts only on an element that does not track the
    // pointer, whose moves are then the pressed ones.
    auto const &i = element->input;
    return i.pointer_down || i.pointer_up || i.pointer_canceled || i.scrolled || i.magnified ||
           (i.pointer_moved && !element->tracks_pointer);
}

Element *window_hit_test(Window *window, WSUPoint point, HitTest kind)
{
    return hit_test(window, point, kind);
}

bool element_can_take_focus(Element const *element) noexcept
{
    if (!element || !element->focusable || !element_effectively_enabled(element) || !element_effectively_visible(element))
        return false;
    Window *window = element_window(element);
    return window && !window->closed;
}

bool window_preview_key(Window *window, const WSUKeyEvent *event, bool is_down)
{
    return window && window->key_preview && window->key_preview(window->key_preview_context, event, is_down);
}

void input_install(Window *window)
{
    auto root = window->root->host;
    HostPanel *self = window->root->impl.get();
    // The root always takes pointer input, so that leaving every element
    // for empty space is seen; it has no callbacks unless the shim sets them.
    // Controls handle their own presses (note 64): the root hears those too,
    // to keep the press, hover and cancel state.
    root.AddHandler(mux::UIElement::PointerPressedEvent(), box_value(muxi::PointerEventHandler(
        [self](auto &&, muxi::PointerRoutedEventArgs const &args) {
            Window *w = window_of(self);
            if (!w) return;
            const auto source = args.OriginalSource().try_as<mux::DependencyObject>();
            Element *handler = args.Handled() ? element_for_xaml(source) : control_with_unhandled_press(source);
            if (pointer_down(w, input_from(w, args), true, handler)) args.Handled(true);
        })), true);
    root.AddHandler(mux::UIElement::PointerMovedEvent(), box_value(muxi::PointerEventHandler(
        [self](auto &&, muxi::PointerRoutedEventArgs const &args) {
            if (Window *w = window_of(self))
                if (pointer_moved(w, input_from(w, args))) args.Handled(true);
        })), true);
    root.AddHandler(mux::UIElement::PointerReleasedEvent(), box_value(muxi::PointerEventHandler(
        [self](auto &&, muxi::PointerRoutedEventArgs const &args) {
            if (Window *w = window_of(self))
                if (pointer_up(w, input_from(w, args))) args.Handled(true);
        })), true);
    root.PointerExited([self](auto &&, muxi::PointerRoutedEventArgs const &args) {
        Window *w = window_of(self);
        if (w && args.OriginalSource() == w->root->host) pointer_leaves(w);
    });
    auto lost = [self](auto &&, muxi::PointerRoutedEventArgs const &) {
        // The system took the pointer away (a capture lost to another window,
        // a touch cancelled): the press ends without a release.
        Window *w = window_of(self);
        if (!w || g_press.window != w || g_press.buttons == 0 || g_press.swallowed) return;
        g_press.pointer = nullptr;
        cancel_press();
    };
    root.PointerCaptureLost(lost);
    root.PointerCanceled(lost);
    root.PointerWheelChanged([self](auto &&, muxi::PointerRoutedEventArgs const &args) {
        if (Window *w = window_of(self))
            if (input_wheel_event(w, args)) args.Handled(true);
    });
    root.ManipulationDelta([self](auto &&, muxi::ManipulationDeltaRoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_manipulation(w, args);
    });
    root.ManipulationCompleted([self](auto &&, muxi::ManipulationCompletedRoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_manipulation_completed(w, args);
    });
    root.PreviewKeyDown([self](auto &&, muxi::KeyRoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_preview_key(w, args, true);
    });
    root.PreviewKeyUp([self](auto &&, muxi::KeyRoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_preview_key(w, args, false);
    });
    root.KeyDown([self](auto &&, muxi::KeyRoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_key(w, args, true);
    });
    root.KeyUp([self](auto &&, muxi::KeyRoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_key(w, args, false);
    });
    root.GotFocus([self](auto &&, mux::RoutedEventArgs const &args) {
        if (Window *w = window_of(self)) on_got_focus(w, args);
    });
    // With nothing focused, keys still need somewhere to arrive in WinUI:
    // the root holds WinUI's focus then, without a focus visual.
    root.IsTabStop(true);
    root.AllowFocusOnInteraction(false);
    root.UseSystemFocusVisuals(false);
}

/// A wheel event at the root, or at a scroll element's content (Scroll.cpp),
/// which keeps WinUI's scroll viewer from taking it first.
bool input_wheel_event(Window *w, muxi::PointerRoutedEventArgs const &args)
{
    {
        auto point = args.GetCurrentPoint(w->root->host);
        auto properties = point.Properties();
        const int32_t delta = properties.MouseWheelDelta();
        UINT lines = 3;
        SystemParametersInfoW(properties.IsHorizontalMouseWheel() ? SPI_GETWHEELSCROLLCHARS : SPI_GETWHEELSCROLLLINES, 0,
                              &lines, 0);
        if (lines == WHEEL_PAGESCROLL) lines = 10;
        // A notch is the system's lines per notch times 16 points.
        const double points = delta / static_cast<double>(WHEEL_DELTA) * lines * 16.0;
        WSUScrollEvent event{};
        const WSUPoint where{point.Position().X, point.Position().Y};
        event.window_location = where;
        // Positive deltas move content towards its start: down for a wheel
        // rolled away from the user, right for a wheel tilted left.
        if (properties.IsHorizontalMouseWheel()) event.delta_x = -points;
        else event.delta_y = points;
        event.is_precise = point.PointerDeviceType() == mui::PointerDeviceType::Touchpad || (delta % WHEEL_DELTA) != 0;
        event.modifiers = key_modifiers(args.KeyModifiers());
        event.timestamp = monotonic_seconds();
        // A wheel message has no gesture phase (B3), even when a precision
        // touchpad sent it: WinUI gives content outside a scroll viewer the
        // touchpad's scrolling only as wheel messages.
        event.phase = WSUGesturePhaseNone;
        event.momentum_phase = WSUGesturePhaseNone;
        return scrolled(w, where, event);
    }
}

void input_tree_changed()
{
    if (g_dispatch_depth == 0 && press_is_broken()) cancel_press();
    else if (press_is_broken()) g_cancel_pending = true;
    for (Window *window : std::vector<Window *>(app().windows))
    {
        if (window->focused && (!element_can_take_focus(window->focused) || element_window(window->focused) != window))
        {
            // Nothing else is focused in its place.
            move_focus_and_sync(window, nullptr, true);
        }
        auto &hovered = window->hovered;
        for (auto it = hovered.begin(); it != hovered.end();)
        {
            if (element_window(*it) != window)
            {
                (*it)->release();
                it = hovered.erase(it);
            }
            else
            {
                ++it;
            }
        }
        // A cursor or tooltip whose element left the window is not shown;
        // the next move finds what is under the pointer.
        if (auto const &shows = window->shows)
        {
            const bool cursor_left = shows->cursor_element && element_window(shows->cursor_element.get()) != window;
            const bool tooltip_left = shows->tooltip_element && element_window(shows->tooltip_element.get()) != window;
            if (cursor_left || tooltip_left) shows_forget(window, false);
        }
    }
}

void input_window_lost(Window *window, bool closed)
{
    if (g_press.window == window && (g_press.buttons || g_press.handler || g_press.capturer)) cancel_press();
    // Hidden, minimized or closed, it shows no tooltip.
    shows_forget(window, closed);
    if (closed)
    {
        if (g_press.window == window)
        {
            g_press.window = nullptr;
            g_press.buttons = 0;
            g_press.swallowed = false;
            g_press.pointer = nullptr;
        }
        move_focus(window, nullptr);
        for (auto element : window->hovered) element->release();
        window->hovered.clear();
        window->has_pointer = false;
    }
}

void input_drag_started(Element *source)
{
    // The drag owns the pointer from now on (see HeadlessWindow.pointerTakenByDrag).
    hold(g_drag_source, source);
    cancel_press();
}

void input_window_shown(Window *window)
{
    post_to_ui([window = Ref<Window>(window)] { sync_xaml_focus(window.get()); });
}

void input_window_destroyed(Window *window)
{
    if (g_press.window == window) g_press = Press{};
    if (g_clicks.window == window) g_clicks.window = nullptr;
    hold(window->focused, nullptr);
    for (auto element : window->hovered) element->release();
    window->hovered.clear();
    window->shows = nullptr;
}

void input_shows_changed(Element *element)
{
    Window *window = element_window(element);
    if (!window || window->closed || !window->root) return;
    const bool frozen = g_press.capturer && g_press.window == window;
    if (window->has_pointer && !frozen && window->visible && !window->minimized)
    {
        update_shows(window, false);
        return;
    }
    // Not under the pointer now: what the window shows of this element is
    // brought up to date, so that a cursor image it no longer has is never
    // shown.
    auto const &shows = window->shows;
    if (!shows) return;
    guarded_void("showing a cursor and a tooltip", [&] {
        if (shows->cursor_element.get() == element)
            show_cursor(window, element->cursor != WSUCursorArrow || element->cursor_image ? element : nullptr);
        if (shows->tooltip_element.get() == element) show_tooltip(window, element->has_tooltip ? element : nullptr);
    });
}

} // namespace wsu

using namespace wsu;

// MARK: Input events

extern "C" WSU_API void wsu_element_set_input_callbacks(WSUElement handle, const WSUInputCallbacks *callbacks)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->input = callbacks ? *callbacks : WSUInputCallbacks{};
        element->has_input = callbacks != nullptr;
        // Touch pinches reach `magnified` through XAML manipulations.
        element->host.ManipulationMode(callbacks && callbacks->magnified ? muxi::ManipulationModes::Scale
                                                                         : muxi::ManipulationModes::System);
        element_update_hit_testing(element);
    });
}

extern "C" WSU_API void wsu_element_set_tracks_pointer(WSUElement handle, bool tracks)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->tracks_pointer = tracks;
        // A move callback takes presses only without tracking (A1).
        element_update_hit_testing(element);
    });
}

extern "C" WSU_API void wsu_element_capture_pointer(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    Window *window = element_window(element);
    if (!window || g_press.window != window || g_press.buttons == 0 || g_press.swallowed)
    {
        set_error(E_NOT_VALID_STATE, "wsu_element_capture_pointer: no pointer button is held in the element's window");
        return;
    }
    hold(g_press.capturer, element);
}

extern "C" WSU_API void wsu_element_release_pointer(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element || g_press.capturer != element) return;
    Window *window = g_press.window;
    hold(g_press.capturer, nullptr);
    update_hover(window);
}

extern "C" WSU_API void wsu_element_set_focusable(WSUElement handle, bool focusable)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->focusable = focusable;
        element->host.IsTabStop(focusable && element->enabled);
        element->host.AllowFocusOnInteraction(focusable);
        // The shim draws its own focus ring.
        element->host.UseSystemFocusVisuals(false);
        if (element->control) control_focusable_changed(element);
        input_tree_changed();
    });
}

extern "C" WSU_API bool wsu_element_focus(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return false;
    return guarded(__func__, false, [&] {
        if (!element_can_take_focus(element))
        {
            set_error(E_NOT_VALID_STATE,
                      "wsu_element_focus: the element must be focusable, enabled, visible and in an open window");
            return false;
        }
        // The element takes focus at once, whether or not the window is
        // shown; WinUI's focus follows as soon as the window can take it.
        Window *window = element_window(element);
        move_focus_and_sync(window, element, true);
        return window->focused == element;
    });
}

extern "C" WSU_API WSUElement wsu_window_focused_element(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed || !window->focused) return nullptr;
    return to_handle<WSUElement>(window->focused);
}

extern "C" WSU_API void wsu_window_clear_focus(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window) return;
    if (window->closed)
    {
        set_error(E_ILLEGAL_STATE_CHANGE, "wsu_window_clear_focus: the window is closed");
        return;
    }
    if (!window->focused) return;
    guarded_void(__func__, [&] {
        // As makeFirstResponder(nil): the element hears focus_changed(false)
        // now, and WinUI's focus goes to the root, which takes the keys with
        // nothing focused; a field's edit ends.
        move_focus_and_sync(window, nullptr, true);
    });
}

extern "C" WSU_API WSUElement wsu_window_element_at(WSUWindow handle, WSUPoint point)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    // An alert over the window takes every press itself (V6).
    if (!window || window->closed || alert_shown_over(window)) return nullptr;
    // The hit test a real press takes (`pointer_down`), over the bridge's own
    // model and through the window's layers. It reads the tree and calls
    // nothing: capture and the popovers' dismissal are a press's, not the
    // hit test's.
    return guarded(__func__, WSUElement{nullptr}, [&] {
        Element *element = window_hit_test(window, point, HitTest::Press);
        return element ? to_handle<WSUElement>(element) : nullptr;
    });
}

// MARK: Testing

/// Not part of the interface. Drives the bridge's pointer handling from a
/// test, as WinUI's pointer events would, with WinUI's own hit testing, so
/// that routing, hover, capture and cancelling can be checked without
/// moving the user's pointer. `action`: 0 press, 1 move, 2 release, 3 the
/// pointer leaves the window, 4 the system takes the pointer away.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_pointer(WSUWindow handle, int32_t action, WSUPoint point,
                                                               uint32_t button)
{
    WSU_UI_THREAD();
    static uint32_t held = 0;
    auto window = from_handle<Window>(handle, __func__);
    if (!window) return E_INVALIDARG;
    if (window->closed)
    {
        held = 0;
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        PointerInput input;
        input.point = point;
        input.modifiers = modifiers_now();
        switch (action)
        {
        case 0:
            input.button = button;
            input.buttons = held;
            held |= button;
            pointer_down(window, input);
            break;
        case 1:
            input.buttons = held;
            pointer_moved(window, input);
            break;
        case 2:
            held &= ~button;
            input.button = button;
            input.buttons = held;
            pointer_up(window, input);
            break;
        case 3:
            pointer_leaves(window);
            break;
        case 4:
            if (g_press.window == window && g_press.buttons && !g_press.swallowed) cancel_press();
            break;
        default:
            return E_INVALIDARG;
        }
        return 0;
    });
}

/// Not part of the interface. The control the window's root leaves a real
/// press at `point` to when WinUI leaves the press unhandled, read from what
/// would be its original source (XAML's topmost element there); nullptr when
/// the root would take such a press itself and capture the pointer.
/// `wsu_testing_pointer` reaches no WinUI event, so this is how a test sees
/// that decision.
extern "C" __declspec(dllexport) WSUElement wsu_testing_unhandled_press(WSUWindow handle, WSUPoint point)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed) return nullptr;
    return guarded(__func__, WSUElement{nullptr}, [&] {
        Element *control = control_with_unhandled_press(xaml_topmost(window, point));
        return control ? to_handle<WSUElement>(control) : nullptr;
    });
}

/// Not part of the interface. A mouse wheel turned over `point`, as WinUI's
/// wheel event would deliver it, without moving the user's pointer.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_wheel(WSUWindow handle, WSUPoint point, double delta_x,
                                                             double delta_y)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed) return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        WSUScrollEvent event{};
        event.window_location = point;
        event.delta_x = delta_x;
        event.delta_y = delta_y;
        event.modifiers = modifiers_now();
        event.timestamp = monotonic_seconds();
        // A wheel's notch is no gesture.
        event.phase = WSUGesturePhaseNone;
        event.momentum_phase = WSUGesturePhaseNone;
        scrolled(window, point, event);
        return 0;
    });
}

/// Not part of the interface. As `wsu_testing_wheel`, with `precise` saying
/// whether the scroll is in points from a precision touchpad, as WinUI
/// reports a touchpad's (`is_precise`), or a wheel's notches.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_scroll(WSUWindow handle, WSUPoint point, double delta_x,
                                                              double delta_y, bool precise)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed) return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        WSUScrollEvent event{};
        event.window_location = point;
        event.delta_x = delta_x;
        event.delta_y = delta_y;
        event.is_precise = precise;
        event.modifiers = modifiers_now();
        event.timestamp = monotonic_seconds();
        // As from WinUI: a wheel message has no gesture phase, a touchpad's included.
        event.phase = WSUGesturePhaseNone;
        event.momentum_phase = WSUGesturePhaseNone;
        scrolled(window, point, event);
        return 0;
    });
}

/// The window's own input site: the child window WinUI takes its keys in.
static HWND own_input_site(Window const *window)
{
    struct Search
    {
        HWND found = nullptr;
    } search;
    EnumChildWindows(
        window->hwnd,
        [](HWND child, LPARAM data) -> BOOL {
            wchar_t name[64] = {};
            GetClassNameW(child, name, 64);
            if (std::wcscmp(name, L"InputSiteWindowClass") != 0) return TRUE;
            reinterpret_cast<Search *>(data)->found = child;
            return FALSE;
        },
        reinterpret_cast<LPARAM>(&search));
    DWORD process = 0;
    if (search.found) GetWindowThreadProcessId(search.found, &process);
    return process == GetCurrentProcessId() ? search.found : nullptr;
}

static bool is_extended_key(uint32_t key)
{
    switch (key)
    {
    case VK_INSERT: case VK_DELETE: case VK_HOME: case VK_END: case VK_PRIOR: case VK_NEXT:
    case VK_LEFT: case VK_UP: case VK_RIGHT: case VK_DOWN: case VK_DIVIDE: case VK_NUMLOCK:
    case VK_RCONTROL: case VK_RMENU: case VK_LWIN: case VK_RWIN: case VK_APPS: case VK_SNAPSHOT:
        return true;
    default:
        return false;
    }
}

/// Not part of the interface. A key going down (`action` 0), up (1), or
/// pressed (2: down, the characters it types, up), as the window's own input
/// site receives a key from the keyboard: the messages are sent to that
/// child window of this process, and WinUI's own key routing takes them
/// from there, through the window's key preview, the menu bar's shortcuts,
/// the focused element and its ancestors, and a field's own editing. The
/// keyboard, the system's key state and the foreground window are not
/// touched. The modifiers are those `modifiers_now` reports
/// (`wsu_testing_modifiers`): with Alt and not Control, the key comes as a
/// system key, as Windows sends it. The characters are those the key types
/// on the thread's keyboard layout with those modifiers. Fails with
/// E_NOT_VALID_STATE when the window has no input site yet.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_key(WSUWindow handle, uint32_t virtual_key, int32_t action)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed || virtual_key == 0 || virtual_key > 0xFE || action < 0 || action > 2)
        return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        HWND site = own_input_site(window);
        if (!site)
        {
            set_error(E_NOT_VALID_STATE, "wsu_testing_key: the window has no input site yet");
            return E_NOT_VALID_STATE;
        }
        const uint32_t modifiers = modifiers_now();
        const bool alt = (modifiers & WSUModifierAlt) != 0, control = (modifiers & WSUModifierControl) != 0;
        const bool system = (alt && !control) || virtual_key == VK_F10 || virtual_key == VK_MENU;
        const UINT scan = MapVirtualKeyW(virtual_key, MAPVK_VK_TO_VSC);
        LPARAM down = 1 | (static_cast<LPARAM>(scan & 0xFF) << 16);
        if (is_extended_key(virtual_key)) down |= 1LL << 24;
        if (alt) down |= 1LL << 29;
        const LPARAM up = down | (1LL << 30) | (1LL << 31);
        Ref<Window> keep(window);
        if (action == 0 || action == 2) SendMessageW(site, system ? WM_SYSKEYDOWN : WM_KEYDOWN, virtual_key, down);
        if (action == 2 && !window->closed)
        {
            BYTE state[256] = {};
            keyboard_state_now(state);
            state[virtual_key] = 0x80;
            wchar_t typed[8] = {};
            // Flag 4: leave the keyboard's dead-key state alone.
            const int count = ToUnicodeEx(virtual_key, scan, state, typed, 8, 4, GetKeyboardLayout(0));
            for (int i = 0; i < count && !window->closed; ++i)
                SendMessageW(site, system ? WM_SYSCHAR : WM_CHAR, typed[i], down);
        }
        if ((action == 1 || action == 2) && !window->closed)
            SendMessageW(site, system ? WM_SYSKEYUP : WM_KEYUP, virtual_key, up);
        return 0;
    });
}

/// Not part of the interface. Text typed into the window as an input method
/// gives it, one character message per UTF-16 unit, sent to the window's own
/// input site: WinUI's focused text control takes it as typing, which the
/// bridge reports as the user's edit. No key goes down, so nothing reaches a
/// `key_down`. Fails with E_NOT_VALID_STATE when the window has no input site.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_type(WSUWindow handle, const char *text)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed || !text) return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        HWND site = own_input_site(window);
        if (!site)
        {
            set_error(E_NOT_VALID_STATE, "wsu_testing_type: the window has no input site yet");
            return E_NOT_VALID_STATE;
        }
        Ref<Window> keep(window);
        for (wchar_t unit : widen(text))
        {
            if (window->closed) break;
            SendMessageW(site, WM_CHAR, unit == L'\n' ? L'\r' : unit, 1);
        }
        return 0;
    });
}

/// Not part of the interface. A touch pinch's step over `point`, as XAML's
/// manipulation events deliver it, without touching the screen: `action` 1
/// is a change of scale by the factor `scale` (the pinch's first is preceded
/// by its beginning), 2 the fingers lifting. The pinch starts from the
/// element the press hit test finds there, where XAML's own hit test would
/// find it.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_magnify(WSUWindow handle, WSUPoint point, double scale,
                                                               int32_t action)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window || window->closed) return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        Element *element = hit_test(window, point);
        switch (action)
        {
        case 1:
            if (!window->pinching)
            {
                window->pinching = true;
                deliver_magnify(element, point, 0, WSUGesturePhaseBegan);
            }
            deliver_magnify(element, point, scale - 1.0, WSUGesturePhaseChanged);
            return 0;
        case 2:
            if (!window->pinching) return 0;
            window->pinching = false;
            deliver_magnify(element, point, 0, WSUGesturePhaseEnded);
            return 0;
        default:
            return E_INVALIDARG;
        }
    });
}

/// Not part of the interface. What the hover path shows in the window now
/// (V5), for a test that moves the pointer through `wsu_testing_pointer`:
/// the cursor it gave the window's root in `cursor` (a WSUCursor; -1 for an
/// image cursor, -2 for none), and in `text` the open tooltip's text, empty
/// when none is open. Returns whether a tooltip is open.
extern "C" __declspec(dllexport) bool wsu_testing_hover(WSUWindow handle, int32_t *cursor, char *text, int32_t capacity)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window) return false;
    return guarded(__func__, false, [&] {
        auto const &s = window->shows;
        if (cursor) *cursor = !s || !s->cursor_element ? -2 : s->cursor_image ? -1 : static_cast<int32_t>(s->cursor);
        const bool open = s && s->tooltip && s->tooltip.IsOpen();
        if (text && capacity > 0)
            std::snprintf(text, static_cast<size_t>(capacity), "%s", open ? narrow(s->tooltip_text).c_str() : "");
        return open;
    });
}