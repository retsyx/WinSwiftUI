// TransparencyTests.cpp: windows that are not opaque, the pointer passing
// through a window, and windows a click does not activate (version 5).
//
// What the desktop composes is seen through `wsu_testing_window_capture`, a
// capture of the test's own window alone (Windows.Graphics.Capture), which
// holds the window's pixels with their alpha and nothing of what is behind
// it. Where the pointer goes is read from the window's extended style, which
// Windows' hit test follows, and from `WindowFromPoint` where a window of the
// test is in front at the point; nothing is clicked.
#include "TestSupport.h"

namespace bridge_tests {

namespace {

using Capture = bool (*)(WSUWindow, void (*)(void *, const uint8_t *, int32_t, int32_t, int32_t), void *);
using PointerOver = void (*)(int32_t, int32_t, bool);

template <typename T> T testing_entry(const char *name)
{
    return reinterpret_cast<T>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

/// The window as the desktop composes it, premultiplied, with alpha.
Pixels capture(WSUWindow window)
{
    static auto entry = testing_entry<Capture>("wsu_testing_window_capture");
    Pixels p;
    if (!entry) return p;
    const bool done = entry(
        window,
        [](void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride) {
            auto p = static_cast<Pixels *>(context);
            p->width = width;
            p->height = height;
            p->stride = stride;
            p->data.assign(pixels, pixels + static_cast<size_t>(stride) * height);
            p->ok = true;
        },
        &p);
    if (!done) log("  capture failed: %s\n", wsu_last_error_message());
    p.scale = wsu_window_scale(window);
    dump(p);
    return p;
}

/// A window at the bottom right of the primary screen's work area, `left`
/// points further left, with the content size given. Not shown.
WSUWindow make_window(uint32_t style, const char *title, WSUSize content, double left = 0)
{
    WSUWindow window = wsu_window_create(style, nullptr);
    wsu_window_set_title(window, title);
    wsu_window_set_content_size(window, content);
    WSUScreenInfo screen{};
    wsu_screen_info(0, &screen);
    const WSURect frame = wsu_window_frame(window);
    wsu_window_set_frame(window, {screen.work_area.x + screen.work_area.width - frame.width - 40 - left,
                                  screen.work_area.y + screen.work_area.height - frame.height - 40, frame.width, frame.height});
    return window;
}

HWND hwnd_of(const char *title)
{
    std::wstring wide(title, title + std::strlen(title));
    return find_own_window(nullptr, wide.c_str());
}

void add(WSUWindow window, WSUElement element)
{
    wsu_element_insert_child(wsu_window_root(window), element, -1);
    wsu_release(element);
}

/// A blue square at (20, 20) and a half-transparent red one at (80, 20),
/// each 40 points.
void add_squares(WSUWindow window)
{
    add(window, container({20, 20, 40, 40}, blue));
    add(window, container({80, 20, 40, 40}, WSUColor{1, 0, 0, 0.5f}));
}

/// The pixel at a point of the content area, in a capture of the visible
/// frame.
Pixels::Color content_pixel(Pixels const &p, WSUWindow window, double x, double y)
{
    const WSUInsets insets = wsu_window_content_insets(window);
    return p.at(x + insets.leading, y + insets.top);
}

LONG_PTR ex_style(HWND hwnd)
{
    return owned(hwnd) ? GetWindowLongPtrW(hwnd, GWL_EXSTYLE) : 0;
}

/// A point of the content area in screen pixels.
POINT screen_point(WSUWindow window, HWND hwnd, double x, double y)
{
    POINT origin{0, 0};
    ClientToScreen(hwnd, &origin);
    const double scale = wsu_window_scale(window);
    return {origin.x + static_cast<LONG>(std::lround(x * scale)), origin.y + static_cast<LONG>(std::lround(y * scale))};
}

/// Which of the test's windows Windows' hit test finds at a point: `front`,
/// `back`, or neither (another application's window is in front there).
enum class Found { Front, Back, Other };
Found found_at(POINT point, HWND front, HWND back)
{
    HWND found = WindowFromPoint(point);
    if (found && (found == front || IsChild(front, found))) return Found::Front;
    if (found && (found == back || IsChild(back, found))) return Found::Back;
    return Found::Other;
}

/// Checks what Windows' hit test finds, where the test's windows are in front.
void check_found(POINT point, HWND front, HWND back, Found expected, const char *what)
{
    const Found found = found_at(point, front, back);
    if (found == Found::Other)
    {
        log("  note: %s not checked by WindowFromPoint: another application's window is in front there\n", what);
        return;
    }
    check(found == expected, "%s: Windows' hit test finds the %s window", what,
          expected == Found::Front ? "front" : "back");
}

} // namespace

Task scenario_transparency()
{
    // MARK: Borderless windows: square, with no border line and no shadow
    WSUWindow plain = make_window(WSUWindowStyleBorderless, "WSU opaque borderless", {160, 120}, 0);
    add_squares(plain);
    WSUWindow clear = make_window(WSUWindowStyleBorderless, "WSU clear borderless", {160, 120}, 200);
    add_squares(clear);
    wsu_window_set_opaque(clear, false);
    wsu_window_show(plain, false);
    wsu_window_show(clear, false);
    co_await Delay{600};
    HWND plain_hwnd = hwnd_of("WSU opaque borderless"), clear_hwnd = hwnd_of("WSU clear borderless");
    for (HWND hwnd : {plain_hwnd, clear_hwnd})
    {
        DWORD corners = 99;
        DwmGetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corners, sizeof corners);
        BOOL nc = TRUE;
        DwmGetWindowAttribute(hwnd, DWMWA_NCRENDERING_ENABLED, &nc, sizeof nc);
        check(corners == DWMWCP_DONOTROUND, "a borderless window's corners are not rounded (preference %lu)", corners);
        check(!nc && !(GetClassLongPtrW(hwnd, GCL_STYLE) & CS_DROPSHADOW),
              "and Windows draws no frame or shadow for it (non-client rendering %d, no drop-shadow class style)", nc);
    }
    {
        Pixels p = capture(plain);
        check(p.ok && close_to(p.at(40, 40), 0, 0, 255) && close_to(p.at(60, 90), 255, 255, 255) &&
                  close_to(p.at(100, 40), 255, 127, 127) && close_to(p.at_pixel(0, 0), 255, 255, 255) &&
                  close_to(p.at_pixel(p.width - 1, p.height - 1), 255, 255, 255),
              "an opaque window has the theme's background under its content, to its corners: blue %s, empty %s, "
              "half red %s, corners %s %s",
              describe(p.at(40, 40)).c_str(), describe(p.at(60, 90)).c_str(), describe(p.at(100, 40)).c_str(),
              describe(p.at_pixel(0, 0)).c_str(), describe(p.at_pixel(p.width - 1, p.height - 1)).c_str());
    }

    // MARK: A window that is not opaque
    {
        Pixels p = capture(clear);
        check(p.ok && close_to(p.at(40, 40), 0, 0, 255) && close_to(p.at(60, 90), 0, 0, 0, 0, 1) &&
                  close_to(p.at(100, 40), 128, 0, 0, 128, 2) && close_to(p.at_pixel(0, 0), 0, 0, 0, 0, 1),
              "a window that is not opaque is transparent where it draws nothing and translucent where it draws so: "
              "blue %s, empty %s, half red %s (premultiplied), corner %s",
              describe(p.at(40, 40)).c_str(), describe(p.at(60, 90)).c_str(), describe(p.at(100, 40)).c_str(),
              describe(p.at_pixel(0, 0)).c_str());
    }
    check(!(ex_style(clear_hwnd) & (WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE)),
          "and it is neither layered nor transparent to the pointer by that (ex style %08llX)",
          static_cast<unsigned long long>(ex_style(clear_hwnd)));
    wsu_window_set_content_size(clear, {200, 150});
    co_await Delay{400};
    {
        Pixels p = capture(clear);
        check(p.ok && close_to(p.at(150, 120), 0, 0, 0, 0, 1) && close_to(p.at(40, 40), 0, 0, 255),
              "it stays so when it grows: new part %s, blue %s", describe(p.at(150, 120)).c_str(),
              describe(p.at(40, 40)).c_str());
    }
    wsu_window_set_style(clear, WSUWindowStyleTitled);
    wsu_window_set_style(clear, WSUWindowStyleBorderless);
    co_await Delay{400};
    {
        Pixels p = capture(clear);
        check(p.ok && close_to(p.at(150, 120), 0, 0, 0, 0, 1) && close_to(p.at(40, 40), 0, 0, 255),
              "and through a change of style: empty %s, blue %s", describe(p.at(150, 120)).c_str(),
              describe(p.at(40, 40)).c_str());
    }
    wsu_window_set_opacity(clear, 0.5);
    {
        BYTE alpha = 0;
        DWORD flags = 0;
        GetLayeredWindowAttributes(clear_hwnd, nullptr, &alpha, &flags);
        check((flags & LWA_ALPHA) && alpha == 128 && !(ex_style(clear_hwnd) & WS_EX_TRANSPARENT),
              "an opacity on top makes the whole window layered at alpha %u", alpha);
    }
    co_await Delay{200};
    {
        // The layered window's opacity is applied after the capture.
        Pixels p = capture(clear);
        check(p.ok && close_to(p.at(60, 90), 0, 0, 0, 0, 1) && close_to(p.at(40, 40), 0, 0, 255),
              "its content keeps its own transparency under the opacity: empty %s, blue %s", describe(p.at(60, 90)).c_str(),
              describe(p.at(40, 40)).c_str());
    }
    wsu_window_set_opacity(clear, 1);
    check(!(ex_style(clear_hwnd) & WS_EX_LAYERED), "an opacity of 1 makes it unlayered again");
    wsu_window_set_opaque(clear, true);
    co_await Delay{400};
    {
        Pixels p = capture(clear);
        check(p.ok && close_to(p.at(60, 90), 255, 255, 255) && close_to(p.at(100, 40), 255, 127, 127),
              "made opaque again, it has its background back: empty %s, half red %s", describe(p.at(60, 90)).c_str(),
              describe(p.at(100, 40)).c_str());
    }
    wsu_window_close(plain);
    wsu_release(plain);

    // MARK: A titled window that is not opaque keeps its title bar
    WSUWindow titled = make_window(WSUWindowStyleTitled | WSUWindowStyleClosable, "WSU clear titled", {160, 120}, 400);
    add_squares(titled);
    wsu_window_set_opaque(titled, false);
    wsu_window_show(titled, false);
    co_await Delay{600};
    {
        Pixels p = capture(titled);
        const WSUInsets insets = wsu_window_content_insets(titled);
        const auto bar = p.at(80 + insets.leading, insets.top / 2);
        check(p.ok && bar.a == 255 && close_to(content_pixel(p, titled, 60, 90), 0, 0, 0, 0, 1) &&
                  close_to(content_pixel(p, titled, 40, 40), 0, 0, 255),
              "a titled window that is not opaque keeps an opaque title bar (%s) over transparent content (%s), blue %s",
              describe(bar).c_str(), describe(content_pixel(p, titled, 60, 90)).c_str(),
              describe(content_pixel(p, titled, 40, 40)).c_str());
        check(wsu_window_takes_pointer_at(titled, {80, -insets.top / 2}), "its title bar takes the pointer");
    }
    wsu_window_close(titled);
    wsu_release(titled);

    // MARK: Where a window that is not opaque draws
    WSUWindow drawn = make_window(WSUWindowStyleBorderless, "WSU drawn", {300, 120}, 0);
    add_squares(drawn);
    {
        // A circle in a 40-point frame at (140, 20).
        WSUElement circle = wsu_element_create(WSUElementShape);
        wsu_element_set_frame(circle, {140, 20, 40, 40});
        WSUPath path = wsu_path_create();
        wsu_path_add_ellipse(path, {0, 0, 40, 40});
        WSUPaint fill = solid(green);
        WSUPaint none{};
        wsu_shape_set(circle, path, &fill, false, &none, nullptr);
        wsu_release(path);
        add(drawn, circle);
        // An image whose left half is clear, at (200, 20).
        std::vector<uint8_t> pixels(4 * 4 * 4, 0);
        for (int y = 0; y < 4; ++y)
            for (int x = 2; x < 4; ++x) pixels[(y * 4 + x) * 4 + 3] = pixels[(y * 4 + x) * 4 + 2] = 255;
        WSUImage image = wsu_image_create_pixels(pixels.data(), 4, 4, 16, WSUPixelFormatBGRA8Premultiplied, 1);
        WSUElement picture = wsu_element_create(WSUElementImage);
        wsu_element_set_frame(picture, {200, 20, 40, 40});
        wsu_image_set(picture, image, WSUImageInterpolationNone, WSUColor{});
        wsu_release(image);
        add(drawn, picture);
        // A canvas over the whole window, filled with a clear colour, with a
        // red rectangle at (250, 20) and text at (250, 80), the rectangle
        // half clipped away.
        WSUElement canvas = wsu_element_create(WSUElementCanvas);
        wsu_element_set_frame(canvas, {0, 0, 300, 120});
        wsu_canvas_begin(canvas, {300, 120});
        WSUPath all = wsu_path_create();
        wsu_path_add_rect(all, {0, 0, 300, 120});
        WSUPaint clear_paint = solid(WSUColor{1, 1, 1, 0});
        wsu_canvas_fill(canvas, all, &clear_paint, false);
        wsu_release(all);
        wsu_canvas_save(canvas);
        WSUPath left_half = wsu_path_create();
        wsu_path_add_rect(left_half, {0, 0, 270, 120});
        wsu_canvas_clip(canvas, left_half, false);
        wsu_release(left_half);
        WSUPath red_rect = wsu_path_create();
        wsu_path_add_rect(red_rect, {250, 20, 40, 40});
        WSUPaint red_paint = solid(red);
        wsu_canvas_fill(canvas, red_rect, &red_paint, false);
        wsu_release(red_rect);
        wsu_canvas_restore(canvas);
        wsu_canvas_draw_text(canvas, "Hi", nullptr, 0, nullptr, {250, 80, 40, 20});
        wsu_canvas_end(canvas);
        add(drawn, canvas);
        // A hidden square and one of opacity 0, at (20, 70) and (80, 70).
        WSUElement hidden = container({20, 70, 40, 40}, blue);
        wsu_element_set_hidden(hidden, true);
        add(drawn, hidden);
        WSUElement faded = container({80, 70, 40, 40}, blue);
        wsu_element_set_opacity(faded, 0);
        add(drawn, faded);
    }
    struct Spot
    {
        double x, y;
        bool draws;
        const char *what;
    };
    const Spot spots[] = {
        {40, 40, true, "a container with a background"},
        {100, 40, true, "a translucent background"},
        {60, 90, false, "nothing"},
        {160, 40, true, "a shape's fill"},
        {142, 22, false, "a shape's frame outside its path"},
        {230, 40, true, "an image's opaque pixels"},
        {210, 40, false, "an image's clear pixels"},
        {260, 40, true, "a canvas's fill"},
        {280, 40, false, "a canvas's fill outside its clip"},
        {150, 100, false, "a canvas's clear fill"},
        {260, 90, true, "a canvas's text"},
        {40, 90, false, "a hidden element"},
        {100, 90, false, "an element of opacity 0"},
    };
    auto check_spots = [&](const char *setting, bool everywhere, bool nowhere) {
        for (auto const &spot : spots)
        {
            const bool expected = nowhere ? false : everywhere ? true : spot.draws;
            check(wsu_window_takes_pointer_at(drawn, {spot.x, spot.y}) == expected, "%s: %s at (%.0f, %.0f) %s the pointer",
                  setting, spot.what, spot.x, spot.y, expected ? "takes" : "does not take");
        }
    };
    check_spots("opaque, None", true, false);
    wsu_window_set_pointer_pass_through(drawn, WSUPointerPassThroughTransparent);
    check_spots("opaque, Transparent", true, false);
    wsu_window_set_opaque(drawn, false);
    check_spots("not opaque, Transparent", false, false);
    check(!wsu_window_takes_pointer_at(drawn, {-5, 40}) && !wsu_window_takes_pointer_at(drawn, {40, 500}),
          "no window takes the pointer outside its frame");
    wsu_window_set_pointer_pass_through(drawn, WSUPointerPassThroughNone);
    check_spots("not opaque, None", true, false);
    wsu_window_set_pointer_pass_through(drawn, WSUPointerPassThroughAll);
    check_spots("not opaque, All", false, true);

    // MARK: The pointer passing through, as Windows' hit test sees it
    // A back window under the front one, which it owns, so that the front
    // one is above it.
    WSUWindow back = make_window(WSUWindowStyleBorderless, "WSU pass-through back", {300, 120}, 0);
    wsu_window_set_owner(drawn, back);
    wsu_window_show(back, false);
    wsu_window_show(drawn, false);
    co_await Delay{500};
    HWND front_hwnd = hwnd_of("WSU drawn"), back_hwnd = hwnd_of("WSU pass-through back");
    const POINT on_blue = screen_point(drawn, front_hwnd, 40, 40), on_nothing = screen_point(drawn, front_hwnd, 60, 90);
    check((ex_style(front_hwnd) & (WS_EX_LAYERED | WS_EX_TRANSPARENT)) == (WS_EX_LAYERED | WS_EX_TRANSPARENT),
          "All: the window is layered and transparent to the pointer");
    check_found(on_blue, front_hwnd, back_hwnd, Found::Back, "All, over the blue square");
    wsu_window_set_pointer_pass_through(drawn, WSUPointerPassThroughNone);
    check(!(ex_style(front_hwnd) & (WS_EX_LAYERED | WS_EX_TRANSPARENT)), "None: neither");
    check_found(on_nothing, front_hwnd, back_hwnd, Found::Front, "None, over nothing");
    static auto pointer_over = testing_entry<PointerOver>("wsu_testing_pointer_over");
    wsu_window_set_pointer_pass_through(drawn, WSUPointerPassThroughTransparent);
    if (check(pointer_over != nullptr, "the bridge exports wsu_testing_pointer_over"))
    {
        pointer_over(on_nothing.x, on_nothing.y, true);
        check(ex_style(front_hwnd) & WS_EX_TRANSPARENT, "Transparent, the pointer over nothing: the window lets it through");
        check_found(on_nothing, front_hwnd, back_hwnd, Found::Back, "Transparent, over nothing");
        pointer_over(on_blue.x, on_blue.y, true);
        check(!(ex_style(front_hwnd) & WS_EX_TRANSPARENT), "the pointer over the blue square: it takes it");
        check_found(on_blue, front_hwnd, back_hwnd, Found::Front, "Transparent, over the blue square");
        // Drawing something where the pointer is: the window takes it there
        // by the next frame.
        pointer_over(on_nothing.x, on_nothing.y, true);
        WSUElement late = container({50, 80, 20, 20}, blue);
        add(drawn, late);
        co_await Delay{100};
        check(!(ex_style(front_hwnd) & WS_EX_TRANSPARENT), "something drawn under a pointer that stays: the window takes it");
        wsu_window_set_opaque(drawn, true);
        check(!(ex_style(front_hwnd) & WS_EX_TRANSPARENT), "an opaque window takes it everywhere");
        pointer_over(0, 0, false);
    }

    // MARK: A window a click does not activate
    wsu_window_set_activates_on_click(drawn, false);
    check(ex_style(front_hwnd) & WS_EX_NOACTIVATE, "a window a click does not activate is WS_EX_NOACTIVATE");
    // What the input site, where WinUI takes clicks, answers when a click
    // would activate: it asks its window, which says no.
    HWND input = own_input_site(front_hwnd);
    const LRESULT answer = send_to_own(input, WM_MOUSEACTIVATE, reinterpret_cast<WPARAM>(front_hwnd),
                                       MAKELPARAM(HTCLIENT, WM_LBUTTONDOWN));
    check(answer == MA_NOACTIVATE || answer == MA_NOACTIVATEANDEAT, "a click on it would not activate it (%lld)",
          static_cast<long long>(answer));
    // What the bridge does to a window that is not active refuses activation
    // with the same style, and gives it back.
    WSURect frame = wsu_window_frame(drawn);
    wsu_window_set_frame(drawn, {frame.x - 1, frame.y, frame.width, frame.height});
    wsu_window_set_style(drawn, WSUWindowStyleBorderless | WSUWindowStyleResizable);
    check(ex_style(front_hwnd) & WS_EX_NOACTIVATE, "it stays so through a move and a change of style");
    wsu_window_set_activates_on_click(drawn, true);
    check(!(ex_style(front_hwnd) & WS_EX_NOACTIVATE), "a window a click activates again is not");

    // MARK: Errors
    wsu_window_set_pointer_pass_through(drawn, static_cast<WSUPointerPassThrough>(7));
    check(std::strstr(wsu_last_error_message(), "unknown mode") != nullptr, "an unknown mode is refused: %s",
          wsu_last_error_message());
    wsu_window_close(drawn);
    wsu_window_close(back);
    wsu_window_set_opaque(drawn, false);
    check(std::strstr(wsu_last_error_message(), "closed") != nullptr, "a closed window refuses: %s", wsu_last_error_message());
    check(!wsu_window_takes_pointer_at(drawn, {40, 40}), "and takes no pointer");
    wsu_release(drawn);
    wsu_release(back);
    wsu_window_close(clear);
    wsu_release(clear);
}

} // namespace bridge_tests
