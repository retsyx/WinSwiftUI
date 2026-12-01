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
std::vector<std::string> launch_urls()
{
    std::vector<std::string> urls;
    int count = 0;
    LPWSTR *arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    if (!arguments) return urls;
    for (int i = 1; i < count; ++i)
    {
        std::wstring argument = arguments[i];
        if (argument.find(L"://") != std::wstring::npos)
        {
            urls.push_back(narrow(argument));
            continue;
        }
        if (argument.empty() || argument[0] == L'-') continue;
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

        if (app().callbacks.launched) app().callbacks.launched(app().callbacks.context);

        deliver_open_urls(launch_urls());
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

uint32_t modifiers_now() noexcept
{
    uint32_t result = 0;
    if (GetKeyState(VK_SHIFT) < 0) result |= WSUModifierShift;
    if (GetKeyState(VK_CONTROL) < 0) result |= WSUModifierControl;
    if (GetKeyState(VK_MENU) < 0) result |= WSUModifierAlt;
    if (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0) result |= WSUModifierWindows;
    if (GetKeyState(VK_CAPITAL) & 1) result |= WSUModifierCapsLock;
    return result;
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

// MARK: Application and run loop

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

    // Windows App SDK 1.7, any servicing release that is installed.
    const HRESULT bootstrap = MddBootstrapInitialize2(0x00010007, L"", PACKAGE_VERSION{},
                                                      MddBootstrapInitializeOptions_None);
    if (FAILED(bootstrap))
    {
        set_error(bootstrap, "wsu_application_run: the Windows App Runtime 1.7 could not be loaded; is it installed, "
                             "and is Microsoft.WindowsAppRuntime.Bootstrap.dll beside the executable?");
        return bootstrap;
    }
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
