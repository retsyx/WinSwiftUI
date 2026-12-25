// Core.cpp: handles, errors, threads, the application and its run loop, and
// system services.
#include "pch.h"
#include "Internal.h"

using namespace winrt;

namespace wsu {

// MARK: Errors

namespace {
thread_local std::string t_last_error;
}

void set_error(HRESULT code, const char *format, ...)
{
    char buffer[1024];
    va_list arguments;
    va_start(arguments, format);
    std::vsnprintf(buffer, sizeof buffer, format, arguments);
    va_end(arguments);
    char suffix[32];
    std::snprintf(suffix, sizeof suffix, " (0x%08X)", static_cast<unsigned>(code));
    t_last_error = std::string(buffer) + suffix;
}

void report_exception(const char *function) noexcept
{
    try
    {
        throw;
    }
    catch (hresult_error const &error)
    {
        set_error(error.code(), "%s: %s", function, narrow(error.message()).c_str());
    }
    catch (std::bad_alloc const &)
    {
        set_error(E_OUTOFMEMORY, "%s: out of memory", function);
    }
    catch (std::exception const &error)
    {
        set_error(E_FAIL, "%s: %s", function, error.what());
    }
    catch (...)
    {
        set_error(E_FAIL, "%s: unknown exception", function);
    }
}

void set_not_implemented(const char *function)
{
    set_error(E_NOTIMPL, "%s is not implemented yet", function);
}

// MARK: Threads

DWORD g_ui_thread = 0;

void ui_thread_violation(const char *function)
{
    std::fprintf(stderr, "WSUBridge: %s was called on thread %lu, but the UI thread is %lu\n", function,
                 GetCurrentThreadId(), g_ui_thread);
    std::fflush(stderr);
    __fastfail(FAST_FAIL_INVALID_ARG);
}

// MARK: Strings

std::wstring widen(const char *utf8, size_t length)
{
    if (!utf8 || length == 0) return {};
    const int count = MultiByteToWideChar(CP_UTF8, 0, utf8, static_cast<int>(length), nullptr, 0);
    std::wstring result(static_cast<size_t>(count), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8, static_cast<int>(length), result.data(), count);
    return result;
}

std::wstring widen(const char *utf8)
{
    return utf8 ? widen(utf8, std::strlen(utf8)) : std::wstring();
}

std::string narrow(std::wstring_view text)
{
    if (text.empty()) return {};
    const int count = WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0,
                                          nullptr, nullptr);
    std::string result(static_cast<size_t>(count), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), result.data(), count, nullptr,
                        nullptr);
    return result;
}

// MARK: Handles

const char *object_type_name(ObjectType type) noexcept
{
    switch (type)
    {
    case ObjectType::Window: return "window";
    case ObjectType::Element: return "element";
    case ObjectType::Path: return "path";
    case ObjectType::Font: return "font";
    case ObjectType::Image: return "image";
    case ObjectType::Menu: return "menu";
    case ObjectType::DragSession: return "drag session";
    case ObjectType::AlertSession: return "alert session";
    case ObjectType::WebView: return "web view";
    }
    return "object";
}

// MARK: Application

App &app()
{
    static App instance;
    return instance;
}

namespace {

struct PendingPost
{
    void (*function)(void *);
    void *context;
};

std::mutex g_post_mutex;
std::vector<PendingPost> g_pending_posts;
bool g_run_called = false;
bool g_will_terminate_sent = false;

struct EventWatch
{
    HANDLE event;
    void (*drain)(void *);
    void *context;
    HANDLE wait;
};
std::vector<EventWatch *> g_pending_watches;

void arm(EventWatch *watch);

void CALLBACK event_signalled(PVOID parameter, BOOLEAN)
{
    auto watch = static_cast<EventWatch *>(parameter);
    app().queue.TryEnqueue([watch] {
        UnregisterWait(watch->wait);
        // Clear the signal before draining: work queued from here on signals
        // again, and work queued earlier is picked up by this drain.
        ResetEvent(watch->event);
        watch->drain(watch->context);
        loop_activity();
        arm(watch);
    });
}

void arm(EventWatch *watch)
{
    if (!RegisterWaitForSingleObject(&watch->wait, watch->event, event_signalled, watch, INFINITE,
                                     WT_EXECUTEONLYONCE))
    {
        std::fprintf(stderr, "WSUBridge: cannot watch event %p (error %lu)\n", watch->event, GetLastError());
    }
}

winrt::Windows::UI::ViewManagement::UISettings g_ui_settings{nullptr};

std::atomic<bool> g_appearance_pending{false};

void notify_appearance_changed()
{
    // Several sources report one change; coalesce them into one callback.
    if (g_appearance_pending.exchange(true)) return;
    post_to_ui([] {
        g_appearance_pending = false;
        if (app().theme == WSUThemeSystem) windows_apply_theme(WSUThemeSystem);
        if (app().callbacks.appearance_changed) app().callbacks.appearance_changed(app().callbacks.context);
    });
}

// MARK: Single instance

/// Names the running instance when `single_instance_key` is set: its mutex
/// and the title of its notification window, which receives further
/// launches' files and URLs.
std::wstring g_instance_name;
constexpr ULONG_PTR open_urls_message = 0x57535555; // "WSUU"

void deliver_open_urls(std::vector<std::string> const &urls)
{
    if (urls.empty() || !app().callbacks.open_urls) return;
    std::vector<const char *> pointers;
    for (auto &url : urls) pointers.push_back(url.c_str());
    app().callbacks.open_urls(app().callbacks.context, pointers.data(), static_cast<int32_t>(pointers.size()));
}

/// Hands this launch's files and URLs to the first instance. False when it
/// could not be reached.
bool forward_to_first_instance(std::vector<std::string> const &urls)
{
    // The first instance may still be starting: wait a little for its window.
    HWND target = nullptr;
    for (int attempt = 0; attempt < 100 && !target; ++attempt)
    {
        target = FindWindowW(L"WSUBridgeNotifications", g_instance_name.c_str());
        if (!target) Sleep(50);
    }
    if (!target) return false;
    DWORD process = 0;
    GetWindowThreadProcessId(target, &process);
    AllowSetForegroundWindow(process);
    std::string payload;
    for (auto &url : urls) payload.append(url).push_back('\0');
    COPYDATASTRUCT data{open_urls_message, static_cast<DWORD>(payload.size()), payload.data()};
    DWORD_PTR result = 0;
    return SendMessageTimeoutW(target, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG, 10000,
                               &result) != 0;
}

// MARK: Notifications

LRESULT CALLBACK notification_window_proc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
    switch (message)
    {
    case WM_COPYDATA: {
        // A further launch of this app, when it is single-instance.
        auto data = reinterpret_cast<const COPYDATASTRUCT *>(lparam);
        if (!data || data->dwData != open_urls_message || g_instance_name.empty()) break;
        std::vector<std::string> urls;
        auto bytes = static_cast<const char *>(data->lpData);
        size_t start = 0;
        for (size_t i = 0; i < data->cbData; ++i)
        {
            if (bytes[i] != '\0') continue;
            if (i > start) urls.emplace_back(bytes + start, i - start);
            start = i + 1;
        }
        post_to_ui([urls] {
            // A launch with nothing to open is the user starting the app again.
            if (urls.empty())
            {
                if (app().callbacks.reopen) app().callbacks.reopen(app().callbacks.context);
            }
            else
            {
                deliver_open_urls(urls);
            }
        });
        return TRUE;
    }
    case WM_SETTINGCHANGE: {
        auto area = reinterpret_cast<const wchar_t *>(lparam);
        if ((area && std::wcscmp(area, L"ImmersiveColorSet") == 0) || wparam == SPI_SETHIGHCONTRAST ||
            wparam == SPI_SETCLIENTAREAANIMATION)
            notify_appearance_changed();
        break;
    }
    case WM_SYSCOLORCHANGE:
    case WM_THEMECHANGED:
        notify_appearance_changed();
        break;
    case WM_ACTIVATEAPP:
        // Every top-level window of the app hears this, this one whether or
        // not a window of the app is open (B13).
        application_activation(wparam != 0);
        break;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

void watch_appearance()
{
    // A hidden top-level window receives the system's setting broadcasts
    // whether or not the app has windows open: theme, high contrast and
    // animation changes all arrive as WM_SETTINGCHANGE.
    WNDCLASSW window_class{};
    window_class.lpfnWndProc = notification_window_proc;
    window_class.hInstance = GetModuleHandleW(nullptr);
    window_class.lpszClassName = L"WSUBridgeNotifications";
    RegisterClassW(&window_class);
    CreateWindowExW(WS_EX_TOOLWINDOW, window_class.lpszClassName, g_instance_name.c_str(), WS_POPUP, 0, 0, 0, 0, nullptr, nullptr,
                    window_class.hInstance, nullptr);
    // The accent colour changes without a broadcast.
    try
    {
        g_ui_settings = winrt::Windows::UI::ViewManagement::UISettings();
        g_ui_settings.ColorValuesChanged([](auto &&, auto &&) { notify_appearance_changed(); });
    }
    catch (...)
    {
        report_exception("UISettings.ColorValuesChanged");
    }
}

/// Files and URLs named on the command line, as URLs.
///
/// As AppKit reads a command line: an argument that begins with a hyphen
/// names a default of the argument domain (`-key value`), and the argument
/// after it is that default's value. Neither is something to open, even when
/// the value is the path of a file that exists or is a URL.
std::vector<std::string> launch_urls()
{
    std::vector<std::string> urls;
    int count = 0;
    LPWSTR *arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!arguments) return urls;
    bool is_value = false;
    for (int i = 1; i < count; ++i)
    {
        std::wstring argument = arguments[i];
        if (is_value)
        {
            is_value = false;
            continue;
        }
        if (!argument.empty() && argument[0] == L'-')
        {
            is_value = true;
            continue;
        }
        if (argument.find(L"://") != std::wstring::npos)
        {
            urls.push_back(narrow(argument));
            continue;
        }
        if (argument.empty()) continue;
        wchar_t full[MAX_PATH * 4];
        if (!GetFullPathNameW(argument.c_str(), static_cast<DWORD>(std::size(full)), full, nullptr)) continue;
        if (GetFileAttributesW(full) == INVALID_FILE_ATTRIBUTES) continue;
        wchar_t url[MAX_PATH * 6];
        DWORD length = static_cast<DWORD>(std::size(url));
        if (SUCCEEDED(UrlCreateFromPathW(full, url, &length, 0))) urls.push_back(narrow(url));
    }
    LocalFree(arguments);
    return urls;
}

// MARK: Before waiting

/// `will_wait`: WinUI owns the loop, so the bridge watches it. Activity that
/// reaches the shim's world (a message for one of the bridge's windows, work
/// posted with wsu_post, a watched event drained) arms one low-priority
/// task, which the dispatcher runs only once nothing more urgent is pending:
/// that is the moment the loop is about to wait. The dispatcher's own
/// messages do not arm it, so running the task does not re-arm it and an
/// idle loop stays idle.
bool g_will_wait_armed = false;

void arm_will_wait()
{
    if (g_will_wait_armed || !app().callbacks.will_wait || !app().queue) return;
    g_will_wait_armed = true;
    app().queue.TryEnqueue(mud::DispatcherQueuePriority::Low, [] {
        g_will_wait_armed = false;
        if (app().callbacks.will_wait) app().callbacks.will_wait(app().callbacks.context);
    });
}

bool is_bridge_window(HWND hwnd)
{
    if (!hwnd) return false;
    for (auto window : app().windows)
        if (window->hwnd == hwnd || IsChild(window->hwnd, hwnd)) return true;
    return false;
}

LRESULT CALLBACK message_taken(int code, WPARAM removal, LPARAM message)
{
    if (code >= 0 && removal == PM_REMOVE && is_bridge_window(reinterpret_cast<MSG *>(message)->hwnd)) arm_will_wait();
    return CallNextHookEx(nullptr, code, removal, message);
}

void install_will_wait()
{
    if (!app().callbacks.will_wait) return;
    SetWindowsHookExW(WH_GETMESSAGE, message_taken, nullptr, GetCurrentThreadId());
    arm_will_wait();
}

struct BridgeApp : mux::ApplicationT<BridgeApp, mux::Markup::IXamlMetadataProvider>
{
    BridgeApp()
    {
        mux::XamlTypeInfo::XamlControlsXamlMetaDataProvider::Initialize();
        // The application theme can only be set before launch; later changes
        // go to each window's content instead.
        if (app().theme == WSUThemeLight) RequestedTheme(mux::ApplicationTheme::Light);
        if (app().theme == WSUThemeDark) RequestedTheme(mux::ApplicationTheme::Dark);
    }

    void OnLaunched(mux::LaunchActivatedEventArgs const &)
    {
        UnhandledException([](auto &&, mux::UnhandledExceptionEventArgs const &args) {
            std::fprintf(stderr, "WSUBridge: unhandled XAML exception 0x%08X: %s\n",
                         static_cast<unsigned>(args.Exception()), narrow(args.Message()).c_str());
            std::fflush(stderr);
        });
        Resources().MergedDictionaries().Append(muxc::XamlControlsResources());
        // The bridge decides when the app ends: macOS apps may run without windows.
        DispatcherShutdownMode(mux::DispatcherShutdownMode::OnExplicitShutdown);
        // No window the bridge makes, the measuring host's first, takes
        // activation that was not asked for (Window.cpp).
        windows_guard_activation();
        // The shim measures controls from `launched` on, before it has any
        // window, in a tree WinUI makes live a moment after it is made: the
        // app starts once it is. Until then posts wait, as before launch.
        control_measuring_host_prepare([] { start(); });
    }

    static void start()
    {
        std::vector<PendingPost> posts;
        {
            std::lock_guard lock(g_post_mutex);
            app().queue = mud::DispatcherQueue::GetForCurrentThread();
            posts.swap(g_pending_posts);
        }
        for (auto watch : g_pending_watches) arm(watch);
        g_pending_watches.clear();
        try
        {
            watch_appearance();
        }
        catch (...)
        {
            report_exception("watch_appearance");
        }
        app().launched = true;

        // First, so that the app can open them before it says it has launched,
        // as AppKit does.
        deliver_open_urls(launch_urls());
        if (app().callbacks.launched) app().callbacks.launched(app().callbacks.context);

        // Posts made before launch run after the launch callback, in order.
        for (auto &post : posts)
            app().queue.TryEnqueue([post] {
                post.function(post.context);
                loop_activity();
            });
        install_will_wait();
    }

    mux::Markup::IXamlType GetXamlType(winrt::Windows::UI::Xaml::Interop::TypeName const &type)
    {
        return provider.GetXamlType(type);
    }
    mux::Markup::IXamlType GetXamlType(hstring const &fullName) { return provider.GetXamlType(fullName); }
    com_array<mux::Markup::XmlnsDefinition> GetXmlnsDefinitions() { return provider.GetXmlnsDefinitions(); }

    mux::XamlTypeInfo::XamlControlsXamlMetaDataProvider provider;
};

void send_will_terminate()
{
    if (g_will_terminate_sent) return;
    g_will_terminate_sent = true;
    // Before the app's callback, which may end the process.
    promise_folders_remove_all();
    web_views_end_all();
    if (app().callbacks.will_terminate) app().callbacks.will_terminate(app().callbacks.context);
}

} // namespace

void loop_activity()
{
    arm_will_wait();
}

void post_to_ui(std::function<void()> function)
{
    std::lock_guard lock(g_post_mutex);
    if (app().queue)
    {
        app().queue.TryEnqueue([function = std::move(function)] {
            function();
            loop_activity();
        });
    }
    else
    {
        auto heap = new std::function<void()>(std::move(function));
        g_pending_posts.push_back({[](void *context) {
                                       auto f = static_cast<std::function<void()> *>(context);
                                       (*f)();
                                       delete f;
                                   },
                                   heap});
    }
}

double monotonic_seconds() noexcept
{
    static const double frequency = [] {
        LARGE_INTEGER value;
        QueryPerformanceFrequency(&value);
        return static_cast<double>(value.QuadPart);
    }();
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now);
    return static_cast<double>(now.QuadPart) / frequency;
}

/// The modifiers `wsu_testing_modifiers` holds, or -1 for the keyboard's own.
static int64_t g_testing_modifiers = -1;

uint32_t modifiers_now() noexcept
{
    if (g_testing_modifiers >= 0) return static_cast<uint32_t>(g_testing_modifiers);
    uint32_t result = 0;
    if (GetKeyState(VK_SHIFT) < 0) result |= WSUModifierShift;
    if (GetKeyState(VK_CONTROL) < 0) result |= WSUModifierControl;
    if (GetKeyState(VK_MENU) < 0) result |= WSUModifierAlt;
    if (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0) result |= WSUModifierWindows;
    if (GetKeyState(VK_CAPITAL) & 1) result |= WSUModifierCapsLock;
    return result;
}

void keyboard_state_now(BYTE state[256]) noexcept
{
    GetKeyboardState(state);
    if (g_testing_modifiers < 0) return;
    const auto modifiers = static_cast<uint32_t>(g_testing_modifiers);
    auto put = [&](std::initializer_list<int> keys, bool down) {
        for (int key : keys) state[key] = down ? 0x80 : 0;
    };
    put({VK_SHIFT, VK_LSHIFT}, (modifiers & WSUModifierShift) != 0);
    put({VK_CONTROL, VK_LCONTROL}, (modifiers & WSUModifierControl) != 0);
    put({VK_MENU, VK_LMENU}, (modifiers & WSUModifierAlt) != 0);
    put({VK_LWIN}, (modifiers & WSUModifierWindows) != 0);
    put({VK_RSHIFT, VK_RCONTROL, VK_RMENU, VK_RWIN}, false);
    state[VK_CAPITAL] = (modifiers & WSUModifierCapsLock) ? 1 : 0;
}

mux::ElementTheme element_theme(WSUTheme theme) noexcept
{
    switch (theme)
    {
    case WSUThemeLight: return mux::ElementTheme::Light;
    case WSUThemeDark: return mux::ElementTheme::Dark;
    default: return mux::ElementTheme::Default;
    }
}

bool system_is_dark()
{
    winrt::Windows::UI::ViewManagement::UISettings settings;
    auto background = settings.GetColorValue(winrt::Windows::UI::ViewManagement::UIColorType::Background);
    return static_cast<int>(background.R) + background.G + background.B < 384;
}

bool background_mode() noexcept
{
    static const bool on = [] {
        wchar_t value[8] = {};
        const DWORD length = GetEnvironmentVariableW(L"WSU_BACKGROUND", value, 8);
        return length == 1 && value[0] == L'1';
    }();
    return on;
}

void application_set_active(bool active)
{
    if (app().active == active) return;
    app().active = active;
    if (app().callbacks.active_changed) app().callbacks.active_changed(app().callbacks.context, active);
}

// MARK: Icon and badge

namespace {

/// The app's icon drawn at each size asked for, in pixels; and the
/// executable's own, which windows show while the app has set none, as a
/// Mac app's windows and Dock tile show its bundle's icon. WinUI gives a
/// window no icon of its own.
std::map<int, HICON> g_icons;
HICON g_executable_icons[2] = {nullptr, nullptr};
bool g_executable_icons_read = false;

/// An icon of `size` pixels square showing `pixels` (BGRA8 premultiplied,
/// `size` square).
HICON make_icon(std::vector<uint8_t> pixels, int size)
{
    // An icon's colour bitmap holds straight alpha.
    for (size_t i = 0; i + 3 < pixels.size(); i += 4)
    {
        const uint8_t alpha = pixels[i + 3];
        if (alpha == 0 || alpha == 255) continue;
        for (int c = 0; c < 3; ++c) pixels[i + c] = static_cast<uint8_t>(std::min(255, pixels[i + c] * 255 / alpha));
    }
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof info.bmiHeader;
    info.bmiHeader.biWidth = size;
    info.bmiHeader.biHeight = -size;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void *bits = nullptr;
    HBITMAP color = CreateDIBSection(nullptr, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!color) return nullptr;
    std::memcpy(bits, pixels.data(), std::min(pixels.size(), static_cast<size_t>(size) * size * 4));
    std::vector<uint8_t> zeros(static_cast<size_t>((size + 15) / 16 * 2) * size, 0);
    HBITMAP mask = CreateBitmap(size, size, 1, 1, zeros.data());
    ICONINFO icon_info{TRUE, 0, 0, mask, color};
    HICON icon = CreateIconIndirect(&icon_info);
    DeleteObject(color);
    DeleteObject(mask);
    return icon;
}

/// The app's icon at `size` pixels: the image scaled to fit the square,
/// keeping its proportions, and centred in it.
HICON app_icon_of_size(Image &image, int size)
{
    if (auto found = g_icons.find(size); found != g_icons.end()) return found->second;
    const double fit = std::min(static_cast<double>(size) / std::max(1, image.width),
                                static_cast<double>(size) / std::max(1, image.height));
    const int width = std::clamp(static_cast<int>(std::lround(image.width * fit)), 1, size);
    const int height = std::clamp(static_cast<int>(std::lround(image.height * fit)), 1, size);
    std::vector<uint8_t> scaled = image_pixels_at(image, width, height);
    std::vector<uint8_t> square(static_cast<size_t>(size) * size * 4, 0);
    const int left = (size - width) / 2, top = (size - height) / 2;
    for (int y = 0; y < height; ++y)
        std::memcpy(square.data() + (static_cast<size_t>(top + y) * size + left) * 4,
                    scaled.data() + static_cast<size_t>(y) * width * 4, static_cast<size_t>(width) * 4);
    HICON icon = make_icon(std::move(square), size);
    g_icons[size] = icon;
    return icon;
}

void forget_app_icons()
{
    for (auto const &entry : g_icons)
        if (entry.second) DestroyIcon(entry.second);
    g_icons.clear();
}

// MARK: The badge

/// The taskbar's interface for overlay icons; NULL where there is none.
ITaskbarList3 *taskbar_list()
{
    static winrt::com_ptr<ITaskbarList3> list = [] {
        winrt::com_ptr<ITaskbarList3> made;
        if (SUCCEEDED(CoCreateInstance(CLSID_TaskbarList, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(made.put()))) &&
            FAILED(made->HrInit()))
            made = nullptr;
        return made;
    }();
    return list.get();
}

/// The badge: a red disc holding the label in white, `size` pixels square,
/// as BGRA8 premultiplied. The label is drawn as large as fits, down to
/// half the disc's height; what still does not fit is cut off at the end.
/// `shown` is what was drawn.
std::vector<uint8_t> draw_badge(std::wstring const &label, int size, std::wstring &shown)
{
    std::vector<uint8_t> pixels(static_cast<size_t>(size) * size * 4, 0);
    com_ptr<IWICBitmap> bitmap;
    check_hresult(wic_factory()->CreateBitmap(size, size, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnLoad, bitmap.put()));
    com_ptr<ID2D1RenderTarget> target;
    const auto properties = D2D1::RenderTargetProperties(
        D2D1_RENDER_TARGET_TYPE_SOFTWARE, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
    check_hresult(d2d_factory()->CreateWicBitmapRenderTarget(bitmap.get(), properties, target.put()));
    const float extent = static_cast<float>(size);
    // The text fits inside the disc's middle: most of its width.
    const float room = extent * 0.86f;
    shown = label;
    float font = extent * 0.66f;
    const float smallest = extent * 0.5f;
    com_ptr<IDWriteTextLayout> layout;
    for (;;)
    {
        com_ptr<IDWriteTextFormat> format;
        check_hresult(dwrite_factory()->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_BOLD,
                                                         DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, font,
                                                         L"", format.put()));
        format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        layout = nullptr;
        check_hresult(dwrite_factory()->CreateTextLayout(shown.c_str(), static_cast<UINT32>(shown.size()), format.get(),
                                                         extent, extent, layout.put()));
        DWRITE_TEXT_METRICS metrics{};
        layout->GetMetrics(&metrics);
        if (metrics.widthIncludingTrailingWhitespace <= room) break;
        if (font > smallest)
        {
            font = std::max(smallest, font * 0.9f);
            continue;
        }
        // Too long even small: cut a character off the end, never half of a
        // surrogate pair, and keep at least one.
        size_t cut = shown.size() - 1;
        if (cut > 0 && IS_LOW_SURROGATE(shown[cut]) && IS_HIGH_SURROGATE(shown[cut - 1])) --cut;
        if (cut == 0) break;
        shown.resize(cut);
    }
    target->BeginDraw();
    target->Clear(D2D1::ColorF(0, 0, 0, 0));
    com_ptr<ID2D1SolidColorBrush> red, white;
    check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(0xC4 / 255.0f, 0x2B / 255.0f, 0x1C / 255.0f), red.put()));
    check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1), white.put()));
    target->FillEllipse(D2D1::Ellipse(D2D1::Point2F(extent / 2, extent / 2), extent / 2, extent / 2), red.get());
    target->PushAxisAlignedClip(D2D1::RectF(0, 0, extent, extent), D2D1_ANTIALIAS_MODE_ALIASED);
    target->DrawTextLayout(D2D1::Point2F(0, 0), layout.get(), white.get(), D2D1_DRAW_TEXT_OPTIONS_CLIP);
    target->PopAxisAlignedClip();
    check_hresult(target->EndDraw());
    check_hresult(bitmap->CopyPixels(nullptr, size * 4, static_cast<UINT>(pixels.size()), pixels.data()));
    return pixels;
}

} // namespace

void application_icon_apply(Window *window)
{
    if (!window || window->closed) return;
    guarded_void("showing the application's icon", [&] {
        const UINT dpi = GetDpiForWindow(window->hwnd);
        // (`small` is a macro of the Windows headers.)
        const int big_size = GetSystemMetricsForDpi(SM_CXICON, dpi);
        const int small_size = GetSystemMetricsForDpi(SM_CXSMICON, dpi);
        HICON big_icon = nullptr, small_icon = nullptr;
        if (auto image = static_cast<Image *>(app().icon.get()))
        {
            big_icon = app_icon_of_size(*image, big_size);
            small_icon = app_icon_of_size(*image, small_size);
        }
        else
        {
            // Back to the executable's own icon, as Windows would show it.
            if (!g_executable_icons_read)
            {
                g_executable_icons_read = true;
                wchar_t path[MAX_PATH * 4];
                if (GetModuleFileNameW(nullptr, path, static_cast<DWORD>(std::size(path))))
                    ExtractIconExW(path, 0, &g_executable_icons[0], &g_executable_icons[1], 1);
            }
            big_icon = g_executable_icons[0];
            small_icon = g_executable_icons[1];
        }
        // AppWindow's own icon, which the taskbar shows; the title bar's
        // small one is given its own size, not scaled down from the big one.
        if (big_icon) window->app_window.SetIcon(winrt::Microsoft::UI::GetIconIdFromIcon(big_icon));
        SendMessageW(window->hwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(big_icon));
        SendMessageW(window->hwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(small_icon ? small_icon : big_icon));
    });
}

void application_badge_apply(Window *window)
{
    // A utility window has no taskbar button.
    if (!window || window->closed || (window->style & WSUWindowStyleUtility)) return;
    ITaskbarList3 *taskbar = taskbar_list();
    if (!taskbar) return;
    guarded_void("showing the application's badge", [&] {
        if (app().badge.empty())
        {
            taskbar->SetOverlayIcon(window->hwnd, nullptr, nullptr);
            return;
        }
        const int size = GetSystemMetricsForDpi(SM_CXSMICON, GetDpiForWindow(window->hwnd));
        std::wstring shown;
        HICON icon = make_icon(draw_badge(app().badge, size, shown), size);
        // The taskbar keeps a copy. A window with no button yet fails here,
        // and is given the badge when its button is made.
        taskbar->SetOverlayIcon(window->hwnd, icon, app().badge.c_str());
        if (icon) DestroyIcon(icon);
    });
}

void application_window_closed(Window *window)
{
    auto &windows = app().windows;
    windows.erase(std::remove(windows.begin(), windows.end(), window), windows.end());
    if (windows.empty() && !app().keeps_running_without_windows && !app().terminating)
        application_terminate(false);
}

void application_terminate(bool force)
{
    if (app().terminating) return;
    if (!force && app().callbacks.should_terminate && !app().callbacks.should_terminate(app().callbacks.context))
        return;
    app().terminating = true;
    send_will_terminate();
    // Close what is still open, then end the loop; wsu_application_run exits
    // the process once Application::Start returns.
    auto windows = app().windows;
    for (auto window : windows) window_close(window);
    if (auto current = mux::Application::Current()) current.Exit();
}

} // namespace wsu

using namespace wsu;

namespace {

/// Windows and elements belong to the UI thread; paths, fonts and images
/// may be retained and released anywhere.
void ui_thread_objects_only([[maybe_unused]] Object *object, [[maybe_unused]] const char *function)
{
#ifdef WSU_DEBUG
    if ((object->type == ObjectType::Window || object->type == ObjectType::Element) && g_ui_thread &&
        GetCurrentThreadId() != g_ui_thread)
        ui_thread_violation(function);
#endif
}

} // namespace

// MARK: Basic types

extern "C" WSU_API void wsu_release(void *handle)
{
    if (!handle) return;
    auto object = static_cast<Object *>(handle);
    if (object->magic != Object::live_magic)
    {
        set_error(E_INVALIDARG, "wsu_release: the handle is not live");
        return;
    }
    ui_thread_objects_only(object, "wsu_release");
    object->release();
}

extern "C" WSU_API void wsu_retain(void *handle)
{
    if (!handle) return;
    auto object = static_cast<Object *>(handle);
    if (object->magic != Object::live_magic)
    {
        set_error(E_INVALIDARG, "wsu_retain: the handle is not live");
        return;
    }
    ui_thread_objects_only(object, "wsu_retain");
    object->retain();
}

extern "C" WSU_API const char *wsu_last_error_message(void)
{
    return t_last_error.c_str();
}

extern "C" WSU_API int32_t wsu_bridge_version(void)
{
    return WSU_BRIDGE_VERSION;
}

// MARK: Application and run loop

// The folder holding a module's file, with its final separator.
static std::wstring module_folder(HMODULE module)
{
    std::wstring path(32768, L'\0');
    const DWORD length = GetModuleFileNameW(module, path.data(), static_cast<DWORD>(path.size()));
    if (length == 0 || length >= path.size()) return {};
    path.resize(length);
    return path.substr(0, path.find_last_of(L"\\/") + 1);
}

static const char *const runtime_download_hint =
    "Install the Windows App Runtime 1.7 for x64 from Microsoft "
    "(https://learn.microsoft.com/windows/apps/windows-app-sdk/downloads), or package the app with "
    "Scripts\\package-app.ps1, which carries the runtime with it";

// Makes the Windows App Runtime, and with it WinUI 3, available to this
// process. Two ways, decided by what is beside the executable:
//
// - The app carries the runtime (the Windows App SDK's self-contained
//   deployment, as Scripts\package-app.ps1 lays it out): the runtime's files
//   are beside the executable and its classes are declared in the
//   executable's manifest, so Windows activates them without any
//   registration. Microsoft.WindowsAppRuntime.dll is loaded from there, as
//   the SDK's own self-contained start-up code does, and nothing installed is
//   used.
// - Otherwise the installed runtime is found through the SDK's bootstrapper,
//   Microsoft.WindowsAppRuntime.Bootstrap.dll, beside the bridge. The bridge
//   does not import it, so a packaged app need not carry it.
static HRESULT start_windows_app_runtime()
{
    const std::wstring app_folder = module_folder(nullptr);
    const std::wstring carried = app_folder + L"Microsoft.WindowsAppRuntime.dll";
    if (!app_folder.empty() && GetFileAttributesW(carried.c_str()) != INVALID_FILE_ATTRIBUTES)
    {
        if (LoadLibraryExW(carried.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH)) return S_OK;
        const HRESULT result = HRESULT_FROM_WIN32(GetLastError());
        set_error(result, "wsu_application_run: the Windows App Runtime the app carries (%s) could not be loaded "
                          "(0x%08X); the app's folder is incomplete. Package it again with Scripts\\package-app.ps1",
                  narrow(carried).c_str(), static_cast<unsigned>(result));
        return result;
    }

    HMODULE bridge = nullptr;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                       reinterpret_cast<LPCWSTR>(&start_windows_app_runtime), &bridge);
    const std::wstring bootstrapper_path = module_folder(bridge) + L"Microsoft.WindowsAppRuntime.Bootstrap.dll";
    HMODULE bootstrapper = LoadLibraryExW(bootstrapper_path.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (!bootstrapper)
    {
        const HRESULT result = HRESULT_FROM_WIN32(GetLastError());
        set_error(result, "wsu_application_run: the Windows App Runtime is neither carried by the app (no "
                          "Microsoft.WindowsAppRuntime.dll beside the executable) nor reachable through its "
                          "bootstrapper (%s could not be loaded). %s.",
                  narrow(bootstrapper_path).c_str(), runtime_download_hint);
        return result;
    }
    const auto initialize = reinterpret_cast<decltype(&MddBootstrapInitialize2)>(
        GetProcAddress(bootstrapper, "MddBootstrapInitialize2"));
    if (!initialize)
    {
        set_error(E_NOINTERFACE, "wsu_application_run: %s has no MddBootstrapInitialize2",
                  narrow(bootstrapper_path).c_str());
        return E_NOINTERFACE;
    }
    // Windows App SDK 1.7, any servicing release that is installed.
    const HRESULT result = initialize(0x00010007, L"", PACKAGE_VERSION{}, MddBootstrapInitializeOptions_None);
    if (FAILED(result))
    {
        set_error(result, "wsu_application_run: the Windows App Runtime 1.7 (x64) is not installed on this machine "
                          "(0x%08X). %s.",
                  static_cast<unsigned>(result), runtime_download_hint);
    }
    return result;
}

extern "C" WSU_API WSUStatus wsu_application_run(const WSUApplicationOptions *options,
                                                 const WSUApplicationCallbacks *callbacks)
{
    if (g_run_called)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_application_run: called more than once");
        return E_ILLEGAL_METHOD_CALL;
    }
    g_run_called = true;
    g_ui_thread = GetCurrentThreadId();
    if (callbacks) app().callbacks = *callbacks;
    if (options)
    {
        app().theme = options->theme;
        app().display_name = widen(options->display_name);
        app().keeps_running_without_windows = options->keeps_running_without_windows;
        if (options->single_instance_key && *options->single_instance_key)
        {
            // One instance per key: a further launch hands its files and URLs
            // to the first instance and exits, before starting WinUI.
            std::wstring key = widen(options->single_instance_key);
            std::replace(key.begin(), key.end(), L'\\', L'/');
            g_instance_name = L"WSUBridge.SingleInstance." + key;
            static HANDLE mutex = CreateMutexW(nullptr, FALSE, (L"Local\\" + g_instance_name).c_str());
            if (mutex && GetLastError() == ERROR_ALREADY_EXISTS && forward_to_first_instance(launch_urls()))
            {
                std::fflush(stdout);
                std::fflush(stderr);
                ExitProcess(0);
            }
        }
    }

    const HRESULT runtime = start_windows_app_runtime();
    if (FAILED(runtime)) return runtime;
    try
    {
        init_apartment(apartment_type::single_threaded);
    }
    catch (hresult_error const &error)
    {
        set_error(error.code(), "wsu_application_run: the calling thread cannot become a single-threaded apartment: %s",
                  narrow(error.message()).c_str());
        return error.code();
    }
    try
    {
        mux::Application::Start([](auto &&) { make<BridgeApp>(); });
    }
    catch (...)
    {
        report_exception("wsu_application_run");
        std::fprintf(stderr, "WSUBridge: %s\n", t_last_error.c_str());
    }
    send_will_terminate();
    std::fflush(stdout);
    std::fflush(stderr);
    ExitProcess(0);
}

extern "C" WSU_API void wsu_application_terminate(bool force)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] { application_terminate(force); });
}

extern "C" WSU_API void wsu_application_set_theme(WSUTheme theme)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        if (theme < WSUThemeSystem || theme > WSUThemeDark)
        {
            set_error(E_INVALIDARG, "wsu_application_set_theme: unknown theme %d", static_cast<int>(theme));
            return;
        }
        app().theme = theme;
        windows_apply_theme(theme);
    });
}

extern "C" WSU_API void wsu_application_set_icon(WSUImage handle)
{
    WSU_UI_THREAD();
    Image *image = nullptr;
    if (handle && !(image = from_handle<Image>(handle, __func__))) return;
    if (image && (image->width <= 0 || image->height <= 0))
    {
        set_error(E_INVALIDARG, "wsu_application_set_icon: the image is empty");
        return;
    }
    guarded_void(__func__, [&] {
        forget_app_icons();
        app().icon = Ref<Object>(image);
        for (auto window : app().windows) application_icon_apply(window);
    });
}

extern "C" WSU_API void wsu_application_set_badge(const char *label)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        app().badge = widen(label);
        for (auto window : app().windows) application_badge_apply(window);
    });
}

extern "C" WSU_API void wsu_post(void (*function)(void *context), void *context)
{
    if (!function)
    {
        set_error(E_INVALIDARG, "wsu_post: the function is NULL");
        return;
    }
    guarded_void(__func__, [&] {
        std::lock_guard lock(g_post_mutex);
        if (app().queue)
        {
            if (!app().queue.TryEnqueue([function, context] {
                    function(context);
                    loop_activity();
                }))
                set_error(E_FAIL, "wsu_post: the UI thread's queue is shut down");
        }
        else
        {
            g_pending_posts.push_back({function, context});
        }
    });
}

extern "C" WSU_API void wsu_watch_event(void *event, void (*drain)(void *context), void *context)
{
    WSU_UI_THREAD();
    if (!event || !drain)
    {
        set_error(E_INVALIDARG, "wsu_watch_event: the event and the drain function must not be NULL");
        return;
    }
    guarded_void(__func__, [&] {
        auto watch = new EventWatch{static_cast<HANDLE>(event), drain, context, nullptr};
        if (app().queue) arm(watch);
        else g_pending_watches.push_back(watch);
    });
}

// MARK: System services

extern "C" WSU_API void wsu_system_appearance(WSUSystemAppearance *out)
{
    WSU_UI_THREAD();
    if (!out)
    {
        set_error(E_INVALIDARG, "wsu_system_appearance: out is NULL");
        return;
    }
    *out = {};
    guarded_void(__func__, [&] {
        HIGHCONTRASTW contrast{sizeof contrast};
        if (SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof contrast, &contrast, 0))
            out->is_high_contrast = (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
        BOOL animations = TRUE;
        if (SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animations, 0)) out->reduces_motion = !animations;
        winrt::Windows::UI::ViewManagement::UISettings settings;
        auto background = settings.GetColorValue(winrt::Windows::UI::ViewManagement::UIColorType::Background);
        out->is_dark = static_cast<int>(background.R) + background.G + background.B < 384;
        auto accent = settings.GetColorValue(winrt::Windows::UI::ViewManagement::UIColorType::Accent);
        out->accent = {accent.R / 255.0f, accent.G / 255.0f, accent.B / 255.0f, accent.A / 255.0f};
    });
}

namespace {

struct MonitorEntry
{
    HMONITOR monitor;
    MONITORINFO info;
    double scale;
};

std::vector<MonitorEntry> monitors()
{
    std::vector<MonitorEntry> result;
    EnumDisplayMonitors(
        nullptr, nullptr,
        [](HMONITOR monitor, HDC, LPRECT, LPARAM data) -> BOOL {
            MonitorEntry entry{monitor, {}, 1.0};
            entry.info.cbSize = sizeof entry.info;
            GetMonitorInfoW(monitor, &entry.info);
            UINT dpiX = 96, dpiY = 96;
            if (SUCCEEDED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpiX, &dpiY))) entry.scale = dpiX / 96.0;
            reinterpret_cast<std::vector<MonitorEntry> *>(data)->push_back(entry);
            return TRUE;
        },
        reinterpret_cast<LPARAM>(&result));
    // The primary screen first, as NSScreen.screens orders them.
    std::stable_sort(result.begin(), result.end(), [](MonitorEntry const &a, MonitorEntry const &b) {
        return (a.info.dwFlags & MONITORINFOF_PRIMARY) > (b.info.dwFlags & MONITORINFOF_PRIMARY);
    });
    return result;
}

WSURect points_rect(RECT const &r, double scale)
{
    return {r.left / scale, r.top / scale, (r.right - r.left) / scale, (r.bottom - r.top) / scale};
}

} // namespace

extern "C" WSU_API int32_t wsu_screen_count(void)
{
    WSU_UI_THREAD();
    return guarded(__func__, 0, [] { return static_cast<int32_t>(monitors().size()); });
}

extern "C" WSU_API WSUStatus wsu_screen_info(int32_t index, WSUScreenInfo *out)
{
    WSU_UI_THREAD();
    if (!out)
    {
        set_error(E_INVALIDARG, "wsu_screen_info: out is NULL");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto list = monitors();
        if (index < 0 || index >= static_cast<int32_t>(list.size()))
        {
            set_error(E_BOUNDS, "wsu_screen_info: index %d is out of range; there are %d screens", index,
                      static_cast<int>(list.size()));
            return E_BOUNDS;
        }
        auto &entry = list[static_cast<size_t>(index)];
        out->frame = points_rect(entry.info.rcMonitor, entry.scale);
        out->work_area = points_rect(entry.info.rcWork, entry.scale);
        out->scale = entry.scale;
        out->is_primary = (entry.info.dwFlags & MONITORINFOF_PRIMARY) != 0;
        return 0;
    });
}

extern "C" WSU_API uint32_t wsu_current_modifiers(void)
{
    WSU_UI_THREAD();
    return modifiers_now();
}

extern "C" WSU_API uint32_t wsu_current_pointer_buttons(void)
{
    WSU_UI_THREAD();
    const bool swapped = GetSystemMetrics(SM_SWAPBUTTON) != 0;
    uint32_t result = 0;
    const bool left = GetAsyncKeyState(VK_LBUTTON) < 0;
    const bool right = GetAsyncKeyState(VK_RBUTTON) < 0;
    if (swapped ? right : left) result |= WSUPointerButtonPrimary;
    if (swapped ? left : right) result |= WSUPointerButtonSecondary;
    if (GetAsyncKeyState(VK_MBUTTON) < 0) result |= WSUPointerButtonMiddle;
    return result;
}

extern "C" WSU_API WSUPoint wsu_pointer_location(void)
{
    WSU_UI_THREAD();
    POINT point{};
    if (!GetCursorPos(&point))
    {
        set_error(HRESULT_FROM_WIN32(GetLastError()), "wsu_pointer_location: GetCursorPos failed");
        return {0, 0};
    }
    double scale = 1;
    UINT dpiX = 96, dpiY = 96;
    if (SUCCEEDED(GetDpiForMonitor(MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST), MDT_EFFECTIVE_DPI, &dpiX, &dpiY)))
        scale = dpiX / 96.0;
    return {point.x / scale, point.y / scale};
}

extern "C" WSU_API void wsu_beep(void)
{
    WSU_UI_THREAD();
    MessageBeep(MB_OK);
}

extern "C" WSU_API WSUStatus wsu_open_url(const char *url)
{
    WSU_UI_THREAD();
    if (!url || !*url)
    {
        set_error(E_INVALIDARG, "wsu_open_url: the URL is empty");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        std::wstring target = widen(url);
        if (target.rfind(L"file:", 0) == 0)
        {
            wchar_t path[MAX_PATH * 4];
            DWORD length = static_cast<DWORD>(std::size(path));
            if (SUCCEEDED(PathCreateFromUrlW(target.c_str(), path, &length, 0))) target = path;
        }
        auto result = reinterpret_cast<INT_PTR>(ShellExecuteW(nullptr, L"open", target.c_str(), nullptr, nullptr,
                                                              SW_SHOWNORMAL));
        if (result <= 32)
        {
            const HRESULT code = HRESULT_FROM_WIN32(GetLastError());
            set_error(code, "wsu_open_url: Windows could not open %s", url);
            return code;
        }
        return 0;
    });
}

// MARK: Testing

/// Not part of the interface. Holds the modifier keys a test names down, for
/// the bridge's own reading of them and nowhere else: `modifiers_now` (the
/// modifiers of the events the bridge makes, `wsu_current_modifiers`) and
/// the keyboard state the characters of a key are worked out with
/// (`keyboard_state_now`). The keyboard, the system's key state and other
/// processes are not touched. `modifiers` is a set of WSUModifiers; -1 goes
/// back to reading the keyboard.
extern "C" __declspec(dllexport) void wsu_testing_modifiers(int32_t modifiers)
{
    WSU_UI_THREAD();
    g_testing_modifiers = modifiers < 0 ? -1 : static_cast<int64_t>(static_cast<uint32_t>(modifiers));
}

/// Not part of the interface. Draws the taskbar badge for `label` at `size`
/// pixels, as `wsu_application_set_badge` gives it to the taskbar (which
/// cannot be read back), and writes the part of the label it shows into
/// `shown` (UTF-8, NUL-terminated, cut to `capacity`). The image is the
/// caller's to release.
extern "C" __declspec(dllexport) WSUImage wsu_testing_badge(const char *label, int32_t size, char *shown, int32_t capacity)
{
    WSU_UI_THREAD();
    if (size <= 0 || size > 256)
    {
        set_error(E_INVALIDARG, "wsu_testing_badge: the size must be 1 to 256 pixels");
        return nullptr;
    }
    return guarded(__func__, WSUImage(nullptr), [&]() -> WSUImage {
        std::wstring drawn;
        auto image = new Image();
        image->width = size;
        image->height = size;
        image->pixels = draw_badge(widen(label), size, drawn);
        if (shown && capacity > 0)
        {
            const std::string text = narrow(drawn);
            const size_t count = std::min(text.size(), static_cast<size_t>(capacity - 1));
            std::memcpy(shown, text.data(), count);
            shown[count] = '\0';
        }
        return to_handle<WSUImage>(image);
    });
}

extern "C" WSU_API WSUStatus wsu_reveal_in_file_manager(const char *path)
{
    WSU_UI_THREAD();
    if (!path || !*path)
    {
        set_error(E_INVALIDARG, "wsu_reveal_in_file_manager: the path is empty");
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        std::wstring target = widen(path);
        if (target.rfind(L"file:", 0) == 0)
        {
            wchar_t buffer[MAX_PATH * 4];
            DWORD length = static_cast<DWORD>(std::size(buffer));
            if (SUCCEEDED(PathCreateFromUrlW(target.c_str(), buffer, &length, 0))) target = buffer;
        }
        std::replace(target.begin(), target.end(), L'/', L'\\');
        PIDLIST_ABSOLUTE item = nullptr;
        HRESULT code = SHParseDisplayName(target.c_str(), nullptr, &item, 0, nullptr);
        if (FAILED(code))
        {
            set_error(code, "wsu_reveal_in_file_manager: %s was not found", path);
            return code;
        }
        code = SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
        CoTaskMemFree(item);
        if (FAILED(code))
        {
            set_error(code, "wsu_reveal_in_file_manager: File Explorer could not show %s", path);
            return code;
        }
        return 0;
    });
}
