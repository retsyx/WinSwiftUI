// Measure.cpp: measuring controls (work package 3.14D).
//
// WinUI gives a control its style and template only in a live tree. A
// control outside one measures as its bare content: a button as its title's
// text, a slider or a picker as nothing. The shim measures controls before
// they are in any window (layout runs before elements exist, and a window's
// first size comes from its content), so every control is measured through
// a twin: a second XAML control of the same kind, kept in the measuring host
// and brought up to the control's look before it is measured.
//
// The measuring host is a canvas in a window that is never shown: a live
// tree, so styles and templates apply, that the user never sees, that takes
// no input or focus, and that UI Automation does not report. The twin is a
// separate object, so measuring never moves the control from where the app
// put it, never touches its state, and fires none of its callbacks. The
// answer is the same whether or not the control is, or has been, in a
// window, and whether or not any window exists.
//
// Cost: a control's last measurement is kept until its look changes or the
// proposal does. Otherwise the twin is brought up to date by applying only
// what differs, and measured with XAML's Measure.
#include "pch.h"
#include "Controls.h"

using namespace winrt;

namespace wsu {

muxc::Panel control_measuring_host()
{
    struct Holder
    {
        mux::Window window;
        muxc::Canvas canvas;
    };
    // Kept for the life of the process, like the render host (Element.cpp).
    static Holder *holder = [] {
        auto h = new Holder{mux::Window(), muxc::Canvas()};
        h->canvas.IsHitTestVisible(false);
        // As the elements' hosts (Element.cpp), so that sizes come out as they do there.
        h->canvas.UseLayoutRounding(false);
        muxa::AutomationProperties::SetAccessibilityView(h->canvas, muxap::AccessibilityView::Raw);
        h->window.Content(h->canvas);
        return h;
    }();
    return holder->canvas;
}

namespace {

bool same_size(WSUSize a, WSUSize b) noexcept
{
    auto same = [](double x, double y) { return x == y || (std::isinf(x) && std::isinf(y)); };
    return same(a.width, b.width) && same(a.height, b.height);
}

WSUSize desired(mux::FrameworkElement const &view, WSUSize proposed)
{
    const float inf = std::numeric_limits<float>::infinity();
    view.Measure({std::isfinite(proposed.width) ? static_cast<float>(std::max(0.0, proposed.width)) : inf,
                  std::isfinite(proposed.height) ? static_cast<float>(std::max(0.0, proposed.height)) : inf});
    const auto size = view.DesiredSize();
    return {size.Width, size.Height};
}

WSUSize measure_twin(ControlState &twin, WSUSize proposed)
{
    const bool finite_w = std::isfinite(proposed.width), finite_h = std::isfinite(proposed.height);
    // XAML never reports more than it is offered, but a control wants its
    // own size whatever it is offered, as in the headless platform: only the
    // controls that stretch are offered the width proposed, and only an
    // editor the height.
    const double inf = std::numeric_limits<double>::infinity();
    WSUSize offered{inf, inf};
    switch (twin.kind)
    {
    case WSUElementTextEditor:
        offered.height = proposed.height;
        [[fallthrough]];
    case WSUElementSlider:
    case WSUElementTextField:
    case WSUElementSecureField:
        offered.width = proposed.width;
        break;
    case WSUElementProgress:
        if (!twin.circular) offered.width = proposed.width;
        break;
    default:
        break;
    }
    proposed = offered;
    WSUSize result = desired(twin.view, proposed);
    switch (twin.kind)
    {
    case WSUElementPicker: {
        // A combo box measures the item it shows; a picker is as wide as
        // its widest item needs, whichever is chosen.
        auto combo = twin.view.as<muxc::ComboBox>();
        const int32_t shown = combo.SelectedIndex();
        for (int32_t i = 0; i < static_cast<int32_t>(twin.items.size()); ++i)
        {
            if (i == shown) continue;
            combo.SelectedIndex(i);
            const WSUSize size = desired(twin.view, proposed);
            result.width = std::max(result.width, size.width);
            result.height = std::max(result.height, size.height);
        }
        if (combo.SelectedIndex() != shown) combo.SelectedIndex(shown);
        break;
    }
    // Controls that fill their width take the width proposed, as their
    // templates stretch to it; an editor takes the height too.
    case WSUElementTextEditor:
        if (finite_h) result.height = std::max(result.height, proposed.height);
        [[fallthrough]];
    case WSUElementSlider:
    case WSUElementTextField:
    case WSUElementSecureField:
        if (finite_w) result.width = std::max(result.width, proposed.width);
        break;
    case WSUElementProgress:
        if (!twin.circular && finite_w) result.width = std::max(result.width, proposed.width);
        break;
    default:
        break;
    }
    return result;
}

} // namespace

void control_measuring_host_prepare(std::function<void()> then)
{
    // WinUI makes a window's content live, with styles and templates, a
    // moment after the content is set, on its own next turn; until then a
    // control in it measures as one in no tree.
    auto canvas = control_measuring_host().as<muxc::Canvas>();
    if (canvas.XamlRoot())
    {
        then();
        return;
    }
    auto done = std::make_shared<bool>(false);
    auto queue = mud::DispatcherQueue::GetForCurrentThread();
    auto fire = [done, then, queue] {
        if (*done) return;
        *done = true;
        // Outside the event that told, at the top of the loop.
        queue.TryEnqueue(mud::DispatcherQueuePriority::High, [then] { then(); });
    };
    canvas.Loaded([fire](auto &&, auto &&) { fire(); });
    // Should the content never be reported loaded, the app starts anyway.
    // Kept for the life of the process: nothing is destroyed at exit.
    struct Holder
    {
        mud::DispatcherQueueTimer timer;
    };
    static auto *timer = &(new Holder{queue.CreateTimer()})->timer;
    timer->Interval(std::chrono::milliseconds(2000));
    timer->IsRepeating(false);
    timer->Tick([fire](auto &&, auto &&) { fire(); });
    timer->Start();
}

ControlState::~ControlState()
{
    if (twin) control_twin_discard(*twin);
}

void control_twin_discard(ControlState &twin) noexcept
{
    try
    {
        auto children = control_measuring_host().Children();
        uint32_t index = 0;
        if (twin.view && children.IndexOf(twin.view, index)) children.RemoveAt(index);
    }
    catch (...)
    {
    }
}

ControlState &control_twin(ControlState &s)
{
    if (!s.twin)
    {
        auto twin = std::make_shared<ControlState>();
        twin->kind = s.kind;
        twin->view = control_make_view(twin);
        // Never focused, hit or reported.
        if (auto control = twin->view.try_as<muxc::Control>()) control.IsTabStop(false);
        twin->view.AllowFocusOnInteraction(false);
        twin->view.IsHitTestVisible(false);
        muxa::AutomationProperties::SetAccessibilityView(twin->view, muxap::AccessibilityView::Raw);
        // Values no control has, so that the first bringing up to date
        // applies the size and the range as a new control's are.
        twin->size = static_cast<WSUControlSize>(-1);
        twin->minimum = std::numeric_limits<double>::quiet_NaN();
        control_measuring_host().Children().Append(twin->view);
        s.twin = twin;
        s.twin_look = 0;
    }
    if (s.twin_look != s.look)
    {
        control_sync_twin(*s.twin, s);
        // A pass of layout lets the control settle as it would in a window
        // (a selector bar realizes its items in it).
        s.twin->view.UpdateLayout();
        s.twin_look = s.look;
    }
    return *s.twin;
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API WSUSize wsu_control_measure(WSUElement handle, WSUSize proposed)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__,
                        {WSUElementButton, WSUElementToggle, WSUElementCheckBox, WSUElementSlider, WSUElementTextField,
                         WSUElementTextEditor, WSUElementSecureField, WSUElementPicker, WSUElementSegmented,
                         WSUElementProgress, WSUElementColorWell, WSUElementStepper});
    if (!s) return {0, 0};
    return guarded(__func__, WSUSize{0, 0}, [&]() -> WSUSize {
        if (s->measured_look == s->look && same_size(s->measured_proposal, proposed)) return s->measured_size;
        const WSUSize result = measure_twin(control_twin(*s), proposed);
        s->measured_look = s->look;
        s->measured_proposal = proposed;
        s->measured_size = result;
        return result;
    });
}

/// Not part of the interface. XAML's own measure of a control where it is,
/// with the rules `wsu_control_measure` adds: what WinUI gives a control that
/// has loaded in a window, for the tests to compare with. Wrong for a control
/// that is not in a live tree, which is the point of the twin.
extern "C" __declspec(dllexport) WSUSize wsu_testing_measure_in_place(WSUElement handle, WSUSize proposed)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__,
                        {WSUElementButton, WSUElementToggle, WSUElementCheckBox, WSUElementSlider, WSUElementTextField,
                         WSUElementTextEditor, WSUElementSecureField, WSUElementPicker, WSUElementSegmented,
                         WSUElementProgress, WSUElementColorWell, WSUElementStepper});
    if (!s) return {0, 0};
    return guarded(__func__, WSUSize{0, 0}, [&]() -> WSUSize {
        Programmatic scope(*s);
        auto view = s->view;
        const double width = view.Width(), height = view.Height();
        view.ClearValue(mux::FrameworkElement::WidthProperty());
        view.ClearValue(mux::FrameworkElement::HeightProperty());
        const WSUSize result = measure_twin(*s, proposed);
        view.Width(width);
        view.Height(height);
        view.InvalidateMeasure();
        return result;
    });
}