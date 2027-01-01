// Controls.cpp: the stock controls (work package 3.14A).
//
// Each control is the WinUI control nearest to its AppKit counterpart, used
// as WinUI provides it:
//
//   button        Button
//   toggle        ToggleSwitch, the title as its content
//   check box     CheckBox, holding null for the mixed state
//   slider        Slider
//   picker        ComboBox, its items ComboBoxItems
//   segmented     SelectorBar
//   progress      ProgressBar, or ProgressRing when circular
//   colour well   DropDownButton showing the colour, a ColorPicker in its flyout
//   stepper       two RepeatButtons, up above down
//   radio button  RadioButton, in a group of its own (the shim groups them)
//   toggle button ToggleButton
//
// Fields are in Fields.cpp and scroll elements in Scroll.cpp; the press,
// focus and key rules the controls share with other elements are Input.cpp's.
#include "pch.h"
#include "Controls.h"

using namespace winrt;

namespace wsu {

#define WSU_ALL_CONTROLS                                                                                          \
    WSUElementButton, WSUElementToggle, WSUElementCheckBox, WSUElementSlider, WSUElementTextField,               \
        WSUElementTextEditor, WSUElementSecureField, WSUElementPicker, WSUElementSegmented, WSUElementProgress,  \
        WSUElementColorWell, WSUElementStepper, WSUElementRadioButton, WSUElementToggleButton

namespace {

/// Clamped to the range, then snapped to the nearest step from the minimum.
double snapped(ControlState const &s, double candidate)
{
    double result = std::min(std::max(candidate, s.minimum), s.maximum);
    if (s.step > 0)
    {
        result = s.minimum + std::round((result - s.minimum) / s.step) * s.step;
        result = std::min(result, s.maximum);
    }
    return result;
}

/// The user changed the value: `value_changed` when it differs.
void report_value(ControlState &s, double value)
{
    if (value == s.value) return;
    s.value = value;
    s.look++;
    if (s.callbacks.value_changed) s.callbacks.value_changed(s.callbacks.context, value);
}

void report_editing(ControlState &s, bool editing)
{
    if (s.callbacks.editing_changed) s.callbacks.editing_changed(s.callbacks.context, editing);
}

wf::IInspectable app_resource(const wchar_t *key)
{
    try
    {
        return mux::Application::Current().Resources().Lookup(box_value(key));
    }
    catch (...)
    {
        return nullptr;
    }
}

WSUColor from_color(winrt::Windows::UI::Color c) noexcept
{
    return {c.R / 255.f, c.G / 255.f, c.B / 255.f, c.A / 255.f};
}

bool same_color(WSUColor a, WSUColor b) noexcept
{
    return a.red == b.red && a.green == b.green && a.blue == b.blue && a.alpha == b.alpha;
}

void release_captures(mux::UIElement const &element)
{
    element.ReleasePointerCaptures();
    const int32_t count = muxm::VisualTreeHelper::GetChildrenCount(element);
    for (int32_t i = 0; i < count; ++i)
        if (auto child = muxm::VisualTreeHelper::GetChild(element, i).try_as<mux::UIElement>()) release_captures(child);
}


// MARK: Content

/// The image as a control shows it: a template in the control's text colour.
muxc::Image control_image(ControlState &s)
{
    auto &image = *s.image.get();
    WSUColor tint{0, 0, 0, 0};
    if (image.is_template)
    {
        tint = system_is_dark() ? WSUColor{1, 1, 1, 1} : WSUColor{0, 0, 0, 1};
        if (auto control = s.view.try_as<muxc::Control>())
            if (auto brush = control.Foreground().try_as<muxm::SolidColorBrush>()) tint = from_color(brush.Color());
    }
    muxc::Image view;
    view.Source(image_source(image, tint, false, 0, 0));
    view.Width(image.width / image.scale);
    view.Height(image.height / image.scale);
    view.Stretch(muxm::Stretch::Fill);
    view.VerticalAlignment(mux::VerticalAlignment::Center);
    return view;
}

void update_content(ControlState &s)
{
    switch (s.kind)
    {
    case WSUElementButton:
    case WSUElementToggleButton: {
        auto button = s.view.as<muxc::ContentControl>();
        if (!s.image)
        {
            button.Content(s.title.empty() ? nullptr : box_value(hstring(s.title)));
            break;
        }
        auto image = control_image(s);
        if (s.title.empty())
        {
            button.Content(image);
            break;
        }
        muxc::StackPanel panel;
        panel.Orientation(muxc::Orientation::Horizontal);
        panel.Spacing(4);
        panel.Children().Append(image);
        muxc::TextBlock text;
        text.Text(s.title);
        text.VerticalAlignment(mux::VerticalAlignment::Center);
        panel.Children().Append(text);
        button.Content(panel);
        break;
    }
    case WSUElementToggle: {
        // The title replaces WinUI's "On" and "Off".
        auto toggle = s.view.as<muxc::ToggleSwitch>();
        toggle.OnContent(box_value(hstring(s.title)));
        toggle.OffContent(box_value(hstring(s.title)));
        break;
    }
    case WSUElementCheckBox:
    case WSUElementRadioButton:
        s.view.as<muxc::ContentControl>().Content(s.title.empty() ? nullptr : box_value(hstring(s.title)));
        break;
    default:
        break;
    }
    control_apply_accessible_name(s);
}


void apply_value(ControlState &s);

/// Shows which items a user can choose: dimmed when not.
void show_items_enabled(ControlState &s)
{
    for (int32_t i = 0; i < static_cast<int32_t>(s.items.size()); ++i)
    {
        const bool enabled = control_item_enabled(s, i);
        if (auto combo = s.view.try_as<muxc::ComboBox>())
        {
            if (auto item = combo.Items().GetAt(static_cast<uint32_t>(i)).try_as<muxc::ComboBoxItem>()) item.IsEnabled(enabled);
        }
        else if (auto bar = s.view.try_as<muxc::SelectorBar>())
        {
            bar.Items().GetAt(static_cast<uint32_t>(i)).IsEnabled(enabled);
        }
    }
}

/// Shows the items of a picker or segmented control, and the value among them.
void show_items(ControlState &s)
{
    Programmatic scope(s);
    if (auto combo = s.view.try_as<muxc::ComboBox>())
    {
        combo.Items().Clear();
        // Items of their own, rather than strings in containers WinUI makes,
        // so that each can be disabled whether or not the list is open.
        for (auto const &title : s.items)
        {
            muxc::ComboBoxItem item;
            item.Content(box_value(hstring(title)));
            combo.Items().Append(item);
        }
    }
    else if (auto bar = s.view.try_as<muxc::SelectorBar>())
    {
        bar.Items().Clear();
        for (auto const &item : s.items)
        {
            muxc::SelectorBarItem entry;
            entry.Text(item);
            bar.Items().Append(entry);
        }
    }
    show_items_enabled(s);
    apply_value(s);
}

/// The next item a user can choose from `start`, one way or the other; -1
/// when there is none.
int32_t next_enabled_item(ControlState const &s, int32_t start, bool backward)
{
    const int32_t count = static_cast<int32_t>(s.items.size());
    int32_t index = backward ? std::min(start - 1, count - 1) : std::max(start + 1, 0);
    while (index >= 0 && index < count && !control_item_enabled(s, index)) index += backward ? -1 : 1;
    return index >= 0 && index < count ? index : -1;
}

/// Shows the value as nearly as the control can.
void apply_value(ControlState &s)
{
    Programmatic scope(s);
    const double v = s.value;
    auto index_for = [&](size_t count) -> int32_t {
        // Below the first item, as at -1, none is selected.
        if (count == 0 || !std::isfinite(v) || v <= -0.5) return -1;
        return static_cast<int32_t>(std::clamp<double>(std::round(v), 0, static_cast<double>(count - 1)));
    };
    switch (s.kind)
    {
    case WSUElementToggle: s.view.as<muxc::ToggleSwitch>().IsOn(v >= 0.5); break;
    case WSUElementCheckBox:
        // -1, AppKit's mixed state, nearest: no value at all.
        if (v <= -0.5) s.view.as<muxc::CheckBox>().IsChecked(nullptr);
        else s.view.as<muxc::CheckBox>().IsChecked(wf::IReference<bool>(v >= 0.5));
        break;
    case WSUElementRadioButton:
    case WSUElementToggleButton:
        s.view.as<muxc::Primitives::ToggleButton>().IsChecked(wf::IReference<bool>(v >= 0.5));
        break;
    case WSUElementSlider: s.view.as<muxc::Slider>().Value(v); break;
    case WSUElementProgress:
        if (auto ring = s.view.try_as<muxc::ProgressRing>()) ring.Value(v);
        else s.view.as<muxc::ProgressBar>().Value(v);
        break;
    case WSUElementPicker: s.view.as<muxc::ComboBox>().SelectedIndex(index_for(s.items.size())); break;
    case WSUElementSegmented: {
        auto bar = s.view.as<muxc::SelectorBar>();
        const int32_t index = index_for(s.items.size());
        bar.SelectedItem(index >= 0 ? bar.Items().GetAt(static_cast<uint32_t>(index)) : nullptr);
        break;
    }
    default:
        break;
    }
}

void apply_range(ControlState &s)
{
    Programmatic scope(s);
    const double span = s.maximum - s.minimum;
    auto set_range = [&](auto const &range) {
        // In this order, so that neither end is pushed by the other's old value.
        range.Minimum(std::min(s.minimum, range.Minimum()));
        range.Maximum(s.maximum);
        range.Minimum(s.minimum);
    };
    if (auto slider = s.view.try_as<muxc::Slider>())
    {
        set_range(slider);
        // A continuous slider still steps by something: a ten-thousandth.
        slider.StepFrequency(s.step > 0 ? s.step : (span > 0 ? span / 10000 : 1));
        slider.SmallChange(s.step > 0 ? s.step : (span > 0 ? span / 100 : 1));
        slider.LargeChange(span > 0 ? span / 10 : 1);
    }
    else if (auto bar = s.view.try_as<muxc::ProgressBar>())
    {
        set_range(bar);
    }
    else if (auto ring = s.view.try_as<muxc::ProgressRing>())
    {
        set_range(ring);
    }
    apply_value(s);
}

void apply_toggle_button_prominence(ControlState &s)
{
    // A toggle button has no accent style of its own: the prominent look is
    // its checked look, in the accent colour, put on its other states too.
    auto button = s.view.as<muxc::Control>();
    auto resources = button.Resources();
    resources.Clear();
    auto put = [&](const wchar_t *key, wf::IInspectable const &value) {
        if (value) resources.Insert(box_value(key), value);
    };
    const muxm::SolidColorBrush clear(winrt::Windows::UI::Color{0, 0, 0, 0});
    switch (s.prominence)
    {
    case WSUControlProminenceProminent:
        for (auto state : {L"", L"PointerOver", L"Pressed"})
        {
            put((std::wstring(L"ToggleButtonBackground") + state).c_str(), app_resource(L"AccentFillColorDefaultBrush"));
            put((std::wstring(L"ToggleButtonForeground") + state).c_str(), app_resource(L"TextOnAccentFillColorPrimaryBrush"));
        }
        break;
    case WSUControlProminenceBorderless:
        for (auto key : {L"ToggleButtonBackground", L"ToggleButtonBackgroundDisabled", L"ToggleButtonBorderBrush",
                         L"ToggleButtonBorderBrushPointerOver", L"ToggleButtonBorderBrushPressed",
                         L"ToggleButtonBorderBrushDisabled"})
            put(key, clear);
        put(L"ToggleButtonBackgroundPointerOver", app_resource(L"SubtleFillColorSecondaryBrush"));
        put(L"ToggleButtonBackgroundPressed", app_resource(L"SubtleFillColorTertiaryBrush"));
        break;
    case WSUControlProminenceDestructive:
        for (auto key : {L"ToggleButtonForeground", L"ToggleButtonForegroundPointerOver", L"ToggleButtonForegroundPressed"})
            put(key, app_resource(L"SystemFillColorCriticalBrush"));
        break;
    default:
        break;
    }
    reread_theme_resources(button);
}

void apply_prominence(ControlState &s)
{
    if (s.kind == WSUElementToggleButton) return apply_toggle_button_prominence(s);
    auto button = s.view.try_as<muxc::Button>();
    if (!button || s.kind != WSUElementButton) return;
    auto resources = button.Resources();
    resources.Clear();
    button.ClearValue(mux::FrameworkElement::StyleProperty());
    auto put = [&](const wchar_t *key, wf::IInspectable const &value) {
        if (value) resources.Insert(box_value(key), value);
    };
    const muxm::SolidColorBrush clear(winrt::Windows::UI::Color{0, 0, 0, 0});
    switch (s.prominence)
    {
    case WSUControlProminenceProminent:
        if (auto style = app_resource(L"AccentButtonStyle")) button.Style(style.as<mux::Style>());
        break;
    case WSUControlProminenceBorderless:
        // WinUI's lightweight styling: no background or border until hovered.
        for (auto key : {L"ButtonBackground", L"ButtonBackgroundDisabled", L"ButtonBorderBrush",
                         L"ButtonBorderBrushPointerOver", L"ButtonBorderBrushPressed", L"ButtonBorderBrushDisabled"})
            put(key, clear);
        put(L"ButtonBackgroundPointerOver", app_resource(L"SubtleFillColorSecondaryBrush"));
        put(L"ButtonBackgroundPressed", app_resource(L"SubtleFillColorTertiaryBrush"));
        break;
    case WSUControlProminenceDestructive:
        for (auto key : {L"ButtonForeground", L"ButtonForegroundPointerOver", L"ButtonForegroundPressed"})
            put(key, app_resource(L"SystemFillColorCriticalBrush"));
        break;
    default:
        break;
    }
    reread_theme_resources(button);
}

// MARK: Making controls

void slider_press_began(ControlState &s)
{
    if (s.dragging) return;
    s.dragging = true;
    report_editing(s, true);
}

void slider_press_ended(ControlState &s)
{
    if (!s.dragging) return;
    s.dragging = false;
    report_editing(s, false);
}

mux::FrameworkElement make_slider(std::shared_ptr<ControlState> const &state)
{
    muxc::Slider slider;
    slider.ValueChanged(user_handler(state, [](ControlState &s, auto &&, auto const &args) {
        report_value(s, snapped(s, args.NewValue()));
    }));
    // A drag is a press on the slider until its release. The press is seen
    // where it enters the slider's template, before the slider moves its
    // value, so that `editing_changed(true)` comes first.
    auto hooked = std::make_shared<bool>(false);
    slider.Loaded(user_handler(state, [hooked, weak = std::weak_ptr<ControlState>(state)](ControlState &s, auto &&...) {
        if (*hooked || muxm::VisualTreeHelper::GetChildrenCount(s.view) == 0) return;
        auto root = muxm::VisualTreeHelper::GetChild(s.view, 0).try_as<mux::UIElement>();
        if (!root) return;
        *hooked = true;
        root.AddHandler(mux::UIElement::PointerPressedEvent(),
                        box_value(muxi::PointerEventHandler([weak](auto &&, muxi::PointerRoutedEventArgs const &args) {
                            auto s = weak.lock();
                            if (!s || !s->element || !s->view.as<muxc::Control>().IsEnabled()) return;
                            if (!args.GetCurrentPoint(nullptr).Properties().IsLeftButtonPressed()) return;
                            Ref<Element> keep(s->element);
                            slider_press_began(*s);
                        })),
                        true);
    }));
    auto ended = [weak = std::weak_ptr<ControlState>(state)](auto &&, muxi::PointerRoutedEventArgs const &) {
        auto s = weak.lock();
        if (!s || !s->element) return;
        Ref<Element> keep(s->element);
        slider_press_ended(*s);
    };
    slider.AddHandler(mux::UIElement::PointerReleasedEvent(), box_value(muxi::PointerEventHandler(ended)), true);
    slider.AddHandler(mux::UIElement::PointerCaptureLostEvent(), box_value(muxi::PointerEventHandler(ended)), true);
    return slider;
}

mux::FrameworkElement make_progress(ControlState &s)
{
    if (s.circular)
    {
        muxc::ProgressRing ring;
        ring.IsActive(true);
        ring.IsIndeterminate(s.indeterminate);
        return ring;
    }
    muxc::ProgressBar bar;
    bar.IsIndeterminate(s.indeterminate);
    return bar;
}

mux::FrameworkElement make_color_well(std::shared_ptr<ControlState> const &state)
{
    auto &s = *state;
    muxc::DropDownButton button;
    s.swatch = muxc::Border();
    s.swatch.Width(24);
    s.swatch.Height(14);
    s.swatch.CornerRadius({2, 2, 2, 2});
    s.swatch.BorderThickness({1, 1, 1, 1});
    s.swatch.BorderBrush(muxm::SolidColorBrush(winrt::Windows::UI::Color{0x40, 0x80, 0x80, 0x80}));
    s.swatch.Background(muxm::SolidColorBrush(to_color(s.color)));
    button.Content(s.swatch);
    s.picker = muxc::ColorPicker();
    s.picker.IsAlphaEnabled(s.supports_alpha);
    s.picker.Color(to_color(s.color));
    s.picker.ColorChanged(user_handler(state, [](ControlState &s, auto &&, muxc::ColorChangedEventArgs const &args) {
        const WSUColor color = from_color(args.NewColor());
        s.swatch.Background(muxm::SolidColorBrush(args.NewColor()));
        if (same_color(color, s.color)) return;
        s.color = color;
        if (s.callbacks.color_changed) s.callbacks.color_changed(s.callbacks.context, color);
    }));
    muxc::Flyout flyout;
    flyout.Content(s.picker);
    button.Flyout(flyout);
    return button;
}

void step_by(ControlState &s, double direction)
{
    report_value(s, snapped(s, s.value + direction * s.step));
}

mux::FrameworkElement make_stepper(std::shared_ptr<ControlState> const &state)
{
    auto &s = *state;
    muxc::Grid grid;
    for (int i = 0; i < 2; ++i)
    {
        muxc::RowDefinition row;
        row.Height(mux::GridLengthHelper::FromValueAndType(1, mux::GridUnitType::Star));
        grid.RowDefinitions().Append(row);
    }
    auto make = [&](bool up) {
        muxc::Primitives::RepeatButton button;
        muxc::FontIcon icon;
        icon.Glyph(up ? L"" : L""); // ChevronUp, ChevronDown
        icon.FontSize(8);
        button.Content(icon);
        button.Padding({0, 0, 0, 0});
        button.MinWidth(0);
        button.MinHeight(0);
        button.HorizontalAlignment(mux::HorizontalAlignment::Stretch);
        button.VerticalAlignment(mux::VerticalAlignment::Stretch);
        button.AllowFocusOnInteraction(false);
        muxc::Grid::SetRow(button, up ? 0 : 1);
        button.Click(user_handler(state, [up](ControlState &s, auto &&...) { step_by(s, up ? 1 : -1); }));
        grid.Children().Append(button);
        return button;
    };
    s.up = make(true);
    s.down = make(false);
    // The stepper is one tab stop: the up button, which takes the arrows too.
    s.down.IsTabStop(false);
    grid.KeyDown(user_handler(state, [](ControlState &s, auto &&, muxi::KeyRoutedEventArgs const &args) {
        const auto key = args.Key();
        if (key != winrt::Windows::System::VirtualKey::Up && key != winrt::Windows::System::VirtualKey::Down) return;
        step_by(s, key == winrt::Windows::System::VirtualKey::Up ? 1 : -1);
        args.Handled(true);
    }));
    return grid;
}

void restyle_progress(ControlState &s)
{
    const bool circular = static_cast<bool>(s.view.try_as<muxc::ProgressRing>());
    if (circular == s.circular)
    {
        if (auto ring = s.view.try_as<muxc::ProgressRing>()) ring.IsIndeterminate(s.indeterminate);
        else s.view.as<muxc::ProgressBar>().IsIndeterminate(s.indeterminate);
        return;
    }
    Element *element = s.element;
    auto view = make_progress(s);
    // A twin's control is in the measuring host, an element's in its host.
    auto children = element ? element->host.Children() : control_measuring_host().Children();
    uint32_t index = 0;
    if (children.IndexOf(s.view, index)) children.SetAt(index, view);
    s.view = view;
    view.AllowFocusOnInteraction(false);
    if (element)
    {
        element->content = view;
        control_frame_changed(element);
        control_enabled_changed(element);
    }
    control_apply_size(s);
    update_content(s);
    apply_range(s);
}

bool reachable(Element *element)
{
    return element_window(element) && element_effectively_visible(element) && element_effectively_enabled(element);
}

} // namespace

// MARK: Shared with the other sources

bool is_field_kind(WSUElementKind kind) noexcept
{
    return kind == WSUElementTextField || kind == WSUElementTextEditor || kind == WSUElementSecureField;
}

bool control_item_enabled(ControlState const &s, int32_t index) noexcept
{
    return index < 0 || static_cast<size_t>(index) >= s.items_enabled.size() || s.items_enabled[static_cast<size_t>(index)];
}

mux::DependencyObject find_named_descendant(mux::DependencyObject const &root, std::wstring_view name)
{
    if (!root) return nullptr;
    const int32_t count = muxm::VisualTreeHelper::GetChildrenCount(root);
    for (int32_t i = 0; i < count; ++i)
    {
        auto child = muxm::VisualTreeHelper::GetChild(root, i);
        if (auto element = child.try_as<mux::FrameworkElement>(); element && element.Name() == name) return child;
        if (auto found = find_named_descendant(child, name)) return found;
    }
    return nullptr;
}

double control_font_size(WSUControlSize size) noexcept
{
    // The headless platform's table (HeadlessControl.sizeMetrics); regular
    // is WinUI's own 14.
    switch (size)
    {
    case WSUControlSizeSmall: return 12;
    case WSUControlSizeMini: return 10;
    case WSUControlSizeLarge: return 16;
    default: return 14;
    }
}

SliderMetrics slider_metrics(WSUControlSize size) noexcept
{
    // WinUI's slider is 32 high at every size, with an 18-point thumb box
    // and a 12-point dot. A Mac's small slider is about 19 high and its mini
    // one about 15: these are the nearest heights at which WinUI's 4-point
    // track sits on whole points, centred (8 and 6 points above and below
    // it), with a thumb that keeps a point clear of the frame above and
    // below (its disc, drawn 2 points beyond its box, is 18 and 14 points)
    // and its dot in the same proportion as WinUI's.
    switch (size)
    {
    case WSUControlSizeSmall: return {20, 14, 10};
    case WSUControlSizeMini: return {16, 10, 8};
    default: return {32, 18, 12};
    }
}

namespace {

/// The slider's height by its control size, by WinUI's lightweight
/// styling: the template's own resources (its height, the space above and
/// below the track, the thumb's box, dot and corners), overridden in the
/// slider's resources for small and mini, and WinUI's own otherwise.
void apply_slider_size(ControlState &s, muxc::Control const &control)
{
    static const wchar_t *const doubles[] = {L"SliderHorizontalHeight", L"SliderVerticalWidth",
                                             L"SliderPreContentMargin", L"SliderPostContentMargin",
                                             L"SliderHorizontalThumbWidth", L"SliderHorizontalThumbHeight",
                                             L"SliderVerticalThumbWidth", L"SliderVerticalThumbHeight",
                                             L"SliderInnerThumbWidth", L"SliderInnerThumbHeight"};
    auto resources = control.Resources();
    const bool own = s.size == WSUControlSizeSmall || s.size == WSUControlSizeMini;
    bool changed = false;
    if (!own)
    {
        for (auto key : doubles)
            if (resources.HasKey(box_value(key)))
            {
                resources.Remove(box_value(key));
                changed = true;
            }
        if (resources.HasKey(box_value(L"SliderThumbCornerRadius")))
        {
            resources.Remove(box_value(L"SliderThumbCornerRadius"));
            changed = true;
        }
    }
    else
    {
        const SliderMetrics m = slider_metrics(s.size);
        // The track's own height, WinUI's, centred between equal margins.
        double track = 4;
        try
        {
            track = unbox_value_or<double>(mux::Application::Current().Resources().Lookup(box_value(L"SliderTrackThemeHeight")), 4);
        }
        catch (...)
        {
        }
        const double margin = std::max(0.0, (m.height - track) / 2);
        const double values[] = {m.height, m.height, margin, margin, m.thumb, m.thumb, m.thumb, m.thumb, m.inner, m.inner};
        for (size_t i = 0; i < std::size(doubles); ++i) resources.Insert(box_value(doubles[i]), box_value(values[i]));
        // A round disc: the box and the 2 points the template draws beyond it.
        resources.Insert(box_value(L"SliderThumbCornerRadius"),
                         box_value(mux::CornerRadiusHelper::FromUniformRadius((m.thumb + 4) / 2)));
        changed = true;
    }
    // A template already applied reads its resources again.
    if (changed) reread_theme_resources(control);
}

} // namespace

void control_apply_size(ControlState &s)
{
    auto control = s.kind == WSUElementStepper ? nullptr : s.view.try_as<muxc::Control>();
    if (!control) return;
    // A field with a font of its own keeps it.
    if (!(is_field_kind(s.kind) && s.font)) control.FontSize(control_font_size(s.size));
    if (s.kind == WSUElementSlider) apply_slider_size(s, control);
    if (s.kind != WSUElementButton && s.kind != WSUElementToggleButton && s.kind != WSUElementColorWell) return;
    switch (s.size)
    {
    case WSUControlSizeSmall: control.Padding({8, 3, 8, 4}); break;
    case WSUControlSizeMini: control.Padding({6, 1, 6, 2}); break;
    case WSUControlSizeLarge: control.Padding({16, 8, 16, 9}); break;
    default: control.ClearValue(muxc::Control::PaddingProperty()); break;
    }
}

void reread_theme_resources(muxc::Control const &control)
{
    // A change of theme makes a control look its theme resources up again
    // (its style's and its template's). Applying the template again instead
    // would not reach the style, and loses a text box's text colour.
    const auto local = control.ReadLocalValue(mux::FrameworkElement::RequestedThemeProperty());
    control.RequestedTheme(control.ActualTheme() == mux::ElementTheme::Dark ? mux::ElementTheme::Light
                                                                             : mux::ElementTheme::Dark);
    if (local == mux::DependencyProperty::UnsetValue()) control.ClearValue(mux::FrameworkElement::RequestedThemeProperty());
    else control.SetValue(mux::FrameworkElement::RequestedThemeProperty(), local);
}

ControlState *control_of(WSUElement handle, const char *function, std::initializer_list<WSUElementKind> kinds)
{
    auto element = from_handle<Element>(handle, function);
    if (!element) return nullptr;
    if (!element->control || std::find(kinds.begin(), kinds.end(), element->kind) == kinds.end())
    {
        set_error(E_INVALIDARG, "%s: not available for an element of kind %d", function, static_cast<int>(element->kind));
        return nullptr;
    }
    return element->control.get();
}

mux::FrameworkElement control_make_view(std::shared_ptr<ControlState> const &state)
{
    switch (state->kind)
    {
    case WSUElementScroll:
        return scroll_create(state->element, state);
    case WSUElementTextField:
    case WSUElementTextEditor:
    case WSUElementSecureField:
        return field_create(state);
    case WSUElementButton: {
        muxc::Button button;
        button.Click(user_handler(state, [](ControlState &s, auto &&...) {
            // A button with a menu shows it instead of activating (Menus.cpp).
            if (button_menu_pressed(s.element)) return;
            if (s.callbacks.activated) s.callbacks.activated(s.callbacks.context);
        }));
        return button;
    }
    case WSUElementToggle: {
        muxc::ToggleSwitch toggle;
        // WinUI's style gives a switch a minimum width of 154 and a check box
        // one of 120, which only pads a short title; macOS's have none, and
        // a control with no title (its label drawn beside it by the shim) is
        // as wide as its switch or box.
        toggle.MinWidth(0);
        // Without a title it says nothing: WinUI's own words are "On" and "Off".
        toggle.OnContent(box_value(hstring()));
        toggle.OffContent(box_value(hstring()));
        toggle.Toggled(user_handler(state, [](ControlState &s, auto &&...) {
            report_value(s, s.view.as<muxc::ToggleSwitch>().IsOn() ? 1 : 0);
        }));
        return toggle;
    }
    case WSUElementCheckBox: {
        muxc::CheckBox box;
        box.MinWidth(0);
        auto changed = user_handler(state, [](ControlState &s, auto &&...) {
            auto checked = s.view.as<muxc::CheckBox>().IsChecked();
            const bool on = checked && checked.Value();
            if (!on && s.value <= -0.5)
            {
                // WinUI's cycle takes a mixed check box to off; the user's
                // click on one turns it on, as AppKit's does.
                Programmatic scope(s);
                s.view.as<muxc::CheckBox>().IsChecked(wf::IReference<bool>(true));
            }
            report_value(s, on || s.value <= -0.5 ? 1 : 0);
        });
        box.Checked(changed);
        box.Unchecked(changed);
        return box;
    }
    case WSUElementRadioButton: {
        muxc::RadioButton radio;
        radio.MinWidth(0);
        // A group of its own: turning one on turns no other off. Grouping is
        // the shim's.
        static uint64_t groups = 0;
        radio.GroupName(L"WSURadio" + std::to_wstring(++groups));
        // The user turns a radio button on, never off.
        radio.Checked(user_handler(state, [](ControlState &s, auto &&...) { report_value(s, 1); }));
        return radio;
    }
    case WSUElementToggleButton: {
        muxc::Primitives::ToggleButton toggle;
        auto changed = user_handler(state, [](ControlState &s, auto &&...) {
            auto checked = s.view.as<muxc::Primitives::ToggleButton>().IsChecked();
            report_value(s, checked && checked.Value() ? 1 : 0);
        });
        toggle.Checked(changed);
        toggle.Unchecked(changed);
        return toggle;
    }
    case WSUElementSlider:
        return make_slider(state);
    case WSUElementPicker: {
        muxc::ComboBox combo;
        combo.SelectionChanged(user_handler(state, [](ControlState &s, auto &&...) {
            const int32_t index = s.view.as<muxc::ComboBox>().SelectedIndex();
            if (index < 0) return;
            if (!control_item_enabled(s, index))
            {
                // A user cannot choose a disabled item: the choice is undone.
                apply_value(s);
                return;
            }
            report_value(s, index);
        }));
        // With items disabled, the arrow keys of a closed picker pass them
        // by: the next item a user can choose that way, or none.
        combo.PreviewKeyDown(user_handler(state, [](ControlState &s, auto &&, muxi::KeyRoutedEventArgs const &args) {
            using VK = winrt::Windows::System::VirtualKey;
            const auto key = args.Key();
            const bool backward = key == VK::Up || key == VK::Left;
            if (!backward && key != VK::Down && key != VK::Right) return;
            if (std::all_of(s.items_enabled.begin(), s.items_enabled.end(), [](bool e) { return e; })) return;
            auto combo = s.view.as<muxc::ComboBox>();
            if (combo.IsDropDownOpen()) return;
            args.Handled(true);
            const int32_t current = std::isfinite(s.value) ? static_cast<int32_t>(std::lround(s.value)) : -1;
            const int32_t next = next_enabled_item(s, current, backward);
            if (next < 0) return;
            {
                Programmatic scope(s);
                combo.SelectedIndex(next);
            }
            report_value(s, next);
        }));
        return combo;
    }
    case WSUElementSegmented: {
        muxc::SelectorBar bar;
        bar.SelectionChanged(user_handler(state, [](ControlState &s, auto &&...) {
            auto bar = s.view.as<muxc::SelectorBar>();
            uint32_t index = 0;
            if (auto item = bar.SelectedItem(); item && bar.Items().IndexOf(item, index))
            {
                if (!control_item_enabled(s, static_cast<int32_t>(index)))
                {
                    apply_value(s);
                    return;
                }
                report_value(s, index);
            }
        }));
        return bar;
    }
    case WSUElementProgress:
        return make_progress(*state);
    case WSUElementColorWell:
        return make_color_well(state);
    case WSUElementStepper:
        return make_stepper(state);
    default:
        return nullptr;
    }
}

bool control_create(Element *element)
{
    auto state = std::make_shared<ControlState>();
    state->kind = element->kind;
    state->element = element;
    element->control = state;
    mux::FrameworkElement view = control_make_view(state);
    if (!view)
    {
        element->control.reset();
        return false;
    }
    state->view = view;
    element->content = view;
    view.Width(0);
    view.Height(0);
    if (element->kind != WSUElementScroll)
    {
        // A click focuses a field, and not a button (as on macOS).
        if (!is_field_kind(element->kind)) view.AllowFocusOnInteraction(false);
        element->focusable = element->kind != WSUElementProgress;
        control_apply_size(*state);
        apply_range(*state);
    }
    control_focusable_changed(element);
    return true;
}

void control_sync_twin(ControlState &t, ControlState const &s)
{
    // Only what differs is applied: the shim's measurer sets the same look
    // again and again, and changes one thing at a time.
    if (t.size != s.size)
    {
        t.size = s.size;
        control_apply_size(t);
    }
    if (t.circular != s.circular || t.indeterminate != s.indeterminate)
    {
        t.circular = s.circular;
        t.indeterminate = s.indeterminate;
        restyle_progress(t);
    }
    if (t.title != s.title || t.image.get() != s.image.get())
    {
        t.title = s.title;
        t.image = s.image;
        update_content(t);
    }
    if (t.prominence != s.prominence)
    {
        t.prominence = s.prominence;
        apply_prominence(t);
    }
    if (t.items != s.items)
    {
        t.items = s.items;
        show_items(t);
    }
    if (t.minimum != s.minimum || t.maximum != s.maximum || t.step != s.step || t.value != s.value)
    {
        t.minimum = s.minimum;
        t.maximum = s.maximum;
        t.step = s.step;
        t.value = s.value;
        apply_range(t);
    }
    if (is_field_kind(s.kind)) field_sync_twin(t, s);
}
void control_frame_changed(Element *element)
{
    auto &s = *element->control;
    if (s.kind == WSUElementScroll)
    {
        scroll_frame_changed(element);
        return;
    }
    s.view.Width(std::max(0.0, element->frame.width));
    s.view.Height(std::max(0.0, element->frame.height));
}

void control_enabled_changed(Element *element)
{
    if (element->control)
    {
        // A disabled control is dimmed, also inside a disabled container.
        auto &s = *element->control;
        const bool enabled = element_effectively_enabled(element);
        if (auto control = s.view.try_as<muxc::Control>()) control.IsEnabled(enabled);
        for (auto const &part : {s.up, s.down})
            if (part) part.IsEnabled(enabled);
        control_focusable_changed(element);
    }
    for (auto child : element->children) control_enabled_changed(child);
}

void control_focusable_changed(Element *element)
{
    // The control is the tab stop, not its host.
    element->host.IsTabStop(false);
    if (auto target = control_focus_target(element)) target.IsTabStop(element->focusable && element->enabled);
}

muxc::Panel element_children_panel(Element const *element) noexcept
{
    if (element->control && element->control->document) return element->control->document;
    return element->host;
}

WSUPoint element_child_shift(Element const *element) noexcept
{
    if (!element || !element->control || element->kind != WSUElementScroll) return {0, 0};
    return element->control->offset;
}

muxc::Control control_focus_target(Element const *element) noexcept
{
    if (!element || !element->control) return nullptr;
    auto const &s = *element->control;
    switch (s.kind)
    {
    case WSUElementScroll:
    case WSUElementProgress: return nullptr;
    case WSUElementStepper: return s.up;
    default: return s.view.try_as<muxc::Control>();
    }
}

void control_press_canceled(Element *element)
{
    auto &s = *element->control;
    try
    {
        release_captures(s.view);
    }
    catch (...)
    {
    }
    // A cancelled drag ends.
    slider_press_ended(s);
}

/// The control's name to assistive technology: the label its element was
/// given (`wsu_element_set_accessibility`), or else its title, which a
/// control that does not show it still gives to assistive technology.
void control_apply_accessible_name(ControlState &s)
{
    const std::wstring &label = s.element ? s.element->accessibility.label : std::wstring();
    const std::wstring &name = !label.empty() ? label : s.title;
    if (!name.empty()) muxa::AutomationProperties::SetName(s.view, name);
    else s.view.ClearValue(muxa::AutomationProperties::NameProperty());
}

} // namespace wsu

using namespace wsu;

// MARK: The interface

extern "C" WSU_API void wsu_control_set_callbacks(WSUElement handle, const WSUControlCallbacks *callbacks)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    s->callbacks = callbacks ? *callbacks : WSUControlCallbacks{};
}

extern "C" WSU_API void wsu_control_set_title(WSUElement handle, const char *title)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    guarded_void(__func__, [&] {
        s->title = title ? widen(title) : std::wstring();
        s->look++;
        update_content(*s);
    });
}

extern "C" WSU_API void wsu_control_set_image(WSUElement handle, WSUImage image)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    Image *value = nullptr;
    if (image && !(value = from_handle<Image>(image, __func__))) return;
    guarded_void(__func__, [&] {
        s->image = Ref<Image>(value);
        s->look++;
        update_content(*s);
    });
}

extern "C" WSU_API void wsu_control_set_size(WSUElement handle, WSUControlSize size)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    if (size < WSUControlSizeRegular || size > WSUControlSizeLarge)
    {
        set_error(E_INVALIDARG, "wsu_control_set_size: unknown size %d", static_cast<int>(size));
        return;
    }
    guarded_void(__func__, [&] {
        s->size = size;
        s->look++;
        control_apply_size(*s);
    });
}

extern "C" WSU_API void wsu_control_set_prominence(WSUElement handle, WSUControlProminence prominence)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    if (prominence < WSUControlProminenceStandard || prominence > WSUControlProminenceDestructive)
    {
        set_error(E_INVALIDARG, "wsu_control_set_prominence: unknown prominence %d", static_cast<int>(prominence));
        return;
    }
    guarded_void(__func__, [&] {
        s->prominence = prominence;
        s->look++;
        apply_prominence(*s);
    });
}

extern "C" WSU_API void wsu_control_set_value(WSUElement handle, double value)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    guarded_void(__func__, [&] {
        s->value = value;
        s->look++;
        apply_value(*s);
    });
}

extern "C" WSU_API double wsu_control_value(WSUElement handle)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    return s ? s->value : 0;
}

extern "C" WSU_API void wsu_control_set_range(WSUElement handle, double minimum, double maximum, double step)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return;
    if (!std::isfinite(minimum) || !std::isfinite(maximum) || !std::isfinite(step) || minimum > maximum || step < 0)
    {
        set_error(E_INVALIDARG, "wsu_control_set_range: the range must be finite, ordered, with a step of 0 or more");
        return;
    }
    guarded_void(__func__, [&] {
        s->minimum = minimum;
        s->maximum = maximum;
        s->step = step;
        s->look++;
        apply_range(*s);
    });
}

extern "C" WSU_API void wsu_control_set_items(WSUElement handle, const char *const *titles, int32_t count)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementPicker, WSUElementSegmented});
    if (!s) return;
    if (count < 0 || (count > 0 && !titles))
    {
        set_error(E_INVALIDARG, "wsu_control_set_items: %d titles", static_cast<int>(count));
        return;
    }
    guarded_void(__func__, [&] {
        std::vector<std::wstring> items;
        for (int32_t i = 0; i < count; ++i) items.push_back(titles[i] ? widen(titles[i]) : std::wstring());
        // New items are all enabled.
        const bool any_disabled = !std::all_of(s->items_enabled.begin(), s->items_enabled.end(), [](bool e) { return e; });
        s->items_enabled.clear();
        if (items == s->items)
        {
            if (any_disabled) show_items_enabled(*s);
            return;
        }
        s->items = std::move(items);
        s->look++;
        show_items(*s);
    });
}

extern "C" WSU_API void wsu_control_set_items_enabled(WSUElement handle, const bool *enabled, int32_t count)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementPicker, WSUElementSegmented});
    if (!s) return;
    if (count < 0 || (count > 0 && !enabled))
    {
        set_error(E_INVALIDARG, "wsu_control_set_items_enabled: %d flags", static_cast<int>(count));
        return;
    }
    guarded_void(__func__, [&] {
        // NULL, or fewer flags than items, leaves the rest enabled.
        s->items_enabled.assign(enabled, enabled + count);
        show_items_enabled(*s);
    });
}

extern "C" WSU_API void wsu_progress_set_style(WSUElement handle, bool indeterminate, bool circular)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementProgress});
    if (!s) return;
    guarded_void(__func__, [&] {
        s->indeterminate = indeterminate;
        s->circular = circular;
        s->look++;
        restyle_progress(*s);
    });
}

extern "C" WSU_API void wsu_color_well_set(WSUElement handle, WSUColor color, bool supports_alpha)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSUElementColorWell});
    if (!s) return;
    guarded_void(__func__, [&] {
        Programmatic scope(*s);
        s->color = color;
        s->supports_alpha = supports_alpha;
        s->picker.IsAlphaEnabled(supports_alpha);
        s->picker.Color(to_color(color));
        s->swatch.Background(muxm::SolidColorBrush(to_color(color)));
    });
}

// MARK: Testing

/// Not part of the interface. Operates a control as a user would: through
/// its UI Automation patterns, as assistive technology does, or where those
/// do not cover the gesture, as the control's own input would. `action`:
/// 0 presses a button, toggle, check box or toggle button, selects a radio
/// button, or steps a stepper (up when `value` > 0); 1 sets the value a user
/// can set (a slider through its RangeValue pattern, a picker's or segmented
/// control's selected index); 2 drags a slider to `value` (press, move,
/// release); 3 chooses a colour in a colour well's picker, `value` being
/// 0xAARRGGBB; 4 chooses the picker's or segmented control's item at index
/// `value` through the item's own SelectionItem pattern; 5 is a slider's
/// press at x = `value` in the element's coordinates, or a move there with
/// the button held, which sets the value under that point (the press's
/// `editing_changed(true)` comes with the first); 6 ends that press.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_control(WSUElement handle, int32_t action, double value)
{
    WSU_UI_THREAD();
    auto s = control_of(handle, __func__, {WSU_ALL_CONTROLS});
    if (!s) return E_INVALIDARG;
    if (!reachable(s->element))
    {
        set_error(E_NOT_VALID_STATE, "wsu_testing_control: a user cannot reach the control");
        return E_NOT_VALID_STATE;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        Ref<Element> keep(s->element);
        auto pattern = [](mux::UIElement const &element, muxap::PatternInterface which) {
            return muxap::FrameworkElementAutomationPeer::CreatePeerForElement(element).GetPattern(which);
        };
        switch (action)
        {
        case 0:
            switch (s->kind)
            {
            case WSUElementButton:
                pattern(s->view, muxap::PatternInterface::Invoke).as<muxapr::IInvokeProvider>().Invoke();
                return 0;
            case WSUElementToggle:
            case WSUElementCheckBox:
            case WSUElementToggleButton:
                pattern(s->view, muxap::PatternInterface::Toggle).as<muxapr::IToggleProvider>().Toggle();
                return 0;
            case WSUElementRadioButton:
                pattern(s->view, muxap::PatternInterface::SelectionItem).as<muxapr::ISelectionItemProvider>().Select();
                return 0;
            case WSUElementStepper:
                pattern(value > 0 ? s->up : s->down, muxap::PatternInterface::Invoke).as<muxapr::IInvokeProvider>().Invoke();
                return 0;
            default:
                break;
            }
            break;
        case 1:
            switch (s->kind)
            {
            case WSUElementSlider:
                pattern(s->view, muxap::PatternInterface::RangeValue).as<muxapr::IRangeValueProvider>().SetValue(value);
                return 0;
            case WSUElementPicker:
                s->view.as<muxc::ComboBox>().SelectedIndex(static_cast<int32_t>(value));
                return 0;
            case WSUElementSegmented: {
                auto bar = s->view.as<muxc::SelectorBar>();
                bar.SelectedItem(bar.Items().GetAt(static_cast<uint32_t>(value)));
                return 0;
            }
            default:
                break;
            }
            break;
        case 2:
            if (s->kind != WSUElementSlider) break;
            slider_press_began(*s);
            s->view.as<muxc::Slider>().Value(value);
            slider_press_ended(*s);
            return 0;
        case 3: {
            if (s->kind != WSUElementColorWell) break;
            const auto argb = static_cast<uint32_t>(value);
            s->picker.Color(winrt::Windows::UI::Color{static_cast<uint8_t>(argb >> 24), static_cast<uint8_t>(argb >> 16),
                                                      static_cast<uint8_t>(argb >> 8), static_cast<uint8_t>(argb)});
            return 0;
        }
        case 4: {
            // An item chosen as assistive technology chooses it: its own
            // automation peer's SelectionItem pattern, which a disabled item
            // refuses.
            const auto index = static_cast<uint32_t>(value);
            mux::UIElement item{nullptr};
            if (auto combo = s->view.try_as<muxc::ComboBox>()) item = combo.Items().GetAt(index).as<mux::UIElement>();
            else if (auto bar = s->view.try_as<muxc::SelectorBar>()) item = bar.Items().GetAt(index);
            if (!item) break;
            auto provider = pattern(item, muxap::PatternInterface::SelectionItem);
            if (!provider)
            {
                set_error(E_NOT_VALID_STATE, "wsu_testing_control: item %u offers no SelectionItem pattern", index);
                return E_NOT_VALID_STATE;
            }
            provider.as<muxapr::ISelectionItemProvider>().Select();
            return 0;
        }
        case 5: {
            // A slider under the pointer, the primary button held: the value
            // under `value`, an x in the element's coordinates, along the
            // track as the slider's template lays it out (the thumb's centre
            // travels the track less the thumb's width).
            if (s->kind != WSUElementSlider) break;
            auto slider = s->view.as<muxc::Slider>();
            auto track = find_named_descendant(slider, L"HorizontalTemplate").try_as<mux::FrameworkElement>();
            mux::FrameworkElement along = track ? track : slider.as<mux::FrameworkElement>();
            auto thumb = find_named_descendant(slider, L"HorizontalThumb").try_as<mux::FrameworkElement>();
            const double thumb_width = thumb ? thumb.ActualWidth() : 0;
            const auto at = s->element->host.TransformToVisual(along).TransformPoint({static_cast<float>(value), 0});
            const double travel = along.ActualWidth() - thumb_width;
            const double fraction = travel > 0 ? std::clamp((at.X - thumb_width / 2) / travel, 0.0, 1.0) : 0.0;
            slider_press_began(*s);
            slider.Value(slider.Minimum() + fraction * (slider.Maximum() - slider.Minimum()));
            return 0;
        }
        case 6:
            // The slider's press, from action 5, ends.
            if (s->kind != WSUElementSlider) break;
            slider_press_ended(*s);
            return 0;
        default:
            break;
        }
        set_error(E_INVALIDARG, "wsu_testing_control: action %d does not apply to element kind %d", static_cast<int>(action),
                  static_cast<int>(s->kind));
        return E_INVALIDARG;
    });
}
