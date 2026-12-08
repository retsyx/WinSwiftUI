// Transparency.cpp: windows that are not opaque, the pointer passing through
// a window, and windows a click does not activate (version 5).
//
// What a window that is not opaque takes, as measured on Windows 11 with the
// Windows App SDK 1.7 (INTERFACE-NOTES, note 166). A WinUI window's top-level
// HWND has a redirection surface (it is not WS_EX_NOREDIRECTIONBITMAP), and
// its content is DirectComposition in a child window above it. So:
//   1. a system backdrop whose brush is fully transparent: without a backdrop
//      XAML paints the theme's window background under the content;
//   2. DWM composing the redirection surface with its alpha: blur-behind with
//      an empty region, which blurs nothing. (Extending the frame into the
//      client area does the same for a borderless window, but fills a titled
//      one's content area with the caption colour.)
//   3. the redirection surface painted transparent black on WM_ERASEBKGND:
//      it holds white with alpha 0 otherwise, which DWM takes as
//      premultiplied and adds to what is behind.
//
// The pointer passing through (note 168): a window that is layered and
// WS_EX_TRANSPARENT is passed over by Windows' hit test, its child windows
// with it. For Transparent, the bridge looks at the pointer every 16 ms while
// a window wants it, and makes the window so while the pointer is over a
// part of it that draws nothing (window_draws_at). A window region would
// pass the pointer exactly at the moment of a click, but it also cuts what
// the window draws; this cuts nothing.
#include "pch.h"
#include "Internal.h"

#include <DispatcherQueue.h>
#include <d3d11.h>
#include <windows.graphics.capture.interop.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <winrt/Windows.Graphics.Capture.h>
#include <winrt/Windows.Graphics.DirectX.Direct3D11.h>
#include <winrt/Windows.UI.Composition.h>

using namespace winrt;

namespace wsu {

namespace {

namespace wuc = winrt::Windows::UI::Composition;

Window *checked(WSUWindow handle, const char *function)
{
    auto window = from_handle<Window>(handle, function);
    if (window && window->closed)
    {
        set_error(E_ILLEGAL_STATE_CHANGE, "%s: the window is closed", function);
        return nullptr;
    }
    return window;
}

/// What this file keeps for the life of the process: made on first use, and
/// never destroyed, since at exit the systems behind them may be gone.
struct Kept
{
    /// The system compositor a system backdrop's brush comes from, and the
    /// Windows.System dispatcher queue on the UI thread it needs, which
    /// WinUI's own (Microsoft.UI.Dispatching) is not.
    wuc::Compositor compositor{nullptr};
    winrt::Windows::System::DispatcherQueueController controller{nullptr};
    /// Checks each frame where the pointer is, while a window wants it.
    mud::DispatcherQueueTimer pointer_timer{nullptr};
};

Kept &kept()
{
    static Kept *kept = new Kept();
    return *kept;
}

// MARK: The backdrop

wuc::Compositor system_compositor()
{
    auto &k = kept();
    if (k.compositor) return k.compositor;
    if (!winrt::Windows::System::DispatcherQueue::GetForCurrentThread())
    {
        DispatcherQueueOptions options{sizeof options, DQTYPE_THREAD_CURRENT, DQTAT_COM_NONE};
        check_hresult(CreateDispatcherQueueController(
            options, reinterpret_cast<ABI::Windows::System::IDispatcherQueueController **>(put_abi(k.controller))));
    }
    k.compositor = wuc::Compositor();
    return k.compositor;
}

/// A system backdrop of nothing: its brush is fully transparent, and with it
/// XAML paints no window background.
struct ClearBackdrop : mux::Media::SystemBackdropT<ClearBackdrop>
{
    void OnTargetConnected(muc::ICompositionSupportsSystemBackdrop const &target, mux::XamlRoot const &root)
    {
        SystemBackdropT<ClearBackdrop>::OnTargetConnected(target, root);
        target.SystemBackdrop(system_compositor().CreateColorBrush(winrt::Windows::UI::Color{0, 0, 0, 0}));
    }
    void OnTargetDisconnected(muc::ICompositionSupportsSystemBackdrop const &target)
    {
        target.SystemBackdrop(nullptr);
        SystemBackdropT<ClearBackdrop>::OnTargetDisconnected(target);
    }
};

/// Whether DWM composes the window's redirection surface with its alpha.
void compose_with_alpha(HWND hwnd, bool on)
{
    DWM_BLURBEHIND blur{};
    blur.dwFlags = DWM_BB_ENABLE;
    blur.fEnable = on ? TRUE : FALSE;
    HRGN nothing = nullptr;
    if (on)
    {
        // An empty region: no part of the window is blurred.
        nothing = CreateRectRgn(0, 0, -1, -1);
        blur.dwFlags |= DWM_BB_BLURREGION;
        blur.hRgnBlur = nothing;
    }
    const HRESULT hr = DwmEnableBlurBehindWindow(hwnd, &blur);
    if (nothing) DeleteObject(nothing);
    check_hresult(hr);
}

// MARK: Extended styles

/// The window lets the pointer through now: everywhere (All), or where the
/// pointer was last found over nothing (Transparent, not opaque).
bool lets_pointer_through(Window const *window) noexcept
{
    switch (window->pass_through)
    {
    case WSUPointerPassThroughAll: return true;
    case WSUPointerPassThroughTransparent: return !window->opaque && window->passing_pointer;
    default: return false;
    }
}

/// Layered (for an opacity below 1, or to let the pointer through, which
/// needs it), transparent to the pointer, and kept from activation by
/// clicks, as the settings ask.
void apply_extended_styles(Window *window)
{
    HWND hwnd = window->hwnd;
    const bool through = lets_pointer_through(window);
    const bool layered = window->opacity < 1 || through;
    const LONG_PTR ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    LONG_PTR want = ex;
    want = layered ? (want | WS_EX_LAYERED) : (want & ~WS_EX_LAYERED);
    want = through ? (want | WS_EX_TRANSPARENT) : (want & ~WS_EX_TRANSPARENT);
    if (!window->activates_on_click) want |= WS_EX_NOACTIVATE;
    if (layered)
    {
        if (!(ex & WS_EX_LAYERED)) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | WS_EX_LAYERED);
        // A layered window shows nothing until it has attributes.
        if (!SetLayeredWindowAttributes(hwnd, 0, static_cast<BYTE>(std::lround(window->opacity * 255)), LWA_ALPHA))
            throw hresult_error(HRESULT_FROM_WIN32(GetLastError()), L"SetLayeredWindowAttributes failed");
    }
    else if (ex & WS_EX_LAYERED)
    {
        SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
    }
    if (GetWindowLongPtrW(hwnd, GWL_EXSTYLE) != want) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, want);
}

// MARK: Following the pointer

/// The point a test put the pointer at, in screen pixels, which the check
/// takes instead of the real pointer's while it is set.
std::optional<POINT> g_testing_pointer;

bool follows_pointer(Window const *window) noexcept
{
    return !window->closed && window->pass_through == WSUPointerPassThroughTransparent && !window->opaque;
}

/// For each window that lets the pointer through where it draws nothing,
/// and that the pointer is over: whether it lets it through there. Nothing
/// changes while a button is held, so that a press keeps going where it went.
void follow_pointer(POINT cursor, bool buttons_up)
{
    if (!buttons_up) return;
    for (auto window : std::vector<Window *>(app().windows))
    {
        if (!follows_pointer(window) || !IsWindowVisible(window->hwnd) || IsIconic(window->hwnd)) continue;
        RECT outer{};
        GetWindowRect(window->hwnd, &outer);
        if (!PtInRect(&outer, cursor)) continue;
        POINT origin{0, 0};
        ClientToScreen(window->hwnd, &origin);
        const double scale = window_scale(window);
        const WSUPoint point{(cursor.x - origin.x) / scale, (cursor.y - origin.y) / scale - window_menu_bar_height(window)};
        const bool passing = !window_draws_at(window, point);
        if (passing == window->passing_pointer) continue;
        window->passing_pointer = passing;
        apply_extended_styles(window);
    }
}

void pointer_tick()
{
    bool wanted = false;
    for (auto window : app().windows) wanted = wanted || follows_pointer(window);
    if (!wanted)
    {
        kept().pointer_timer.Stop();
        return;
    }
    if (g_testing_pointer)
    {
        follow_pointer(*g_testing_pointer, true);
        return;
    }
    POINT cursor{};
    if (!GetCursorPos(&cursor)) return;
    bool up = true;
    for (int key : {VK_LBUTTON, VK_RBUTTON, VK_MBUTTON, VK_XBUTTON1, VK_XBUTTON2})
        if (GetAsyncKeyState(key) & 0x8000) up = false;
    follow_pointer(cursor, up);
}

/// Starts following the pointer when a window wants it; the tick stops when
/// none does.
void follow_pointer_if_wanted(Window const *window)
{
    if (!follows_pointer(window)) return;
    auto &timer = kept().pointer_timer;
    if (!timer)
    {
        timer = app().queue.CreateTimer();
        timer.Interval(std::chrono::milliseconds(16));
        timer.Tick([](auto &&, auto &&) { guarded_void("following the pointer", pointer_tick); });
    }
    if (!timer.IsRunning()) timer.Start();
}

// MARK: What a window draws

bool path_covers(Path const &path, bool even_odd, WSUPoint point, double line_width, bool fill)
{
    auto geometry = make_d2d_geometry(path, even_odd);
    BOOL inside = FALSE;
    const D2D1_POINT_2F p{static_cast<float>(point.x), static_cast<float>(point.y)};
    if (fill) geometry->FillContainsPoint(p, nullptr, &inside);
    else geometry->StrokeContainsPoint(p, static_cast<float>(line_width), nullptr, nullptr, &inside);
    return inside != FALSE;
}

/// Whether the element itself, not its children, draws at `point` in its
/// own coordinates, inside its frame of `size`.
bool draws_itself_at(Element *element, WSUPoint point, WSUSize size)
{
    if (element->background.alpha > 0) return true;
    switch (element->kind)
    {
    case WSUElementContainer:
    case WSUElementScroll: return false;
    case WSUElementText: return !element->text.empty();
    case WSUElementShape: {
        if (!element->shape_path) return false;
        if (paint_can_draw(element->fill) && path_covers(*element->shape_path.get(), element->even_odd, point, 0, true)) return true;
        return paint_can_draw(element->stroke) && element->stroke_style.line_width > 0 &&
               path_covers(*element->shape_path.get(), false, point, element->stroke_style.line_width, false);
    }
    case WSUElementImage:
        return element->image && image_has_alpha_at(*element->image.get(), {0, 0, size.width, size.height}, point);
    case WSUElementCanvas:
        // Its drawing is looked at whether or not the point is in its frame
        // (subtree_draws_at).
        return false;
    default:
        // A swap chain, and the stock controls, over their frames.
        return true;
    }
}

/// Whether the subtree draws at `point`, in the parent's coordinates (the
/// root's own for the root, which is `root_size`).
bool subtree_draws_at(Element *element, WSUPoint point, WSUSize root_size)
{
    if (element->hidden || !(element->opacity > 0)) return false;
    WSUPoint local = point;
    WSUSize size = root_size;
    if (element->parent)
    {
        local = {point.x - element->frame.x, point.y - element->frame.y};
        if (element->has_transform)
        {
            auto const &t = element->transform;
            const double det = t.a * t.d - t.b * t.c;
            if (det == 0) return false;
            const double x = local.x - t.tx, y = local.y - t.ty;
            local = {(t.d * x - t.c * y) / det, (-t.b * x + t.a * y) / det};
        }
        size = {element->frame.width, element->frame.height};
    }
    if (!clip_contains(element, local)) return false;
    const bool in_bounds = local.x >= 0 && local.y >= 0 && local.x < size.width && local.y < size.height;
    // A scroll element shows its content only inside it, scrolled.
    if (element->kind == WSUElementScroll && !in_bounds) return false;
    const WSUPoint shift = element_child_shift(element);
    const WSUPoint inside{local.x + shift.x, local.y + shift.y};
    for (auto it = element->children.rbegin(); it != element->children.rend(); ++it)
        if (subtree_draws_at(*it, inside, size)) return true;
    // A canvas draws from its top-left at its own size, not cut at its frame.
    if (element->kind == WSUElementCanvas && canvas_draws_at(element, local)) return true;
    return in_bounds && draws_itself_at(element, local, size);
}

} // namespace

std::optional<POINT> testing_pointer_position() noexcept
{
    return g_testing_pointer;
}

bool paint_can_draw(PaintSpec const &paint) noexcept
{
    switch (paint.kind)
    {
    case WSUPaintNone: return false;
    case WSUPaintColor: return paint.color.alpha > 0;
    case WSUPaintLinearGradient:
    case WSUPaintRadialGradient:
    case WSUPaintAngularGradient:
        return std::any_of(paint.stops.begin(), paint.stops.end(), [](auto const &stop) { return stop.color.alpha > 0; });
    default: return true;
    }
}

bool image_has_alpha_at(Image &image, WSURect frame, WSUPoint point) noexcept
{
    if (!(frame.width > 0) || !(frame.height > 0) || image.width <= 0 || image.height <= 0) return false;
    const double u = (point.x - frame.x) / frame.width, v = (point.y - frame.y) / frame.height;
    if (u < 0 || v < 0 || u >= 1 || v >= 1) return false;
    const auto x = std::min(image.width - 1, static_cast<int32_t>(u * image.width));
    const auto y = std::min(image.height - 1, static_cast<int32_t>(v * image.height));
    const size_t at = (static_cast<size_t>(y) * image.width + x) * 4 + 3;
    return at < image.pixels.size() && image.pixels[at] > 0;
}

bool window_paints_clear(Window const *window) noexcept
{
    return window && !window->opaque && !window->closed;
}

bool window_draws_at(Window *window, WSUPoint point)
{
    if (!window || window->closed || !window->root) return false;
    if (window->opaque) return true;
    auto client = window->app_window.ClientSize();
    const double scale = window_scale(window);
    const WSUSize content{client.Width / scale, client.Height / scale - window_menu_bar_height(window)};
    // The title bar, the menu bar and the border are drawn.
    if (!(point.x >= 0 && point.y >= 0 && point.x < content.width && point.y < content.height)) return true;
    // An alert's dialog, and a sheet with the smoke around it, cover the
    // window; a popover is drawn on a surface of its own.
    if (alert_shown_over(window)) return true;
    Element *layer = nullptr;
    WSUPoint origin{};
    WSUSize size{};
    if (layer_at(window, point, &layer, &origin, &size)) return true;
    return subtree_draws_at(window->root, point, content);
}

void window_apply_transparency(Window *window)
{
    if (!window || !window->hwnd || window->closed) return;
    HWND hwnd = window->hwnd;
    // A borderless window has square corners and no border line: Windows 11
    // gives a WinUI window both, a borderless one included (note 167).
    const bool borderless = (window->style & WSUWindowStyleBorderless) != 0;
    const DWORD corners = borderless ? DWMWCP_DONOTROUND : DWMWCP_DEFAULT;
    DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corners, sizeof corners);
    const COLORREF border = borderless ? DWMWA_COLOR_NONE : DWMWA_COLOR_DEFAULT;
    DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &border, sizeof border);
    if (!window->opaque) compose_with_alpha(hwnd, true);
    apply_extended_styles(window);
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API void wsu_window_set_opaque(WSUWindow handle, bool opaque)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (window->opaque == opaque) return;
    guarded_void(__func__, [&] {
        window->opaque = opaque;
        window->passing_pointer = false;
        window->xaml.SystemBackdrop(opaque ? nullptr : mux::Media::SystemBackdrop(make<ClearBackdrop>()));
        if (opaque) compose_with_alpha(window->hwnd, false);
        window_apply_transparency(window);
        // The redirection surface is painted again: transparent black, or the
        // window's own background.
        RedrawWindow(window->hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_FRAME);
        follow_pointer_if_wanted(window);
    });
}

extern "C" WSU_API void wsu_window_set_pointer_pass_through(WSUWindow handle, WSUPointerPassThrough mode)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (mode < WSUPointerPassThroughNone || mode > WSUPointerPassThroughTransparent)
    {
        set_error(E_INVALIDARG, "wsu_window_set_pointer_pass_through: unknown mode %d", static_cast<int>(mode));
        return;
    }
    guarded_void(__func__, [&] {
        window->pass_through = mode;
        window->passing_pointer = false;
        apply_extended_styles(window);
        follow_pointer_if_wanted(window);
    });
}

extern "C" WSU_API bool wsu_window_takes_pointer_at(WSUWindow handle, WSUPoint point)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return false;
    return guarded(__func__, false, [&] {
        // Inside the visible frame, whose top-left is the content area's
        // less the insets.
        const WSURect frame = window_visible_frame(window);
        const WSUInsets insets = wsu_window_content_insets(handle);
        const WSUPoint on_screen{frame.x + insets.leading + point.x, frame.y + insets.top + point.y};
        if (!(on_screen.x >= frame.x && on_screen.y >= frame.y && on_screen.x < frame.x + frame.width &&
              on_screen.y < frame.y + frame.height))
            return false;
        switch (window->pass_through)
        {
        case WSUPointerPassThroughAll: return false;
        case WSUPointerPassThroughTransparent: return window_draws_at(window, point);
        default: return true;
        }
    });
}

extern "C" WSU_API void wsu_window_set_activates_on_click(WSUWindow handle, bool activates)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        window->activates_on_click = activates;
        const LONG_PTR ex = GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE);
        // While the bridge refuses the window's activation it keeps the style
        // anyway, and lets it go afterwards (ActivationRefusal).
        if (activates && (ex & WS_EX_NOACTIVATE) && window->refusing_activation <= 0)
            SetWindowLongPtrW(window->hwnd, GWL_EXSTYLE, ex & ~WS_EX_NOACTIVATE);
        apply_extended_styles(window);
    });
}

extern "C" WSU_API void wsu_window_set_opacity(WSUWindow handle, double opacity)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        window->opacity = std::clamp(std::isfinite(opacity) ? opacity : 1.0, 0.0, 1.0);
        apply_extended_styles(window);
    });
}

// MARK: Testing

/// Not part of the interface. The window as the system composes it, through
/// Windows.Graphics.Capture of the window alone: its own pixels, with their
/// alpha, and nothing of what is behind it. `receive` gets BGRA8
/// premultiplied rows during the call. False with a message when no frame
/// came within three seconds. A layered window's opacity is applied after
/// the capture, so it does not show.
extern "C" __declspec(dllexport) bool wsu_testing_window_capture(WSUWindow handle,
                                                                  void (*receive)(void *context, const uint8_t *pixels,
                                                                                  int32_t width, int32_t height,
                                                                                  int32_t stride),
                                                                  void *context)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window || !receive) return false;
    return guarded(__func__, false, [&] {
        namespace wgc = winrt::Windows::Graphics::Capture;
        namespace wgd = winrt::Windows::Graphics::DirectX;
        // Direct3D is loaded here, as canvases load it (Canvas.cpp).
        HMODULE module = LoadLibraryExW(L"d3d11.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        using CreateDevice = HRESULT(WINAPI *)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT, const D3D_FEATURE_LEVEL *,
                                               UINT, UINT, ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);
        using WrapDevice = HRESULT(WINAPI *)(IDXGIDevice *, ::IInspectable **);
        auto create = module ? reinterpret_cast<CreateDevice>(GetProcAddress(module, "D3D11CreateDevice")) : nullptr;
        auto wrap = module ? reinterpret_cast<WrapDevice>(GetProcAddress(module, "CreateDirect3D11DeviceFromDXGIDevice")) : nullptr;
        if (!create || !wrap) throw hresult_error(HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND), L"Direct3D 11 is not available");
        com_ptr<ID3D11Device> d3d;
        com_ptr<ID3D11DeviceContext> immediate;
        check_hresult(create(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                             D3D11_SDK_VERSION, d3d.put(), nullptr, immediate.put()));
        com_ptr<::IInspectable> inspectable;
        check_hresult(wrap(d3d.as<IDXGIDevice>().get(), inspectable.put()));
        auto device = inspectable.as<wgd::Direct3D11::IDirect3DDevice>();
        auto interop = get_activation_factory<wgc::GraphicsCaptureItem, IGraphicsCaptureItemInterop>();
        wgc::GraphicsCaptureItem item{nullptr};
        check_hresult(interop->CreateForWindow(window->hwnd, guid_of<wgc::GraphicsCaptureItem>(), put_abi(item)));
        auto pool = wgc::Direct3D11CaptureFramePool::CreateFreeThreaded(device, wgd::DirectXPixelFormat::B8G8R8A8UIntNormalized,
                                                                        1, item.Size());
        auto session = pool.CreateCaptureSession(item);
        // No yellow border around the window, and no pointer in the picture.
        try { session.IsBorderRequired(false); } catch (...) {}
        try { session.IsCursorCaptureEnabled(false); } catch (...) {}
        session.StartCapture();
        wgc::Direct3D11CaptureFrame frame{nullptr};
        for (int i = 0; i < 300 && !frame; ++i)
        {
            frame = pool.TryGetNextFrame();
            if (!frame) Sleep(10);
        }
        bool done = false;
        if (frame)
        {
            auto access = frame.Surface().as<::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess>();
            com_ptr<ID3D11Texture2D> texture;
            check_hresult(access->GetInterface(IID_PPV_ARGS(texture.put())));
            D3D11_TEXTURE2D_DESC desc{};
            texture->GetDesc(&desc);
            desc.Usage = D3D11_USAGE_STAGING;
            desc.BindFlags = 0;
            desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            desc.MiscFlags = 0;
            com_ptr<ID3D11Texture2D> staging;
            check_hresult(d3d->CreateTexture2D(&desc, nullptr, staging.put()));
            immediate->CopyResource(staging.get(), texture.get());
            D3D11_MAPPED_SUBRESOURCE mapped{};
            check_hresult(immediate->Map(staging.get(), 0, D3D11_MAP_READ, 0, &mapped));
            receive(context, static_cast<const uint8_t *>(mapped.pData), static_cast<int32_t>(desc.Width),
                    static_cast<int32_t>(desc.Height), static_cast<int32_t>(mapped.RowPitch));
            immediate->Unmap(staging.get(), 0);
            frame.Close();
            done = true;
        }
        session.Close();
        pool.Close();
        if (!done) set_error(E_FAIL, "%s: no frame of the window came", __func__);
        return done;
    });
}

/// Not part of the interface. Puts the pointer, as the check of windows that
/// let it through where they draw nothing sees it, at (x, y) in screen
/// pixels with no button held, and runs the check at once; `on` false gives
/// the check the real pointer back. The real pointer is not moved, and while
/// this is on the check does not look at it.
extern "C" __declspec(dllexport) void wsu_testing_pointer_over(int32_t x, int32_t y, bool on)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        if (!on)
        {
            g_testing_pointer.reset();
            return;
        }
        g_testing_pointer = POINT{x, y};
        follow_pointer(*g_testing_pointer, true);
    });
}
