// OwnWindowTests.cpp: tests act only on their own windows (CLAUDE.md).
//
// Every window a test looks up goes through the helpers in TestSupport.h,
// which return only windows of this process. This scenario asks them for
// windows of other processes and checks that they refuse; the run as a
// whole fails if any other test was refused one (run_all).
#include "TestSupport.h"

namespace bridge_tests {

Task scenario_own_windows()
{
    const int before = g_foreign_windows;
    // The desktop window belongs to the system, not to this process.
    HWND desktop = GetDesktopWindow();
    check(owned(desktop) == nullptr, "a window of another process is refused");
    check(!post_to_own(desktop, WM_NULL, 0, 0), "and nothing is posted to it");
    check(send_to_own(desktop, WM_NULL, 0, 0) == 0, "or sent");
    check(own_input_site(desktop) == nullptr, "and none of its children is looked for");
    check(g_foreign_windows == before + 4, "each refusal is counted (%d)", g_foreign_windows - before);
    // Searching by class or title finds only this process's windows.
    check(find_own_window(L"Shell_TrayWnd", nullptr) == nullptr, "the taskbar, another process's, is not found by class");
    HWND own = find_own_window(L"WSUBridgeNotifications", nullptr);
    check(own != nullptr && owned(own) == own, "the bridge's own notification window is found and owned");
    // These refusals were asked for; the run's own count starts again.
    g_foreign_windows = before;
    co_return;
}

} // namespace bridge_tests