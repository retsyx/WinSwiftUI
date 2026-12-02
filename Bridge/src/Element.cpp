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
#include "Controls.h"

#include <inspectable.h>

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
    return element_effectively_enabled(element);
}

Element *element_of(mux::UIElement const &owner)
{
    auto host = owner ? owner.try_as<IElementHost>() : nullptr;
    return host ? host->bridge_element() : nullptr;
}

/// The RangeValue pattern, read-only: a separate object, since its `Value`
/// clashes with the Value pattern's.
struct RangeProvider : implements<RangeProvider, muxapr::IRangeValueProvider>
{
    explicit RangeProvider(mux::UIElement const &owner) : owner(owner) {}
    winrt::weak_ref<mux::UIElement> owner;

    Element::Accessibility const *info() const
    {
        auto e = element_of(owner.get());
        return e ? &e->accessibility : nullptr;
    }
    bool IsReadOnly() { return true; }
    double Value() { auto a = info(); return a ? a->range_value : 0; }
    double Minimum() { auto a = info(); return a ? a->range_minimum : 0; }
    double Maximum() { auto a = info(); return a ? a->range_maximum : 0; }
    double SmallChange() { return 0; }
    double LargeChange() { return 0; }
    void SetValue(double) { throw hresult_access_denied(L"the value is read-only"); }
};

/// One of an element's custom actions (WSUAccessibility.action_names), as
/// assistive technology sees it. UI Automation has no pattern for custom
/// actions, so each is a button inside the element, after its own children,
/// named by the action: invoking it calls `accessibility_action` with its
/// index. Screen readers list them among the element's children (Narrator's
/// scan mode and item navigation reach them), and UI Automation clients find
/// them as the element's children of control type Button.
struct ActionPeer : muxap::AutomationPeerT<ActionPeer, muxapr::IInvokeProvider>
{
    ActionPeer(mux::UIElement const &owner, int32_t index) : owner(owner), index(index) {}
    winrt::weak_ref<mux::UIElement> owner;
    int32_t index;

    Element *element() const { return element_of(owner.get()); }
    muxap::AutomationPeer owner_peer() const
    {
        auto o = owner.get();
        return o ? muxap::FrameworkElementAutomationPeer::FromElement(o) : nullptr;
    }

    hstring GetNameCore()
    {
        auto e = element();
        if (!e || index >= static_cast<int32_t>(e->accessibility.actions.size())) return {};
        return hstring(e->accessibility.actions[static_cast<size_t>(index)]);
    }
    hstring GetClassNameCore() { return L"WSUAccessibilityAction"; }
    muxap::AutomationControlType GetAutomationControlTypeCore() { return muxap::AutomationControlType::Button; }
    hstring GetLocalizedControlTypeCore() { return L"action"; }
    bool IsControlElementCore() { return true; }
    bool IsContentElementCore() { return true; }
    bool IsKeyboardFocusableCore() { return false; }
    bool HasKeyboardFocusCore() { return false; }
    bool IsEnabledCore()
    {
        auto e = element();
        return e && element_enabled(e);
    }
    bool IsOffscreenCore()
    {
        auto peer = owner_peer();
        return !peer || peer.IsOffscreen();
    }
    wf::Rect GetBoundingRectangleCore()
    {
        auto peer = owner_peer();
        return peer ? peer.GetBoundingRectangle() : wf::Rect{};
    }
    wf::IInspectable GetPatternCore(muxap::PatternInterface pattern)
    {
        if (pattern == muxap::PatternInterface::Invoke) return *this;
        return nullptr;
    }
    wf::Collections::IVector<muxap::AutomationPeer> GetChildrenCore() { return nullptr; }

    // IInvokeProvider
    void Invoke()
    {
        auto e = element();
        if (!e || index >= static_cast<int32_t>(e->accessibility.actions.size()))
            throw hresult_error(uia_invalid_operation, L"the action is gone");
        if (!element_enabled(e)) throw hresult_error(uia_element_not_enabled, L"the element is disabled");
        Ref<Element> keep(e);
        if (e->has_input && e->input.accessibility_action) e->input.accessibility_action(e->input.context, index);
    }
};

struct ElementPeer : muxap::FrameworkElementAutomationPeerT<ElementPeer, muxapr::IInvokeProvider, muxapr::IValueProvider,
                                                            muxapr::IToggleProvider, muxapr::ISelectionItemProvider>
{
    using base = muxap::FrameworkElementAutomationPeerT<ElementPeer, muxapr::IInvokeProvider, muxapr::IValueProvider,
                                                        muxapr::IToggleProvider, muxapr::ISelectionItemProvider>;
    explicit ElementPeer(mux::FrameworkElement const &owner) : base(owner) {}

    Element *element() const { return element_of(Owner()); }

    /// The peers of the element's custom actions, kept so that assistive
    /// technology sees the same ones from one query to the next.
    std::vector<muxap::AutomationPeer> action_peers;

    std::vector<muxap::AutomationPeer> const &actions()
    {
        auto e = element();
        const size_t count = e ? e->accessibility.actions.size() : 0;
        while (action_peers.size() > count) action_peers.pop_back();
        while (action_peers.size() < count)
        {
            muxap::AutomationPeer peer = make<ActionPeer>(Owner(), static_cast<int32_t>(action_peers.size()));
            peer.SetParent(*this);
            action_peers.push_back(peer);
        }
        return action_peers;
    }

    /// The nearest element, this one or an ancestor, that stands for its
    /// children, or nullptr.
    static Element *standing_for(Element *e)
    {
        for (; e; e = e->parent)
            if (e->accessibility.set && e->accessibility.stands_for_children && !e->accessibility.hidden) return e;
        return nullptr;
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
        // view; its children are promoted to its parent. One that stands for
        // its children, or has actions, is one element to assistive technology.
        auto const &a = e->accessibility;
        return a.set && (a.role != WSUAccessibilityRoleNone || !a.label.empty() || a.has_action || a.stands_for_children ||
                         !a.actions.empty());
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
            auto const &a = e->accessibility;
            if (pattern == muxap::PatternInterface::Invoke && a.has_action) return *this;
            if (pattern == muxap::PatternInterface::Value && !a.value.empty()) return *this;
            if (pattern == muxap::PatternInterface::Toggle && a.role == WSUAccessibilityRoleToggle &&
                a.toggle_state != WSUAccessibilityToggleNone)
                return *this;
            if (pattern == muxap::PatternInterface::RangeValue && a.has_range) return make<RangeProvider>(Owner());
            // Selected or not, as a list row, a tab or a segment is.
            if (pattern == muxap::PatternInterface::SelectionItem && (a.is_selected || a.role == WSUAccessibilityRoleListItem))
                return *this;
        }
        return base::GetPatternCore(pattern);
    }

    wf::Collections::IVector<muxap::AutomationPeer> GetChildrenCore()
    {
        auto e = element();
        // Hidden from assistive technology with all its children.
        if (e && e->accessibility.hidden) return nullptr;
        auto const &custom = actions();
        // An element that stands for its children shows none of them: only
        // its custom actions.
        if (e && e->accessibility.set && e->accessibility.stands_for_children)
        {
            if (custom.empty()) return nullptr;
            auto result = single_threaded_vector<muxap::AutomationPeer>();
            for (auto const &peer : custom) result.Append(peer);
            return result;
        }
        if (!custom.empty())
        {
            auto all = children_of(e);
            auto result = single_threaded_vector<muxap::AutomationPeer>();
            if (all)
                for (auto const &peer : all) result.Append(peer);
            for (auto const &peer : custom) result.Append(peer);
            return result;
        }
        return children_of(e);
    }

    /// What is under a point: an element that stands for its children
    /// answers for every point inside it.
    muxap::AutomationPeer GetPeerFromPointCore(wf::Point point)
    {
        if (Element *standing = standing_for(element()))
        {
            if (standing == element()) return *this;
            if (auto peer = muxap::FrameworkElementAutomationPeer::FromElement(standing->host)) return peer;
        }
        return base::GetPeerFromPointCore(point);
    }

    wf::Collections::IVector<muxap::AutomationPeer> children_of(Element *e)
    {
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
        activate(e);
    }

    // IValueProvider: the value is read-only to assistive technology.
    bool IsReadOnly() { return true; }
    hstring Value()
    {
        auto e = element();
        return e ? hstring(e->accessibility.value) : hstring();
    }
    void SetValue(hstring const &) { throw hresult_access_denied(L"the value is read-only"); }

    // ISelectionItemProvider: selecting is the element's default action;
    // the shim reports the new state with wsu_element_set_accessibility.
    bool IsSelected()
    {
        auto e = element();
        return e && e->accessibility.is_selected;
    }
    muxapr::IRawElementProviderSimple SelectionContainer()
    {
        // The nearest ancestor that is a list.
        auto e = element();
        for (Element *up = e ? e->parent : nullptr; up; up = up->parent)
        {
            if (up->accessibility.role != WSUAccessibilityRoleList) continue;
            auto peer = muxap::FrameworkElementAutomationPeer::FromElement(up->host);
            if (!peer) peer = muxap::FrameworkElementAutomationPeer::CreatePeerForElement(up->host);
            return peer ? ProviderFromPeer(peer) : nullptr;
        }
        return nullptr;
    }
    void Select()
    {
        auto e = element();
        if (!e || !e->accessibility.has_action) throw hresult_error(uia_invalid_operation, L"the element cannot be selected");
        activate(e);
    }
    void AddToSelection() { throw hresult_error(uia_invalid_operation, L"the element cannot be added to a selection"); }
    void RemoveFromSelection() { throw hresult_error(uia_invalid_operation, L"the element cannot be taken out of a selection"); }

    // IToggleProvider: toggling is the element's default action; the shim
    // reports the new state with wsu_element_set_accessibility.
    muxa::ToggleState ToggleState()
    {
        auto e = element();
        switch (e ? e->accessibility.toggle_state : WSUAccessibilityToggleNone)
        {
        case WSUAccessibilityToggleOn: return muxa::ToggleState::On;
        case WSUAccessibilityToggleMixed: return muxa::ToggleState::Indeterminate;
        default: return muxa::ToggleState::Off;
        }
    }
    void Toggle()
    {
        auto e = element();
        if (!e) throw hresult_error(uia_invalid_operation, L"the element is gone");
        activate(e);
    }

    static void activate(Element *e)
    {
        if (!element_enabled(e)) throw hresult_error(uia_element_not_enabled, L"the element is disabled");
        if (e->has_input && e->input.accessibility_activated) e->input.accessibility_activated(e->input.context);
    }
};

// MARK: Cursors

struct __declspec(uuid("ac6f5065-90c4-46ce-beb7-05e138e54117")) IInputCursorStaticsInterop : ::IInspectable
{
    virtual HRESULT __stdcall CreateFromHCursor(HCURSOR cursor, void **result) = 0;
};

/// A cursor from BGRA8 premultiplied pixels.
HCURSOR make_cursor(std::vector<uint8_t> const &pixels, int32_t width, int32_t height, int32_t hot_x, int32_t hot_y)
{
    BITMAPV5HEADER header{};
    header.bV5Size = sizeof header;
    header.bV5Width = width;
    header.bV5Height = -height;
    header.bV5Planes = 1;
    header.bV5BitCount = 32;
    header.bV5Compression = BI_BITFIELDS;
    header.bV5RedMask = 0x00FF0000;
    header.bV5GreenMask = 0x0000FF00;
    header.bV5BlueMask = 0x000000FF;
    header.bV5AlphaMask = 0xFF000000;
    void *bits = nullptr;
    HDC screen = GetDC(nullptr);
    HBITMAP color = CreateDIBSection(screen, reinterpret_cast<BITMAPINFO *>(&header), DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, screen);
    if (!color) throw hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"cannot make the cursor's bitmap");
    // Cursors take straight alpha.
    auto out = static_cast<uint8_t *>(bits);
    for (size_t i = 0; i < static_cast<size_t>(width) * height; ++i)
    {
        const uint8_t a = pixels[i * 4 + 3];
        for (int c = 0; c < 3; ++c)
            out[i * 4 + c] = a ? static_cast<uint8_t>(std::min(255, pixels[i * 4 + c] * 255 / a)) : 0;
        out[i * 4 + 3] = a;
    }
    HBITMAP mask = CreateBitmap(width, height, 1, 1, nullptr);
    ICONINFO info{FALSE, static_cast<DWORD>(std::clamp(hot_x, 0, width - 1)),
                  static_cast<DWORD>(std::clamp(hot_y, 0, height - 1)), mask, color};
    HCURSOR cursor = CreateIconIndirect(&info);
    DeleteObject(color);
    DeleteObject(mask);
    if (!cursor) throw hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"cannot make the cursor");
    return cursor;
}

/// The open and closed hand Windows lacks: a white hand with a black
/// outline, drawn on a 32-unit grid at the cursor size for `dpi`.
HCURSOR hand_cursor(bool closed, UINT dpi)
{
    static std::map<std::pair<bool, UINT>, HCURSOR> cache;
    auto key = std::make_pair(closed, dpi);
    if (auto found = cache.find(key); found != cache.end()) return found->second;
    const int32_t size = GetSystemMetricsForDpi(SM_CXCURSOR, dpi);
    const float unit = size / 32.0f;
    com_ptr<IWICBitmap> bitmap;
    check_hresult(wic_factory()->CreateBitmap(size, size, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnDemand, bitmap.put()));
    com_ptr<ID2D1RenderTarget> target;
    auto properties = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                                                   D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
    check_hresult(d2d_factory()->CreateWicBitmapRenderTarget(bitmap.get(), properties, target.put()));
    struct Part
    {
        D2D1_ROUNDED_RECT shape;
        float angle;
    };
    auto part = [](float l, float t, float r, float b, float radius, float angle = 0) {
        return Part{D2D1::RoundedRect(D2D1::RectF(l, t, r, b), radius, radius), angle};
    };
    std::vector<Part> parts;
    if (!closed)
    {
        parts = {part(9.2f, 6, 12.8f, 18, 1.8f), part(13.2f, 4, 16.8f, 18, 1.8f), part(17.2f, 5, 20.8f, 18, 1.8f),
                 part(21.2f, 8, 24.8f, 18, 1.8f), part(9, 14, 25.5f, 27, 5), part(4.5f, 14, 8.1f, 23, 1.8f, -32)};
    }
    else
    {
        parts = {part(9.5f, 10, 13.1f, 16, 1.8f), part(13.1f, 9.5f, 16.7f, 16, 1.8f), part(16.7f, 9.5f, 20.3f, 16, 1.8f),
                 part(20.3f, 10.5f, 23.9f, 16, 1.8f), part(9, 13, 25, 26, 5), part(6, 15, 11.5f, 19, 2)};
    }
    com_ptr<ID2D1SolidColorBrush> black, white;
    check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 1), black.put()));
    check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1, 1), white.put()));
    target->BeginDraw();
    target->Clear(D2D1::ColorF(0, 0, 0, 0));
    // Outlines first, then the fills over them: only the outer edge stays.
    for (int pass = 0; pass < 2; ++pass)
    {
        for (auto const &p : parts)
        {
            const D2D1_POINT_2F pivot{p.shape.rect.right, p.shape.rect.bottom};
            target->SetTransform(D2D1::Matrix3x2F::Rotation(p.angle, pivot) * D2D1::Matrix3x2F::Scale(unit, unit));
            if (pass == 0) target->DrawRoundedRectangle(p.shape, black.get(), 2.0f);
            else target->FillRoundedRectangle(p.shape, white.get());
        }
    }
    check_hresult(target->EndDraw());
    std::vector<uint8_t> pixels(static_cast<size_t>(size) * size * 4);
    check_hresult(bitmap->CopyPixels(nullptr, size * 4, static_cast<UINT>(pixels.size()), pixels.data()));
    HCURSOR cursor = make_cursor(pixels, size, size, static_cast<int32_t>(16 * unit), static_cast<int32_t>(15 * unit));
    cache[key] = cursor;
    return cursor;
}

UINT element_dpi(Element const *element)
{
    if (auto window = element_window(element)) return static_cast<UINT>(std::lround(window_scale(window) * 96));
    return GetDpiForSystem();
}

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
    case WSUCursorOpenHand:
    case WSUCursorClosedHand:
        // Windows has neither; the bridge draws its own.
        set_cursor(hand_cursor(cursor == WSUCursorClosedHand, element ? element_dpi(element) : GetDpiForSystem()));
        return;
    case WSUCursorCrosshair: shape = S::Cross; break;
    case WSUCursorResizeLeftRight: shape = S::SizeWestEast; break;
    case WSUCursorResizeUpDown: shape = S::SizeNorthSouth; break;
    case WSUCursorNotAllowed: shape = S::UniversalNo; break;
    default: break;
    }
    ProtectedCursor(mui::InputSystemCursor::Create(shape));
}

void HostPanel::set_cursor(HCURSOR cursor)
{
    static auto statics = get_activation_factory<mui::InputCursor, IInputCursorStaticsInterop>();
    void *result = nullptr;
    check_hresult(statics->CreateFromHCursor(cursor, &result));
    ProtectedCursor(mui::InputCursor{result, take_ownership_from_abi});
}

// MARK: Element objects

namespace {

/// Image elements, so that an image that becomes or stops being a template
/// can be shown again. UI thread only.
std::vector<Element *> g_image_elements;

} // namespace

Element::Element(WSUElementKind kind) : Object(ObjectType::Element), kind(kind)
{
    impl = make_self<HostPanel>();
    impl->element = this;
    host = impl.as<muxc::Canvas>();
    // Frames are exact: pixel snapping is the shim's decision, not WinUI's.
    host.UseLayoutRounding(false);
    if (kind == WSUElementImage) g_image_elements.push_back(this);
}

Element::~Element()
{
    if (kind == WSUElementImage)
        g_image_elements.erase(std::remove(g_image_elements.begin(), g_image_elements.end(), this), g_image_elements.end());
    element_note_material(this, false, false);
    if (cursor_image) DestroyCursor(cursor_image);
    try
    {
        for (auto child : children)
        {
            child->parent = nullptr;
            child->release();
        }
        children.clear();
        if (host) host.Children().Clear();
        if (control) element_children_panel(this).Children().Clear();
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
    // The content of a shown popover or sheet is in its window too.
    return element ? (element->window ? element->window : element->layer_window) : nullptr;
}

namespace {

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
    // A scroll element's extent is its content's size.
    if (element->parent && element->parent->control) control_frame_changed(element->parent);
    if (element->shadow_layer) shadow_layer_sync(element);
    if (element->background_layer)
    {
        element->background_layer.Width(std::max(0.0, f.width));
        element->background_layer.Height(std::max(0.0, f.height));
    }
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
    auto panel = element_children_panel(parent).Children();
    if (panel.IndexOf(element->host, xaml_index)) panel.RemoveAt(xaml_index);
    if (position != list.end()) list.erase(position);
    element->parent = nullptr;
    element->release();
}

} // namespace

void shadow_layer_attach(Element *element)
{
    if (!element->shadow_layer || !element->parent) return;
    auto children = element_children_panel(element->parent).Children();
    uint32_t index = 0;
    if (children.IndexOf(element->shadow_layer, index)) return;
    if (!children.IndexOf(element->host, index)) return;
    children.InsertAt(index, element->shadow_layer);
    shadow_layer_sync(element);
}

void shadow_layer_detach(Element *element)
{
    if (!element->shadow_layer || !element->parent) return;
    auto children = element_children_panel(element->parent).Children();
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
    return root;
}

void element_tear_down(Element *element)
{
    for (auto child : element->children) element_tear_down(child);
    element->has_input = false;
}

void element_content_frame_changed(Element *element)
{
    switch (element->kind)
    {
    case WSUElementText: text_element_update(element); break;
    case WSUElementShape: shape_element_update(element); break;
    case WSUElementImage: image_element_update(element); break;
    case WSUElementSwapChain: swap_chain_element_update(element); break;
    default: break;
    }
    if (element->control) control_frame_changed(element);
    if (element->has_shadow) element_update_shadow(element);
}

void element_update_hit_testing(Element *element)
{
    auto &host = element->host;
    // The hit-testing rules: an element without input callbacks is
    // transparent to the pointer, and one with them is hit over its whole
    // frame (a shape too, not only its path). XAML hit-tests a panel exactly
    // where it has a background, so the host gets a transparent one when it
    // takes input and none otherwise. A window's root always takes input,
    // so that the bridge sees the pointer anywhere in the window; it passes
    // nothing on unless it has callbacks.
    const winrt::Windows::UI::Color clear{0, 0, 0, 0};
    if (element->window)
    {
        host.Background(muxm::SolidColorBrush(element->background.alpha > 0 ? to_color(element->background) : clear));
        return;
    }
    // Only an element that takes presses is hit by WinUI: one with only a
    // cursor or a tooltip lets a press through to what is behind it, a
    // stock control included; the hover path shows them (Input.cpp, V5).
    const bool hit = element_takes_pointer_input(element);
    host.Background(hit ? muxm::SolidColorBrush(clear) : nullptr);
    // A colour is drawn by a layer of its own that never takes input.
    if (element->background.alpha > 0)
    {
        if (!element->background_layer)
        {
            element->background_layer = muxc::Canvas();
            element->background_layer.IsHitTestVisible(false);
            element->background_layer.UseLayoutRounding(false);
            host.Children().InsertAt(0, element->background_layer);
        }
        element->background_layer.Width(std::max(0.0, element->frame.width));
        element->background_layer.Height(std::max(0.0, element->frame.height));
        element->background_layer.Background(muxm::SolidColorBrush(to_color(element->background)));
    }
    else if (element->background_layer)
    {
        uint32_t index = 0;
        if (host.Children().IndexOf(element->background_layer, index)) host.Children().RemoveAt(index);
        element->background_layer = nullptr;
    }
}

bool element_effectively_visible(Element const *element) noexcept
{
    for (auto e = element; e; e = e->parent)
        if (e->hidden) return false;
    return true;
}

bool element_effectively_enabled(Element const *element) noexcept
{
    for (auto e = element; e; e = e->parent)
        if (!e->enabled) return false;
    return true;
}

WSUPoint element_from_window(Element const *element, WSUPoint point) noexcept
{
    std::vector<Element const *> chain;
    for (auto e = element; e && e->parent; e = e->parent) chain.push_back(e);
    Element const *top = chain.empty() ? element : chain.back()->parent;
    WSUPoint p = {point.x - top->layer_origin.x, point.y - top->layer_origin.y};
    for (auto it = chain.rbegin(); it != chain.rend(); ++it)
    {
        Element const *e = *it;
        p.x -= e->frame.x - element_child_shift(e->parent).x;
        p.y -= e->frame.y - element_child_shift(e->parent).y;
        if (e->has_transform)
        {
            auto const &t = e->transform;
            const double det = t.a * t.d - t.b * t.c;
            if (det != 0)
            {
                const double x = p.x - t.tx, y = p.y - t.ty;
                p = {(t.d * x - t.c * y) / det, (-t.b * x + t.a * y) / det};
            }
        }
    }
    return p;
}

void image_elements_refresh(Image *image)
{
    for (auto element : std::vector<Element *>(g_image_elements))
    {
        if (element->image.get() != image) continue;
        guarded_void("wsu_image_set_template", [&] {
            image_element_update(element);
            if (element->has_shadow) element_update_shadow(element);
        });
    }
}

winrt::Windows::UI::Color to_color(WSUColor color) noexcept
{
    auto channel = [](float value) {
        return static_cast<uint8_t>(std::lround(std::clamp(value, 0.0f, 1.0f) * 255.0f));
    };
    return {channel(color.alpha), channel(color.red), channel(color.green), channel(color.blue)};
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
    case WSUElementRadioButton:
    case WSUElementToggleButton:
    case WSUElementContainer:
    case WSUElementText:
    case WSUElementShape:
    case WSUElementImage:
    case WSUElementCanvas:
    case WSUElementSwapChain:
        break;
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
        case WSUElementRadioButton:
        case WSUElementToggleButton:
            control_create(element.get());
            break;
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
        case WSUElementCanvas:
            canvas_element_create(element.get());
            break;
        case WSUElementSwapChain:
            swap_chain_element_create(element.get());
            break;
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
    if (child->window || child->layer_window)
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
        auto xaml_children = element_children_panel(parent).Children();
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
        if (parent->control) control_frame_changed(parent);
        control_enabled_changed(child);
        // The element may have left the window of a press or of the focus.
        input_tree_changed();
        // Its materials take the theme of the window it is in now (V10).
        materials_follow_themes();
    });
}

extern "C" WSU_API void wsu_element_remove_from_parent(WSUElement handle)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element || !element->parent) return;
    guarded_void(__func__, [&] {
        detach_from_parent(element);
        input_tree_changed();
        materials_follow_themes();
    });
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
        input_tree_changed();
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
        element->clip_geometry = nullptr;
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
        // A disabled or non-hit-testable element is skipped with its subtree.
        element->host.IsHitTestVisible(hit_testable && element->enabled);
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
        control_enabled_changed(element);
        element->host.IsHitTestVisible(element->hit_testable && enabled);
        input_tree_changed();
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
        // A cursor image, while set, takes precedence. The hover path shows
        // it (V5).
        element->cursor = cursor;
        input_shows_changed(element);
    });
}

extern "C" WSU_API void wsu_element_set_cursor_image(WSUElement handle, WSUImage image_handle, WSUPoint hot_spot)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    Image *image = nullptr;
    if (image_handle)
    {
        image = from_handle<Image>(image_handle, __func__);
        if (!image) return;
    }
    guarded_void(__func__, [&] {
        HCURSOR previous = element->cursor_image;
        element->cursor_image = nullptr;
        if (image)
        {
            // Drawn at the element's scale: the image's size in points.
            const double scale = element_dpi(element) / 96.0;
            const int32_t width = std::max(1, static_cast<int32_t>(std::lround(image->width / image->scale * scale)));
            const int32_t height = std::max(1, static_cast<int32_t>(std::lround(image->height / image->scale * scale)));
            auto pixels = image_pixels_at(*image, width, height);
            element->cursor_image = make_cursor(pixels, width, height, static_cast<int32_t>(std::lround(hot_spot.x * scale)),
                                                static_cast<int32_t>(std::lround(hot_spot.y * scale)));
        }
        // The hover path shows the new cursor (V5) before the old one goes.
        input_shows_changed(element);
        if (previous) DestroyCursor(previous);
    });
}

extern "C" WSU_API void wsu_element_set_tooltip(WSUElement handle, const char *text)
{
    WSU_UI_THREAD();
    auto element = checked(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        // Shown by the hover path (V5), not by XAML's tooltip service, which
        // would need the element hit by XAML.
        element->has_tooltip = text && *text;
        element->tooltip = element->has_tooltip ? widen(text) : std::wstring();
        input_shows_changed(element);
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
    Element const *top = element;
    for (auto e = element; e && e->parent; e = e->parent)
    {
        if (e->has_transform) p = apply_transform(e->transform, p);
        p.x += e->frame.x - element_child_shift(e->parent).x;
        p.y += e->frame.y - element_child_shift(e->parent).y;
        top = e->parent;
    }
    return {p.x + top->layer_origin.x, p.y + top->layer_origin.y};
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
        const bool was_selected = a.is_selected;
        const size_t had_actions = a.actions.size();
        const bool stood_for_children = a.stands_for_children;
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
            a.toggle_state = info->toggle_state;
            a.has_range = info->has_range;
            a.range_value = info->range_value;
            a.range_minimum = info->range_minimum;
            a.range_maximum = info->range_maximum;
            a.is_selected = info->is_selected;
            // The names are valid only during the call.
            if (info->action_names)
                for (int32_t i = 0; i < info->action_count; ++i) a.actions.push_back(widen(info->action_names[i]));
            a.stands_for_children = info->stands_for_children;
        }
        auto &host = element->host;
        // Assistive technology hears of what changed, where it is listening.
        if (auto peer = muxap::FrameworkElementAutomationPeer::FromElement(host))
        {
            if (was_selected != a.is_selected &&
                muxap::AutomationPeer::ListenerExists(muxap::AutomationEvents::PropertyChanged))
                peer.RaisePropertyChangedEvent(muxa::SelectionItemPatternIdentifiers::IsSelectedProperty(),
                                               box_value(was_selected), box_value(a.is_selected));
            if (had_actions != a.actions.size() || stood_for_children != a.stands_for_children)
                peer.RaiseStructureChangedEvent(muxap::AutomationStructureChangeType::ChildrenInvalidated, peer);
        }
        if (element->control)
        {
            // A control is what assistive technology finds: its own peer has
            // the role, the value and the actions, so the label, help,
            // identifier and visibility go on it, and the element around it
            // stays out of the tree, so that the control is not found twice.
            auto view = element->control->view;
            control_apply_accessible_name(*element->control);
            muxa::AutomationProperties::SetHelpText(view, a.hint);
            muxa::AutomationProperties::SetAutomationId(view, a.identifier);
            muxa::AutomationProperties::SetAutomationId(host, a.identifier);
            muxa::AutomationProperties::SetAccessibilityView(view, a.hidden ? muxap::AccessibilityView::Raw
                                                                            : muxap::AccessibilityView::Content);
            muxa::AutomationProperties::SetAccessibilityView(host, muxap::AccessibilityView::Raw);
            return;
        }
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
                               void (*receive)(void *, const uint8_t *, int32_t, int32_t, int32_t, double), void *context)
{
    bool delivered = false;
    Element *top = element.get();
    while (top->parent) top = top->parent;
    Ref<Element> lent;
    std::vector<Element *> collapsed;
    muxc::Canvas anchor{nullptr};
    try
    {
        if (!top->window && !top->layer_window)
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
                size = {client.Width / scale, client.Height / scale - window_menu_bar_height(window)};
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
        receive(context, pixels.data(), width, height, width * 4, scale);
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
    if (!delivered) receive(context, nullptr, 0, 0, 0, 0);
}

} // namespace

extern "C" WSU_API void wsu_element_render(WSUElement handle,
                                           void (*receive)(void *context, const uint8_t *pixels, int32_t width,
                                                           int32_t height, int32_t bytes_per_row, double scale),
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
        receive(context, nullptr, 0, 0, 0, 0);
        return;
    }
    render_element(Ref<Element>(element), receive, context);
}
