// Revision2BTests.cpp: version 2 of the header for controls, fields, text,
// menus, alerts, accessibility and rendering (work package 3.16B).
//
// As everywhere in the bridge's tests: windows are the test's own, shown
// without activation; controls are operated through `wsu_testing_control`
// (their UI Automation patterns), presses through `wsu_testing_pointer`,
// keys are messages posted to the test window's own input window (with
// this thread's keyboard state saying which modifiers are held, put back
// after), and UI Automation searches start at the test's own windows. The
// clipboard is saved and put back (ClipboardTests.cpp).
#include "TestSupport.h"

namespace bridge_tests {

namespace {

template <typename F> F testing(const char *name)
{
    return reinterpret_cast<F>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), name));
}

using TestingPointer = WSUStatus (*)(WSUWindow, int32_t, WSUPoint, uint32_t);
using TestingControl = WSUStatus (*)(WSUElement, int32_t, double);
using TestingScrollBars = int32_t (*)(WSUElement);
using TestingFieldOffset = WSUStatus (*)(WSUElement, WSUPoint *);
using TestingMenu = WSUStatus (*)(WSUMenu, int32_t, uint64_t);
using TestingMenuItem = int32_t (*)(WSUMenu, int32_t, char *, int32_t);
using TestingAlert = int32_t (*)(WSUAlertSession, int32_t, uint32_t, uint32_t, char *, int32_t);

WSUStatus operate(WSUElement element, int32_t action, double value = 0)
{
    static auto function = testing<TestingControl>("wsu_testing_control");
    return function(element, action, value);
}

void pointer(WSUWindow window, int32_t action, WSUPoint point, uint32_t button = WSUPointerButtonPrimary)
{
    static auto function = testing<TestingPointer>("wsu_testing_pointer");
    function(window, action, point, button);
}

std::vector<std::string> g_events;

std::string take()
{
    std::string text;
    for (auto const &entry : g_events) text += (text.empty() ? "" : ",") + entry;
    g_events.clear();
    return text;
}

std::string number(double value)
{
    char buffer[32];
    std::snprintf(buffer, sizeof buffer, "%g", value);
    return buffer;
}

/// Control callbacks logging "name:event".
WSUControlCallbacks logging(const char *name)
{
    WSUControlCallbacks c{};
    c.context = const_cast<char *>(name);
    c.activated = [](void *x) { g_events.push_back(std::string(static_cast<const char *>(x)) + ":activated"); };
    c.value_changed = [](void *x, double v) {
        g_events.push_back(std::string(static_cast<const char *>(x)) + ":value=" + number(v));
    };
    return c;
}

WSUElement make(WSUElement parent, WSUElementKind kind, WSURect frame, const char *name = nullptr)
{
    WSUElement element = wsu_element_create(kind);
    wsu_element_set_frame(element, frame);
    if (name)
    {
        WSUControlCallbacks callbacks = logging(name);
        wsu_control_set_callbacks(element, &callbacks);
    }
    wsu_element_insert_child(parent, element, -1);
    wsu_release(element);
    return element;
}

WSUWindow own_window(const char *title, WSUSize size)
{
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, title);
    wsu_window_set_content_size(window, size);
    wsu_window_set_frame(window, {80, 80, wsu_window_frame(window).width, wsu_window_frame(window).height});
    wsu_window_show(window, false);
    return window;
}

HWND input_site(const wchar_t *title)
{
    return own_input_site(find_own_window(nullptr, title));
}

/// Posts a key to this process's own input window: not system input. The
/// modifiers are this thread's keyboard state while it is handled, put back
/// after.
Task post_key(HWND input, UINT key, uint32_t modifiers = 0)
{
    BYTE saved[256] = {};
    GetKeyboardState(saved);
    if (modifiers)
    {
        BYTE state[256];
        std::memcpy(state, saved, sizeof state);
        if (modifiers & WSUModifierControl) state[VK_CONTROL] = state[VK_LCONTROL] = 0x80;
        if (modifiers & WSUModifierShift) state[VK_SHIFT] = state[VK_LSHIFT] = 0x80;
        SetKeyboardState(state);
    }
    const LPARAM scan = static_cast<LPARAM>(MapVirtualKeyW(key, MAPVK_VK_TO_VSC)) << 16;
    post_to_own(input, WM_KEYDOWN, key, scan | 1);
    post_to_own(input, WM_KEYUP, key, scan | 0xC0000001);
    co_await Delay{300};
    if (modifiers) SetKeyboardState(saved);
}

Task wait_until(std::function<bool()> done, int milliseconds)
{
    for (int waited = 0; waited < milliseconds && !done(); waited += 50) co_await Delay{50};
}

/// An image's pixels, BGRA8 premultiplied.
Pixels image_pixels(WSUImage image)
{
    Pixels result;
    if (!image) return result;
    wsu_image_read_pixels(
        image,
        [](void *c, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride) {
            auto r = static_cast<Pixels *>(c);
            r->ok = true;
            r->width = width;
            r->height = height;
            r->stride = stride;
            r->data.assign(pixels, pixels + static_cast<size_t>(stride) * height);
        },
        &result);
    const WSUSize size = wsu_image_size(image);
    result.scale = size.width > 0 ? result.width / size.width : 1;
    dump(result);
    return result;
}

std::string text_of(WSURect r)
{
    char buffer[96];
    std::snprintf(buffer, sizeof buffer, "(%.2f, %.2f, %.2f, %.2f)", r.x, r.y, r.width, r.height);
    return buffer;
}

std::string text_of(WSUInsets i)
{
    char buffer[96];
    std::snprintf(buffer, sizeof buffer, "(top %.2f, leading %.2f, bottom %.2f, trailing %.2f)", i.top, i.leading, i.bottom,
                  i.trailing);
    return buffer;
}

bool same(WSUInsets a, WSUInsets b, double tolerance = 1e-6)
{
    return std::abs(a.top - b.top) <= tolerance && std::abs(a.leading - b.leading) <= tolerance &&
           std::abs(a.bottom - b.bottom) <= tolerance && std::abs(a.trailing - b.trailing) <= tolerance;
}

WSUTextRun run_of(std::string const &text, WSUFont font, WSUColor color = black)
{
    WSUTextRun run{};
    run.length = text.size();
    run.font = font;
    run.color = color;
    return run;
}

WSUFont font_of(double size)
{
    WSUFontDescription description{};
    description.size = size;
    description.weight = 400;
    return wsu_font_create(&description);
}

} // namespace

// MARK: Drawing: miter limits and angular gradients (notes 108 and 109)

namespace {

/// How far above the apex of a sharp join (its half-angle's sine is 1/4, so
/// Core Graphics's miter ratio is 4) the stroke reaches, in points, drawn
/// with a line width of 8 and `limit`; and the same for a shape element.
double miter_reach(Pixels const &p, double apex_x, double apex_y)
{
    // The topmost inked pixel in the apex's column.
    double top = apex_y;
    for (double y = apex_y; y > 0; y -= 0.125)
        if (p.at(apex_x, y).a > 128) top = y;
    return apex_y - top;
}

WSUPath sharp_join()
{
    // Apex at (50, 40), arms 60 long at a half-angle whose sine is 1/4.
    const double s = 0.25, c = std::sqrt(1 - s * s);
    WSUPath path = wsu_path_create();
    wsu_path_move_to(path, {50 - 60 * s, 40 + 60 * c});
    wsu_path_line_to(path, {50, 40});
    wsu_path_line_to(path, {50 + 60 * s, 40 + 60 * c});
    return path;
}

} // namespace

Task scenario_drawing_v2()
{
    // A join whose miter ratio (Core Graphics's: miter length over line
    // width, 1 / sin of the half-angle) is 4: the full miter reaches 16
    // points above the apex with a line width of 8.
    WSUPath path = sharp_join();
    WSUPaint ink = solid(black);
    struct Case
    {
        double limit;
        const char *what;
    } cases[] = {{4.4, "just inside the limit"}, {3.6, "just outside"}, {2.0, "well outside"}};
    double reach[3] = {};
    for (int i = 0; i < 3; ++i)
    {
        WSUElement canvas = wsu_element_create(WSUElementCanvas);
        wsu_element_set_frame(canvas, {0, 0, 100, 110});
        WSUStrokeStyle style{8, WSULineCapButt, WSULineJoinMiter, cases[i].limit, nullptr, 0, 0};
        wsu_canvas_begin(canvas, {100, 110});
        wsu_canvas_stroke(canvas, path, &ink, &style);
        wsu_canvas_end(canvas);
        WSUImage image = wsu_canvas_snapshot(canvas, 4);
        Pixels p = image_pixels(image);
        reach[i] = miter_reach(p, 50, 40);
        log("  miter limit %.1f (%s): the join reaches %.2f points above the apex\n", cases[i].limit, cases[i].what, reach[i]);
        wsu_release(image);
        wsu_release(canvas);
    }
    check(std::abs(reach[0] - 16) < 0.75, "just inside Core Graphics's limit, the whole miter is drawn (%.2f of 16)", reach[0]);
    check(reach[1] < 16 - 0.75, "just outside it, the join is cut off (%.2f of 16)", reach[1]);
    check(reach[2] < 9, "well outside, it is cut off well short of the tip (%.2f)", reach[2]);

    // A shape element cuts the same join at the same place.
    for (int i = 0; i < 3; ++i)
    {
        WSUElement shape = wsu_element_create(WSUElementShape);
        wsu_element_set_frame(shape, {0, 0, 100, 110});
        WSUStrokeStyle style{8, WSULineCapButt, WSULineJoinMiter, cases[i].limit, nullptr, 0, 0};
        WSUPaint none{};
        wsu_shape_set(shape, path, &none, false, &ink, &style);
        stage_add(shape);
        co_await Delay{100};
        Pixels p = co_await Render{shape, 100};
        const double shape_reach = miter_reach(p, 50, 40);
        check(std::abs(shape_reach - reach[i]) < 0.75, "a shape element %s reaches as far as the canvas (%.2f, %.2f)",
              cases[i].what, shape_reach, reach[i]);
        stage_clear(shape);
    }
    wsu_release(path);

    // An angular gradient interpolates with straight alpha: half way from a
    // transparent red to an opaque blue is a half-transparent purple.
    WSUGradientStop stops[] = {{{1, 0, 0, 0}, 0}, {{0, 0, 1, 1}, 1}};
    WSUPaint angular{};
    angular.kind = WSUPaintAngularGradient;
    angular.stops = stops;
    angular.stop_count = 2;
    angular.start = {0.5, 0.5};
    WSUElement canvas = wsu_element_create(WSUElementCanvas);
    WSUPath square = rect_path({0, 0, 100, 100});
    wsu_canvas_begin(canvas, {100, 100});
    wsu_canvas_fill(canvas, square, &angular, false);
    wsu_canvas_end(canvas);
    WSUImage image = wsu_canvas_snapshot(canvas, 1);
    Pixels p = image_pixels(image);
    // Half a turn from +x: straight down the left of the centre... the point
    // at angle pi (left of the centre) is half way along the stops.
    auto mid = p.at(10, 50.5);
    check(std::abs(mid.a - 128) < 12 && mid.r > 40 && std::abs(mid.r - mid.b) < 16,
          "half way, a transparent red still tints the blue: %s", describe(mid).c_str());
    wsu_release(image);
    wsu_release(canvas);
    wsu_release(square);
}

} // namespace bridge_tests
