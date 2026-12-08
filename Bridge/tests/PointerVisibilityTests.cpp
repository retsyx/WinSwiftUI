// PointerVisibilityTests.cpp: hiding the pointer (version 6).
//
// What hides the pointer is the UI thread's cursor display count, which
// Windows keeps per input queue, read here by raising it and lowering it
// again. The pointer a hidden-until-moved pointer is watched for is put by
// `wsu_testing_pointer_over`, and moves in the window are made by
// `wsu_testing_pointer`; the real pointer is neither moved nor looked at.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using PointerOver = void (*)(int32_t, int32_t, bool);

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

/// The UI thread's cursor display count.
int display_count()
{
    const int raised = ShowCursor(TRUE);
    ShowCursor(FALSE);
    return raised - 1;
}

} // namespace

Task scenario_pointer_hiding()
{
    static auto pointer = testing<TestingPointer>("wsu_testing_pointer");
    static auto pointer_over = testing<PointerOver>("wsu_testing_pointer_over");
    if (!check(pointer && pointer_over, "the bridge exports wsu_testing_pointer and wsu_testing_pointer_over")) co_return;

    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU pointer hiding");
    wsu_window_set_content_size(window, {200, 120});
    wsu_window_show(window, false);
    co_await Delay{300};
    HWND hwnd = find_own_window(nullptr, L"WSU pointer hiding");
    check(hwnd != nullptr, "the test's window is found");
    // The display count holds over the windows of this thread's input queue:
    // the window's own and every child WinUI makes in it are this thread's.
    struct Threads
    {
        int children = 0;
        int others = 0;
    } threads;
    EnumChildWindows(
        hwnd,
        [](HWND child, LPARAM context) -> BOOL {
            auto t = reinterpret_cast<Threads *>(context);
            ++t->children;
            if (GetWindowThreadProcessId(child, nullptr) != GetCurrentThreadId()) ++t->others;
            return TRUE;
        },
        reinterpret_cast<LPARAM>(&threads));
    check(GetWindowThreadProcessId(hwnd, nullptr) == GetCurrentThreadId() && threads.children > 0 && threads.others == 0,
          "the window and its %d child windows are the UI thread's (%d are not)", threads.children, threads.others);
    // The screen pixel of a content point; the window has no menu bar.
    auto screen = [&](double x, double y) {
        POINT origin{0, 0};
        ClientToScreen(hwnd, &origin);
        const double scale = wsu_window_scale(window);
        return POINT{origin.x + static_cast<LONG>(std::lround(x * scale)),
                     origin.y + static_cast<LONG>(std::lround(y * scale))};
    };
    const POINT at = screen(40, 40);
    pointer_over(at.x, at.y, true);

    // MARK: Hidden
    const int shown = display_count();
    check(!wsu_pointer_is_hidden(), "the pointer starts shown");
    wsu_pointer_set_hidden(true);
    check(wsu_pointer_is_hidden() && display_count() == shown - 1, "hidden: the display count is one lower (%d, was %d)",
          display_count(), shown);
    wsu_pointer_set_hidden(true);
    check(display_count() == shown - 1, "hiding again takes no more off it");
    pointer(window, 1, {120, 80}, 0);
    co_await Delay{100};
    check(wsu_pointer_is_hidden(), "a move does not show a pointer hidden without a move's ending it");
    wsu_pointer_set_hidden(false);
    check(!wsu_pointer_is_hidden() && display_count() == shown, "shown again: the count is back (%d)", display_count());
    wsu_pointer_set_hidden(false);
    check(display_count() == shown, "showing again gives no more back");

    // MARK: Hidden until it moves
    pointer(window, 1, {40, 40}, 0);
    wsu_pointer_set_hidden_until_moved(true);
    check(wsu_pointer_is_hidden() && display_count() == shown - 1, "hidden until it moves");
    co_await Delay{100};
    check(wsu_pointer_is_hidden(), "a pointer that stays stays hidden");
    pointer(window, 1, {40, 40}, 0);
    check(wsu_pointer_is_hidden(), "a move to where the pointer was, as Windows reports when a window changes under it, "
                                   "does not show it");
    pointer(window, 1, {41, 40}, 0);
    check(!wsu_pointer_is_hidden() && display_count() == shown, "a move in the window shows it");

    wsu_pointer_set_hidden_until_moved(true);
    const POINT away = screen(60, 40);
    pointer_over(away.x, away.y, true);
    co_await Delay{100};
    check(!wsu_pointer_is_hidden() && display_count() == shown,
          "the pointer somewhere else on the screen when the bridge looks shows it");

    wsu_pointer_set_hidden_until_moved(true);
    co_await Delay{100};
    check(wsu_pointer_is_hidden(), "hidden until it moves again, from where it is now");
    wsu_pointer_set_hidden_until_moved(false);
    check(!wsu_pointer_is_hidden() && display_count() == shown, "false shows it");

    // MARK: Both
    wsu_pointer_set_hidden(true);
    wsu_pointer_set_hidden_until_moved(true);
    check(display_count() == shown - 1, "hidden both ways: one off the count");
    pointer_over(at.x, at.y, true);
    co_await Delay{100};
    check(wsu_pointer_is_hidden() && display_count() == shown - 1, "a move leaves it hidden while it is hidden");
    wsu_pointer_set_hidden_until_moved(true);
    wsu_pointer_set_hidden(false);
    check(wsu_pointer_is_hidden() && display_count() == shown - 1, "and showing leaves it hidden until it moves");
    pointer(window, 1, {100, 60}, 0);
    check(!wsu_pointer_is_hidden() && display_count() == shown, "until it moves");

    pointer_over(0, 0, false);
    wsu_window_close(window);
    wsu_release(window);
}

} // namespace bridge_tests
