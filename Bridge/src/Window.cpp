// Window.cpp: top-level windows. Each is a WinUI `Window` whose content is
// the window's root element, with its `AppWindow` for placement and chrome
// and a Win32 subclass for the few messages WinUI does not surface.
//
// Geometry (A2). The frame is the window's visible bounds; the content area
// sits inside it by the content insets: the title bar, the menu bar and the
// top border above it, the border at the sides and the bottom. Each inset is
// measured, from the window's own rectangles, so a hidden window has them
// too (its invisible resize border is inferred, note 68). The minimum and
// maximum content sizes limit the user only: WM_GETMINMAXINFO applies them
// except while the bridge itself resizes the window.
//
// Activation (B5, B13, note 124). WM_ACTIVATE reports a window's activation,
// WM_ACTIVATEAPP the app's. The app becomes active before its window, and
// stops after it; a window's popovers close as it is deactivated; a click's
// activation marks the press that follows it.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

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

/// Whether a window of the theme shows dark: the theme, or the system's.
bool theme_is_dark(WSUTheme theme)
{
    if (theme == WSUThemeDark) return true;
    if (theme == WSUThemeLight) return false;
    return system_is_dark();
}

/// The window's chrome in its theme (B15). Windows draws an ordinary
/// window's title bar and caption buttons, the buttons as the window's style
/// has them (Maximize greyed out for a window that cannot be resized): the
/// bridge gives it the theme (DWMWA_USE_IMMERSIVE_DARK_MODE) and the colour
/// of the menu bar under it (DWMWA_CAPTION_COLOR, which systems before
/// Windows 11 refuse, keeping their own). A window whose content runs under
/// its title bar has caption buttons WinUI draws over the content, coloured
/// through AppWindowTitleBar. Colours given an ordinary title bar that way
/// would make WinUI draw its caption too, and WinUI's caption ignores
/// IsMaximizable. The colours are those Windows 11 gives a light or dark
/// title bar.
void apply_chrome_theme(Window *window)
{
    const WSUTheme theme = window->theme;
    const bool dark = theme_is_dark(theme);
    const BOOL immersive_dark = dark ? TRUE : FALSE;
    DwmSetWindowAttribute(window->hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &immersive_dark, sizeof immersive_dark);
    using Color = winrt::Windows::UI::Color;
    using Reference = wf::IReference<Color>;
    const Color background = chrome_background_color(theme);
    auto bar = window->app_window.TitleBar();
    if (!(window->style & WSUWindowStyleFullSizeContent))
    {
        const COLORREF caption = RGB(background.R, background.G, background.B);
        DwmSetWindowAttribute(window->hwnd, DWMWA_CAPTION_COLOR, &caption, sizeof caption);
        if (!window->title_bar_coloured) return;
        // The content ran under the title bar before: its colours go.
        window->title_bar_coloured = false;
        bar.PreferredTheme(muw::TitleBarTheme::UseDefaultAppMode);
        try
        {
            bar.BackgroundColor(nullptr);
            bar.InactiveBackgroundColor(nullptr);
            bar.ForegroundColor(nullptr);
            bar.InactiveForegroundColor(nullptr);
            bar.ButtonBackgroundColor(nullptr);
            bar.ButtonInactiveBackgroundColor(nullptr);
            bar.ButtonForegroundColor(nullptr);
            bar.ButtonInactiveForegroundColor(nullptr);
            bar.ButtonHoverBackgroundColor(nullptr);
            bar.ButtonHoverForegroundColor(nullptr);
            bar.ButtonPressedBackgroundColor(nullptr);
            bar.ButtonPressedForegroundColor(nullptr);
        }
        catch (...)
        {
            // Title bar colours are not supported on this system: none were given.
        }
        return;
    }
    // The caption WinUI draws over the content.
    const COLORREF system_caption = DWMWA_COLOR_DEFAULT;
    DwmSetWindowAttribute(window->hwnd, DWMWA_CAPTION_COLOR, &system_caption, sizeof system_caption);
    muw::TitleBarTheme title_theme = muw::TitleBarTheme::UseDefaultAppMode;
    if (theme == WSUThemeLight) title_theme = muw::TitleBarTheme::Light;
    if (theme == WSUThemeDark) title_theme = muw::TitleBarTheme::Dark;
    bar.PreferredTheme(title_theme);
    window->title_bar_coloured = true;
    auto grey = [](uint8_t level) { return Color{255, level, level, level}; };
    const Color text = dark ? grey(0xFF) : grey(0x00);
    const Color inactive_text = dark ? grey(0x8A) : grey(0x7A);
    const Color hover = dark ? grey(0x2D) : grey(0xE5);
    const Color pressed = dark ? grey(0x29) : grey(0xCC);
    try
    {
        bar.BackgroundColor(Reference(background));
        bar.InactiveBackgroundColor(Reference(background));
        bar.ForegroundColor(Reference(text));
        bar.InactiveForegroundColor(Reference(inactive_text));
        bar.ButtonBackgroundColor(Reference(background));
        bar.ButtonInactiveBackgroundColor(Reference(background));
        bar.ButtonForegroundColor(Reference(text));
        bar.ButtonInactiveForegroundColor(Reference(inactive_text));
        bar.ButtonHoverBackgroundColor(Reference(hover));
        bar.ButtonHoverForegroundColor(Reference(text));
        bar.ButtonPressedBackgroundColor(Reference(pressed));
        bar.ButtonPressedForegroundColor(Reference(text));
    }
    catch (...)
    {
        // Title bar colours are not supported on this system; the preferred
        // theme and the frame's colour still apply.
    }
}

/// Applies the window's theme, its own or the application's, to its chrome
/// and as the default theme of its content, menu bar, popovers and sheets.
/// (Alerts read it when they are shown.)
void apply_window_theme(Window *window)
{
    window->theme = window->own_theme == WSUThemeSystem ? app().theme : window->own_theme;
    if (window->root) window->root->host.RequestedTheme(element_theme(window->theme));
    menus_theme_changed(window);
    layers_theme_changed(window);
    apply_chrome_theme(window);
    // Material paints are resolved in the theme, which XAML does not do for
    // them (V10).
    materials_follow_themes();
}

/// Gives the window the style, with a new overlapped presenter, or with
/// `reused` (the one it had before full screen, whose state it keeps).
void apply_style(Window *window, uint32_t style, muw::OverlappedPresenter reused = nullptr)
{
    // A presenter activates the window it takes: not one that is not active.
    ActivationRefusal refusal(window);
    window->style = style;
    const bool borderless = style & WSUWindowStyleBorderless;
    const bool utility = style & WSUWindowStyleUtility;
    // The presenter is attached first: settings made before attaching do
    // not all reach the window.
    auto overlapped = reused;
    if (!overlapped)
        overlapped = utility ? muw::OverlappedPresenter::CreateForToolWindow() : muw::OverlappedPresenter::Create();
    window->app_window.SetPresenter(overlapped);
    // A new presenter keeps the window above others as the old one did.
    if (!reused && window->always_on_top) overlapped.IsAlwaysOnTop(true);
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
    // menu's Close, which also disables the caption button and Alt+F4. A window
    // that cannot be resized has the system menu's Maximize greyed out too,
    // and the command refused (window_subclass, WM_SYSCOMMAND). The caption
    // WinUI draws for a title bar given colours (apply_chrome_theme) ignores
    // IsMaximizable: its button stays enabled and maximizes through the presenter.
    if (HMENU menu = GetSystemMenu(window->hwnd, FALSE))
    {
        EnableMenuItem(menu, SC_CLOSE, MF_BYCOMMAND | ((style & WSUWindowStyleClosable) ? MF_ENABLED : MF_GRAYED));
        EnableMenuItem(menu, SC_MAXIMIZE, MF_BYCOMMAND | ((style & WSUWindowStyleResizable) ? MF_ENABLED : MF_GRAYED));
    }
    // A borderless window's corners, and what the window's transparency asks
    // of the extended style, which a new presenter may have reset.
    window_apply_transparency(window);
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

/// The insets a window had when last measured not minimized: a minimized
/// window's rectangles are the system's, not its own.
std::map<Window const *, WSUInsets> g_last_insets;

/// From the visible frame in to the content area, in points: the client
/// area's place in the visible frame, plus the menu bar, which sits at the
/// top of the client area.
WSUInsets content_insets(Window *window)
{
    if (IsIconic(window->hwnd))
    {
        auto found = g_last_insets.find(window);
        WSUInsets insets = found != g_last_insets.end() ? found->second : WSUInsets{};
        return insets;
    }
    const double scale = dpi_scale(window->hwnd);
    RECT outer{}, client{};
    GetWindowRect(window->hwnd, &outer);
    GetClientRect(window->hwnd, &client);
    const RECT border = invisible_border(window);
    const RECT visible{outer.left + border.left, outer.top + border.top, outer.right - border.right,
                       outer.bottom - border.bottom};
    POINT origin{0, 0};
    ClientToScreen(window->hwnd, &origin);
    WSUInsets insets{};
    insets.top = std::max(0.0, (origin.y - visible.top) / scale);
    insets.leading = std::max(0.0, (origin.x - visible.left) / scale);
    insets.trailing = std::max(0.0, (visible.right - (origin.x + client.right)) / scale);
    insets.bottom = std::max(0.0, (visible.bottom - (origin.y + client.bottom)) / scale);
    g_last_insets[window] = insets;
    insets.top += window_menu_bar_height(window);
    return insets;
}

/// WinUI's menu bar height (its MenuBarHeight resource), as the window's
/// menu bar has it (Menus.cpp).
double standard_menu_bar_height()
{
    double height = 40;
    try
    {
        auto value = mux::Application::Current().Resources().Lookup(box_value(L"MenuBarHeight"));
        height = unbox_value_or<double>(value, height);
    }
    catch (...)
    {
    }
    return height;
}

/// The bridge resizes or moves the window itself: the user's limits do not
/// apply, so WM_GETMINMAXINFO leaves them out while this lives.
struct SizingByCall
{
    Window *window;
    explicit SizingByCall(Window *w) : window(w) { ++window->sizing_by_call; }
    ~SizingByCall() { --window->sizing_by_call; }
    SizingByCall(SizingByCall const &) = delete;
    SizingByCall &operator=(SizingByCall const &) = delete;
};

// MARK: Activation the bridge never takes (see windows_guard_activation)

/// The windows whose activation is refused now (ActivationRefusal).
std::vector<HWND> g_refused;

bool class_is(HWND hwnd, const wchar_t *name, bool prefix = false)
{
    wchar_t text[96] = {};
    if (!hwnd || !GetClassNameW(hwnd, text, 96)) return false;
    return prefix ? std::wcsncmp(text, name, std::wcslen(name)) == 0 : std::wcscmp(text, name) == 0;
}

/// Whether setting Win32 focus in `target` (a window of this thread) would
/// activate a WinUI window that nothing asked to activate: a WinUI window
/// that is not the thread's active window, or, while none of the thread's
/// windows is active, one of WinUI's own pop-ups (a menu's, a tooltip's).
/// SetFocus activates the top-level window it sets focus in, and with it the
/// app takes the foreground whenever Windows lets it.
bool focus_would_activate(HWND target)
{
    HWND top = target ? GetAncestor(target, GA_ROOT) : nullptr;
    if (!top) return false;
    HWND active = GetActiveWindow();
    if (top == active) return false;
    if (class_is(top, L"WinUIDesktopWin32WindowClass")) return true;
    return !active && class_is(top, L"Microsoft.UI.", true);
}

/// Dialog boxes made while a DialogActivationRefusal lives, whose activation
/// is refused until it ends.
int g_refusing_dialogs = 0;
std::vector<HWND> g_refused_dialogs;

/// The UI thread's CBT hook (windows_guard_activation): it refuses focus
/// that would activate a window, and the activation of a window inside an
/// ActivationRefusal. Everything else goes on to the next hook.
LRESULT CALLBACK activation_guard(int code, WPARAM wparam, LPARAM lparam)
{
    HWND hwnd = reinterpret_cast<HWND>(wparam);
    if (code == HCBT_CREATEWND && hwnd && (background_mode() || g_refusing_dialogs > 0))
    {
        // The background mode: a dialog of the system's made on this thread
        // (a file dialog) cannot take the foreground (note 160). Nor can a
        // dialog box of the bridge's own inside a DialogActivationRefusal.
        auto create = reinterpret_cast<CBT_CREATEWNDW *>(lparam);
        if (create && create->lpcs && !(create->lpcs->style & WS_CHILD) && class_is(hwnd, L"#32770"))
        {
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, GetWindowLongPtrW(hwnd, GWL_EXSTYLE) | WS_EX_NOACTIVATE);
            if (g_refusing_dialogs > 0)
            {
                g_refused.push_back(hwnd);
                g_refused_dialogs.push_back(hwnd);
            }
        }
    }
    if (code == HCBT_ACTIVATE && std::find(g_refused.begin(), g_refused.end(), hwnd) != g_refused.end()) return 1;
    if (code == HCBT_SETFOCUS && focus_would_activate(hwnd)) return 1;
    // Focus set in a dialog box whose activation is refused would activate it.
    if (code == HCBT_SETFOCUS && hwnd && !g_refused_dialogs.empty())
        if (HWND top = GetAncestor(hwnd, GA_ROOT); top && top != GetActiveWindow() &&
            std::find(g_refused_dialogs.begin(), g_refused_dialogs.end(), top) != g_refused_dialogs.end())
            return 1;
    return CallNextHookEx(nullptr, code, wparam, lparam);
}

/// The window is entering or leaving full screen while this lives.
///
/// WinUI's presenters activate the window they take (their SetWindowPos
/// asks for it), which would take the foreground from whatever window the
/// user is in, and the overlapped presenter shows a hidden window as it
/// restores its state; neither is part of the change. So a window that is
/// not active already is not activated (ActivationRefusal: the presenter's
/// extended style gains WS_EX_NOACTIVATE as it sets it, not before, since
/// the presenter keeps the style it finds to give back later). A hidden
/// window is not shown (WM_WINDOWPOSCHANGING), and a minimized one is not
/// restored (WM_QUERYOPEN).
struct FullScreenChanging
{
    Window *window;
    ActivationRefusal refusal;
    explicit FullScreenChanging(Window *w) : window(w), refusal(w)
    {
        window->full_screen_changing = true;
        window->full_screen_changing_hidden = !IsWindowVisible(window->hwnd);
        window->full_screen_changing_iconic = IsIconic(window->hwnd) != FALSE;
    }
    ~FullScreenChanging()
    {
        window->full_screen_changing = false;
        window->full_screen_changing_hidden = false;
        window->full_screen_changing_iconic = false;
    }
    FullScreenChanging(FullScreenChanging const &) = delete;
    FullScreenChanging &operator=(FullScreenChanging const &) = delete;
};

/// Shown and not minimized, as the bridge reports it: minimized once
/// `minimized_changed` has said so, so that the two come in that order.
bool shown_now(Window *window)
{
    return IsWindowVisible(window->hwnd) && !window->minimized;
}

/// Reports `occlusion_changed` when the window became visible or stopped
/// being visible: shown or hidden (by a call, or by Windows, as an owned
/// window is with its owner), minimized or restored.
void update_occlusion(Window *window)
{
    if (window->closed || window->occlusion_deferred > 0) return;
    const bool visible = shown_now(window);
    if (visible == window->visible) return;
    window->visible = visible;
    if (window->callbacks.occlusion_changed) window->callbacks.occlusion_changed(window->callbacks.context, visible);
}

/// A call that shows, hides, minimizes or restores the window reports
/// `occlusion_changed` last, before it returns: after the activation, the
/// minimizing and the popovers its change reports.
struct OcclusionLast
{
    Ref<Window> window;
    explicit OcclusionLast(Window *w) : window(w) { ++window->occlusion_deferred; }
    ~OcclusionLast()
    {
        --window->occlusion_deferred;
        guarded_void("reporting occlusion", [&] { update_occlusion(window.get()); });
    }
    OcclusionLast(OcclusionLast const &) = delete;
    OcclusionLast &operator=(OcclusionLast const &) = delete;
};

/// Places the window's visible frame, in points: its own rectangle adds the
/// invisible resize border its style has around it. Applied as given (A2).
void set_visible_frame(Window *window, WSURect frame)
{
    const double scale = dpi_scale(window->hwnd);
    const RECT insets = invisible_border(window);
    SizingByCall sizing(window);
    ActivationRefusal refusal(window);
    window->app_window.MoveAndResize(
        {static_cast<int32_t>(std::lround(frame.x * scale)) - insets.left,
         static_cast<int32_t>(std::lround(frame.y * scale)) - insets.top,
         static_cast<int32_t>(std::lround(frame.width * scale)) + insets.left + insets.right,
         static_cast<int32_t>(std::lround(frame.height * scale)) + insets.top + insets.bottom});
}

/// The user's limits on the window's size (A2, B4): the minimum and maximum
/// content sizes as tracking sizes, and the maximum as the maximized size,
/// from the work area's top-left. While the bridge itself sizes the window
/// nothing limits it, not even the system's smallest window.
void apply_size_limits(Window *window, MINMAXINFO *info)
{
    // In full screen the window is its monitor's size, whatever the limits.
    if (window->sizing_by_call > 0 || window->full_screen)
    {
        info->ptMinTrackSize = {0, 0};
        return;
    }
    RECT outer{}, client{};
    GetWindowRect(window->hwnd, &outer);
    GetClientRect(window->hwnd, &client);
    const double scale = dpi_scale(window->hwnd);
    // What the window has around its content, the menu bar included.
    const LONG extra_w = (outer.right - outer.left) - (client.right - client.left);
    const LONG extra_h = (outer.bottom - outer.top) - (client.bottom - client.top) +
                         static_cast<LONG>(std::lround(window_menu_bar_height(window) * scale));
    auto const &min = window->min_content;
    if (min.width > 0)
        info->ptMinTrackSize.x = std::max<LONG>(info->ptMinTrackSize.x, static_cast<LONG>(std::ceil(min.width * scale)) + extra_w);
    if (min.height > 0)
        info->ptMinTrackSize.y = std::max<LONG>(info->ptMinTrackSize.y, static_cast<LONG>(std::ceil(min.height * scale)) + extra_h);
    auto const &max = window->max_content;
    bool limited = false;
    if (std::isfinite(max.width))
    {
        const LONG limit = std::max<LONG>(info->ptMinTrackSize.x, static_cast<LONG>(std::floor(max.width * scale)) + extra_w);
        info->ptMaxTrackSize.x = std::min<LONG>(info->ptMaxTrackSize.x, limit);
        if (limit < info->ptMaxSize.x)
        {
            info->ptMaxSize.x = limit;
            limited = true;
        }
    }
    if (std::isfinite(max.height))
    {
        const LONG limit = std::max<LONG>(info->ptMinTrackSize.y, static_cast<LONG>(std::floor(max.height * scale)) + extra_h);
        info->ptMaxTrackSize.y = std::min<LONG>(info->ptMaxTrackSize.y, limit);
        if (limit < info->ptMaxSize.y)
        {
            info->ptMaxSize.y = limit;
            limited = true;
        }
    }
    if (limited)
    {
        // A maximized window smaller than its monitor is placed at the work
        // area's top-left, its invisible border hanging outside it.
        MONITORINFO monitor{sizeof monitor};
        if (GetMonitorInfoW(MonitorFromWindow(window->hwnd, MONITOR_DEFAULTTONEAREST), &monitor))
        {
            const RECT border = invisible_border(window);
            info->ptMaxPosition = {monitor.rcWork.left - monitor.rcMonitor.left - border.left,
                                   monitor.rcWork.top - monitor.rcMonitor.top - border.top};
        }
    }
}

/// Whether `hwnd` is one of this process's windows.
bool own_window(HWND hwnd)
{
    DWORD process = 0;
    return hwnd && GetWindowThreadProcessId(hwnd, &process) && process == GetCurrentProcessId();
}

/// Whether the window is minimized now: its overlapped presenter's state,
/// or in full screen, where the presenter has no state, whether the system
/// minimized it (V3).
bool minimized_now(Window *window)
{
    if (window->full_screen) return IsIconic(window->hwnd) != FALSE;
    auto overlapped = presenter(window);
    return overlapped && overlapped.State() == muw::OverlappedPresenterState::Minimized;
}

void background_deactivation(Window *window);

/// Reports a change of the minimized state, from AppWindow's changes or, in
/// full screen, from WM_SIZE.
void update_minimized(Window *window)
{
    if (window->closed) return;
    const bool minimized = minimized_now(window);
    if (minimized == window->minimized) return;
    // A window minimized is deactivated first, as Windows deactivates one
    // it activated (the background mode's, which it did not).
    if (minimized) background_deactivation(window);
    window->minimized = minimized;
    if (minimized) input_window_lost(window, false);
    if (minimized) layers_window_lost(window, false);
    if (window->callbacks.minimized_changed) window->callbacks.minimized_changed(window->callbacks.context, minimized);
    // Then whether it can be seen.
    update_occlusion(window);
}

/// The window's activation changed. A window's activation and the app's
/// are reported in the order the header states: the app's becoming active
/// before the window's, the window's deactivation (after its popovers
/// closed) before the app's. `decide_app` lets a deactivation towards a
/// window of another process end the app's activation at once; otherwise
/// WM_ACTIVATEAPP does.
void window_activation(Window *window, bool active, bool decide_app = true)
{
    if (active == window->active) return;
    if (active)
    {
        // In the background mode a window the app reports active was never
        // activated, so Windows does not deactivate it: activation moving to
        // another window, asked for or the user's, takes it from it first,
        // as Windows would (note 160).
        if (background_mode())
            for (auto other : std::vector<Window *>(app().windows))
            {
                if (other == window || other->closed || !other->active) continue;
                other->activation_other = window->hwnd;
                window_activation(other, false, false);
            }
        // The click that activated the window marks its press (B5).
        window->click_activation_time = window->activation_by_click ? monotonic_seconds() : -1;
        window->active = true;
        // Popovers kept while a dialog of another window had activation
        // close now that activation went elsewhere (V8).
        window->popovers_kept_for_dialog = false;
        for (auto other : std::vector<Window *>(app().windows))
        {
            if (other == window || other->closed || !other->popovers_kept_for_dialog) continue;
            other->popovers_kept_for_dialog = false;
            layers_window_deactivated(other);
        }
        application_set_active(true);
        if (window->callbacks.activation_changed) window->callbacks.activation_changed(window->callbacks.context, true);
        // XAML's focus moved while the window was not active: it is moved
        // again, now that Win32 focus can follow.
        if (window->focus_sync_pending) input_window_shown(window);
        return;
    }
    window->click_activation_time = -1;
    window->activation_pretended = false;
    // A popover closes when its window is deactivated (note 124), but not
    // when activation moves to a dialog the bridge shows for the window: a
    // file dialog it owns, or the colour panel (V8).
    if (dialog_shown_for(window, window->activation_other)) window->popovers_kept_for_dialog = true;
    else layers_window_deactivated(window);
    window->active = false;
    if (window->callbacks.activation_changed) window->callbacks.activation_changed(window->callbacks.context, false);
    HWND next = window->activation_other;
    if (decide_app && next && !own_window(next)) application_set_active(false);
}

/// The background mode: no window of the app is reported active any more,
/// so the app is not either. (Windows never activated them, and sends no
/// WM_ACTIVATEAPP.)
void background_app_check()
{
    if (!background_mode()) return;
    for (auto w : app().windows)
        if (w->active && !w->closed) return;
    application_set_active(false);
}

/// The background mode: a window the app reports active, which Windows
/// never activated, is hidden or minimized. Activation leaves the app's
/// windows, as no other window of the app is taken to have it (note 160).
void background_deactivation(Window *window)
{
    if (!window->active || !window->activation_pretended) return;
    window->activation_other = nullptr;
    window_activation(window, false, false);
    background_app_check();
}

/// The message the taskbar sends a window once it has made its button.
UINT taskbar_button_created()
{
    static const UINT message = RegisterWindowMessageW(L"TaskbarButtonCreated");
    return message;
}

/// The bridge's part of a window message. `next` passes the message on to
/// WinUI and Windows and returns their answer; the testing export passes one
/// that does nothing, so that only the bridge's part runs.
template <typename Next> LRESULT window_message(Window *window, UINT message, WPARAM wparam, LPARAM lparam, Next &&next)
{
    switch (message)
    {
    case WM_MOUSEACTIVATE:
        // A window a click does not activate says so to the click, which
        // WinUI's input site passes up to it (Transparency.cpp).
        if (!window->activates_on_click) return MA_NOACTIVATE;
        break;
    case WM_ERASEBKGND:
        // A window that is not opaque: its redirection surface is transparent
        // black, which DWM composes with its alpha (Transparency.cpp).
        if (window_paints_clear(window))
        {
            RECT client{};
            GetClientRect(window->hwnd, &client);
            FillRect(reinterpret_cast<HDC>(wparam), &client, static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)));
            return 1;
        }
        break;
    case WM_NCCALCSIZE:
        // Borderless: the client area is the whole window, with no
        // non-client border left over from the presenter.
        if (wparam && (window->style & WSUWindowStyleBorderless)) return 0;
        break;
    case WM_GETMINMAXINFO: {
        const LRESULT result = next();
        apply_size_limits(window, reinterpret_cast<MINMAXINFO *>(lparam));
        return result;
    }
    case WM_STYLECHANGING:
        // What the bridge does to a window that is not active does not let
        // it take the foreground (ActivationRefusal): a presenter's extended
        // style gains WS_EX_NOACTIVATE until the change is made.
        if (window->refusing_activation > 0 && wparam == static_cast<WPARAM>(GWL_EXSTYLE))
            reinterpret_cast<STYLESTRUCT *>(lparam)->styleNew |= WS_EX_NOACTIVATE;
        break;
    case WM_WINDOWPOSCHANGING: {
        // Nor does a move, a resize or a change of state activate it; and
        // entering or leaving full screen does not show a hidden window
        // (FullScreenChanging).
        if (window->refusing_activation > 0) reinterpret_cast<WINDOWPOS *>(lparam)->flags |= SWP_NOACTIVATE;
        if (window->full_screen_changing && window->full_screen_changing_hidden)
            reinterpret_cast<WINDOWPOS *>(lparam)->flags &= ~SWP_SHOWWINDOW;
        // A size the bridge sets is applied as given: WinUI and Windows keep
        // a window at least as large as its caption needs, which a call may
        // go below (A2).
        if (window->sizing_by_call <= 0) break;
        auto position = reinterpret_cast<WINDOWPOS *>(lparam);
        const WINDOWPOS asked = *position;
        const LRESULT result = next();
        if (!(asked.flags & SWP_NOSIZE))
        {
            position->cx = asked.cx;
            position->cy = asked.cy;
        }
        return result;
    }
    case WM_QUERYOPEN:
        // A window the system minimized in full screen leaves it minimized:
        // the overlapped presenter coming back does not restore it (V4).
        if (window->full_screen_changing && window->full_screen_changing_iconic) return FALSE;
        break;
    case WM_SIZE:
        // In full screen the presenter reports no state: the system's
        // minimizing and restoring are seen here (V3).
        if (window->full_screen && !window->full_screen_changing && (wparam == SIZE_MINIMIZED || wparam == SIZE_RESTORED))
        {
            const LRESULT result = next();
            update_minimized(window);
            return result;
        }
        break;
    case WM_ENTERSIZEMOVE:
        // A move or a resize by the user's drag begins; it is a live resize
        // once it sizes the window (B4).
        window->in_size_move = true;
        window->live_resizing = false;
        break;
    case WM_SIZING:
        if (window->in_size_move && !window->live_resizing && !window->closed)
        {
            window->live_resizing = true;
            if (window->callbacks.live_resize_changed)
                window->callbacks.live_resize_changed(window->callbacks.context, true);
        }
        break;
    case WM_EXITSIZEMOVE: {
        const LRESULT result = next();
        const bool was_resizing = window->live_resizing;
        window->in_size_move = false;
        window->live_resizing = false;
        if (was_resizing && !window->closed && window->callbacks.live_resize_changed)
            window->callbacks.live_resize_changed(window->callbacks.context, false);
        return result;
    }
    case WM_ACTIVATE: {
        const bool active = LOWORD(wparam) != WA_INACTIVE;
        window->activation_by_click = LOWORD(wparam) == WA_CLICKACTIVE;
        window->activation_other = active ? nullptr : reinterpret_cast<HWND>(lparam);
        // Windows activated it: whatever the background mode pretended,
        // this activation is real (note 160).
        if (active) window->activation_pretended = false;
        const LRESULT result = next();
        if (!window->closed) window_activation(window, active);
        return result;
    }
    case WM_ACTIVATEAPP: {
        const LRESULT result = next();
        application_activation(wparam != 0);
        return result;
    }
    case WM_NCLBUTTONDOWN:
    case WM_NCRBUTTONDOWN:
    case WM_NCMBUTTONDOWN:
        // A click on the title bar or the border brings no press to mark.
        window->click_activation_time = -1;
        break;
    case WM_SYSCOMMAND:
        // In full screen the user cannot minimize, maximize, restore, move
        // or resize the window: from the taskbar, the keyboard, or a drag of
        // a drag region (wsu_window_begin_drag posts SC_MOVE). A window the
        // system minimized all the same (it has ways of its own, such as
        // showing the desktop) is reported so, and can be restored (V3).
        if (window->full_screen)
        {
            switch (wparam & 0xFFF0)
            {
            case SC_RESTORE:
                if (IsIconic(window->hwnd)) break;
                return 0;
            case SC_MINIMIZE:
            case SC_MAXIMIZE:
            case SC_MOVE:
            case SC_SIZE:
                return 0;
            default:
                break;
            }
        }
        // A window that cannot be resized cannot be maximized through the
        // system menu or the keyboard, as AppKit greys out its zoom button.
        // The app still can (wsu_window_toggle_maximize, through the presenter).
        if ((wparam & 0xFFF0) == SC_MAXIMIZE && !(window->style & WSUWindowStyleResizable)) return 0;
        break;
    case WM_DPICHANGED: {
        const LRESULT result = next();
        const double scale = LOWORD(wparam) / 96.0;
        if (scale != window->last_scale)
        {
            window->last_scale = scale;
            // The icon and the badge are drawn for the new size.
            application_icon_apply(window);
            application_badge_apply(window);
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
    default:
        // The taskbar made the window's button: the badge goes on it.
        if (message != 0 && message == taskbar_button_created())
        {
            const LRESULT result = next();
            application_badge_apply(window);
            return result;
        }
        break;
    }
    return next();
}

LRESULT CALLBACK window_subclass(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam, UINT_PTR, DWORD_PTR data)
{
    auto window = reinterpret_cast<Window *>(data);
    // Sent messages (size, activation, closing) bypass the message hook.
    loop_activity();
    if (message == WM_NCDESTROY) RemoveWindowSubclass(hwnd, window_subclass, subclass_id);
    return window_message(window, message, wparam, lparam,
                          [&] { return DefSubclassProc(hwnd, message, wparam, lparam); });
}

void window_closed(Window *window)
{
    if (window->closed) return;
    // The press in the window is cancelled and its focus dropped first.
    input_window_lost(window, true);
    layers_window_lost(window, true);
    // A closing window that is active is deactivated first, as it is in the
    // headless platform; where activation goes next decides the app's.
    if (window->active)
    {
        // For an activation the background mode pretended, no WM_ACTIVATEAPP
        // decides the app's.
        const bool pretended = window->activation_pretended;
        window->activation_other = nullptr;
        window_activation(window, false, false);
        if (pretended) background_app_check();
    }
    window->closed = true;
    // Full screen ends with the window, without a callback.
    window->full_screen = false;
    window->kept_presenter = nullptr;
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
    // Activation is reported from WM_ACTIVATE (window_message), which says
    // whether a click caused it and where it went. Whether the window can be
    // seen is the bridge's own reckoning (update_occlusion): WinUI's
    // VisibilityChanged does not come for AppWindow's Show and Hide.
    window->xaml.VisibilityChanged([window](auto &&, mux::WindowVisibilityChangedEventArgs const &) {
        update_occlusion(window);
    });
    window->app_window.Changed([window](muw::AppWindow const &, muw::AppWindowChangedEventArgs const &args) {
        if (window->closed) return;
        auto &callbacks = window->callbacks;
        if (args.DidSizeChange()) layers_window_resized(window);
        if (args.DidSizeChange())
        {
            // Only a change of the content area's size is reported: a menu
            // bar that grows the frame keeps it (A2).
            const WSUSize size = content_size(window);
            const bool changed = size.width != window->reported_size.width || size.height != window->reported_size.height;
            window->reported_size = size;
            if (changed && callbacks.resized) callbacks.resized(callbacks.context, size);
        }
        if (args.DidPositionChange() && callbacks.moved)
        {
            const WSURect frame = window_visible_frame(window);
            callbacks.moved(callbacks.context, {frame.x, frame.y});
        }
        if (args.DidPresenterChange() || args.DidSizeChange() || args.DidVisibilityChange()) update_minimized(window);
        // Shown or hidden by Windows (an owned window with its owner).
        if (args.DidVisibilityChange()) update_occlusion(window);
    });
}

/// Puts the window in full screen: WinUI's full-screen presenter, over the
/// monitor most of the window is on. The overlapped presenter (with its
/// state, maximized or not), the style and the visible frame are kept to
/// give back. The window is in full screen from the start, so that the moves
/// and resizes the presenter's change reports see it so (V2).
void enter_full_screen(Window *window)
{
    auto overlapped = presenter(window);
    window->kept_presenter = overlapped;
    window->kept_style = window->style;
    window->kept_maximized = overlapped && overlapped.State() == muw::OverlappedPresenterState::Maximized;
    window->kept_frame = window_visible_frame(window);
    window->full_screen = true;
    try
    {
        // The window takes its monitor's size whatever its limits, and is
        // not activated by it.
        SizingByCall sizing(window);
        FullScreenChanging changing(window);
        window->app_window.SetPresenter(muw::AppWindowPresenterKind::FullScreen);
        window_apply_transparency(window);
    }
    catch (...)
    {
        // A window whose presenter did not change is not in full screen.
        bool changed = false;
        try
        {
            changed = !window->closed && window->app_window.Presenter().Kind() == muw::AppWindowPresenterKind::FullScreen;
        }
        catch (...)
        {
        }
        if (!changed)
        {
            window->full_screen = false;
            window->kept_presenter = nullptr;
        }
        throw;
    }
    // (A window closed by a callback meanwhile has ended it already.)
    if (window->closed) window->kept_presenter = nullptr;
}

/// Keeps a minimized window minimized, inactive, and has restoring it give
/// it the visible frame `frame` (in points), maximized if `maximized`.
void restore_placement_minimized(Window *window, WSURect frame, bool maximized)
{
    const double scale = dpi_scale(window->hwnd);
    const RECT border = invisible_border(window);
    RECT outer{static_cast<LONG>(std::lround(frame.x * scale)) - border.left,
               static_cast<LONG>(std::lround(frame.y * scale)) - border.top,
               static_cast<LONG>(std::lround((frame.x + frame.width) * scale)) + border.right,
               static_cast<LONG>(std::lround((frame.y + frame.height) * scale)) + border.bottom};
    // A placement is in workspace coordinates, which start at the work area
    // of the monitor, but a tool window's, which are the screen's.
    if (!(GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW))
    {
        MONITORINFO monitor{sizeof monitor};
        if (GetMonitorInfoW(MonitorFromRect(&outer, MONITOR_DEFAULTTONEAREST), &monitor))
            OffsetRect(&outer, -(monitor.rcWork.left - monitor.rcMonitor.left), -(monitor.rcWork.top - monitor.rcMonitor.top));
    }
    WINDOWPLACEMENT placement{sizeof placement};
    if (!GetWindowPlacement(window->hwnd, &placement)) return;
    placement.flags = maximized ? WPF_RESTORETOMAXIMIZED : 0;
    placement.showCmd = SW_SHOWMINNOACTIVE;
    placement.rcNormalPosition = outer;
    SetWindowPlacement(window->hwnd, &placement);
}

/// Takes the window out of full screen: the overlapped presenter it had
/// comes back with the style (one set meanwhile included), and with it the
/// frame and maximized state it had. WinUI's presenter gives back the outer
/// rectangle; when a style set meanwhile changed the invisible border around
/// the visible frame, the visible frame is put back.
void leave_full_screen(Window *window)
{
    auto kept = window->kept_presenter;
    const WSURect frame = window->kept_frame;
    window->kept_presenter = nullptr;
    window->full_screen = false;
    // A style set meanwhile that changes the kind of presenter (a tool
    // window's or not) needs a new one; otherwise the kept one returns.
    const bool same_kind = kept && !((window->kept_style ^ window->style) & WSUWindowStyleUtility);
    SizingByCall sizing(window);
    FullScreenChanging changing(window);
    apply_style(window, window->style, same_kind ? kept : nullptr);
    apply_chrome_theme(window);
    if (window->full_screen_changing_iconic)
    {
        // Minimized by the system, it stays minimized (V4): restoring it
        // gives back the frame and the maximized state it had.
        restore_placement_minimized(window, frame, window->kept_maximized);
        return;
    }
    // The kept presenter comes back maximized if it was. A new one is
    // maximized here, unless the window is hidden (it would show it); its
    // activation is refused as the presenter's is.
    if (window->kept_maximized && !IsZoomed(window->hwnd) && IsWindowVisible(window->hwnd))
    {
        if (window->refusing_activation > 0)
            SetWindowLongPtrW(window->hwnd, GWL_EXSTYLE, GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE) | WS_EX_NOACTIVATE);
        if (auto overlapped = presenter(window)) overlapped.Maximize();
    }
    if (!IsZoomed(window->hwnd))
    {
        const WSURect now = window_visible_frame(window);
        const double scale = dpi_scale(window->hwnd);
        if (std::abs(now.x - frame.x) * scale >= 0.5 || std::abs(now.y - frame.y) * scale >= 0.5 ||
            std::abs(now.width - frame.width) * scale >= 0.5 || std::abs(now.height - frame.height) * scale >= 0.5)
            set_visible_frame(window, frame);
    }
}

} // namespace

bool window_is_active_now(HWND hwnd) noexcept
{
    return hwnd && (GetActiveWindow() == hwnd || GetForegroundWindow() == hwnd);
}

void windows_guard_activation()
{
    // On the UI thread, for the life of the process: every WinUI window is
    // the UI thread's, the bridge's own (the measuring host, an alert's
    // window, the colour panel) included.
    static HHOOK hook = SetWindowsHookExW(WH_CBT, activation_guard, nullptr, GetCurrentThreadId());
    (void)hook;
}

ActivationRefusal::ActivationRefusal(Window *w, bool foreground) : window(w)
{
    if (!window || window->closed || !window->hwnd || window->refusing_activation > 0 || window_is_active_now(window->hwnd))
        return;
    engaged = true;
    hwnd = window->hwnd;
    ++window->refusing_activation;
    g_refused.push_back(hwnd);
    // A shown window is kept from the foreground by its style too; a hidden
    // one is not given the style, which would cost it its taskbar button
    // when it shows.
    if (foreground && IsWindowVisible(hwnd))
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, GetWindowLongPtrW(hwnd, GWL_EXSTYLE) | WS_EX_NOACTIVATE);
}

ActivationRefusal::~ActivationRefusal()
{
    if (!engaged) return;
    // First, so that window_message lets the extended style go.
    --window->refusing_activation;
    if (auto found = std::find(g_refused.begin(), g_refused.end(), hwnd); found != g_refused.end()) g_refused.erase(found);
    if (!IsWindow(hwnd)) return;
    // A window a click does not activate keeps the style (Transparency.cpp).
    const LONG_PTR ex_style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
    if ((ex_style & WS_EX_NOACTIVATE) && window->activates_on_click)
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex_style & ~WS_EX_NOACTIVATE);
}

DialogActivationRefusal::DialogActivationRefusal() : first(g_refused_dialogs.size())
{
    ++g_refusing_dialogs;
}

DialogActivationRefusal::~DialogActivationRefusal()
{
    --g_refusing_dialogs;
    for (size_t i = first; i < g_refused_dialogs.size(); ++i)
        if (auto found = std::find(g_refused.begin(), g_refused.end(), g_refused_dialogs[i]); found != g_refused.end())
            g_refused.erase(found);
    g_refused_dialogs.resize(first);
}

winrt::Windows::UI::Color chrome_background_color(WSUTheme theme) noexcept
{
    const uint8_t level = theme_is_dark(theme) ? 0x20 : 0xF3;
    return winrt::Windows::UI::Color{255, level, level, level};
}

Window::~Window()
{
    g_last_insets.erase(this);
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

void windows_apply_theme(WSUTheme)
{
    // Each window shows the app's theme (app().theme, already set) unless it
    // has one of its own; a System theme, the window's or the app's, is
    // looked up again, since the system's may be what changed.
    for (auto window : std::vector<Window *>(app().windows))
    {
        if (window->closed) continue;
        guarded_void("applying a window's theme", [&] { apply_window_theme(window); });
    }
}

void application_activation(bool active)
{
    if (active)
    {
        application_set_active(true);
        return;
    }
    // No window of the app is active any more. One still marked active
    // hears it first, so that the app's change comes after the window's;
    // popovers kept while a dialog had activation close too (V8).
    for (auto window : std::vector<Window *>(app().windows))
    {
        if (window->closed) continue;
        if (window->popovers_kept_for_dialog)
        {
            window->popovers_kept_for_dialog = false;
            layers_window_deactivated(window);
        }
        if (!window->active) continue;
        window->activation_other = nullptr;
        window_activation(window, false, false);
    }
    application_set_active(false);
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
        window->own_theme = WSUThemeSystem;
        window->title = app().display_name;

        window->root = make_root_element();
        window->root->window = window;
        window->xaml.Content(window->root->host);

        // Before the style, whose frame change the subclass must see (a
        // borderless window's client area is all of it).
        SetWindowSubclass(window->hwnd, window_subclass, subclass_id, reinterpret_cast<DWORD_PTR>(window));
        apply_style(window, style);
        apply_title(window);
        apply_window_theme(window);
        install_events(window);
        input_install(window);
        drop_install(window);
        window->reported_size = content_size(window);
        // The application's icon, present and later (B13).
        application_icon_apply(window);

        // The open window holds a reference until it closes, so the shim may
        // release its handle while the window stays up.
        window->retain();
        app().windows.push_back(window);
        return to_handle<WSUWindow>(window);
    });
}

extern "C" WSU_API void wsu_window_set_callbacks(WSUWindow handle, const WSUWindowCallbacks *callbacks)
{
    WSU_UI_THREAD();
    // A closed window's callbacks can be replaced too.
    auto window = checked(handle, __func__, false);
    if (!window) return;
    // The bridge queues no window callback: each is called during the event
    // that causes it, from the window's callbacks as they are then. So none
    // of the old ones is called once this returns.
    window->callbacks = callbacks ? *callbacks : WSUWindowCallbacks{};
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
    // In full screen the style is kept, and applied when the window leaves.
    if (window->full_screen)
    {
        window->style = style;
        return;
    }
    guarded_void(__func__, [&] {
        apply_style(window, style);
        // Whether Windows or WinUI draws the caption follows the style.
        apply_chrome_theme(window);
    });
}

extern "C" WSU_API void wsu_window_set_theme(WSUWindow handle, WSUTheme theme)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (theme < WSUThemeSystem || theme > WSUThemeDark)
    {
        set_error(E_INVALIDARG, "wsu_window_set_theme: unknown theme %d", static_cast<int>(theme));
        return;
    }
    guarded_void(__func__, [&] {
        window->own_theme = theme;
        apply_window_theme(window);
    });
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
    // In full screen the window is not moved or resized.
    if (!window || window->full_screen) return;
    // The frame given is the visible one, applied as given (A2).
    guarded_void(__func__, [&] { set_visible_frame(window, frame); });
}

extern "C" WSU_API double wsu_window_title_bar_height(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return 0;
    // The title area: the content insets' top, menu bar included, whatever
    // the style (a full-size-content window's title bar is the content's).
    return guarded(__func__, 0.0, [&] { return content_insets(window).top; });
}

extern "C" WSU_API WSUInsets wsu_window_content_insets(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return {};
    return guarded(__func__, WSUInsets{}, [&] { return content_insets(window); });
}

extern "C" WSU_API WSUInsets wsu_window_style_content_insets(uint32_t style, bool has_menu_bar)
{
    WSU_UI_THREAD();
    if (!app().launched)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_window_style_content_insets: WinUI is not running; ask from `launched` on");
        return {};
    }
    return guarded(__func__, WSUInsets{}, [&] {
        // Measured on a hidden window of the style, made once per style and
        // scale and closed again, on the primary screen: the same
        // measurement as a window's own, so the two agree.
        constexpr uint32_t known = WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleMinimizable |
                                   WSUWindowStyleResizable | WSUWindowStyleFullSizeContent | WSUWindowStyleUtility |
                                   WSUWindowStyleBorderless;
        UINT dpi_x = 96, dpi_y = 96;
        GetDpiForMonitor(MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY), MDT_EFFECTIVE_DPI, &dpi_x, &dpi_y);
        static std::map<std::pair<uint32_t, UINT>, WSUInsets> measured;
        const auto key = std::make_pair(style & known, dpi_x);
        auto found = measured.find(key);
        if (found == measured.end())
        {
            Window probe;
            probe.xaml = mux::Window();
            check_hresult(probe.xaml.as<IWindowNative>()->get_WindowHandle(&probe.hwnd));
            probe.app_window = probe.xaml.AppWindow();
            MONITORINFO primary{sizeof primary};
            GetMonitorInfoW(MonitorFromPoint({0, 0}, MONITOR_DEFAULTTOPRIMARY), &primary);
            probe.app_window.Move({primary.rcWork.left, primary.rcWork.top});
            // With the bridge's handling of its frame (a borderless window's
            // client area is all of it), as a window of the style has.
            SetWindowSubclass(probe.hwnd, window_subclass, subclass_id, reinterpret_cast<DWORD_PTR>(&probe));
            apply_style(&probe, style & known);
            const WSUInsets insets = content_insets(&probe);
            RemoveWindowSubclass(probe.hwnd, window_subclass, subclass_id);
            g_last_insets.erase(&probe);
            probe.xaml.Close();
            found = measured.emplace(key, insets).first;
        }
        WSUInsets insets = found->second;
        if (has_menu_bar) insets.top += standard_menu_bar_height();
        return insets;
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
    // In full screen the window is not resized.
    if (window->full_screen) return;
    guarded_void(__func__, [&] {
        const double scale = dpi_scale(window->hwnd);
        // A size set by a call is applied as given, whatever the limits (A2).
        SizingByCall sizing(window);
        ActivationRefusal refusal(window);
        window->app_window.ResizeClient({static_cast<int32_t>(std::lround(size.width * scale)),
                                         static_cast<int32_t>(std::lround((size.height + window_menu_bar_height(window)) * scale))});
    });
}

extern "C" WSU_API void wsu_window_set_min_content_size(WSUWindow handle, WSUSize size)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (!(size.width >= 0) || !(size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_window_set_min_content_size: the size must not be negative");
        return;
    }
    // A limit on the user's resizing: setting it resizes nothing.
    window->min_content = size;
}

extern "C" WSU_API void wsu_window_set_max_content_size(WSUWindow handle, WSUSize size)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    if (!(size.width >= 0) || !(size.height >= 0))
    {
        set_error(E_INVALIDARG, "wsu_window_set_max_content_size: the size must not be negative or NaN");
        return;
    }
    // A limit on the user's resizing and maximizing (WM_GETMINMAXINFO):
    // setting it resizes nothing. Infinity is no limit.
    window->max_content = size;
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
    // Reported before this returns, after any activation.
    OcclusionLast occlusion(window);
    guarded_void(__func__, [&] {
        if (activate && background_mode())
        {
            // The background mode: shown, and restored if minimized, without
            // activation; reported active as if Windows had activated it,
            // taking that from the window that was (note 160).
            {
                ActivationRefusal refusal(window, true);
                if (IsIconic(window->hwnd))
                    if (auto overlapped = presenter(window)) overlapped.Restore(false);
                window->app_window.Show(false);
            }
            window->activation_by_click = false;
            window_activation(window, true);
            if (window->active) window->activation_pretended = true;
        }
        else if (activate)
        {
            // Asked for: not refused, even from a callback of a call that
            // refuses the window's activation.
            const int refusing = window->refusing_activation;
            auto found = std::find(g_refused.begin(), g_refused.end(), window->hwnd);
            const bool listed = found != g_refused.end();
            if (listed) g_refused.erase(found);
            window->refusing_activation = 0;
            try
            {
                window->xaml.Activate();
            }
            catch (...)
            {
                window->refusing_activation = refusing;
                if (listed) g_refused.push_back(window->hwnd);
                throw;
            }
            window->refusing_activation = refusing;
            if (listed) g_refused.push_back(window->hwnd);
        }
        else
        {
            // Only `activate` activates a window (and the user).
            ActivationRefusal refusal(window);
            window->app_window.Show(false);
        }
        input_window_shown(window);
    });
}

extern "C" WSU_API void wsu_window_hide(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    // Reported last, once the press, the tooltip and the popovers are gone.
    OcclusionLast occlusion(window);
    guarded_void(__func__, [&] {
        window->app_window.Hide();
        // Windows deactivates a window it hides; the background mode's
        // active window it never activated.
        background_deactivation(window);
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
    // In full screen the window is not minimized.
    if (!window || window->full_screen) return;
    OcclusionLast occlusion(window);
    guarded_void(__func__, [&] {
        auto overlapped = presenter(window);
        if (!overlapped)
        {
            set_error(E_NOT_VALID_STATE, "wsu_window_minimize: the window cannot be minimised");
            return;
        }
        // An active window gives activation to the next window, as Windows
        // minimizes one; one that is not active changes no one's.
        if (window_is_active_now(window->hwnd)) overlapped.Minimize();
        else overlapped.Minimize(false);
    });
}

extern "C" WSU_API void wsu_window_restore(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return;
    OcclusionLast occlusion(window);
    if (window->full_screen)
    {
        // In full screen only a window the system minimized is restored,
        // still in full screen (V3). The full-screen presenter has no
        // Restore, so the window's own placement brings it back.
        if (IsIconic(window->hwnd)) ShowWindow(window->hwnd, SW_SHOWNOACTIVATE);
        return;
    }
    guarded_void(__func__, [&] {
        // Restoring takes no activation: the shim activates the window when
        // it wants to (`wsu_window_show(window, true)`).
        ActivationRefusal refusal(window, true);
        if (auto overlapped = presenter(window)) overlapped.Restore(false);
        else set_error(E_NOT_VALID_STATE, "wsu_window_restore: the window cannot be restored");
    });
}

extern "C" WSU_API void wsu_window_toggle_maximize(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    // In full screen the window is neither maximized nor restored.
    if (!window || window->full_screen) return;
    guarded_void(__func__, [&] {
        auto overlapped = presenter(window);
        if (!overlapped)
        {
            set_error(E_NOT_VALID_STATE, "wsu_window_toggle_maximize: the window cannot be maximised");
            return;
        }
        // Neither takes activation (OverlappedPresenter.Maximize has no form
        // that does not ask for it: its ShowWindow is refused it).
        ActivationRefusal refusal(window, true);
        if (overlapped.State() == muw::OverlappedPresenterState::Maximized) overlapped.Restore(false);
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
    // In full screen, whether the system minimized it (V3).
    return guarded(__func__, false, [&] { return minimized_now(window); });
}

extern "C" WSU_API bool wsu_window_is_maximized(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    // In full screen a window that was maximized is not, until it leaves.
    if (!window || window->closed || window->full_screen) return false;
    return guarded(__func__, false, [&] {
        auto overlapped = presenter(window);
        return overlapped && overlapped.State() == muw::OverlappedPresenterState::Maximized;
    });
}

extern "C" WSU_API void wsu_window_request_attention(WSUWindow handle, WSUAttention attention)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window || window->closed) return;
    if (attention != WSUAttentionNone && attention != WSUAttentionInformational && attention != WSUAttentionCritical)
    {
        set_error(E_INVALIDARG, "wsu_window_request_attention: not a kind of attention");
        return;
    }
    guarded_void(__func__, [&] {
        // The foreground window has the user's attention; flashing it would
        // only draw its title bar as an inactive one's.
        if (attention != WSUAttentionNone && GetForegroundWindow() == window->hwnd) return;
        FLASHWINFO flash{sizeof(FLASHWINFO), window->hwnd, FLASHW_STOP, 0, 0};
        if (attention == WSUAttentionInformational)
        {
            flash.dwFlags = FLASHW_ALL;
            flash.uCount = 3;
        }
        else if (attention == WSUAttentionCritical)
        {
            // Windows stops it when the window comes to the foreground.
            flash.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
            flash.uCount = UINT_MAX;
        }
        FlashWindowEx(&flash);
    });
}

extern "C" WSU_API void wsu_window_set_full_screen(WSUWindow handle, bool full_screen)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window || full_screen == window->full_screen) return;
    if (full_screen)
    {
        const bool shown = guarded(__func__, false, [&] { return window->app_window.IsVisible(); });
        if (!shown || IsIconic(window->hwnd) || window->minimized)
        {
            set_error(E_NOT_VALID_STATE, "wsu_window_set_full_screen: a %s window cannot enter full screen",
                      shown ? "minimized" : "hidden");
            return;
        }
    }
    // Keep the window alive through the change, whatever the callbacks do.
    Ref<Window> keep(window);
    guarded_void(__func__, [&] {
        if (full_screen) enter_full_screen(window);
        else leave_full_screen(window);
    });
    // The new frame and insets hold now (the presenter's change is made by
    // the time SetPresenter returns), and the change is reported before this
    // returns. A window that failed to enter is not in full screen; one that
    // failed to come back whole has left it all the same. A window that
    // closed meanwhile is not reported.
    if (window->full_screen == full_screen && !window->closed && window->callbacks.full_screen_changed)
        window->callbacks.full_screen_changed(window->callbacks.context, full_screen);
}

extern "C" WSU_API bool wsu_window_is_full_screen(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__, false);
    // Set from the start of entering and cleared from the start of leaving
    // (V2); a closed window is not in full screen.
    return window && !window->closed && window->full_screen;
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
        ActivationRefusal refusal(window);
        window->always_on_top = on_top;
        // In full screen it goes to the overlapped presenter that comes back.
        auto overlapped = window->full_screen ? window->kept_presenter : presenter(window);
        if (overlapped) overlapped.IsAlwaysOnTop(on_top);
        else if (!window->full_screen)
            set_error(E_NOT_VALID_STATE, "wsu_window_set_always_on_top: the window has no overlapped presenter");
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
    // The background mode activates nothing: the system's move loop would,
    // and with no real button held it would wait for the user's keys
    // (note 160).
    const int primary = GetSystemMetrics(SM_SWAPBUTTON) ? VK_RBUTTON : VK_LBUTTON;
    if (background_mode() && !(GetAsyncKeyState(primary) & 0x8000)) return;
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

// MARK: Testing

/// Not part of the interface. Runs the bridge's own handling of a window
/// message, as if Windows had sent it to the window, without passing it on
/// to WinUI or Windows: so a test can play the user's activation of its own
/// window (WM_ACTIVATE, WM_ACTIVATEAPP), a resize by the border
/// (WM_ENTERSIZEMOVE, WM_SIZING, WM_EXITSIZEMOVE) or ask for the limits
/// (WM_GETMINMAXINFO, with a MINMAXINFO it filled as Windows would), without
/// touching the user's desktop: no window is activated or moved by it.
extern "C" __declspec(dllexport) intptr_t wsu_testing_window_message(WSUWindow handle, uint32_t message, uintptr_t wparam,
                                                                     intptr_t lparam)
{
    WSU_UI_THREAD();
    auto window = from_handle<Window>(handle, __func__);
    if (!window) return 0;
    return guarded(__func__, intptr_t(0), [&] {
        return static_cast<intptr_t>(window_message(window, message, wparam, lparam, [] { return LRESULT(0); }));
    });
}

/// Not part of the interface. The element XAML's focus is in, in the
/// window: what Win32 focus, and the keyboard with it, goes to when the
/// window is activated. NULL when it is the root with nothing focused, or
/// nowhere in the window. Reads only.
extern "C" __declspec(dllexport) WSUElement wsu_testing_xaml_focus(WSUWindow handle)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window) return nullptr;
    return guarded(__func__, WSUElement(nullptr), [&]() -> WSUElement {
        auto root = window->root ? window->root->host.XamlRoot() : nullptr;
        if (!root) return nullptr;
        auto focused = muxi::FocusManager::GetFocusedElement(root).try_as<mux::DependencyObject>();
        Element *element = focused ? element_for_xaml(focused) : nullptr;
        if (!element || element == window->root || element_window(element) != window) return nullptr;
        return to_handle<WSUElement>(element);
    });
}

/// Not part of the interface. The colours the window's title bar was given
/// through AppWindowTitleBar (which a test cannot read from outside): its
/// background and its caption buttons' glyphs. False when none were set, as
/// for an ordinary window, whose caption Windows draws (apply_chrome_theme).
extern "C" __declspec(dllexport) bool wsu_testing_title_bar(WSUWindow handle, WSUColor *background, WSUColor *buttons)
{
    WSU_UI_THREAD();
    auto window = checked(handle, __func__);
    if (!window || !background || !buttons) return false;
    return guarded(__func__, false, [&] {
        auto bar = window->app_window.TitleBar();
        auto back = bar.BackgroundColor();
        auto glyphs = bar.ButtonForegroundColor();
        if (!back || !glyphs) return false;
        auto convert = [](winrt::Windows::UI::Color c) {
            return WSUColor{c.R / 255.0f, c.G / 255.0f, c.B / 255.0f, c.A / 255.0f};
        };
        *background = convert(back.Value());
        *buttons = convert(glyphs.Value());
        return true;
    });
}
