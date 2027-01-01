// AttentionTests.cpp: a window's asking for the user's attention (version 13).
//
// Windows tells a shell hook window when a window starts to flash
// (HSHELL_FLASH) and when its taskbar button is drawn again (HSHELL_REDRAW),
// for every window on the desktop. The test registers a hidden window of its
// own for that and counts only what it hears about the window it made: it
// flashes no other window and looks at none, and nothing here activates a
// window or moves the focus.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

/// What the shell said about one window.
struct ShellWatch
{
    UINT message = 0;
    HWND about = nullptr;
    int flashes = 0;
    int redraws = 0;
    int others_flashed = 0;
};
ShellWatch g_shell;

LRESULT CALLBACK shell_watch_proc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
    if (g_shell.message != 0 && message == g_shell.message)
    {
        const bool ours = reinterpret_cast<HWND>(lparam) == g_shell.about;
        if (wparam == HSHELL_FLASH) ++(ours ? g_shell.flashes : g_shell.others_flashed);
        else if (wparam == HSHELL_REDRAW && ours) ++g_shell.redraws;
        return 0;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

} // namespace

Task scenario_attention()
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU attention");
    wsu_window_set_content_size(window, {200, 120});
    wsu_window_show(window, false);
    co_await Delay{300};
    HWND hwnd = find_own_window(nullptr, L"WSU attention");
    if (!check(hwnd != nullptr, "the test's window is found")) co_return;
    check(GetForegroundWindow() != hwnd, "the test's window is not in front, as a window asking for attention is not");

    // A hidden top-level window of the test's own hears the shell.
    WNDCLASSW window_class{};
    window_class.lpfnWndProc = shell_watch_proc;
    window_class.hInstance = GetModuleHandleW(nullptr);
    window_class.lpszClassName = L"WSUBridgeTestsShellWatch";
    RegisterClassW(&window_class);
    HWND watch = CreateWindowExW(0, window_class.lpszClassName, L"", WS_OVERLAPPED, 0, 0, 0, 0, nullptr, nullptr,
                                 window_class.hInstance, nullptr);
    g_shell = ShellWatch{};
    g_shell.about = hwnd;
    g_shell.message = RegisterWindowMessageW(L"SHELLHOOK");
    const bool watching = watch != nullptr && RegisterShellHookWindow(watch);
    check(watching, "the test's own hidden window is told what the shell draws");

    // MARK: Informational
    wsu_window_request_attention(window, WSUAttentionInformational);
    check(std::strstr(wsu_last_error_message(), "wsu_window_request_attention") == nullptr, "asking for attention fails nothing (%s)",
          wsu_last_error_message());
    co_await Delay{2500};
    check(!watching || g_shell.flashes >= 1, "informational: the window flashes (%d)", g_shell.flashes);
    check(GetForegroundWindow() != hwnd && !wsu_window_is_active(window), "and the window was not activated");
    // Three flashes at the rate the caret blinks at are over within seconds.
    co_await Delay{5000};
    const int informational = g_shell.flashes;
    co_await Delay{3000};
    check(g_shell.flashes == informational, "and stops flashing after a few times (%d, then %d more)", informational,
          g_shell.flashes - informational);

    // MARK: None
    const int redraws = g_shell.redraws;
    wsu_window_request_attention(window, WSUAttentionNone);
    co_await Delay{500};
    check(!watching || g_shell.redraws > redraws, "none: the taskbar button is drawn again, put out (%d, was %d)",
          g_shell.redraws, redraws);
    const int stopped = g_shell.flashes;
    co_await Delay{1200};
    check(g_shell.flashes == stopped, "and the window flashes no more (%d more)", g_shell.flashes - stopped);

    // MARK: Critical
    wsu_window_request_attention(window, WSUAttentionCritical);
    co_await Delay{1500};
    const int critical = g_shell.flashes - stopped;
    check(!watching || critical >= 1, "critical: the window flashes (%d)", critical);
    co_await Delay{2500};
    check(!watching || g_shell.flashes - stopped > critical, "and goes on flashing (%d, then %d)", critical,
          g_shell.flashes - stopped);
    check(GetForegroundWindow() != hwnd && !wsu_window_is_active(window), "and the window was not activated");
    wsu_window_request_attention(window, WSUAttentionNone);
    co_await Delay{500};
    const int ended = g_shell.flashes;
    co_await Delay{1500};
    check(g_shell.flashes == ended, "until none is asked (%d more)", g_shell.flashes - ended);

    // MARK: What is refused, and a window that has gone
    wsu_window_request_attention(window, static_cast<WSUAttention>(7));
    check(std::strstr(wsu_last_error_message(), "wsu_window_request_attention") != nullptr,
          "a kind of attention that is none of the three is an error (%s)", wsu_last_error_message());

    if (watching) DeregisterShellHookWindow(watch);
    g_shell.message = 0;
    if (watch) DestroyWindow(watch);
    wsu_window_close(window);
    wsu_window_request_attention(window, WSUAttentionNone);
    wsu_window_request_attention(window, WSUAttentionCritical);
    check(!IsWindow(hwnd), "asking with a closed window brings none back");
    wsu_release(window);
}

} // namespace bridge_tests
