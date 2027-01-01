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
    case WSUElementToggle:
    case WSUElementCheckBox:
    case WSUElementRadioButton: {
        // The templates keep room between the switch, box or circle and its
        // title also when there is none; then the control is as wide as that.
        if (!twin.title.empty()) break;
        const wchar_t *part = twin.kind == WSUElementToggle     ? L"OuterBorder"
                              : twin.kind == WSUElementCheckBox ? L"NormalRectangle"
                                                                : L"OuterEllipse";
        if (auto indicator = find_named_descendant(twin.view, part).try_as<mux::UIElement>())
            result.width = indicator.DesiredSize().Width;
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
        // A spinner of a small size is half as large, as AppKit's is, which
        // is also the least WinUI draws.
        if (twin.circular && (twin.size == WSUControlSizeSmall || twin.size == WSUControlSizeMini)) result = {16, 16};
        if (!twin.circular && finite_w) result.width = std::max(result.width, proposed.width);
        break;
    default:
        break;
    }
    return result;
}

// MARK: Content insets

/// The rectangle a template gives the element showing a control's content,
/// in the control's coordinates: the element's layout slot, less its margin,
/// border and padding. Where the content sits inside that rectangle is its
/// alignment's business; the rectangle is the control's content area.
std::optional<WSURect> content_box(mux::FrameworkElement const &control, mux::FrameworkElement const &presenter)
{
    if (!presenter || presenter.Visibility() != mux::Visibility::Visible) return std::nullopt;
    const wf::Rect slot = muxc::Primitives::LayoutInformation::GetLayoutSlot(presenter);
    wf::Point origin{slot.X, slot.Y};
    // The slot is in the coordinates of the presenter's parent.
    if (auto parent = muxm::VisualTreeHelper::GetParent(presenter).try_as<mux::UIElement>())
        origin = parent.TransformToVisual(control).TransformPoint(origin);
    double x = origin.X, y = origin.Y, w = slot.Width, h = slot.Height;
    auto deflate = [&](mux::Thickness const &t) {
        x += t.Left;
        y += t.Top;
        w -= t.Left + t.Right;
        h -= t.Top + t.Bottom;
    };
    deflate(presenter.Margin());
    if (auto cp = presenter.try_as<muxc::ContentPresenter>())
    {
        deflate(cp.BorderThickness());
        deflate(cp.Padding());
    }
    else if (auto c = presenter.try_as<muxc::Control>())
    {
        deflate(c.BorderThickness());
        deflate(c.Padding());
    }
    return WSURect{x, y, std::max(0.0, w), std::max(0.0, h)};
}

mux::FrameworkElement named(mux::DependencyObject const &root, const wchar_t *name)
{
    return find_named_descendant(root, name).try_as<mux::FrameworkElement>();
}

/// The control's content insets, from its twin laid out at `size`.
WSUInsets template_insets(ControlState &twin, WSUSize size)
{
    auto view = twin.view;
    std::optional<WSURect> box;
    switch (twin.kind)
    {
    case WSUElementButton:
    case WSUElementToggleButton:
    case WSUElementCheckBox:
    case WSUElementRadioButton:
    case WSUElementPicker:
        box = content_box(view, named(view, L"ContentPresenter"));
        break;
    case WSUElementToggle: {
        // The title is shown by the presenter for the switch's state.
        const bool on = view.as<muxc::ToggleSwitch>().IsOn();
        box = content_box(view, named(view, on ? L"OnContentPresenter" : L"OffContentPresenter"));
        if (!box) box = content_box(view, named(view, on ? L"OffContentPresenter" : L"OnContentPresenter"));
        break;
    }
    case WSUElementSegmented: {
        // The segments' titles together: from the first one's to the last one's.
        auto bar = view.as<muxc::SelectorBar>();
        for (auto const &item : bar.Items())
        {
            auto element = item.as<mux::FrameworkElement>();
            mux::FrameworkElement text = named(element, L"PART_ContentPresenter");
            if (!text) text = muxm::VisualTreeHelper::GetChildrenCount(element) ? named(element, L"ContentPresenter") : nullptr;
            auto part = content_box(view, text ? text : element);
            if (!part) continue;
            if (!box)
            {
                box = part;
                continue;
            }
            const double x0 = std::min(box->x, part->x), y0 = std::min(box->y, part->y);
            const double x1 = std::max(box->x + box->width, part->x + part->width);
            const double y1 = std::max(box->y + box->height, part->y + part->height);
            box = WSURect{x0, y0, x1 - x0, y1 - y0};
        }
        break;
    }
    case WSUElementTextField:
    case WSUElementTextEditor:
    case WSUElementSecureField:
        box = content_box(view, named(view, L"ContentElement"));
        break;
    default:
        // A slider, stepper, progress indicator or colour well has no label
        // or text of its own.
        return {};
    }
    if (!box) return {};
    // Content larger than the frame overflows it: no space is left there.
    auto space = [](double value) { return std::max(0.0, value); };
    return {space(box->y), space(box->x), space(size.height - (box->y + box->height)),
            space(size.width - (box->x + box->width))};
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
                         WSUElementProgress, WSUElementColorWell, WSUElementStepper, WSUElementRadioButton,
                         WSUElementToggleButton});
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

extern "C" WSU_API WSUInsets wsu_control_content_insets(WSUElement handle)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__,
                        {WSUElementButton, WSUElementToggle, WSUElementCheckBox, WSUElementSlider, WSUElementTextField,
                         WSUElementTextEditor, WSUElementSecureField, WSUElementPicker, WSUElementSegmented,
                         WSUElementProgress, WSUElementColorWell, WSUElementStepper, WSUElementRadioButton,
                         WSUElementToggleButton});
    if (!s) return {};
    return guarded(__func__, WSUInsets{}, [&]() -> WSUInsets {
        // A field's own insets, when the shim set them, are the answer.
        WSUInsets insets{};
        if (is_field_kind(s->kind) && field_text_insets(*s, insets)) return insets;
        switch (s->kind)
        {
        case WSUElementSlider:
        case WSUElementStepper:
        case WSUElementProgress:
        case WSUElementColorWell: return WSUInsets{};
        default: break;
        }
        // The twin, as the control is at its current frame and look: like
        // measurement, the same wherever the control is.
        ControlState &twin = control_twin(*s);
        auto view = twin.view;
        WSUSize size{s->element ? s->element->frame.width : 0, s->element ? s->element->frame.height : 0};
        if (!(size.width > 0) || !(size.height > 0))
        {
            const WSUSize natural = measure_twin(twin, {INFINITY, INFINITY});
            if (!(size.width > 0)) size.width = natural.width;
            if (!(size.height > 0)) size.height = natural.height;
        }
        view.Width(size.width);
        view.Height(size.height);
        view.UpdateLayout();
        insets = template_insets(twin, size);
        view.ClearValue(mux::FrameworkElement::WidthProperty());
        view.ClearValue(mux::FrameworkElement::HeightProperty());
        view.InvalidateMeasure();
        return insets;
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
                         WSUElementProgress, WSUElementColorWell, WSUElementStepper, WSUElementRadioButton,
                         WSUElementToggleButton});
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