// Presentations.cpp: popovers and sheets, as layers above a window's root.
//
// A popover or a sheet shows an element the shim lays out (its content)
// above the rest of its window, as the headless platform's layers do
// (Sources/WSUPlatform/Headless/HeadlessWindow.swift, HeadlessPresentations.swift):
//   * A sheet sits at the top of the content area, centred across it, over a
//     smoke layer that blocks the rest of the window: while it is shown,
//     points outside it reach nothing, and keys go to it unless focus is in
//     it or in a popover.
//   * A popover sits against the preferred edge of its anchor rectangle,
//     centred along it, kept inside the content area. A press outside every
//     popover dismisses them and goes nowhere; an unhandled Escape dismisses
//     the front one; so does hiding, minimizing, closing or deactivating the
//     window (note 124). `dismissed` is called however it closes: at once
//     when the user dismissed it (deactivation included), on a later turn
//     when a call did.
//   * Both take the window's theme, its own or the application's (B15).
// The content stays out of the element tree (it has no parent) but belongs
// to the window: Element.layer_window and layer_origin place it, so that
// hit testing, focus, coordinate conversion and rendering treat it as part
// of the window.
//
// In XAML each layer is a child of the root's host, above every element by
// its Canvas.ZIndex, drawn with WinUI's own resources: a flyout's surface
// for a popover, a dialog's surface over the smoke for a sheet. Being inside
// the root, its pointer and key events reach the bridge as the root's do.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

namespace {

// Above every element (which have none); Canvas.ZIndex stays within ±1,000,000.
constexpr int32_t sheet_z = 999000;
constexpr int32_t popover_z = 999100;
/// The width of the surface's border around the content.
constexpr double border = 1;

struct Layer
{
    enum class Kind { Popover, Sheet } kind = Kind::Popover;
    Window *window = nullptr;
    Ref<Element> content;
    WSUSize size{};
    /// In the window's content coordinates.
    WSURect frame{};
    bool shown = true;

    // Popovers.
    Ref<Element> anchor;
    WSURect anchor_rect{};
    WSUEdge edge = WSUEdgeBottom;
    void (*dismissed)(void *) = nullptr;
    void *context = nullptr;

    // XAML: a sheet's smoke covers the content area; `surface` holds the
    // content's host.
    muxc::Canvas smoke{nullptr};
    muxc::Border surface{nullptr};
};

} // namespace

struct WindowLayers
{
    std::shared_ptr<Layer> sheet;
    /// Oldest first.
    std::vector<std::shared_ptr<Layer>> popovers;
};

namespace {

mux::FrameworkElement load_xaml(const wchar_t *markup)
{
    return mux::Markup::XamlReader::Load(markup).as<mux::FrameworkElement>();
}

WSUSize content_area(Window *window)
{
    auto client = window->app_window.ClientSize();
    const double scale = window_scale(window);
    return {client.Width / scale, std::max(0.0, client.Height / scale - window_menu_bar_height(window))};
}

bool contains(WSURect const &r, WSUPoint p)
{
    return p.x >= r.x && p.y >= r.y && p.x < r.x + r.width && p.y < r.y + r.height;
}

/// The popover's area: against the preferred edge of the anchor rectangle,
/// centred along it, then moved inside the content area where it can be.
WSURect popover_frame(Layer const &layer)
{
    WSUPoint corners[4] = {{layer.anchor_rect.x, layer.anchor_rect.y},
                           {layer.anchor_rect.x + layer.anchor_rect.width, layer.anchor_rect.y},
                           {layer.anchor_rect.x, layer.anchor_rect.y + layer.anchor_rect.height},
                           {layer.anchor_rect.x + layer.anchor_rect.width, layer.anchor_rect.y + layer.anchor_rect.height}};
    double min_x = INFINITY, min_y = INFINITY, max_x = -INFINITY, max_y = -INFINITY;
    for (auto corner : corners)
    {
        const WSUPoint p = wsu_element_convert_to_window(to_handle<WSUElement>(layer.anchor.get()), corner);
        min_x = std::min(min_x, p.x);
        min_y = std::min(min_y, p.y);
        max_x = std::max(max_x, p.x);
        max_y = std::max(max_y, p.y);
    }
    const double w = layer.size.width, h = layer.size.height;
    WSURect r{};
    switch (layer.edge)
    {
    case WSUEdgeTop: r = {(min_x + max_x) / 2 - w / 2, min_y - h, w, h}; break;
    case WSUEdgeLeading: r = {min_x - w, (min_y + max_y) / 2 - h / 2, w, h}; break;
    case WSUEdgeTrailing: r = {max_x, (min_y + max_y) / 2 - h / 2, w, h}; break;
    default: r = {(min_x + max_x) / 2 - w / 2, max_y, w, h}; break;
    }
    // Inside the content area, with room for the surface's border, as a
    // flyout is kept inside its window.
    const WSUSize area = content_area(layer.window);
    r.x = std::max(border, std::min(r.x, area.width - w - border));
    r.y = std::max(border, std::min(r.y, area.height - h - border));
    return r;
}

WSURect sheet_frame(Layer const &layer)
{
    const WSUSize area = content_area(layer.window);
    return {(area.width - layer.size.width) / 2, 0, layer.size.width, layer.size.height};
}

/// Puts the layer's XAML where its frame says.
void place(Layer &layer)
{
    layer.frame = layer.kind == Layer::Kind::Sheet ? sheet_frame(layer) : popover_frame(layer);
    layer.content->layer_origin = {layer.frame.x, layer.frame.y};
    const bool sheet = layer.kind == Layer::Kind::Sheet;
    // A sheet hangs from the top edge: its surface has no top border.
    layer.surface.Width(layer.frame.width + 2 * border);
    layer.surface.Height(layer.frame.height + (sheet ? border : 2 * border));
    muxc::Canvas::SetLeft(layer.surface, layer.frame.x - border);
    muxc::Canvas::SetTop(layer.surface, layer.frame.y - (sheet ? 0 : border));
    if (layer.smoke)
    {
        const WSUSize area = content_area(layer.window);
        layer.smoke.Width(area.width);
        layer.smoke.Height(area.height);
    }
}

std::vector<std::shared_ptr<Layer>> &g_layers = *new std::vector<std::shared_ptr<Layer>>();

std::shared_ptr<Layer> shown_layer(Element const *content, Layer::Kind kind)
{
    for (auto const &layer : g_layers)
        if (layer->shown && layer->content.get() == content && layer->kind == kind) return layer;
    return nullptr;
}

/// Takes the layer off screen. A popover's `dismissed` is called at once,
/// or on a later turn when `later`.
void end_layer(std::shared_ptr<Layer> layer, bool later)
{
    if (!layer->shown) return;
    layer->shown = false;
    g_layers.erase(std::remove(g_layers.begin(), g_layers.end(), layer), g_layers.end());
    Window *window = layer->window;
    if (auto &layers = window->layers)
    {
        if (layers->sheet == layer) layers->sheet = nullptr;
        auto &popovers = layers->popovers;
        popovers.erase(std::remove(popovers.begin(), popovers.end(), layer), popovers.end());
    }
    try
    {
        layer->surface.Child(nullptr);
        auto children = window->root->host.Children();
        uint32_t index = 0;
        if (layer->smoke && children.IndexOf(layer->smoke, index)) children.RemoveAt(index);
        else if (children.IndexOf(layer->surface, index)) children.RemoveAt(index);
        layer->content->host.HorizontalAlignment(mux::HorizontalAlignment::Stretch);
        layer->content->host.VerticalAlignment(mux::VerticalAlignment::Stretch);
    }
    catch (...)
    {
        report_exception("dismissing a popover or sheet");
    }
    layer->content->layer_window = nullptr;
    layer->content->layer_origin = {};
    // The content left the window: a press or the focus in it ends.
    input_tree_changed();
    materials_follow_themes();
    if (layer->kind != Layer::Kind::Popover || !layer->dismissed) return;
    if (later)
    {
        post_to_ui([layer] { layer->dismissed(layer->context); });
    }
    else
    {
        layer->dismissed(layer->context);
    }
}

void begin_layer_steps(std::shared_ptr<Layer> const &layer, const char *&step);

/// Shows the layer's content in its window.
void begin_layer(std::shared_ptr<Layer> const &layer)
{
    const char *step = "start";
    try
    {
        begin_layer_steps(layer, step);
    }
    catch (hresult_error const &error)
    {
        throw hresult_error(error.code(), hstring(widen(step) + L": " + std::wstring(error.message())));
    }
}

void begin_layer_steps(std::shared_ptr<Layer> const &layer, const char *&step)
{
    Window *window = layer->window;
    if (!window->layers) window->layers = std::make_shared<WindowLayers>();
    auto root = window->root->host;
    const bool sheet = layer->kind == Layer::Kind::Sheet;
    if (sheet)
    {
        layer->smoke = load_xaml(LR"(<Canvas xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            Background="{ThemeResource SmokeFillColorDefaultBrush}"/>)")
                           .as<muxc::Canvas>();
        layer->surface = load_xaml(LR"(<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            Background="{ThemeResource ContentDialogBackground}" BorderBrush="{ThemeResource ContentDialogBorderBrush}"
            BorderThickness="1,0,1,1" CornerRadius="0,0,8,8" TabFocusNavigation="Cycle"/>)")
                             .as<muxc::Border>();
    }
    else
    {
        layer->surface = load_xaml(LR"(<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            Background="{ThemeResource FlyoutPresenterBackground}" BorderBrush="{ThemeResource FlyoutBorderThemeBrush}"
            BorderThickness="1" CornerRadius="8"/>)")
                             .as<muxc::Border>();
    }
    step = "surface";
    layer->surface.UseLayoutRounding(false);
    // The window's theme, its own or the application's (B15).
    (layer->smoke ? mux::FrameworkElement(layer->smoke) : mux::FrameworkElement(layer->surface))
        .RequestedTheme(element_theme(window->theme));
    auto host = layer->content->host;
    host.HorizontalAlignment(mux::HorizontalAlignment::Left);
    host.VerticalAlignment(mux::VerticalAlignment::Top);
    step = "child";
    layer->surface.Child(host);
    step = "append";
    if (sheet)
    {
        layer->smoke.Children().Append(layer->surface);
        muxc::Canvas::SetZIndex(layer->smoke, sheet_z);
        root.Children().Append(layer->smoke);
        window->layers->sheet = layer;
    }
    else
    {
        muxc::Canvas::SetZIndex(layer->surface, popover_z + static_cast<int32_t>(window->layers->popovers.size()));
        root.Children().Append(layer->surface);
        window->layers->popovers.push_back(layer);
    }
    layer->content->layer_window = window;
    step = "place";
    place(*layer);
    g_layers.push_back(layer);
    // The content's materials take the window's theme (V10).
    materials_follow_themes();
}

const char *refusal(Element *content)
{
    if (content->window) return "the content is a window's root element";
    if (content->parent) return "the content is already in a tree";
    if (content->layer_window) return "the content is already shown";
    return nullptr;
}

} // namespace

bool layer_at(Window *window, WSUPoint point, Element **layer, WSUPoint *origin, WSUSize *size)
{
    auto const &layers = window->layers;
    if (!layers) return false;
    for (auto it = layers->popovers.rbegin(); it != layers->popovers.rend(); ++it)
    {
        Layer const &popover = **it;
        if (!contains(popover.frame, point)) continue;
        *layer = popover.content.get();
        *origin = {popover.frame.x, popover.frame.y};
        *size = {popover.content->frame.width, popover.content->frame.height};
        return true;
    }
    if (auto const &sheet = layers->sheet)
    {
        *layer = contains(sheet->frame, point) ? sheet->content.get() : nullptr;
        *origin = {sheet->frame.x, sheet->frame.y};
        *size = {sheet->content->frame.width, sheet->content->frame.height};
        return true;
    }
    return false;
}

bool popovers_dismiss_for_press(Window *window, WSUPoint point)
{
    auto const &layers = window->layers;
    if (!layers || layers->popovers.empty()) return false;
    for (auto const &popover : layers->popovers)
        if (contains(popover->frame, point)) return false;
    auto popovers = layers->popovers;
    for (auto it = popovers.rbegin(); it != popovers.rend(); ++it) end_layer(*it, false);
    return true;
}

bool popover_dismiss_front(Window *window)
{
    auto const &layers = window->layers;
    if (!layers || layers->popovers.empty()) return false;
    end_layer(layers->popovers.back(), false);
    return true;
}

Element *layer_key_target(Window *window, Element *focused)
{
    auto const &layers = window->layers;
    if (!layers || !layers->sheet) return nullptr;
    if (focused)
    {
        Element const *top = focused;
        while (top->parent) top = top->parent;
        if (top == layers->sheet->content.get()) return nullptr;
        for (auto const &popover : layers->popovers)
            if (top == popover->content.get()) return nullptr;
    }
    return layers->sheet->content.get();
}

void layers_window_lost(Window *window, bool closed)
{
    auto layers = window->layers;
    if (!layers) return;
    auto popovers = layers->popovers;
    for (auto it = popovers.rbegin(); it != popovers.rend(); ++it) end_layer(*it, true);
    if (closed && layers->sheet) end_layer(layers->sheet, true);
}

void layers_window_deactivated(Window *window)
{
    // The user's switching windows closes them, so `dismissed` comes during
    // the event, before the window hears of its deactivation.
    auto layers = window->layers;
    if (!layers) return;
    auto popovers = layers->popovers;
    for (auto it = popovers.rbegin(); it != popovers.rend(); ++it) end_layer(*it, false);
}

void layers_theme_changed(Window *window)
{
    auto layers = window->layers;
    if (!layers) return;
    const auto theme = element_theme(window->theme);
    if (auto const &sheet = layers->sheet)
    {
        // The smoke holds the sheet's surface.
        mux::FrameworkElement top = sheet->smoke ? mux::FrameworkElement(sheet->smoke) : mux::FrameworkElement(sheet->surface);
        top.RequestedTheme(theme);
    }
    for (auto const &popover : layers->popovers) popover->surface.RequestedTheme(theme);
}

void layers_window_resized(Window *window)
{
    auto layers = window->layers;
    if (!layers) return;
    guarded_void("placing popovers and sheets", [&] {
        if (layers->sheet) place(*layers->sheet);
        for (auto const &popover : layers->popovers) place(*popover);
    });
}

} // namespace wsu

using namespace wsu;

// MARK: Popovers

extern "C" WSU_API WSUStatus wsu_popover_show(WSUElement content_handle, WSUSize content_size, WSUElement anchor_handle,
                                              WSURect anchor_rect, WSUEdge preferred_edge, void (*dismissed)(void *context),
                                              void *context)
{
    WSU_UI_THREAD();
    auto content = from_handle<Element>(content_handle, __func__);
    auto anchor = from_handle<Element>(anchor_handle, __func__);
    if (!content || !anchor) return E_INVALIDARG;
    if (auto reason = refusal(content))
    {
        set_error(E_INVALIDARG, "wsu_popover_show: %s", reason);
        return E_INVALIDARG;
    }
    Window *window = element_window(anchor);
    if (!window || window->closed || window->minimized || !window->app_window.IsVisible())
    {
        set_error(E_NOT_VALID_STATE, "wsu_popover_show: the anchor is in no visible window (%s)",
                  !window ? "no window" : window->closed ? "closed" : window->minimized ? "minimized" : "hidden");
        return E_NOT_VALID_STATE;
    }
    if (!(content_size.width >= 0) || !(content_size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_popover_show: the size must not be negative");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto layer = std::make_shared<Layer>();
        layer->kind = Layer::Kind::Popover;
        layer->window = window;
        layer->content = Ref<Element>(content);
        layer->size = content_size;
        layer->anchor = Ref<Element>(anchor);
        layer->anchor_rect = anchor_rect;
        layer->edge = preferred_edge;
        layer->dismissed = dismissed;
        layer->context = context;
        try
        {
            begin_layer(layer);
        }
        catch (...)
        {
            // Leave nothing half shown.
            if (layer->surface) layer->surface.Child(nullptr);
            content->layer_window = nullptr;
            content->layer_origin = {};
            if (window->layers)
            {
                auto &popovers = window->layers->popovers;
                popovers.erase(std::remove(popovers.begin(), popovers.end(), layer), popovers.end());
            }
            g_layers.erase(std::remove(g_layers.begin(), g_layers.end(), layer), g_layers.end());
            throw;
        }
        return 0;
    });
}

extern "C" WSU_API void wsu_popover_dismiss(WSUElement content_handle)
{
    WSU_UI_THREAD();
    auto content = from_handle<Element>(content_handle, __func__);
    if (!content) return;
    guarded_void(__func__, [&] {
        if (auto layer = shown_layer(content, Layer::Kind::Popover)) end_layer(layer, true);
    });
}

extern "C" WSU_API void wsu_popover_set_content_size(WSUElement content_handle, WSUSize content_size)
{
    WSU_UI_THREAD();
    auto content = from_handle<Element>(content_handle, __func__);
    if (!content) return;
    if (!(content_size.width >= 0) || !(content_size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_popover_set_content_size: the size must not be negative");
        return;
    }
    guarded_void(__func__, [&] {
        auto layer = shown_layer(content, Layer::Kind::Popover);
        if (!layer) return;
        layer->size = content_size;
        place(*layer);
    });
}

// MARK: Sheets

extern "C" WSU_API WSUStatus wsu_sheet_show(WSUWindow window_handle, WSUElement content_handle, WSUSize content_size)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(window_handle, __func__);
    auto content = from_handle<Element>(content_handle, __func__);
    if (!window || !content) return E_INVALIDARG;
    if (window->closed)
    {
        set_error(E_ILLEGAL_STATE_CHANGE, "wsu_sheet_show: the window is closed");
        return E_ILLEGAL_STATE_CHANGE;
    }
    if (window->layers && window->layers->sheet)
    {
        set_error(E_NOT_VALID_STATE, "wsu_sheet_show: the window already shows a sheet");
        return E_NOT_VALID_STATE;
    }
    if (auto reason = refusal(content))
    {
        set_error(E_INVALIDARG, "wsu_sheet_show: %s", reason);
        return E_INVALIDARG;
    }
    if (!(content_size.width >= 0) || !(content_size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_sheet_show: the size must not be negative");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto layer = std::make_shared<Layer>();
        layer->kind = Layer::Kind::Sheet;
        layer->window = window;
        layer->content = Ref<Element>(content);
        layer->size = content_size;
        begin_layer(layer);
        // Hover and a press behind the sheet are not its business any more.
        input_tree_changed();
        return 0;
    });
}

extern "C" WSU_API void wsu_sheet_dismiss(WSUElement content_handle)
{
    WSU_UI_THREAD();
    auto content = from_handle<Element>(content_handle, __func__);
    if (!content) return;
    guarded_void(__func__, [&] {
        if (auto layer = shown_layer(content, Layer::Kind::Sheet)) end_layer(layer, true);
    });
}

extern "C" WSU_API void wsu_sheet_set_content_size(WSUElement content_handle, WSUSize content_size)
{
    WSU_UI_THREAD();
    auto content = from_handle<Element>(content_handle, __func__);
    if (!content) return;
    if (!(content_size.width >= 0) || !(content_size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_sheet_set_content_size: the size must not be negative");
        return;
    }
    guarded_void(__func__, [&] {
        auto layer = shown_layer(content, Layer::Kind::Sheet);
        if (!layer)
        {
            set_error(E_INVALIDARG, "wsu_sheet_set_content_size: the content is not shown as a sheet");
            return;
        }
        // It stays at the top of the content area, centred across it.
        layer->size = content_size;
        place(*layer);
    });
}
