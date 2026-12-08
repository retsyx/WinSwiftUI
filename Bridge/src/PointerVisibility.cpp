// PointerVisibility.cpp: hiding the pointer (version 6).
//
// The pointer is hidden by the UI thread's cursor display count
// (ShowCursor), which Windows keeps per input queue: while it is below zero
// the pointer is hidden over the windows of this thread, title bars and
// stock controls included, and over other applications' windows it shows as
// they show it. The bridge takes at most one off the count, and gives it back
// when neither call hides the pointer any more.
//
// Hidden until it moves: a move is a pointer move the bridge handles in one
// of its windows to a screen point other than where the pointer was when it
// was hidden, or the pointer's screen position, which the bridge looks at
// every 16 ms while the pointer is hidden this way, being somewhere else.
#include "pch.h"
#include "Internal.h"

#include <DispatcherQueue.h>
#include <climits>

namespace wsu {

namespace {

struct Visibility
{
    /// `wsu_pointer_set_hidden`.
    bool hidden = false;
    /// `wsu_pointer_set_hidden_until_moved`, until the pointer moves.
    bool until_moved = false;
    /// The one the bridge took off the display count.
    bool applied = false;
    /// Where the pointer was, in screen pixels, when it was hidden until it
    /// moves.
    POINT at{};
    /// Looks at the pointer while it is hidden until it moves. Made on first
    /// use, and never destroyed, since at exit the queue may be gone.
    mud::DispatcherQueueTimer timer{nullptr};
};

Visibility &visibility()
{
    static Visibility *kept = new Visibility();
    return *kept;
}

/// The pointer's screen position: where a test put it, while it has, or
/// the real pointer's. False when neither can be had (a secure desktop).
bool pointer_now(POINT &point) noexcept
{
    if (auto testing = testing_pointer_position())
    {
        point = *testing;
        return true;
    }
    return GetCursorPos(&point) != FALSE;
}

/// Gives the display count what the two calls ask for, and starts or stops
/// looking at the pointer.
void apply()
{
    auto &v = visibility();
    const bool hide = v.hidden || v.until_moved;
    if (hide != v.applied)
    {
        ShowCursor(hide ? FALSE : TRUE);
        v.applied = hide;
    }
    if (v.until_moved)
    {
        if (!v.timer)
        {
            v.timer = app().queue.CreateTimer();
            v.timer.Interval(std::chrono::milliseconds(16));
            v.timer.Tick([](auto &&, auto &&) {
                guarded_void("looking at the hidden pointer", [] {
                    POINT now{};
                    auto &v = visibility();
                    if (!v.until_moved || !pointer_now(now) || (now.x == v.at.x && now.y == v.at.y)) return;
                    v.until_moved = false;
                    apply();
                });
            });
        }
        if (!v.timer.IsRunning()) v.timer.Start();
    }
    else if (v.timer && v.timer.IsRunning())
    {
        v.timer.Stop();
    }
}

} // namespace

void pointer_visibility_moved(Window const *window, WSUPoint point) noexcept
{
    auto &v = visibility();
    if (!v.until_moved || !window || window->closed || !window->hwnd) return;
    guarded_void("a move of the hidden pointer", [&] {
        POINT origin{0, 0};
        ClientToScreen(window->hwnd, &origin);
        const double scale = window_scale(window);
        const POINT screen{origin.x + static_cast<LONG>(std::lround(point.x * scale)),
                           origin.y + static_cast<LONG>(std::lround((point.y + window_menu_bar_height(window)) * scale))};
        if (screen.x == v.at.x && screen.y == v.at.y) return;
        v.until_moved = false;
        apply();
    });
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API void wsu_pointer_set_hidden(bool hidden)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        visibility().hidden = hidden;
        apply();
    });
}

extern "C" WSU_API void wsu_pointer_set_hidden_until_moved(bool hidden)
{
    WSU_UI_THREAD();
    guarded_void(__func__, [&] {
        auto &v = visibility();
        if (hidden)
        {
            POINT now{};
            if (!pointer_now(now)) now = POINT{LONG_MIN, LONG_MIN};
            v.at = now;
        }
        v.until_moved = hidden;
        apply();
    });
}

extern "C" WSU_API bool wsu_pointer_is_hidden(void)
{
    WSU_UI_THREAD();
    auto &v = visibility();
    return v.hidden || v.until_moved;
}
