// Window.cpp: top-level windows. Each is a WinUI `Window` whose content is
// the window's root element, with its `AppWindow` for placement and chrome
// and a Win32 subclass for the few messages WinUI does not surface.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

namespace {

constexpr UINT_PTR subclass_id = 0x57535557; // "WSUW"

Window *checked(WSUWindow handle, const char *function, bool must_be_open = true)
{
    auto window = from_handle<Window>(handle, function);
    if (window && must_be_open && window->closed)
    {
        set_error(E_ILLEGAL_STATE_CHANGE, "%s: the window is closed", function);
        return nullptr;
    }
    return window;
}

double dpi_scale(HWND hwnd) noexcept
{
    const UINT dpi = hwnd ? GetDpiForWindow(hwnd) : 0;
    return dpi ? dpi / 96.0 : 1.0;
}

muw::OverlappedPresenter presenter(Window *window)
{
    return window->app_window.Presenter().try_as<muw::OverlappedPresenter>();
}

void apply_title(Window *window)
{
    std::wstring shown = window->title;
    // Windows marks unsaved documents with an asterisk before the name.
    if (window->document_edited) shown = L"*" + shown;
    window->xaml.Title(shown);
}

void apply_title_bar_theme(Window *window)
{
    auto theme = window->theme == WSUThemeSystem ? app().theme : window->theme;
    muw::TitleBarTheme title_theme = muw::TitleBarTheme::UseDefaultAppMode;
    if (theme == WSUThemeLight) title_theme = muw::TitleBarTheme::Light;
    if (theme == WSUThemeDark) title_theme = muw::TitleBarTheme::Dark;
    window->app_window.TitleBar().PreferredTheme(title_theme);
}

void apply_style(Window *window, uint32_t style)
{
    window->style = style;
    const bool borderless = style & WSUWindowStyleBorderless;
    const bool utility = style & WSUWindowStyleUtility;
    // The presenter is attached first: settings made before attaching do
    // not all reach the window.
    auto overlapped = utility ? muw::OverlappedPresenter::CreateForToolWindow() : muw::OverlappedPresenter::Create();
    window->app_window.SetPresenter(overlapped);
    overlapped.IsResizable((style & WSUWindowStyleResizable) != 0);
    overlapped.IsMaximizable((style & WSUWindowStyleResizable) != 0);
    overlapped.IsMinimizable((style & WSUWindowStyleMinimizable) != 0 && !utility);
    // A window without the titled style has no title bar, as in AppKit; with
    // full-size content the title bar stays and the content runs under it.
    overlapped.SetBorderAndTitleBar(!borderless, !borderless && (style & WSUWindowStyleTitled) != 0);
    window->app_window.IsShownInSwitchers(!utility);
    // A tool window's small caption.
    LONG_PTR ex_style = GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE);
    ex_style = utility ? (ex_style | WS_EX_TOOLWINDOW) : (ex_style & ~WS_EX_TOOLWINDOW);
    SetWindowLongPtrW(window->hwnd, GWL_EXSTYLE, ex_style);
    if (borderless)
    {
        // The presenter leaves a dialog frame; borderless means none.
        const LONG_PTR frame = WS_CAPTION | WS_THICKFRAME | WS_DLGFRAME | WS_BORDER;
        SetWindowLongPtrW(window->hwnd, GWL_STYLE, (GetWindowLongPtrW(window->hwnd, GWL_STYLE) & ~frame) | WS_POPUP);
    }
    SetWindowPos(window->hwnd, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    window->xaml.ExtendsContentIntoTitleBar((style & WSUWindowStyleFullSizeContent) != 0);

    // There is no presenter switch for the close button: grey out the system
    // menu's Close, which also disables the caption button and Alt+F4.
    if (HMENU menu = GetSystemMenu(window->hwnd, FALSE))
        EnableMenuItem(menu, SC_CLOSE, MF_BYCOMMAND | ((style & WSUWindowStyleClosable) ? MF_ENABLED : MF_GRAYED));
}

WSUSize content_size(Window *window)
{
    auto size = window->app_window.ClientSize();
    const double scale = dpi_scale(window->hwnd);
    // A menu bar sits above the content area, inside the client area.
    return {size.Width / scale, std::max(0.0, size.Height / scale - window_menu_bar_height(window))};
}

/// The invisible resize border Windows puts around a framed window, in
/// pixels on each side. Desktop Window Manager reports it once the window has
/// been shown, and the bridge remembers it for that style and DPI; before
/// that it is what the window's style implies.
RECT invisible_border(Window const *window)
{
    static std::map<std::tuple<DWORD, DWORD, UINT>, RECT> learned;
    const DWORD style = static_cast<DWORD>(GetWindowLongPtrW(window->hwnd, GWL_STYLE));
    const DWORD ex_style = static_cast<DWORD>(GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE));
    const UINT dpi = GetDpiForWindow(window->hwnd);
    const auto key = std::make_tuple(style & ~WS_VISIBLE, ex_style, dpi);
    RECT outer{}, visible{};
    GetWindowRect(window->hwnd, &outer);
    if (IsWindowVisible(window->hwnd) && !IsIconic(window->hwnd) &&
        SUCCEEDED(DwmGetWindowAttribute(window->hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &visible, sizeof visible)) &&
        visible.right > visible.left && visible.left >= outer.left && visible.right <= outer.right)
    {
        const RECT insets{visible.left - outer.left, visible.top - outer.top, outer.right - visible.right,
                          outer.bottom - visible.bottom};
        learned[key] = insets;
        return insets;
    }
    if (auto found = learned.find(key); found != learned.end()) return found->second;
    if (window->style & WSUWindowStyleBorderless) return {0, 0, 0, 0};
    // The frame the window's style implies, less the part of it that is
    // drawn (a pixel at 100%, scaled): the rest of the left, right and
    // bottom edges is invisible.
    RECT frame{0, 0, 0, 0};
    AdjustWindowRectExForDpi(&frame, style, FALSE, ex_style, dpi);
    const LONG drawn = std::max(1L, std::lround(dpi / 96.0));
    return {std::max(0L, -frame.left - drawn), 0, std::max(0L, frame.right - drawn), std::max(0L, frame.bottom - drawn)};
}

LRESULT CALLBACK window_subclass(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam, UINT_PTR, DWORD_PTR data)
{
    auto window = reinterpret_cast<Window *>(data);
    // Sent messages (size, activation, closing) bypass the message hook.
    loop_activity();
    switch (message)
    {
    case WM_NCCALCSIZE:
        // Borderless: the client area is the whole window, with no
        // non-client border left over from the presenter.
        if (wparam && (window->style & WSUWindowStyleBorderless)) return 0;
        break;
    case WM_GETMINMAXINFO:
        if (window->min_content.width > 0 || window->min_content.height > 0)
        {
            const LRESULT result = DefSubclassProc(hwnd, message, wparam, lparam);
            RECT outer{}, client{};
            GetWindowRect(hwnd, &outer);
            GetClientRect(hwnd, &client);
            const double scale = dpi_scale(hwnd);
            const LONG extra_w = (outer.right - outer.left) - (client.right - client.left);
            const LONG extra_h = (outer.bottom - outer.top) - (client.bottom - client.top);
            auto info = reinterpret_cast<MINMAXINFO *>(lparam);
            info->ptMinTrackSize.x = std::max<LONG>(info->ptMinTrackSize.x,
                                                    static_cast<LONG>(std::ceil(window->min_content.width * scale)) + extra_w);
            const double menu_bar = window_menu_bar_height(window);
            info->ptMinTrackSize.y = std::max<LONG>(
                info->ptMinTrackSize.y, static_cast<LONG>(std::ceil((window->min_content.height + menu_bar) * scale)) + extra_h);
            return result;
        }
        break;
    case WM_DPICHANGED: {
        const LRESULT result = DefSubclassProc(hwnd, message, wparam, lparam);
        const double scale = LOWORD(wparam) / 96.0;
        if (scale != window->last_scale)
        {
            window->last_scale = scale;
            if (window->callbacks.scale_changed) window->callbacks.scale_changed(window->callbacks.context, scale);
        }
        return result;
    }
    case WM_QUERYENDSESSION:
        // The system is asking the app to quit.
        if (app().callbacks.should_terminate && !app().callbacks.should_terminate(app().callbacks.context))
            return FALSE;
        break;
    case WM_ENDSESSION:
        if (wparam) application_terminate(true);
        break;
    case WM_NCDESTROY:
        RemoveWindowSubclass(hwnd, window_subclass, subclass_id);
        break;
    }
    return DefSubclassProc(hwnd, message, wparam, lparam);
}

void window_closed(Window *window)
{
    if (window->closed) return;
    // The press in the window is cancelled and its focus dropped first.
    input_window_lost(window, true);
    layers_window_lost(window, true);
    window->closed = true;
    // Windows this one owns close with it, first.
    auto owned = window->owned;
    for (auto child : owned) window_close(child);
    if (window->owner)
    {
        auto &list = window->owner->owned;
        list.erase(std::remove(list.begin(), list.end(), window), list.end());
        window->owner = nullptr;
    }
    if (window->callbacks.closed) window->callbacks.closed(window->callbacks.context);
    application_window_closed(window);
    // Drop the reference the open window held, once WinUI is done with it.
    post_to_ui([window] { window->release(); });
}

void install_events(Window *window)
{
    window->app_window.Closing([window](muw::AppWindow const &, muw::AppWindowClosingEventArgs const &args) {
        if (window->closed || window->closing) return;
        if (window->callbacks.should_close && !window->callbacks.should_close(window->callbacks.context))
            args.Cancel(true);
    });
    window->xaml.Closed([window](auto &&, mux::WindowEventArgs const &) { window_closed(window); });
    window->xaml.Activated([window](auto &&, mux::WindowActivatedEventArgs const &args) {
        const bool active = args.WindowActivationState() != mux::WindowActivationState::Deactivated;
        if (active == window->active) return;
        window->active = active;
        if (window->callbacks.activation_changed) window->callbacks.activation_changed(window->callbacks.context, active);
    });
    window->xaml.VisibilityChanged([window](auto &&, mux::WindowVisibilityChangedEventArgs const &args) {
        const bool visible = args.Visible();
        if (visible == window->visible) return;
        window->visible = visible;
        if (window->callbacks.occlusion_changed) window->callbacks.occlusion_changed(window->callbacks.context, visible);
    });
    window->app_window.Changed([window](muw::AppWindow const &, muw::AppWindowChangedEventArgs const &args) {
        if (window->closed) return;
        auto &callbacks = window->callbacks;
        if (args.DidSizeChange()) layers_window_resized(window);
        if (args.DidSizeChange() && callbacks.resized) callbacks.resized(callbacks.context, content_size(window));
        if (args.DidPositionChange() && callbacks.moved)
        {
            const WSURect frame = window_visible_frame(window);
            callbacks.moved(callbacks.context, {frame.x, frame.y});
        }
        if (args.DidPresenterChange() || args.DidSizeChange() || args.DidVisibilityChange())
        {
            auto overlapped = presenter(window);
            const bool minimized = overlapped && overlapped.State() == muw::OverlappedPresenterState::Minimized;
            if (minimized != window->minimized)
            {
                window->minimized = minimized;
                if (minimized) input_window_lost(window, false);
                if (minimized) layers_window_lost(window, false);
                if (callbacks.minimized_changed) callbacks.minimized_changed(callbacks.context, minimized);
            }
        }
    });
}

} // namespace

Window::~Window()
{
    input_window_destroyed(this);
    if (root)
    {
        root->window = nullptr;
        root->release();
        root = nullptr;
    }
}

double window_scale(Window const *window) noexcept
{
    return dpi_scale(window ? window->hwnd : nullptr);
}

WSURect window_visible_frame(Window const *window)
{
    RECT outer{};
    GetWindowRect(window->hwnd, &outer);
    const RECT insets = invisible_border(window);
    const double scale = dpi_scale(window->hwnd);
    return {(outer.left + insets.left) / scale, (outer.top + insets.top) / scale,
            (outer.right - outer.left - insets.left - insets.right) / scale,
            (outer.bottom - outer.top - insets.top - insets.bottom) / scale};
}

void window_close(Window *window)
{
    if (!window || window->closed || window->closing) return;
    // Keep the object alive through the close, whatever the callbacks do.
    Ref<Window> keep(window);
    window->closing = true;
    window->xaml.Close();
    // WinUI raises Closed during Close; make sure the bridge saw it.
    if (!window->closed) window_closed(window);
}

void windows_apply_theme(WSUTheme theme)
{
    for (auto window : app().windows)
    {
        if (window->closed) continue;
        window->theme = theme;
        if (window->root) window->root->host.RequestedTheme(element_theme(theme));
        menus_theme_changed(window);
        apply_title_bar_theme(window);
    }
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API WSUWindow wsu_window_create(uint32_t style, const WSUWindowCallbacks *callbacks)
{
    WSU_UI_THREAD();
    if (!app().launched)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_window_create: WinUI is not running; create windows from `launched` on");
        return nullptr;
    }
    return guarded(__func__, WSUWindow(nullptr), [&]() -> WSUWindow {
        auto window = new Window();
        if (callbacks) window->callbacks = *callbacks;
        window->xaml = mux::Window();
        check_hresult(window->xaml.as<IWindowNative>()->get_WindowHandle(&window->hwnd));
        window->app_window = window->xaml.AppWindow();
        window->last_scale = dpi_scale(window->hwnd);
        window->theme = app().theme;
        window->title = app().display_name;

        window->root = make_root_element();
        window->root->window = window;
        window->root->host.RequestedTheme(element_theme(app().theme));
        window->xaml.Content(window->root->host);

        apply_style(window, style);
        apply_title(window);
        apply_title_bar_theme(window);
        install_events(window);
        input_install(window);
        drop_install(window);
        SetWindowSubclass(window->hwnd, window_subclass, subclass_id, reinterpret_cast<DWORD_PTR>(window));

        // The open window holds a reference until it closes, so the shim may
        // release its handle while the window stays up.
        window->retain();
        app().windows.push_back(window);
        return to_handle<WSUWindow>(window);
    });
}

extern "C" WSU_API WSUElement wsu_window_root(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    return window && window->root ? to_handle<WSUElement>(window->root) : nullptr;
}

extern "C" WSU_API void wsu_window_set_title(WSUWindow handle, const char *title)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        window->title = widen(title);
        apply_title(window);
    });
}

extern "C" WSU_API void wsu_window_set_style(WSUWindow handle, uint32_t style)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] { apply_style(window, style); });
}

extern "C" WSU_API WSURect wsu_window_frame(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return {};
    return guarded(__func__, WSURect{}, [&] { return window_visible_frame(window); });
}

extern "C" WSU_API void wsu_window_set_frame(WSUWindow handle, WSURect frame)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        // The frame given is the visible one; the window's own rectangle
        // adds the invisible resize border around it.
        const double scale = dpi_scale(window->hwnd);
        const RECT insets = invisible_border(window);
        window->app_window.MoveAndResize(
            {static_cast<int32_t>(std::lround(frame.x * scale)) - insets.left,
             static_cast<int32_t>(std::lround(frame.y * scale)) - insets.top,
             static_cast<int32_t>(std::lround(frame.width * scale)) + insets.left + insets.right,
             static_cast<int32_t>(std::lround(frame.height * scale)) + insets.top + insets.bottom});
    });
}

extern "C" WSU_API double wsu_window_title_bar_height(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return 0;
    return guarded(__func__, 0.0, [&] {
        const uint32_t style = window->style;
        if (!(style & WSUWindowStyleTitled) || (style & (WSUWindowStyleBorderless | WSUWindowStyleFullSizeContent)))
            return 0.0;
        // From the top of the visible frame down to the content.
        RECT outer{};
        GetWindowRect(window->hwnd, &outer);
        POINT content{0, 0};
        ClientToScreen(window->hwnd, &content);
        const RECT insets = invisible_border(window);
        return std::max(0.0, (content.y - (outer.top + insets.top)) / dpi_scale(window->hwnd)) + window_menu_bar_height(window);
    });
}

extern "C" WSU_API WSUSize wsu_window_content_size(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return {};
    return guarded(__func__, WSUSize{}, [&] { return content_size(window); });
}

extern "C" WSU_API void wsu_window_set_content_size(WSUWindow handle, WSUSize size)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (!(size.width >= 0) || !(size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_window_set_content_size: the size must not be negative");
        return;
    }
    guarded_void(__func__, [&] {
        const double scale = dpi_scale(window->hwnd);
        window->app_window.ResizeClient({static_cast<int32_t>(std::lround(size.width * scale)),
                                         static_cast<int32_t>(std::lround((size.height + window_menu_bar_height(window)) * scale))});
    });
}

extern "C" WSU_API void wsu_window_set_min_content_size(WSUWindow handle, WSUSize size)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        window->min_content = size;
        // Grow the window now if it is below the new minimum.
        auto current = content_size(window);
        if (current.width < size.width || current.height < size.height)
        {
            const double scale = dpi_scale(window->hwnd);
            window->app_window.ResizeClient(
                {static_cast<int32_t>(std::lround(std::max(current.width, size.width) * scale)),
                 static_cast<int32_t>(std::lround((std::max(current.height, size.height) + window_menu_bar_height(window)) * scale))});
        }
    });
}

extern "C" WSU_API double wsu_window_scale(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    return window ? dpi_scale(window->hwnd) : 1.0;
}

extern "C" WSU_API void wsu_window_show(WSUWindow handle, bool activate)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        if (activate) window->xaml.Activate();
        else window->app_window.Show(false);
        input_window_shown(window);
    });
}

extern "C" WSU_API void wsu_window_hide(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        window->app_window.Hide();
        input_window_lost(window, false);
        layers_window_lost(window, false);
    });
}

extern "C" WSU_API void wsu_window_close(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    if (!window || window->closed) return;
    guarded_void(__func__, [&] { window_close(window); });
}

extern "C" WSU_API void wsu_window_minimize(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        if (auto overlapped = presenter(window)) overlapped.Minimize();
        else set_error(E_NOT_VALID_STATE, "wsu_window_minimize: the window cannot be minimised");
    });
}

extern "C" WSU_API void wsu_window_restore(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        if (auto overlapped = presenter(window)) overlapped.Restore();
        else set_error(E_NOT_VALID_STATE, "wsu_window_restore: the window cannot be restored");
    });
}

extern "C" WSU_API void wsu_window_toggle_maximize(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        auto overlapped = presenter(window);
        if (!overlapped)
        {
            set_error(E_NOT_VALID_STATE, "wsu_window_toggle_maximize: the window cannot be maximised");
            return;
        }
        if (overlapped.State() == muw::OverlappedPresenterState::Maximized) overlapped.Restore();
        else overlapped.Maximize();
    });
}

extern "C" WSU_API bool wsu_window_is_visible(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    if (!window || window->closed) return false;
    return guarded(__func__, false, [&] { return window->app_window.IsVisible(); });
}

extern "C" WSU_API bool wsu_window_is_active(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    if (!window || window->closed) return false;
    return window->active || GetForegroundWindow() == window->hwnd;
}

extern "C" WSU_API bool wsu_window_is_minimized(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    if (!window || window->closed) return false;
    return guarded(__func__, false, [&] {
        auto overlapped = presenter(window);
        return overlapped && overlapped.State() == muw::OverlappedPresenterState::Minimized;
    });
}

extern "C" WSU_API bool wsu_window_is_maximized(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    if (!window || window->closed) return false;
    return guarded(__func__, false, [&] {
        auto overlapped = presenter(window);
        return overlapped && overlapped.State() == muw::OverlappedPresenterState::Maximized;
    });
}

extern "C" WSU_API void wsu_window_set_owner(WSUWindow handle, WSUWindow owner_handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    Window *owner = nullptr;
    if (owner_handle)
    {
        owner = checked(owner_handle, __func__);
        if (!owner) return;
        if (owner == window)
        {
            set_error(E_INVALIDARG, "wsu_window_set_owner: a window cannot own itself");
            return;
        }
    }
    guarded_void(__func__, [&] {
        if (window->owner)
        {
            auto &list = window->owner->owned;
            list.erase(std::remove(list.begin(), list.end(), window), list.end());
        }
        window->owner = owner;
        if (owner) owner->owned.push_back(window);
        // An owned window stays above its owner and leaves the taskbar.
        SetWindowLongPtrW(window->hwnd, GWLP_HWNDPARENT, reinterpret_cast<LONG_PTR>(owner ? owner->hwnd : nullptr));
    });
}

extern "C" WSU_API void wsu_window_set_always_on_top(WSUWindow handle, bool on_top)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        if (auto overlapped = presenter(window)) overlapped.IsAlwaysOnTop(on_top);
        else set_error(E_NOT_VALID_STATE, "wsu_window_set_always_on_top: the window has no overlapped presenter");
    });
}

extern "C" WSU_API void wsu_window_set_opacity(WSUWindow handle, double opacity)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        const double clamped = std::clamp(opacity, 0.0, 1.0);
        LONG_PTR ex_style = GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE);
        if (clamped >= 1.0)
        {
            if (ex_style & WS_EX_LAYERED)
            {
                SetLayeredWindowAttributes(window->hwnd, 0, 255, LWA_ALPHA);
                SetWindowLongPtrW(window->hwnd, GWL_EXSTYLE, ex_style & ~WS_EX_LAYERED);
            }
            return;
        }
        if (!(ex_style & WS_EX_LAYERED)) SetWindowLongPtrW(window->hwnd, GWL_EXSTYLE, ex_style | WS_EX_LAYERED);
        if (!SetLayeredWindowAttributes(window->hwnd, 0, static_cast<BYTE>(std::lround(clamped * 255)), LWA_ALPHA))
            set_error(HRESULT_FROM_WIN32(GetLastError()), "wsu_window_set_opacity: SetLayeredWindowAttributes failed");
    });
}

extern "C" WSU_API void wsu_window_set_drag_region(WSUWindow handle, const WSURect *rects, int32_t count)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (count < 0 || (count > 0 && !rects))
    {
        set_error(E_INVALIDARG, "wsu_window_set_drag_region: invalid rectangles");
        return;
    }
    guarded_void(__func__, [&] {
        const double scale = dpi_scale(window->hwnd);
        const double top = window_menu_bar_height(window);
        std::vector<winrt::Windows::Graphics::RectInt32> pixels;
        for (int32_t i = 0; i < count; ++i)
        {
            auto &r = rects[i];
            pixels.push_back({static_cast<int32_t>(std::floor(r.x * scale)), static_cast<int32_t>(std::floor((r.y + top) * scale)),
                              static_cast<int32_t>(std::ceil(r.width * scale)),
                              static_cast<int32_t>(std::ceil(r.height * scale))});
        }
        auto source = mui::InputNonClientPointerSource::GetForWindowId(window->app_window.Id());
        source.SetRegionRects(mui::NonClientRegionKind::Caption, pixels);
    });
}

extern "C" WSU_API void wsu_window_set_document_edited(WSUWindow handle, bool edited)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    guarded_void(__func__, [&] {
        window->document_edited = edited;
        apply_title(window);
    });
}

extern "C" WSU_API void wsu_window_begin_drag(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    // The system's own move loop, as a caption drag starts it. Posted, so
    // that the pointer callback that asked for it returns first.
    ReleaseCapture();
    PostMessageW(window->hwnd, WM_SYSCOMMAND, SC_MOVE | HTCAPTION, 0);
}

extern "C" WSU_API void wsu_window_set_key_preview(WSUWindow handle,
                                                   bool (*preview)(void *context, const WSUKeyEvent *event, bool is_down),
                                                   void *context)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    window->key_preview = preview;
    window->key_preview_context = context;
}
