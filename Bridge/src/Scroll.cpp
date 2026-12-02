// Scroll.cpp: scroll elements (work package 3.14A).
//
// A scroll element is a WinUI ScrollViewer whose content is a canvas, the
// document, holding the element's children. The shim sets its one child's
// frame, and the document is as large as that child: the scrollable extent.
//
// The bridge keeps the offset in its model, so that hit testing and
// coordinate conversion follow it at once (`element_child_shift`). The mouse
// wheel is the bridge's: it goes to the elements under the pointer first and
// then scrolls the first scroll element their callbacks leave it to, in the
// headless platform's order (`scrolled` in Input.cpp), so the document keeps
// wheel events from the ScrollViewer. Touch, touchpad panning and the scroll
// bars are WinUI's own; the bridge reports what they do.
#include "pch.h"
#include "Controls.h"

using namespace winrt;

namespace wsu {

namespace {

WSUPoint maximum_offset(ControlState const &s)
{
    Element *e = s.element;
    WSUSize extent{0, 0};
    if (!e->children.empty()) extent = {e->children.front()->frame.width, e->children.front()->frame.height};
    return {s.scrolls_horizontally ? std::max(0.0, extent.width - e->frame.width) : 0,
            s.scrolls_vertically ? std::max(0.0, extent.height - e->frame.height) : 0};
}

WSUPoint clamped(ControlState const &s, WSUPoint p)
{
    const WSUPoint limit = maximum_offset(s);
    return {std::clamp(std::isfinite(p.x) ? p.x : 0.0, 0.0, limit.x), std::clamp(std::isfinite(p.y) ? p.y : 0.0, 0.0, limit.y)};
}

bool same(WSUPoint a, WSUPoint b) noexcept
{
    return a.x == b.x && a.y == b.y;
}

/// `offset_changed` for an offset the shim has not been told of.
void report(ControlState &s)
{
    if (same(s.offset, s.reported)) return;
    s.reported = s.offset;
    if (s.scroll_callbacks.offset_changed) s.scroll_callbacks.offset_changed(s.scroll_callbacks.context, s.offset);
}

/// Reports after the call that moved the offset has returned.
void report_later(std::shared_ptr<ControlState> const &state)
{
    post_to_ui([weak = std::weak_ptr<ControlState>(state)] {
        auto s = weak.lock();
        if (!s || !s->element) return;
        Ref<Element> keep(s->element);
        report(*s);
    });
}

void begin_user(ControlState &s)
{
    // The user moves the viewer from wherever it is now.
    s.programmatic_scroll = false;
    if (s.user_scrolling) return;
    s.user_scrolling = true;
    if (s.scroll_callbacks.interaction_changed) s.scroll_callbacks.interaction_changed(s.scroll_callbacks.context, true);
}

void end_user(ControlState &s)
{
    if (!s.user_scrolling) return;
    s.user_scrolling = false;
    if (s.scroll_callbacks.interaction_changed) s.scroll_callbacks.interaction_changed(s.scroll_callbacks.context, false);
}

/// Shows `offset`, already clamped, at once.
void jump(ControlState &s, WSUPoint offset)
{
    s.offset = offset;
    s.programmatic_scroll = true;
    // The viewer clamps to the extent it knows: let it know the latest.
    if (s.viewer.XamlRoot()) s.viewer.UpdateLayout();
    s.viewer.ChangeView(wf::IReference<double>(offset.x), wf::IReference<double>(offset.y), nullptr, true);
}

void apply_axes(ControlState &s)
{
    using SM = muxc::ScrollMode;
    using SBV = muxc::ScrollBarVisibility;
    s.viewer.HorizontalScrollMode(s.scrolls_horizontally ? SM::Enabled : SM::Disabled);
    s.viewer.VerticalScrollMode(s.scrolls_vertically ? SM::Enabled : SM::Disabled);
    s.viewer.HorizontalScrollBarVisibility(s.scrolls_horizontally && s.horizontal_indicator ? SBV::Auto : SBV::Hidden);
    s.viewer.VerticalScrollBarVisibility(s.scrolls_vertically && s.vertical_indicator ? SBV::Auto : SBV::Hidden);
}

bool in_scroll_bar(mux::DependencyObject object, muxc::ScrollViewer const &viewer)
{
    while (object && object != viewer)
    {
        if (object.try_as<muxc::Primitives::ScrollBar>()) return true;
        object = muxm::VisualTreeHelper::GetParent(object);
    }
    return false;
}

std::shared_ptr<ControlState> scroll_state(Element *element)
{
    return element && element->kind == WSUElementScroll ? element->control : nullptr;
}

} // namespace

mux::FrameworkElement scroll_create(Element *element, std::shared_ptr<ControlState> const &state)
{
    auto &s = *state;
    s.viewer = muxc::ScrollViewer();
    s.document = muxc::Canvas();
    // Hit by WinUI over its whole extent, so that touch pans anywhere.
    s.document.Background(muxm::SolidColorBrush(winrt::Windows::UI::Color{0, 0, 0, 0}));
    // At the top left when smaller than the viewport, where the model has it
    // (hit testing, `element_child_shift`): the viewer would centre content of
    // a fixed size.
    s.document.HorizontalAlignment(mux::HorizontalAlignment::Left);
    s.document.VerticalAlignment(mux::VerticalAlignment::Top);
    s.viewer.Content(s.document);
    s.viewer.IsTabStop(false);
    s.viewer.ZoomMode(muxc::ZoomMode::Disabled);
    apply_axes(s);
    (void)element;

    s.viewer.ViewChanged(user_handler(state, [](ControlState &s, auto &&, muxc::ScrollViewerViewChangedEventArgs const &args) {
        const WSUPoint now{s.viewer.HorizontalOffset(), s.viewer.VerticalOffset()};
        if (s.programmatic_scroll)
        {
            // The bridge's own jumps, which the model already has: the viewer
            // passes through them until it is where the model is.
            (void)args;
            if (same(now, s.offset)) s.programmatic_scroll = false;
            return;
        }
        s.offset = now;
        report(s);
    }));
    // An offset set before the viewer was in a live tree is shown once it
    // is: a viewer not loaded ignores ChangeView.
    s.viewer.Loaded(user_handler(state, [](ControlState &s, auto &&...) {
        const WSUPoint shown{s.viewer.HorizontalOffset(), s.viewer.VerticalOffset()};
        if (!same(shown, s.offset)) jump(s, s.offset);
    }));
    // Panning by touch or touchpad.
    s.viewer.DirectManipulationStarted(user_handler(state, [](ControlState &s, auto &&...) { begin_user(s); }));
    s.viewer.DirectManipulationCompleted(user_handler(state, [](ControlState &s, auto &&...) {
        s.offset = {s.viewer.HorizontalOffset(), s.viewer.VerticalOffset()};
        report(s);
        end_user(s);
    }));
    // Dragging a scroll bar. A press elsewhere on the viewer is not the
    // viewer's: it goes on to the bridge's routing (Input.cpp).
    auto weak = std::weak_ptr<ControlState>(state);
    s.viewer.AddHandler(mux::UIElement::PointerPressedEvent(),
                        box_value(muxi::PointerEventHandler([weak](auto &&, muxi::PointerRoutedEventArgs const &args) {
                            auto s = weak.lock();
                            if (!s || !s->element) return;
                            auto source = args.OriginalSource().try_as<mux::DependencyObject>();
                            if (in_scroll_bar(source, s->viewer))
                            {
                                Ref<Element> keep(s->element);
                                s->dragging = true;
                                begin_user(*s);
                            }
                            else if (element_for_xaml(source) == s->element)
                            {
                                args.Handled(false);
                            }
                        })),
                        true);
    auto released = [weak](auto &&, muxi::PointerRoutedEventArgs const &) {
        auto s = weak.lock();
        if (!s || !s->element || !s->dragging) return;
        Ref<Element> keep(s->element);
        s->dragging = false;
        end_user(*s);
    };
    s.viewer.AddHandler(mux::UIElement::PointerReleasedEvent(), box_value(muxi::PointerEventHandler(released)), true);
    s.viewer.AddHandler(mux::UIElement::PointerCaptureLostEvent(), box_value(muxi::PointerEventHandler(released)), true);
    // The wheel over the content is the bridge's.
    s.document.PointerWheelChanged([weak](auto &&, muxi::PointerRoutedEventArgs const &args) {
        auto s = weak.lock();
        if (!s || !s->element) return;
        Ref<Element> keep(s->element);
        if (Window *window = element_window(s->element)) input_wheel_event(window, args);
        args.Handled(true);
    });
    return s.viewer;
}

void scroll_frame_changed(Element *element)
{
    auto state = scroll_state(element);
    if (!state) return;
    auto &s = *state;
    s.viewer.Width(std::max(0.0, element->frame.width));
    s.viewer.Height(std::max(0.0, element->frame.height));
    WSUSize extent{0, 0};
    if (!element->children.empty()) extent = {element->children.front()->frame.width, element->children.front()->frame.height};
    s.document.Width(std::max(0.0, extent.width));
    s.document.Height(std::max(0.0, extent.height));
    // A smaller extent or a larger viewport can push the offset back.
    const WSUPoint next = clamped(s, s.offset);
    if (!same(next, s.offset))
    {
        jump(s, next);
        report_later(state);
    }
}

bool scroll_element_scroll_by(Element *element, WSUScrollEvent const &event)
{
    auto state = scroll_state(element);
    if (!state || !element_window(element) || !element_effectively_visible(element) || !element_effectively_enabled(element))
        return false;
    auto &s = *state;
    // Positive deltas move the content towards its start.
    const WSUPoint next = clamped(s, {s.offset.x - event.delta_x, s.offset.y - event.delta_y});
    if (same(next, s.offset)) return false;
    Ref<Element> keep(element);
    const bool was_scrolling = s.user_scrolling;
    begin_user(s);
    jump(s, next);
    report(s);
    if (!was_scrolling) end_user(s);
    return true;
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API void wsu_scroll_set_callbacks(WSUElement handle, const WSUScrollCallbacks *callbacks)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementScroll});
    if (!s) return;
    s->scroll_callbacks = callbacks ? *callbacks : WSUScrollCallbacks{};
}

extern "C" WSU_API void wsu_scroll_set_axes(WSUElement handle, bool horizontal, bool vertical)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementScroll});
    if (!s) return;
    guarded_void(__func__, [&] {
        s->scrolls_horizontally = horizontal;
        s->scrolls_vertically = vertical;
        apply_axes(*s);
        // As in the headless platform, the offset is limited to the new axes.
        const WSUPoint next = clamped(*s, s->offset);
        if (same(next, s->offset)) return;
        jump(*s, next);
        report_later(s->element->control);
    });
}

extern "C" WSU_API void wsu_scroll_set_indicators_visible(WSUElement handle, bool visible)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementScroll});
    if (!s) return;
    guarded_void(__func__, [&] {
        s->horizontal_indicator = s->vertical_indicator = visible;
        apply_axes(*s);
    });
}

extern "C" WSU_API void wsu_scroll_set_indicators(WSUElement handle, bool horizontal, bool vertical)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementScroll});
    if (!s) return;
    guarded_void(__func__, [&] {
        // A hidden indicator does not stop scrolling: the viewer's scroll
        // bar is hidden, not disabled.
        s->horizontal_indicator = horizontal;
        s->vertical_indicator = vertical;
        apply_axes(*s);
    });
}

/// Not part of the interface. Whether a scroll element's viewer shows its
/// horizontal and vertical scroll bars (while the content overflows), and
/// whether a field's own scroller does: bit 0 horizontal, bit 1 vertical;
/// for a field, bit 2 when its lines wrap.
extern "C" __declspec(dllexport) int32_t wsu_testing_scroll_bars(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element || !element->control) return -1;
    return guarded(__func__, int32_t(-1), [&]() -> int32_t {
        using SBV = muxc::ScrollBarVisibility;
        auto &s = *element->control;
        if (s.viewer)
            return (s.viewer.HorizontalScrollBarVisibility() == SBV::Auto ? 1 : 0) |
                   (s.viewer.VerticalScrollBarVisibility() == SBV::Auto ? 2 : 0);
        if (s.text_box)
            return (muxc::ScrollViewer::GetHorizontalScrollBarVisibility(s.text_box) == SBV::Auto ? 1 : 0) |
                   (muxc::ScrollViewer::GetVerticalScrollBarVisibility(s.text_box) == SBV::Auto ? 2 : 0) |
                   (s.text_box.TextWrapping() == mux::TextWrapping::Wrap ? 4 : 0);
        return -1;
    });
}

extern "C" WSU_API WSUPoint wsu_scroll_offset(WSUElement handle)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementScroll});
    return s ? s->offset : WSUPoint{0, 0};
}

extern "C" WSU_API void wsu_scroll_set_offset(WSUElement handle, WSUPoint offset, bool animated)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementScroll});
    if (!s) return;
    guarded_void(__func__, [&] {
        const WSUPoint next = clamped(*s, offset);
        if (!animated || !s->viewer.XamlRoot())
        {
            // Without a window to animate in, the offset moves at once.
            jump(*s, next);
            report_later(s->element->control);
            return;
        }
        // The offset follows WinUI's animation, reported as it moves.
        s->programmatic_scroll = false;
        s->viewer.UpdateLayout();
        s->viewer.ChangeView(wf::IReference<double>(next.x), wf::IReference<double>(next.y), nullptr, false);
    });
}
