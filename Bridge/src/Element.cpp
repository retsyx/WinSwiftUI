// Element.cpp: elements, accessibility, input events and verification.
//
// Every element is a HostPanel: a XAML Canvas subclass. Its children sit
// exactly at their frames (Canvas.Left/Top plus explicit Width/Height), and
// WinUI's layout never moves them. A text, shape or image element puts its
// drawing object (TextBlock, Path, Image) first among the host's children;
// element children follow. The host carries the frame, transform, opacity,
// clip, background, input handlers and automation peer for every kind.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

// MARK: Automation peer

namespace {

// From UIAutomationCoreApi.h, which the precompiled header leaves out.
constexpr HRESULT uia_element_not_enabled = static_cast<HRESULT>(0x80040200);
constexpr HRESULT uia_invalid_operation = static_cast<HRESULT>(0x80131509);

muxap::AutomationControlType control_type(Element const *element)
{
    using T = muxap::AutomationControlType;
    switch (element->accessibility.role)
    {
    case WSUAccessibilityRoleButton: return T::Button;
    case WSUAccessibilityRoleText: return T::Text;
    case WSUAccessibilityRoleImage: return T::Image;
    case WSUAccessibilityRoleGroup: return T::Group;
    case WSUAccessibilityRoleList: return T::List;
    case WSUAccessibilityRoleListItem: return T::ListItem;
    case WSUAccessibilityRoleHeader: return T::Text; // with a heading level
    case WSUAccessibilityRoleToggle: return T::Button;
    case WSUAccessibilityRoleSlider: return T::Slider;
    case WSUAccessibilityRoleLink: return T::Hyperlink;
    default: break;
    }
    switch (element->kind)
    {
    case WSUElementText: return T::Text;
    case WSUElementImage: return T::Image;
    case WSUElementContainer: return T::Group;
    default: return T::Custom;
    }
}

bool element_enabled(Element const *element)
{
    for (auto e = element; e; e = e->parent)
        if (!e->enabled) return false;
    return true;
}

struct ElementPeer : muxap::FrameworkElementAutomationPeerT<ElementPeer, muxapr::IInvokeProvider, muxapr::IValueProvider>
{
    using base = muxap::FrameworkElementAutomationPeerT<ElementPeer, muxapr::IInvokeProvider, muxapr::IValueProvider>;
    explicit ElementPeer(mux::FrameworkElement const &owner) : base(owner) {}

    Element *element() const
    {
        auto owner = Owner();
        auto host = owner ? owner.try_as<IElementHost>() : nullptr;
        return host ? host->bridge_element() : nullptr;
    }

    hstring GetClassNameCore() { return L"WSUElement"; }

    muxap::AutomationControlType GetAutomationControlTypeCore()
    {
        auto e = element();
        return e ? control_type(e) : muxap::AutomationControlType::Custom;
    }

    hstring GetLocalizedControlTypeCore() { return base::GetLocalizedControlTypeCore(); }

    bool IsControlElementCore()
    {
        auto e = element();
        if (!e || e->accessibility.hidden) return false;
        // A plain container with nothing to say stays out of the control
        // view; its children are promoted to its parent.
        return e->accessibility.set && (e->accessibility.role != WSUAccessibilityRoleNone ||
                                        !e->accessibility.label.empty() || e->accessibility.has_action);
    }

    bool IsContentElementCore() { return IsControlElementCore(); }

    bool IsEnabledCore()
    {
        auto e = element();
        return e ? element_enabled(e) : false;
    }

    wf::IInspectable GetPatternCore(muxap::PatternInterface pattern)
    {
        auto e = element();
        if (e && !e->accessibility.hidden)
        {
            if (pattern == muxap::PatternInterface::Invoke && e->accessibility.has_action) return *this;
            if (pattern == muxap::PatternInterface::Value && !e->accessibility.value.empty()) return *this;
        }
        return base::GetPatternCore(pattern);
    }

    wf::Collections::IVector<muxap::AutomationPeer> GetChildrenCore()
    {
        auto e = element();
        // Hidden from assistive technology with all its children.
        if (e && e->accessibility.hidden) return nullptr;
        // A labelled text element speaks for its text block.
        if (e && e->kind == WSUElementText && !e->accessibility.label.empty())
        {
            auto all = base::GetChildrenCore();
            if (!all) return all;
            auto result = single_threaded_vector<muxap::AutomationPeer>();
            for (auto const &peer : all)
            {
                auto framework = peer.try_as<muxap::FrameworkElementAutomationPeer>();
                if (framework && framework.Owner() == e->content) continue;
                result.Append(peer);
            }
            return result;
        }
        return base::GetChildrenCore();
    }

    // IInvokeProvider
    void Invoke()
    {
        auto e = element();
        if (!e || !e->accessibility.has_action) throw hresult_error(uia_invalid_operation, L"no default action");
        if (!element_enabled(e)) throw hresult_error(uia_element_not_enabled, L"the element is disabled");
        if (e->has_input && e->input.accessibility_activated) e->input.accessibility_activated(e->input.context);
    }

    // IValueProvider: the value is read-only to assistive technology.
    bool IsReadOnly() { return true; }
    hstring Value()
    {
        auto e = element();
        return e ? hstring(e->accessibility.value) : hstring();
    }
    void SetValue(hstring const &) { throw hresult_access_denied(L"the value is read-only"); }
};

} // namespace

muxap::AutomationPeer HostPanel::OnCreateAutomationPeer()
{
    return make<ElementPeer>(*this);
}

void HostPanel::set_cursor(WSUCursor cursor)
{
    using S = mui::InputSystemCursorShape;
    S shape = S::Arrow;
    switch (cursor)
    {
    case WSUCursorIBeam: shape = S::IBeam; break;
    case WSUCursorPointingHand: shape = S::Hand; break;
    case WSUCursorOpenHand: shape = S::SizeAll; break; // Windows has no open hand
    case WSUCursorClosedHand: shape = S::SizeAll; break;
    case WSUCursorCrosshair: shape = S::Cross; break;
    case WSUCursorResizeLeftRight: shape = S::SizeWestEast; break;
    case WSUCursorResizeUpDown: shape = S::SizeNorthSouth; break;
    case WSUCursorNotAllowed: shape = S::UniversalNo; break;
    default: break;
    }
    ProtectedCursor(mui::InputSystemCursor::Create(shape));
}

// MARK: Element objects

struct InputHandlers
{
    mux::UIElement::PointerPressed_revoker pressed;
    mux::UIElement::PointerReleased_revoker released;
    mux::UIElement::PointerMoved_revoker moved;
    mux::UIElement::PointerEntered_revoker entered;
    mux::UIElement::PointerExited_revoker exited;
    mux::UIElement::PointerCanceled_revoker canceled;
    mux::UIElement::PointerWheelChanged_revoker wheel;
    mux::UIElement::KeyDown_revoker key_down;
    mux::UIElement::KeyUp_revoker key_up;
    mux::UIElement::GotFocus_revoker got_focus;
    mux::UIElement::LostFocus_revoker lost_focus;
    mux::UIElement::ManipulationDelta_revoker manipulation;
};

Element::Element(WSUElementKind kind) : Object(ObjectType::Element), kind(kind)
{
    impl = make_self<HostPanel>();
    impl->element = this;
    host = impl.as<muxc::Canvas>();
    // Frames are exact: pixel snapping is the shim's decision, not WinUI's.
    host.UseLayoutRounding(false);
}

Element::~Element()
{
    try
    {
        handlers.reset();
        for (auto child : children)
        {
            child->parent = nullptr;
            child->release();
        }
        children.clear();
        if (host) host.Children().Clear();
    }
    catch (...)
    {
        report_exception("wsu_release(element)");
    }
    if (impl) impl->element = nullptr;
}

Element *element_for_xaml(mux::DependencyObject object) noexcept
{
    try
    {
        while (object)
        {
            if (auto host = object.try_as<IElementHost>())
            {
                if (auto element = host->bridge_element()) return element;
            }
            object = muxm::VisualTreeHelper::GetParent(object);
        }
    }
    catch (...)
    {
    }
    return nullptr;
}

Window *element_window(Element const *element) noexcept
{
    while (element && element->parent) element = element->parent;
    return element ? element->window : nullptr;
}

namespace {

void install_key_preview(Element *root);

Element *checked(WSUElement handle, const char *function)
{
    return from_handle<Element>(handle, function);
}

void apply_frame(Element *element)
{
    auto &f = element->frame;
    element->host.Width(std::max(0.0, f.width));
    element->host.Height(std::max(0.0, f.height));
    muxc::Canvas::SetLeft(element->host, f.x);
    muxc::Canvas::SetTop(element->host, f.y);
    if (element->shadow_layer) shadow_layer_sync(element);
}

/// Takes the element out of its parent, with its shadow, dropping the
/// parent's reference.
void detach_from_parent(Element *element)
{
    auto parent = element->parent;
    shadow_layer_detach(element);
    auto &list = parent->children;
    auto position = std::find(list.begin(), list.end(), element);
    uint32_t xaml_index = 0;
    if (parent->host.Children().IndexOf(element->host, xaml_index)) parent->host.Children().RemoveAt(xaml_index);
    if (position != list.end()) list.erase(position);
    element->parent = nullptr;
    element->pointer_inside = false;
    element->release();
}

} // namespace

void shadow_layer_attach(Element *element)
{
    if (!element->shadow_layer || !element->parent) return;
    auto children = element->parent->host.Children();
    uint32_t index = 0;
    if (children.IndexOf(element->shadow_layer, index)) return;
    if (!children.IndexOf(element->host, index)) return;
    children.InsertAt(index, element->shadow_layer);
    shadow_layer_sync(element);
}

void shadow_layer_detach(Element *element)
{
    if (!element->shadow_layer || !element->parent) return;
    auto children = element->parent->host.Children();
    uint32_t index = 0;
    if (children.IndexOf(element->shadow_layer, index)) children.RemoveAt(index);
}

void shadow_layer_sync(Element *element)
{
    auto &layer = element->shadow_layer;
    if (!layer) return;
    muxc::Canvas::SetLeft(layer, element->frame.x);
    muxc::Canvas::SetTop(layer, element->frame.y);
    layer.Opacity(element->opacity);
    layer.Visibility(element->hidden ? mux::Visibility::Collapsed : mux::Visibility::Visible);
    if (element->has_transform)
    {
        auto const &t = element->transform;
        muxm::MatrixTransform matrix;
        matrix.Matrix({t.a, t.b, t.c, t.d, t.tx, t.ty});
        layer.RenderTransform(matrix);
    }
    else
    {
        layer.RenderTransform(nullptr);
    }
}

Element *make_root_element()
{
    auto root = new Element(WSUElementContainer);
    install_key_preview(root);
    return root;
}

void element_tear_down(Element *element)
{
    for (auto child : element->children) element_tear_down(child);
    element->handlers.reset();
    element->has_input = false;
}

void element_content_frame_changed(Element *element)
{
    switch (element->kind)
    {
    case WSUElementText: text_element_update(element); break;
    case WSUElementShape: shape_element_update(element); break;
    case WSUElementImage: image_element_update(element); break;
    default: break;
    }
    if (element->has_shadow) element_update_shadow(element);
}

void element_update_hit_testing(Element *element)
{
    // XAML does not hit-test a panel with no background. A transparent brush
    // draws nothing but makes the whole frame take pointer input.
    if (element->background.alpha > 0)
    {
        element->host.Background(muxm::SolidColorBrush(to_color(element->background)));
    }
    else if (element->has_input)
    {
        element->host.Background(muxm::SolidColorBrush(winrt::Windows::UI::Color{0, 0, 0, 0}));
    }
    else
    {
        element->host.Background(nullptr);
    }
}

winrt::Windows::UI::Color to_color(WSUColor color) noexcept
{
    auto channel = [](float value) {
        return static_cast<uint8_t>(std::lround(std::clamp(value, 0.0f, 1.0f) * 255.0f));
    };
    return {channel(color.alpha), channel(color.red), channel(color.green), channel(color.blue)};
}

// MARK: Input

namespace {

struct ClickTracker
{
    double time = -1;
    POINT screen{};
    uint32_t button = 0;
    int32_t count = 0;
};
ClickTracker g_clicks;
muxi::Pointer g_pressed_pointer{nullptr};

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

/// Whether the event was raised for this element itself rather than bubbled
/// up from a descendant.
bool is_own_event(Element *element, wf::IInspectable const &source)
{
    return source == element->host || (element->content && source == element->content);
}

mux::UIElement window_content(Element *element)
{
    auto top = element;
    while (top->parent) top = top->parent;
    return top->host;
}

WSUPointerEvent make_pointer_event(Element *element, muxi::PointerRoutedEventArgs const &args)
{
    auto point = args.GetCurrentPoint(element->host);
    auto window_point = args.GetCurrentPoint(window_content(element));
    auto properties = point.Properties();
    WSUPointerEvent event{};
    event.location = {point.Position().X, point.Position().Y};
    event.window_location = {window_point.Position().X, window_point.Position().Y};
    event.button = changed_button(properties.PointerUpdateKind());
    event.buttons = pointer_buttons(properties);
    event.modifiers = key_modifiers(args.KeyModifiers());
    event.click_count = g_clicks.count > 0 ? g_clicks.count : 1;
    event.device = device_of(point.PointerDeviceType());
    event.timestamp = monotonic_seconds();
    return event;
}

void count_click(WSUPointerEvent &event)
{
    POINT screen{};
    GetCursorPos(&screen);
    const double now = event.timestamp;
    const bool same = g_clicks.button == event.button &&
                      now - g_clicks.time <= GetDoubleClickTime() / 1000.0 &&
                      std::abs(screen.x - g_clicks.screen.x) <= GetSystemMetrics(SM_CXDOUBLECLK) / 2 &&
                      std::abs(screen.y - g_clicks.screen.y) <= GetSystemMetrics(SM_CYDOUBLECLK) / 2;
    g_clicks.count = same ? g_clicks.count + 1 : 1;
    g_clicks.time = now;
    g_clicks.screen = screen;
    g_clicks.button = event.button;
    event.click_count = g_clicks.count;
}

bool deliverable(Element *element)
{
    return element && element->has_input && element_enabled(element);
}

void on_pressed(HostPanel *self, muxi::PointerRoutedEventArgs const &args)
{
    auto element = self->element;
    if (!deliverable(element)) return;
    auto event = make_pointer_event(element, args);
    // A press bubbles through several elements; count it once, by its
    // input frame.
    static uint32_t last_frame = 0;
    static uint32_t last_pointer = 0;
    auto point = args.GetCurrentPoint(nullptr);
    if (point.FrameId() != last_frame || point.PointerId() != last_pointer || g_clicks.time < 0)
    {
        last_frame = point.FrameId();
        last_pointer = point.PointerId();
        count_click(event);
        g_pressed_pointer = args.Pointer();
    }
    else
    {
        event.click_count = g_clicks.count;
    }
    if (element->input.pointer_down && element->input.pointer_down(element->input.context, &event)) args.Handled(true);
}

void on_released(HostPanel *self, muxi::PointerRoutedEventArgs const &args)
{
    auto element = self->element;
    if (!deliverable(element)) return;
    auto event = make_pointer_event(element, args);
    if (element->input.pointer_up && element->input.pointer_up(element->input.context, &event)) args.Handled(true);
}

void on_moved(HostPanel *self, muxi::PointerRoutedEventArgs const &args)
{
    auto element = self->element;
    if (!deliverable(element)) return;
    auto event = make_pointer_event(element, args);
    event.button = 0;
    // Moves with no button held arrive only while tracking is on.
    if (event.buttons == 0 && !element->tracks_pointer) return;
    if (element->input.pointer_moved && element->input.pointer_moved(element->input.context, &event)) args.Handled(true);
}

void on_entered(HostPanel *self, muxi::PointerRoutedEventArgs const &args)
{
    auto element = self->element;
    if (!deliverable(element) || !is_own_event(element, args.OriginalSource())) return;
    auto event = make_pointer_event(element, args);
    event.button = 0;
    if (element->pointer_inside) return;
    element->pointer_inside = true;
    if (event.buttons == 0 && !element->tracks_pointer) return;
    if (element->input.pointer_entered) element->input.pointer_entered(element->input.context, &event);
}

void on_exited(HostPanel *self, muxi::PointerRoutedEventArgs const &args)
{
    auto element = self->element;
    if (!deliverable(element) || !is_own_event(element, args.OriginalSource())) return;
    auto event = make_pointer_event(element, args);
    event.button = 0;
    if (!element->pointer_inside) return;
    element->pointer_inside = false;
    if (event.buttons == 0 && !element->tracks_pointer) return;
    if (element->input.pointer_exited) element->input.pointer_exited(element->input.context, &event);
}

void on_wheel(HostPanel *self, muxi::PointerRoutedEventArgs const &args)
{
    auto element = self->element;
    if (!deliverable(element) || !element->input.scrolled) return;
    auto point = args.GetCurrentPoint(element->host);
    auto window_point = args.GetCurrentPoint(window_content(element));
    auto properties = point.Properties();
    const int32_t delta = properties.MouseWheelDelta();
    UINT lines = 3;
    SystemParametersInfoW(properties.IsHorizontalMouseWheel() ? SPI_GETWHEELSCROLLCHARS : SPI_GETWHEELSCROLLLINES, 0,
                          &lines, 0);
    if (lines == WHEEL_PAGESCROLL) lines = 10;
    // One notch scrolls `lines` lines of about 16 points each.
    const double points = delta / static_cast<double>(WHEEL_DELTA) * lines * 16.0;
    WSUScrollEvent event{};
    event.location = {point.Position().X, point.Position().Y};
    event.window_location = {window_point.Position().X, window_point.Position().Y};
    // Positive deltas move content towards its start: down for a wheel
    // rolled away from the user, right for a wheel tilted left.
    if (properties.IsHorizontalMouseWheel()) event.delta_x = -points;
    else event.delta_y = points;
    event.is_precise = point.PointerDeviceType() == mui::PointerDeviceType::Touchpad || (delta % WHEEL_DELTA) != 0;
    event.modifiers = key_modifiers(args.KeyModifiers());
    event.timestamp = monotonic_seconds();
    if (element->input.scrolled(element->input.context, &event)) args.Handled(true);
}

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

void on_key(HostPanel *self, muxi::KeyRoutedEventArgs const &args, bool down)
{
    auto element = self->element;
    if (!deliverable(element)) return;
    auto status = args.KeyStatus();
    const auto key = static_cast<uint32_t>(args.Key());
    // As in AppKit, a modifier key on its own is a change of modifiers
    // (flagsChanged), not a key press.
    if (is_modifier_key(key))
    {
        if (element->input.modifiers_changed) element->input.modifiers_changed(element->input.context, modifiers_now());
        return;
    }
    auto callback = down ? element->input.key_down : element->input.key_up;
    if (!callback) return;
    WSUKeyEvent event{};
    std::string characters, unmodified;
    fill_key_event(event, key, status.ScanCode, down && status.WasKeyDown, characters, unmodified);
    if (callback(element->input.context, &event)) args.Handled(true);
}

void on_focus(HostPanel *self, mux::RoutedEventArgs const &args, bool has_focus)
{
    auto element = self->element;
    if (!deliverable(element) || !is_own_event(element, args.OriginalSource())) return;
    // WinUI can report the same focus twice (programmatic focus, then the
    // window's activation); report changes only.
    if (element->has_focus == has_focus) return;
    element->has_focus = has_focus;
    if (element->input.focus_changed) element->input.focus_changed(element->input.context, has_focus);
}

void install_input(Element *element)
{
    if (element->handlers) return;
    auto handlers = std::make_unique<InputHandlers>();
    HostPanel *self = element->impl.get();
    auto &host = element->host;
    handlers->pressed = host.PointerPressed(auto_revoke, [self](auto &&, auto const &args) { on_pressed(self, args); });
    handlers->released = host.PointerReleased(auto_revoke, [self](auto &&, auto const &args) { on_released(self, args); });
    handlers->moved = host.PointerMoved(auto_revoke, [self](auto &&, auto const &args) { on_moved(self, args); });
    handlers->entered = host.PointerEntered(auto_revoke, [self](auto &&, auto const &args) { on_entered(self, args); });
    handlers->exited = host.PointerExited(auto_revoke, [self](auto &&, auto const &args) { on_exited(self, args); });
    handlers->canceled = host.PointerCanceled(auto_revoke, [self](auto &&, auto const &args) { on_exited(self, args); });
    handlers->wheel = host.PointerWheelChanged(auto_revoke, [self](auto &&, auto const &args) { on_wheel(self, args); });
    handlers->key_down = host.KeyDown(auto_revoke, [self](auto &&, auto const &args) { on_key(self, args, true); });
    handlers->key_up = host.KeyUp(auto_revoke, [self](auto &&, auto const &args) { on_key(self, args, false); });
    handlers->got_focus = host.GotFocus(auto_revoke, [self](auto &&, auto const &args) { on_focus(self, args, true); });
    handlers->lost_focus = host.LostFocus(auto_revoke, [self](auto &&, auto const &args) { on_focus(self, args, false); });
    handlers->manipulation = host.ManipulationDelta(auto_revoke, [self](auto &&, muxi::ManipulationDeltaRoutedEventArgs const &args) {
        auto element = self->element;
        if (!deliverable(element) || !element->input.magnified) return;
        const double scale = args.Delta().Scale;
        if (scale == 1.0) return;
        WSUMagnifyEvent event{};
        event.location = {args.Position().X, args.Position().Y};
        event.magnification = scale - 1.0;
        event.timestamp = monotonic_seconds();
        if (element->input.magnified(element->input.context, &event)) args.Handled(true);
    });
    element->handlers = std::move(handlers);
}

void install_key_preview(Element *root)
{
    HostPanel *self = root->impl.get();
    auto preview = [self](muxi::KeyRoutedEventArgs const &args, bool down) {
        auto element = self->element;
        if (!element || !element->window || !element->window->key_preview) return;
        auto status = args.KeyStatus();
        WSUKeyEvent event{};
        std::string characters, unmodified;
        fill_key_event(event, static_cast<uint32_t>(args.Key()), status.ScanCode, down && status.WasKeyDown, characters,
                       unmodified);
        if (window_preview_key(element->window, &event, down)) args.Handled(true);
    };
    root->host.PreviewKeyDown([preview](auto &&, muxi::KeyRoutedEventArgs const &args) { preview(args, true); });
    root->host.PreviewKeyUp([preview](auto &&, muxi::KeyRoutedEventArgs const &args) { preview(args, false); });
}

} // namespace

void fill_key_event(WSUKeyEvent &event, uint32_t virtual_key, uint32_t scan_code, bool is_repeat,
                    std::string &characters, std::string &unmodified)
{
    event.virtual_key = virtual_key;
    event.scan_code = scan_code;
    event.modifiers = modifiers_now();
    event.is_repeat = is_repeat;
    event.timestamp = monotonic_seconds();
    BYTE state[256] = {};
    GetKeyboardState(state);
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

// MARK: Clips

namespace {

struct __declspec(uuid("0657AF73-53FD-47CF-84FF-C8492D2A80A3")) IGeometrySource2DInterop : ::IUnknown
{
    virtual HRESULT __stdcall GetGeometry(ID2D1Geometry **value) = 0;
    virtual HRESULT __stdcall TryGetGeometryUsingFactory(ID2D1Factory *factory, ID2D1Geometry **value) = 0;
};

/// Hands a path to composition as a Direct2D geometry. Composition asks for
/// it through IGeometrySource2DInterop, possibly with a factory of its own.
struct GeometrySource : implements<GeometrySource, winrt::Windows::Graphics::IGeometrySource2D, IGeometrySource2DInterop>
{
    GeometrySource(Ref<Path> path, bool even_odd) : path(std::move(path)), even_odd(even_odd) {}

    HRESULT __stdcall GetGeometry(ID2D1Geometry **value) override
    {
        if (!value) return E_POINTER;
        *value = nullptr;
        try
        {
            auto geometry = make_d2d_geometry(*path.get(), even_odd);
            *value = geometry.detach();
            return S_OK;
        }
        catch (...)
        {
            return to_hresult();
        }
    }

    HRESULT __stdcall TryGetGeometryUsingFactory(ID2D1Factory *factory, ID2D1Geometry **value) override
    {
        if (!value) return E_POINTER;
        *value = nullptr;
        if (!factory) return E_INVALIDARG;
        com_ptr<ID2D1Factory> mine;
        mine.copy_from(static_cast<ID2D1Factory *>(d2d_factory()));
        if (factory == mine.get()) return GetGeometry(value);
        // Rebuild the path in the caller's factory.
        try
        {
            com_ptr<ID2D1PathGeometry> geometry;
            check_hresult(factory->CreatePathGeometry(geometry.put()));
            com_ptr<ID2D1Geometry> built = make_d2d_geometry(*path.get(), even_odd);
            com_ptr<ID2D1GeometrySink> sink;
            check_hresult(geometry->Open(sink.put()));
            check_hresult(built->Outline(nullptr, sink.get()));
            check_hresult(sink->Close());
            *value = geometry.as<ID2D1Geometry>().detach();
            return S_OK;
        }
        catch (...)
        {
            return to_hresult();
        }
    }

    Ref<Path> path;
    bool even_odd;
};

void apply_clip(Element *element)
{
    auto visual = mux::Hosting::ElementCompositionPreview::GetElementVisual(element->host);
    auto path = element->clip.get();
    if (!path || path->simple == Path::Simple::Empty)
    {
        element->host.Clip(nullptr);
        visual.Clip(nullptr);
        if (path)
        {
            // An empty path clips everything away.
            muxm::RectangleGeometry nothing;
            nothing.Rect({0, 0, 0, 0});
            element->host.Clip(nothing);
        }
        return;
    }
    if (path->simple == Path::Simple::Rect)
    {
        // XAML's own clip takes rectangles, exactly.
        visual.Clip(nullptr);
        muxm::RectangleGeometry rectangle;
        auto &r = path->simple_rect;
        rectangle.Rect({static_cast<float>(r.x), static_cast<float>(r.y), static_cast<float>(r.width),
                        static_cast<float>(r.height)});
        element->host.Clip(rectangle);
        return;
    }
    // Anything else needs a composition geometric clip on the element's visual.
    element->host.Clip(nullptr);
    auto compositor = visual.Compositor();
    muc::CompositionGeometry geometry{nullptr};
    if (path->simple == Path::Simple::RoundedRect)
    {
        auto rounded = compositor.CreateRoundedRectangleGeometry();
        auto &r = path->simple_rect;
        rounded.Offset({static_cast<float>(r.x), static_cast<float>(r.y)});
        rounded.Size({static_cast<float>(r.width), static_cast<float>(r.height)});
        rounded.CornerRadius({static_cast<float>(path->simple_radii.width), static_cast<float>(path->simple_radii.height)});
        geometry = rounded;
    }
    else
    {
        muc::CompositionPath composition_path(make<GeometrySource>(element->clip, false));
        geometry = compositor.CreatePathGeometry(composition_path);
    }
    visual.Clip(compositor.CreateGeometricClip(geometry));
}

WSUPoint apply_transform(WSUTransform const &t, WSUPoint p)
{
    return {t.a * p.x + t.c * p.y + t.tx, t.b * p.x + t.d * p.y + t.ty};
}

void apply_render_transform(Element *element)
{
    if (!element->has_transform)
    {
        element->host.RenderTransform(nullptr);
        return;
    }
    auto const &t = element->transform;
    // XAML multiplies row vectors: x' = x*M11 + y*M21 + OffsetX.
    muxm::MatrixTransform matrix;
    matrix.Matrix({t.a, t.b, t.c, t.d, t.tx, t.ty});
    element->host.RenderTransformOrigin({0, 0});
    element->host.RenderTransform(matrix);
}

/// A window that is never shown, for rendering elements that are in no
/// window: WinUI renders only elements in a live tree.
muxc::Canvas render_host()
{
    struct Holder
    {
        mux::Window window;
        muxc::Canvas canvas;
    };
    static Holder *holder = [] {
        auto h = new Holder{mux::Window(), muxc::Canvas()};
        h->window.Content(h->canvas);
        return h;
    }();
    return holder->canvas;
}

void remove_from_render_host(Element *element)
{
    auto children = render_host().Children();
    uint32_t index = 0;
    if (children.IndexOf(element->host, index)) children.RemoveAt(index);
}

void leave_render_host(Element *element)
{
    if (!element->render_hosted) return;
    remove_from_render_host(element);
    element->render_hosted = 0;
}

void return_from_render_host(Element *element)
{
    if (element->render_hosted > 0 && --element->render_hosted == 0) remove_from_render_host(element);
}

} // namespace

} // namespace wsu

using namespace wsu;

// MARK: Elements

extern "C" WSU_API WSUElement wsu_element_create(WSUElementKind kind)
{
    WSU_UI_THREAD();
    switch (kind)
    {
    case WSUElementContainer:
    case WSUElementText:
    case WSUElementShape:
    case WSUElementImage:
        break;
    case WSUElementCanvas:
    case WSUElementSwapChain:
    case WSUElementScroll:
    case WSUElementButton:
    case WSUElementToggle:
    case WSUElementCheckBox:
    case WSUElementSlider:
    case WSUElementTextField:
    case WSUElementTextEditor:
    case WSUElementSecureField:
    case WSUElementPicker:
    case WSUElementSegmented:
    case WSUElementProgress:
    case WSUElementColorWell:
    case WSUElementStepper:
        set_error(E_NOTIMPL, "wsu_element_create: element kind %d is not implemented yet", static_cast<int>(kind));
        return nullptr;
    default:
        set_error(E_INVALIDARG, "wsu_element_create: unknown element kind %d", static_cast<int>(kind));
        return nullptr;
    }
    if (!app().launched)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_element_create: WinUI is not running; create elements from `launched` on");
        return nullptr;
    }
    return guarded(__func__, WSUElement(nullptr), [&]() -> WSUElement {
        std::unique_ptr<Element> element(new Element(kind));
        switch (kind)
        {
        case WSUElementText: {
            auto block = make_text_block();
            element->content = block;
            break;
        }
        case WSUElementShape: {
            muxs::Path path;
            path.IsHitTestVisible(false);
            path.UseLayoutRounding(false);
            element->content = path;
            break;
        }
        case WSUElementImage: {
            muxc::Image image;
            image.Stretch(muxm::Stretch::Fill);
            image.IsHitTestVisible(false);
            image.UseLayoutRounding(false);
            element->content = image;
            break;
        }
        default:
            break;
        }
        if (element->content) element->host.Children().Append(element->content);
        apply_frame(element.get());
        return to_handle<WSUElement>(element.release());
    });
}

extern "C" WSU_API WSUElementKind wsu_element_kind(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    return element ? element->kind : WSUElementContainer;
}

extern "C" WSU_API void wsu_element_insert_child(WSUElement parent_handle, WSUElement child_handle, int32_t index)
{
    WSU_UI_THREAD();
    auto parent = checked(parent_handle, __func__);
    auto child = checked(child_handle, __func__);
    if (!parent || !child) return;
    for (auto e = parent; e; e = e->parent)
    {
        if (e == child)
        {
            set_error(E_INVALIDARG, "wsu_element_insert_child: an element cannot contain itself or its ancestor");
            return;
        }
    }
    if (child->window)
    {
        set_error(E_INVALIDARG, "wsu_element_insert_child: a window's root element cannot be inserted elsewhere");
        return;
    }
    guarded_void(__func__, [&] {
        Ref<Element> keep(child);
        // A render may have lent the element to the hidden render window.
        leave_render_host(child);
        if (child->parent) detach_from_parent(child);
        const auto count = static_cast<int32_t>(parent->children.size());
        const int32_t at = (index < 0 || index > count) ? count : index;
        // In XAML the child goes before the next element child (or its
        // shadow), or last; the parent's own drawing object stays first.
        auto xaml_children = parent->host.Children();
        uint32_t xaml_at = xaml_children.Size();
        if (at < count)
        {
            Element *next = parent->children[static_cast<size_t>(at)];
            uint32_t found = 0;
            if (xaml_children.IndexOf(next->shadow_layer ? next->shadow_layer : next->host, found)) xaml_at = found;
        }
        parent->children.insert(parent->children.begin() + at, child);
        child->retain();
        child->parent = parent;
        xaml_children.InsertAt(xaml_at, child->host);
        shadow_layer_attach(child);
    });
}

extern "C" WSU_API void wsu_element_remove_from_parent(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element || !element->parent) return;
    guarded_void(__func__, [&] { detach_from_parent(element); });
}

extern "C" WSU_API void wsu_element_set_frame(WSUElement handle, WSURect frame)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    if (element->window)
    {
        set_error(E_INVALIDARG, "wsu_element_set_frame: a window's root element always fills its content area");
        return;
    }
    if (!std::isfinite(frame.x) || !std::isfinite(frame.y) || !std::isfinite(frame.width) || !std::isfinite(frame.height))
    {
        set_error(E_INVALIDARG, "wsu_element_set_frame: the frame is not finite");
        return;
    }
    guarded_void(__func__, [&] {
        const bool resized = frame.width != element->frame.width || frame.height != element->frame.height;
        element->frame = frame;
        apply_frame(element);
        if (resized) element_content_frame_changed(element);
    });
}

extern "C" WSU_API void wsu_element_set_transform(WSUElement handle, WSUTransform transform)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->transform = transform;
        element->has_transform = !(transform.a == 1 && transform.b == 0 && transform.c == 0 && transform.d == 1 &&
                                   transform.tx == 0 && transform.ty == 0);
        apply_render_transform(element);
        shadow_layer_sync(element);
    });
}

extern "C" WSU_API void wsu_element_set_opacity(WSUElement handle, double opacity)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->opacity = std::clamp(std::isfinite(opacity) ? opacity : 1.0, 0.0, 1.0);
        element->host.Opacity(element->opacity);
        shadow_layer_sync(element);
    });
}

extern "C" WSU_API void wsu_element_set_hidden(WSUElement handle, bool hidden)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->hidden = hidden;
        element->host.Visibility(hidden ? mux::Visibility::Collapsed : mux::Visibility::Visible);
        shadow_layer_sync(element);
    });
}

extern "C" WSU_API void wsu_element_set_clip(WSUElement handle, WSUPath path_handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    Path *path = nullptr;
    if (path_handle)
    {
        path = from_handle<Path>(path_handle, __func__);
        if (!path) return;
    }
    guarded_void(__func__, [&] {
        // The path is copied, so that later edits to it do not move the clip.
        if (path)
        {
            auto copy = new Path();
            copy->commands = path->commands;
            copy->simple = path->simple;
            copy->simple_rect = path->simple_rect;
            copy->simple_radii = path->simple_radii;
            element->clip = Ref<Path>(copy);
            copy->release();
        }
        else
        {
            element->clip = Ref<Path>();
        }
        apply_clip(element);
        // A container's shadow takes the clip's shape.
        if (element->has_shadow) element_update_shadow(element);
    });
}

extern "C" WSU_API void wsu_element_set_hit_testable(WSUElement handle, bool hit_testable)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->hit_testable = hit_testable;
        element->host.IsHitTestVisible(hit_testable);
    });
}

extern "C" WSU_API void wsu_element_set_enabled(WSUElement handle, bool enabled)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->enabled = enabled;
        // A disabled element takes no input: its callbacks stop, and it
        // leaves the tab order.
        element->host.IsTabStop(enabled && element->focusable);
    });
}

extern "C" WSU_API void wsu_element_set_cursor(WSUElement handle, WSUCursor cursor)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    if (cursor < WSUCursorArrow || cursor > WSUCursorNotAllowed)
    {
        set_error(E_INVALIDARG, "wsu_element_set_cursor: unknown cursor %d", static_cast<int>(cursor));
        return;
    }
    guarded_void(__func__, [&] {
        element->cursor = cursor;
        element->impl->set_cursor(cursor);
    });
}

extern "C" WSU_API void wsu_element_set_tooltip(WSUElement handle, const char *text)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        if (text && *text) muxc::ToolTipService::SetToolTip(element->host, box_value(hstring(widen(text))));
        else muxc::ToolTipService::SetToolTip(element->host, nullptr);
    });
}

extern "C" WSU_API void wsu_element_set_background(WSUElement handle, WSUColor color)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->background = color;
        element_update_hit_testing(element);
    });
}

extern "C" WSU_API WSUPoint wsu_element_convert_to_window(WSUElement handle, WSUPoint point)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return point;
    // Computed from the frames and transforms the shim set, so the answer
    // does not wait for WinUI's next layout pass.
    WSUPoint p = point;
    for (auto e = element; e && e->parent; e = e->parent)
    {
        if (e->has_transform) p = apply_transform(e->transform, p);
        p.x += e->frame.x;
        p.y += e->frame.y;
    }
    return p;
}

extern "C" WSU_API WSUWindow wsu_element_window(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return nullptr;
    auto window = element_window(element);
    return window && !window->closed ? to_handle<WSUWindow>(window) : nullptr;
}

// MARK: Accessibility

extern "C" WSU_API void wsu_element_set_accessibility(WSUElement handle, const WSUAccessibility *info)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        auto &a = element->accessibility;
        a = {};
        if (info)
        {
            a.set = true;
            a.role = info->role;
            a.label = widen(info->label);
            a.value = widen(info->value);
            a.hint = widen(info->hint);
            a.identifier = widen(info->identifier);
            a.hidden = info->hidden;
            a.has_action = info->has_action;
        }
        auto &host = element->host;
        muxa::AutomationProperties::SetName(host, a.label);
        muxa::AutomationProperties::SetHelpText(host, a.hint);
        muxa::AutomationProperties::SetAutomationId(host, a.identifier);
        muxa::AutomationProperties::SetHeadingLevel(host, a.role == WSUAccessibilityRoleHeader
                                                              ? muxap::AutomationHeadingLevel::Level1
                                                              : muxap::AutomationHeadingLevel::None);
        muxa::AutomationProperties::SetAccessibilityView(host, a.hidden ? muxap::AccessibilityView::Raw
                                                                        : muxap::AccessibilityView::Content);
        if (element->content)
        {
            // A text element's own label replaces what its text block says.
            muxa::AutomationProperties::SetAccessibilityView(
                element->content, (a.hidden || !a.label.empty()) ? muxap::AccessibilityView::Raw
                                                                : muxap::AccessibilityView::Content);
        }
    });
}

// MARK: Input events

extern "C" WSU_API void wsu_element_set_input_callbacks(WSUElement handle, const WSUInputCallbacks *callbacks)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        if (callbacks)
        {
            element->input = *callbacks;
            element->has_input = true;
            install_input(element);
            element->host.ManipulationMode(callbacks->magnified ? muxi::ManipulationModes::Scale
                                                                : muxi::ManipulationModes::System);
        }
        else
        {
            element->input = {};
            element->has_input = false;
            element->handlers.reset();
            element->pointer_inside = false;
            element->host.ManipulationMode(muxi::ManipulationModes::System);
        }
        element_update_hit_testing(element);
    });
}

extern "C" WSU_API void wsu_element_set_tracks_pointer(WSUElement handle, bool tracks)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    element->tracks_pointer = tracks;
}

extern "C" WSU_API void wsu_element_capture_pointer(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        if (!g_pressed_pointer || wsu_current_pointer_buttons() == 0)
        {
            set_error(E_NOT_VALID_STATE, "wsu_element_capture_pointer: no pointer button is down");
            return;
        }
        if (!element->host.CapturePointer(g_pressed_pointer))
            set_error(E_FAIL, "wsu_element_capture_pointer: WinUI refused the capture");
    });
}

extern "C" WSU_API void wsu_element_release_pointer(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] { element->host.ReleasePointerCaptures(); });
}

extern "C" WSU_API void wsu_element_set_focusable(WSUElement handle, bool focusable)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->focusable = focusable;
        element->host.IsTabStop(focusable && element->enabled);
        element->host.AllowFocusOnInteraction(focusable);
        // The shim draws its own focus ring.
        element->host.UseSystemFocusVisuals(false);
    });
}

extern "C" WSU_API bool wsu_element_focus(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return false;
    return guarded(__func__, false, [&] {
        if (!element->focusable || !element_enabled(element))
        {
            set_error(E_NOT_VALID_STATE, "wsu_element_focus: the element is not focusable or is disabled");
            return false;
        }
        if (!element->host.XamlRoot())
        {
            set_error(E_NOT_VALID_STATE, "wsu_element_focus: the element is not in a window");
            return false;
        }
        const bool focused = element->host.Focus(mux::FocusState::Programmatic);
        if (!focused) set_error(E_FAIL, "wsu_element_focus: WinUI did not move focus to the element");
        return focused;
    });
}

// MARK: Verification

namespace {

struct Bounds
{
    double x0, y0, x1, y1;
    void add(double x, double y)
    {
        x0 = std::min(x0, x);
        y0 = std::min(y0, y);
        x1 = std::max(x1, x);
        y1 = std::max(y1, y);
    }
    void add(Bounds const &b)
    {
        add(b.x0, b.y0);
        add(b.x1, b.y1);
    }
    bool intersects(Bounds const &b) const { return x0 < b.x1 && b.x0 < x1 && y0 < b.y1 && b.y0 < y1; }
};

/// The rectangle an element's own drawing can reach, in its coordinates,
/// erring large: its frame, a shape's path and stroke, a shadow.
Bounds own_bounds(Element const *element, WSUSize size)
{
    Bounds b{0, 0, std::max(0.0, size.width), std::max(0.0, size.height)};
    if (element->kind == WSUElementShape && element->shape_path)
    {
        const WSURect path = path_bounds(*element->shape_path.get());
        double stroke = 0;
        if (element->stroke.kind != WSUPaintNone)
            stroke = element->stroke_style.line_width * std::max(1.0, element->stroke_style.miter_limit);
        b.add(path.x - stroke, path.y - stroke);
        b.add(path.x + path.width + stroke, path.y + path.height + stroke);
    }
    if (element->has_shadow)
    {
        const double reach = std::abs(element->shadow.offset.x) + std::abs(element->shadow.offset.y) + 3 * element->shadow.radius;
        b.add(b.x0 - reach, b.y0 - reach);
        b.add(b.x1 + reach, b.y1 + reach);
    }
    return b;
}

/// A child's reach in its parent's coordinates.
Bounds child_bounds(Element const *child);

Bounds subtree_bounds(Element const *element, WSUSize size)
{
    Bounds b = own_bounds(element, size);
    for (auto child : element->children)
        if (!child->hidden) b.add(child_bounds(child));
    return b;
}

Bounds child_bounds(Element const *child)
{
    const Bounds local = subtree_bounds(child, {child->frame.width, child->frame.height});
    Bounds result{INFINITY, INFINITY, -INFINITY, -INFINITY};
    const WSUPoint corners[4] = {{local.x0, local.y0}, {local.x1, local.y0}, {local.x0, local.y1}, {local.x1, local.y1}};
    for (auto corner : corners)
    {
        const WSUPoint p = child->has_transform ? apply_transform(child->transform, corner) : corner;
        result.add(p.x + child->frame.x, p.y + child->frame.y);
    }
    return result;
}

void restore_after_render(Element *element, std::vector<Element *> const &collapsed, muxc::Canvas const &anchor)
{
    // Put back what the shim set, as it is now.
    apply_render_transform(element);
    for (auto child : collapsed)
    {
        child->host.Visibility(child->hidden ? mux::Visibility::Collapsed : mux::Visibility::Visible);
        shadow_layer_sync(child);
    }
    if (anchor)
    {
        uint32_t index = 0;
        if (element->host.Children().IndexOf(anchor, index)) element->host.Children().RemoveAt(index);
    }
}

/// Renders with RenderTargetBitmap, which has three quirks this works around:
///  * It renders only elements in a live tree, so a detached element is lent
///    to a hidden window for the capture.
///  * Its bitmap spans everything the element's subtree draws, clipped or
///    not, starting wherever that is. A transparent 1x1 anchor placed at or
///    beyond the furthest any content can reach up and to the left fixes the
///    bitmap's origin, and the frame is cut out of it from there. Children
///    wholly outside the frame are collapsed for the capture, so that they do
///    not stretch the bitmap.
///  * An image set in this turn shows from the next frame, so a first pass
///    lets it load.
/// The element's own transform is removed for the capture, so the result is
/// in its own coordinates.
fire_and_forget render_element(Ref<Element> element,
                               void (*receive)(void *, const uint8_t *, int32_t, int32_t, int32_t), void *context)
{
    bool delivered = false;
    Element *top = element.get();
    while (top->parent) top = top->parent;
    Ref<Element> lent;
    std::vector<Element *> collapsed;
    muxc::Canvas anchor{nullptr};
    try
    {
        if (!top->window)
        {
            if (top->render_hosted++ == 0) render_host().Children().Append(top->host);
            lent = Ref<Element>(top);
        }
        auto host = element->host;
        WSUSize size{element->frame.width, element->frame.height};
        double scale = GetDpiForSystem() / 96.0;
        if (auto window = element_window(element.get()))
        {
            scale = window_scale(window);
            if (element->window)
            {
                auto client = window->app_window.ClientSize();
                size = {client.Width / scale, client.Height / scale};
            }
        }
        if (auto root = host.XamlRoot()) scale = root.RasterizationScale();
        const int32_t width = static_cast<int32_t>(std::lround(std::max(0.0, size.width) * scale));
        const int32_t height = static_cast<int32_t>(std::lround(std::max(0.0, size.height) * scale));
        if (width <= 0 || height <= 0) throw hresult_error(E_INVALIDARG, L"the element has no area to render");

        std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4, 0);
        const bool empty_clip = element->clip && element->clip->simple == Path::Simple::Empty;
        if (!element->hidden && !empty_clip)
        {
            const Bounds frame{0, 0, size.width, size.height};
            Bounds reach = own_bounds(element.get(), size);
            for (auto child : element->children)
            {
                if (child->hidden) continue;
                const Bounds b = child_bounds(child);
                if (!b.intersects(frame))
                {
                    child->host.Visibility(mux::Visibility::Collapsed);
                    if (child->shadow_layer) child->shadow_layer.Visibility(mux::Visibility::Collapsed);
                    collapsed.push_back(child);
                    continue;
                }
                reach.add(b);
            }
            // The anchor sits on a whole pixel, with room for text and
            // antialiasing that the estimate does not model.
            const double overflow = std::max({0.0, -reach.x0, -reach.y0});
            const double margin = overflow > 0 ? std::ceil((overflow + 16) * scale) / scale : 0;
            anchor = muxc::Canvas();
            anchor.Width(1);
            anchor.Height(1);
            anchor.IsHitTestVisible(false);
            anchor.Background(muxm::SolidColorBrush(winrt::Windows::UI::Color{0, 0, 0, 0}));
            muxc::Canvas::SetLeft(anchor, -margin);
            muxc::Canvas::SetTop(anchor, -margin);
            host.Children().Append(anchor);
            host.RenderTransform(nullptr);
            {
                muxm::Imaging::RenderTargetBitmap first;
                try
                {
                    co_await first.RenderAsync(host);
                }
                catch (...)
                {
                }
            }
            muxm::Imaging::RenderTargetBitmap bitmap;
            co_await bitmap.RenderAsync(host);
            auto buffer = co_await bitmap.GetPixelsAsync();
            const int32_t bw = bitmap.PixelWidth(), bh = bitmap.PixelHeight();
            if (buffer.Length() < static_cast<uint32_t>(bw) * bh * 4) throw hresult_error(E_FAIL, L"short pixel buffer");
            // Cut the frame out of the bitmap, which starts at the anchor.
            const int32_t ox = static_cast<int32_t>(std::lround(margin * scale));
            const uint8_t *source = buffer.data();
            const int32_t count = std::min(width, bw - ox);
            for (int32_t y = 0; y < height && y + ox < bh && count > 0; ++y)
            {
                std::memcpy(pixels.data() + static_cast<size_t>(y) * width * 4,
                            source + (static_cast<size_t>(y + ox) * bw + ox) * 4, static_cast<size_t>(count) * 4);
            }
            restore_after_render(element.get(), collapsed, anchor);
            collapsed.clear();
            anchor = nullptr;
        }
        if (lent) return_from_render_host(top);
        lent = Ref<Element>();
        delivered = true;
        receive(context, pixels.data(), width, height, width * 4);
    }
    catch (...)
    {
        report_exception("wsu_element_render");
        try
        {
            restore_after_render(element.get(), collapsed, anchor);
            if (lent) return_from_render_host(top);
        }
        catch (...)
        {
        }
    }
    if (!delivered) receive(context, nullptr, 0, 0, 0);
}

} // namespace

extern "C" WSU_API void wsu_element_render(WSUElement handle,
                                           void (*receive)(void *context, const uint8_t *pixels, int32_t width,
                                                           int32_t height, int32_t bytes_per_row),
                                           void *context)
{
    WSU_UI_THREAD();
    if (!receive)
    {
        set_error(E_INVALIDARG, "wsu_element_render: receive is NULL");
        return;
    }
    auto element = checked(handle, __func__);
    if (!element)
    {
        receive(context, nullptr, 0, 0, 0);
        return;
    }
    render_element(Ref<Element>(element), receive, context);
}
