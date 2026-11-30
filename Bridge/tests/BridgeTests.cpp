// BridgeTests.cpp: automated tests for WSUBridge.dll.
//
// Starts the app through the bridge, runs every scenario from `launched`,
// and exits the process with 0 when all checks pass, 1 otherwise. Output is
// checked with wsu_element_render, which renders in-process; nothing here
// captures the screen or synthesizes real input.
//
//   BridgeTests.exe                 run every scenario
//   BridgeTests.exe frames text     run the named scenarios
//   BridgeTests.exe --thread-violation
//       calls a UI-thread function from another thread; a Debug bridge must
//       end the process with a fail-fast (0xC0000409)
#include <windows.h>
#include <psapi.h>
#include <UIAutomation.h>

#include <atomic>
#include <cmath>
#include <coroutine>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <functional>
#include <string>
#include <thread>
#include <vector>

#include "WSUBridge.h"

int g_appearance_changes = 0;

namespace {

// MARK: Checks

int g_failures = 0;
int g_checks = 0;
std::string g_scenario;

void log(const char *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    std::vfprintf(stdout, format, arguments);
    va_end(arguments);
    std::fflush(stdout);
}

bool check(bool condition, const char *format, ...)
{
    ++g_checks;
    char message[1024];
    va_list arguments;
    va_start(arguments, format);
    std::vsnprintf(message, sizeof message, format, arguments);
    va_end(arguments);
    if (!condition)
    {
        ++g_failures;
        log("  FAIL [%s] %s\n", g_scenario.c_str(), message);
    }
    else
    {
        log("  ok   %s\n", message);
    }
    return condition;
}

// MARK: Coroutines

struct Task
{
    struct promise_type
    {
        std::coroutine_handle<> continuation;
        Task get_return_object() { return Task{std::coroutine_handle<promise_type>::from_promise(*this)}; }
        std::suspend_always initial_suspend() noexcept { return {}; }
        struct Final
        {
            bool await_ready() noexcept { return false; }
            std::coroutine_handle<> await_suspend(std::coroutine_handle<promise_type> handle) noexcept
            {
                auto next = handle.promise().continuation;
                return next ? next : std::noop_coroutine();
            }
            void await_resume() noexcept {}
        };
        Final final_suspend() noexcept { return {}; }
        void return_void() {}
        void unhandled_exception() { std::terminate(); }
    };
    std::coroutine_handle<promise_type> handle;
    explicit Task(std::coroutine_handle<promise_type> h) : handle(h) {}
    Task(Task &&other) noexcept : handle(other.handle) { other.handle = {}; }
    ~Task()
    {
        if (handle) handle.destroy();
    }
    bool await_ready() { return false; }
    std::coroutine_handle<> await_suspend(std::coroutine_handle<> awaiting)
    {
        handle.promise().continuation = awaiting;
        return handle;
    }
    void await_resume() {}
    void start() { handle.resume(); }
};

void resume_from_post(void *context)
{
    std::coroutine_handle<>::from_address(context).resume();
}

/// Resumes after the UI loop has had a turn.
struct NextTurn
{
    bool await_ready() { return false; }
    void await_suspend(std::coroutine_handle<> handle) { wsu_post(resume_from_post, handle.address()); }
    void await_resume() {}
};

/// Resumes on the UI thread after `milliseconds`.
struct Delay
{
    int milliseconds;
    bool await_ready() { return false; }
    void await_suspend(std::coroutine_handle<> handle)
    {
        std::thread([handle, ms = milliseconds] {
            Sleep(static_cast<DWORD>(ms));
            wsu_post(resume_from_post, handle.address());
        }).detach();
    }
    void await_resume() {}
};

struct Pixels
{
    std::vector<uint8_t> data;
    int width = 0, height = 0, stride = 0;
    bool ok = false;
    /// Pixels per point, from the element's width in points.
    double scale = 1;

    struct Color
    {
        int b, g, r, a;
    };
    Color at_pixel(int x, int y) const
    {
        if (!ok || x < 0 || y < 0 || x >= width || y >= height) return {-1, -1, -1, -1};
        const uint8_t *p = data.data() + static_cast<size_t>(y) * stride + static_cast<size_t>(x) * 4;
        return {p[0], p[1], p[2], p[3]};
    }
    /// The pixel under a point given in the element's coordinates.
    Color at(double x, double y) const
    {
        return at_pixel(static_cast<int>(std::floor(x * scale)), static_cast<int>(std::floor(y * scale)));
    }
};

std::string describe(Pixels::Color c)
{
    char text[64];
    std::snprintf(text, sizeof text, "rgba(%d,%d,%d,%d)", c.r, c.g, c.b, c.a);
    return text;
}

/// With WSU_TEST_DUMP set to a directory, every render is saved there as a
/// numbered BMP, for looking at failures.
void dump(Pixels const &p)
{
    static int counter = 0;
    char directory[MAX_PATH];
    if (!GetEnvironmentVariableA("WSU_TEST_DUMP", directory, MAX_PATH)) return;
    char path[MAX_PATH + 64];
    std::snprintf(path, sizeof path, "%s\\%03d-%s.bmp", directory, counter++, g_scenario.c_str());
    FILE *file = std::fopen(path, "wb");
    if (!file) return;
    BITMAPFILEHEADER header{};
    BITMAPINFOHEADER info{};
    info.biSize = sizeof info;
    info.biWidth = p.width;
    info.biHeight = -p.height;
    info.biPlanes = 1;
    info.biBitCount = 32;
    header.bfType = 0x4D42;
    header.bfOffBits = sizeof header + sizeof info;
    header.bfSize = header.bfOffBits + static_cast<DWORD>(p.width) * p.height * 4;
    std::fwrite(&header, sizeof header, 1, file);
    std::fwrite(&info, sizeof info, 1, file);
    for (int y = 0; y < p.height; ++y) std::fwrite(p.data.data() + static_cast<size_t>(y) * p.stride, 4, p.width, file);
    std::fclose(file);
}

bool close_to(Pixels::Color c, int r, int g, int b, int a = 255, int tolerance = 6)
{
    return std::abs(c.r - r) <= tolerance && std::abs(c.g - g) <= tolerance && std::abs(c.b - b) <= tolerance &&
           std::abs(c.a - a) <= tolerance;
}

struct Render
{
    WSUElement element;
    double width_points;
    Pixels result;
    std::coroutine_handle<> handle;

    bool await_ready() { return false; }
    void await_suspend(std::coroutine_handle<> h)
    {
        handle = h;
        wsu_element_render(element, &Render::receive, this);
    }
    Pixels await_resume() { return std::move(result); }

    static void receive(void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride)
    {
        auto self = static_cast<Render *>(context);
        if (pixels)
        {
            self->result.ok = true;
            self->result.width = width;
            self->result.height = height;
            self->result.stride = stride;
            self->result.data.assign(pixels, pixels + static_cast<size_t>(stride) * height);
            self->result.scale = self->width_points > 0 ? width / self->width_points : 1;
            dump(self->result);
        }
        else
        {
            log("  render failed: %s\n", wsu_last_error_message());
        }
        self->handle.resume();
    }
};

// MARK: Helpers

constexpr WSUColor red{1, 0, 0, 1}, green{0, 1, 0, 1}, blue{0, 0, 1, 1}, white{1, 1, 1, 1}, black{0, 0, 0, 1};

/// A hidden window that hosts elements for rendering. Never shown.
WSUWindow g_stage = nullptr;

WSUElement container(WSURect frame, WSUColor background)
{
    WSUElement element = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(element, frame);
    wsu_element_set_background(element, background);
    return element;
}

/// Adds `element` to the stage's root, taking over the caller's reference.
void stage_add(WSUElement element)
{
    wsu_element_insert_child(wsu_window_root(g_stage), element, -1);
    wsu_release(element);
}

void stage_clear(WSUElement element)
{
    wsu_element_remove_from_parent(element);
}

WSUPath rect_path(WSURect rect)
{
    WSUPath path = wsu_path_create();
    wsu_path_add_rect(path, rect);
    return path;
}

WSUPaint solid(WSUColor color)
{
    WSUPaint paint{};
    paint.kind = WSUPaintColor;
    paint.color = color;
    return paint;
}

// MARK: Scenarios

Task scenario_frames()
{
    // A white board with two coloured containers at known frames.
    WSUElement board = container({0, 0, 200, 150}, white);
    WSUElement a = container({10, 10, 50, 40}, red);
    WSUElement b = container({100, 60, 60, 50}, blue);
    wsu_element_insert_child(board, a, -1);
    wsu_element_insert_child(board, b, -1);
    wsu_release(a);
    wsu_release(b);
    stage_add(board);
    Pixels p = co_await Render{board, 200};
    check(p.ok, "render produced pixels (%dx%d, %.2f px/pt)", p.width, p.height, p.scale);
    check(close_to(p.at(35, 30), 255, 0, 0), "inside A is red: %s", describe(p.at(35, 30)).c_str());
    check(close_to(p.at(11, 11), 255, 0, 0), "A's top-left corner is red: %s", describe(p.at(11, 11)).c_str());
    check(close_to(p.at(58.5, 48.5), 255, 0, 0), "A's bottom-right corner is red: %s", describe(p.at(58.5, 48.5)).c_str());
    check(close_to(p.at(61, 30), 255, 255, 255), "just right of A is white: %s", describe(p.at(61, 30)).c_str());
    check(close_to(p.at(35, 51), 255, 255, 255), "just below A is white: %s", describe(p.at(35, 51)).c_str());
    check(close_to(p.at(9, 9), 255, 255, 255), "just above-left of A is white: %s", describe(p.at(9, 9)).c_str());
    check(close_to(p.at(130, 85), 0, 0, 255), "inside B is blue: %s", describe(p.at(130, 85)).c_str());
    check(close_to(p.at(99, 85), 255, 255, 255), "just left of B is white: %s", describe(p.at(99, 85)).c_str());
    check(close_to(p.at(130, 111), 255, 255, 255), "just below B is white: %s", describe(p.at(130, 111)).c_str());
    check(close_to(p.at(190, 140), 255, 255, 255), "far corner is white: %s", describe(p.at(190, 140)).c_str());
    check(p.width == static_cast<int>(std::lround(200 * p.scale)) && p.height == static_cast<int>(std::lround(150 * p.scale)),
          "render size matches the frame at the window scale (%dx%d)", p.width, p.height);

    // Moving a frame moves the drawing.
    wsu_element_set_frame(b, {0, 100, 60, 50});
    p = co_await Render{board, 200};
    check(close_to(p.at(30, 125), 0, 0, 255) && close_to(p.at(130, 85), 255, 255, 255),
          "a new frame moves the element: %s, %s", describe(p.at(30, 125)).c_str(), describe(p.at(130, 85)).c_str());

    // Converting to window coordinates follows frames.
    WSUPoint w = wsu_element_convert_to_window(b, {5, 6});
    check(std::abs(w.x - 5) < 1e-9 && std::abs(w.y - 106) < 1e-9, "convert_to_window gives (%.1f, %.1f)", w.x, w.y);
    check(wsu_element_window(b) == g_stage, "element_window finds the stage window");

    // A render covers exactly the element's frame, in its own coordinates,
    // even when it has no background and its children overflow it.
    WSUElement clear = container({0, 0, 40, 40}, {0, 0, 0, 0});
    WSUElement inner = container({10, 10, 10, 10}, green);
    WSUElement overflow = container({30, 30, 30, 30}, red);
    wsu_element_insert_child(clear, inner, -1);
    wsu_element_insert_child(clear, overflow, -1);
    wsu_release(inner);
    wsu_release(overflow);
    wsu_element_insert_child(board, clear, -1);
    wsu_element_set_transform(clear, {1, 0, 0, 1, 100, 0});
    p = co_await Render{clear, 40};
    check(p.ok && p.width == static_cast<int>(std::lround(40 * p.scale)), "a transparent element renders at its frame size (%dx%d)",
          p.width, p.height);
    check(close_to(p.at(15, 15), 0, 255, 0) && p.at(5, 5).a == 0 && close_to(p.at(35, 35), 255, 0, 0),
          "children land at their frames: %s %s %s", describe(p.at(15, 15)).c_str(), describe(p.at(5, 5)).c_str(),
          describe(p.at(35, 35)).c_str());
    p = co_await Render{board, 200};
    check(close_to(p.at(115, 15), 0, 255, 0), "rendering it did not disturb its transform: %s", describe(p.at(115, 15)).c_str());
    wsu_element_remove_from_parent(clear);

    // An element in no window is rendered too.
    p = co_await Render{clear, 40};
    check(p.ok && close_to(p.at(15, 15), 0, 255, 0), "a detached element renders: %s", describe(p.at(15, 15)).c_str());
    wsu_element_insert_child(board, clear, -1);
    check(std::strlen(wsu_last_error_message()) == 0 || std::strstr(wsu_last_error_message(), "insert") == nullptr,
          "and can be inserted afterwards");
    wsu_release(clear);
    stage_clear(board);

    // Children reaching outside the frame on any side do not shift the
    // render, and one wholly outside does not matter.
    WSUElement framed = container({0, 0, 100, 50}, white);
    WSUElement left = container({-10, 10, 20, 20}, blue);
    WSUElement right = container({90, 30, 30, 30}, red);
    WSUElement far_away = container({-5000, -5000, 10, 10}, green);
    wsu_element_insert_child(framed, left, -1);
    wsu_element_insert_child(framed, right, -1);
    wsu_element_insert_child(framed, far_away, -1);
    wsu_release(left);
    wsu_release(right);
    wsu_release(far_away);
    stage_add(framed);
    p = co_await Render{framed, 100};
    check(p.ok && p.width == static_cast<int>(std::lround(100 * p.scale)), "overflowing children: the render is the frame (%dx%d)",
          p.width, p.height);
    check(close_to(p.at(1, 15), 0, 0, 255) && close_to(p.at(11, 15), 255, 255, 255) && close_to(p.at(5, 5), 255, 255, 255),
          "a child over the left edge is cut at the frame: %s %s %s", describe(p.at(1, 15)).c_str(),
          describe(p.at(11, 15)).c_str(), describe(p.at(5, 5)).c_str());
    check(close_to(p.at(95, 45), 255, 0, 0) && close_to(p.at(85, 45), 255, 255, 255),
          "a child over the bottom-right corner is cut at the frame: %s %s", describe(p.at(95, 45)).c_str(),
          describe(p.at(85, 45)).c_str());
    stage_clear(framed);
}

Task scenario_stacking()
{
    WSUElement board = container({0, 0, 200, 100}, white);
    WSUElement first = container({20, 20, 60, 60}, red);
    WSUElement second = container({50, 20, 60, 60}, green);
    wsu_element_insert_child(board, first, -1);
    wsu_element_insert_child(board, second, -1);
    stage_add(board);
    Pixels p = co_await Render{board, 200};
    check(close_to(p.at(65, 50), 0, 255, 0), "a later child draws above an earlier one: %s", describe(p.at(65, 50)).c_str());

    // Re-inserting at index 0 moves the green one below.
    wsu_element_insert_child(board, second, 0);
    p = co_await Render{board, 200};
    check(close_to(p.at(65, 50), 255, 0, 0), "inserting at index 0 puts it below: %s", describe(p.at(65, 50)).c_str());

    // Opacity.
    WSUElement half = container({130, 20, 40, 40}, black);
    wsu_element_set_opacity(half, 0.5);
    wsu_element_insert_child(board, half, -1);
    p = co_await Render{board, 200};
    auto c = p.at(150, 40);
    check(close_to(c, 128, 128, 128, 255, 8), "black at opacity 0.5 over white is mid grey: %s", describe(c).c_str());

    // Hidden.
    wsu_element_set_hidden(half, true);
    p = co_await Render{board, 200};
    check(close_to(p.at(150, 40), 255, 255, 255), "a hidden element does not draw: %s", describe(p.at(150, 40)).c_str());
    wsu_element_set_hidden(half, false);
    p = co_await Render{board, 200};
    check(close_to(p.at(150, 40), 128, 128, 128, 255, 8), "unhiding brings it back: %s", describe(p.at(150, 40)).c_str());

    // Transform: translate, then scale about the frame's top-left corner.
    WSUElement moved = container({0, 0, 10, 10}, blue);
    wsu_element_insert_child(board, moved, -1);
    wsu_element_set_transform(moved, {1, 0, 0, 1, 180, 85});
    p = co_await Render{board, 200};
    check(close_to(p.at(185, 90), 0, 0, 255) && close_to(p.at(5, 5), 255, 255, 255),
          "a translation moves it: %s at (185,90), %s at (5,5)", describe(p.at(185, 90)).c_str(), describe(p.at(5, 5)).c_str());
    wsu_element_set_frame(moved, {5, 5, 10, 10});
    wsu_element_set_transform(moved, {2, 0, 0, 2, 0, 0});
    p = co_await Render{board, 200};
    check(close_to(p.at(23, 23), 0, 0, 255) && close_to(p.at(4, 4), 255, 255, 255) && close_to(p.at(26, 10), 255, 255, 255),
          "a scale of 2 grows it from its top-left corner: (23,23) %s, (4,4) %s, (26,10) %s", describe(p.at(23, 23)).c_str(),
          describe(p.at(4, 4)).c_str(), describe(p.at(26, 10)).c_str());
    check(close_to(p.at(26, 26), 255, 255, 255) || close_to(p.at(26, 26), 255, 0, 0),
          "it ends at 25 points: (26,26) %s", describe(p.at(26, 26)).c_str());
    WSUPoint w = wsu_element_convert_to_window(moved, {10, 10});
    check(std::abs(w.x - 25) < 1e-9 && std::abs(w.y - 25) < 1e-9, "convert_to_window applies the transform: (%.1f, %.1f)", w.x, w.y);
    wsu_element_set_transform(moved, {0, 1, -1, 0, 0, 0}); // a quarter turn: x' = -y, y' = x
    p = co_await Render{board, 200};
    check(close_to(p.at(2, 10), 0, 0, 255), "a rotation turns it about its corner: (2,10) %s", describe(p.at(2, 10)).c_str());

    wsu_release(first);
    wsu_release(second);
    wsu_release(half);
    wsu_release(moved);
    stage_clear(board);
}

Task scenario_clip()
{
    WSUElement board = container({0, 0, 300, 100}, white);
    stage_add(board);

    // A rounded rectangle: corners clipped, centre not.
    WSUElement rounded = container({0, 0, 100, 100}, red);
    WSUPath shape = wsu_path_create();
    wsu_path_add_rounded_rect(shape, {0, 0, 100, 100}, {30, 30}, false);
    wsu_element_set_clip(rounded, shape);
    wsu_release(shape);
    // A child that would cover the corner is clipped too.
    WSUElement child = container({0, 0, 20, 20}, blue);
    wsu_element_insert_child(rounded, child, -1);
    wsu_release(child);
    wsu_element_insert_child(board, rounded, -1);

    // A general path: a triangle pointing up.
    WSUElement triangle = container({100, 0, 100, 100}, green);
    WSUPath tri = wsu_path_create();
    wsu_path_move_to(tri, {50, 0});
    wsu_path_line_to(tri, {100, 100});
    wsu_path_line_to(tri, {0, 100});
    wsu_path_close(tri);
    wsu_element_set_clip(triangle, tri);
    wsu_release(tri);
    wsu_element_insert_child(board, triangle, -1);

    // A continuous-corner rounded rectangle goes through the general path.
    WSUElement squircle = container({200, 0, 100, 100}, blue);
    WSUPath smooth = wsu_path_create();
    wsu_path_add_rounded_rect(smooth, {0, 0, 100, 100}, {25, 25}, true);
    wsu_element_set_clip(squircle, smooth);
    wsu_release(smooth);
    wsu_element_insert_child(board, squircle, -1);

    Pixels p = co_await Render{board, 300};
    check(close_to(p.at(2, 2), 255, 255, 255), "rounded clip: corner pixel is clipped: %s", describe(p.at(2, 2)).c_str());
    check(close_to(p.at(97, 97), 255, 255, 255), "rounded clip: opposite corner is clipped: %s", describe(p.at(97, 97)).c_str());
    check(close_to(p.at(50, 50), 255, 0, 0), "rounded clip: centre is not: %s", describe(p.at(50, 50)).c_str());
    check(close_to(p.at(50, 2), 255, 0, 0), "rounded clip: the middle of an edge is not: %s", describe(p.at(50, 2)).c_str());
    check(close_to(p.at(15, 15), 0, 0, 255), "rounded clip: a child inside the curve shows: %s", describe(p.at(15, 15)).c_str());
    check(close_to(p.at(4, 4), 255, 255, 255), "rounded clip: a child is clipped at the corner: %s", describe(p.at(4, 4)).c_str());
    check(close_to(p.at(150, 80), 0, 255, 0), "path clip: inside the triangle: %s", describe(p.at(150, 80)).c_str());
    check(close_to(p.at(110, 10), 255, 255, 255), "path clip: outside the triangle: %s", describe(p.at(110, 10)).c_str());
    check(close_to(p.at(190, 10), 255, 255, 255), "path clip: outside on the other side: %s", describe(p.at(190, 10)).c_str());
    check(close_to(p.at(250, 50), 0, 0, 255), "continuous corners: centre shows: %s", describe(p.at(250, 50)).c_str());
    check(close_to(p.at(201, 1), 255, 255, 255), "continuous corners: corner is clipped: %s", describe(p.at(201, 1)).c_str());

    // A rectangle clip and removing a clip.
    WSUPath half = rect_path({0, 0, 50, 100});
    wsu_element_set_clip(triangle, half);
    wsu_release(half);
    p = co_await Render{board, 300};
    check(close_to(p.at(110, 10), 0, 255, 0) && close_to(p.at(160, 50), 255, 255, 255),
          "rect clip keeps the left half: %s, %s", describe(p.at(110, 10)).c_str(), describe(p.at(160, 50)).c_str());
    wsu_element_set_clip(rounded, nullptr);
    p = co_await Render{board, 300};
    check(close_to(p.at(2, 2), 0, 0, 255), "removing the clip shows the corner again: %s", describe(p.at(2, 2)).c_str());

    wsu_release(rounded);
    wsu_release(triangle);
    wsu_release(squircle);
    stage_clear(board);
}

Task scenario_shapes()
{
    WSUElement board = container({0, 0, 400, 100}, white);
    stage_add(board);

    // Fill.
    WSUElement filled = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(filled, {0, 0, 100, 100});
    WSUPath square = rect_path({20, 20, 60, 60});
    WSUPaint fill = solid(green);
    wsu_shape_set(filled, square, &fill, false, nullptr, nullptr);
    wsu_element_insert_child(board, filled, -1);

    // Stroke 10 points wide, centred on the outline.
    WSUElement stroked = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(stroked, {100, 0, 100, 100});
    WSUPaint none{};
    WSUPaint stroke = solid(blue);
    WSUStrokeStyle style{10, WSULineCapButt, WSULineJoinMiter, 10, nullptr, 0, 0};
    wsu_shape_set(stroked, square, &none, false, &stroke, &style);
    wsu_element_insert_child(board, stroked, -1);

    // Even-odd: two nested squares wound the same way.
    WSUPath nested = wsu_path_create();
    wsu_path_add_rect(nested, {10, 10, 80, 80});
    wsu_path_add_rect(nested, {30, 30, 40, 40});
    WSUElement even = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(even, {200, 0, 100, 100});
    WSUPaint dark = solid(black);
    wsu_shape_set(even, nested, &dark, true, nullptr, nullptr);
    wsu_element_insert_child(board, even, -1);
    WSUElement nonzero = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(nonzero, {300, 0, 100, 100});
    wsu_shape_set(nonzero, nested, &dark, false, nullptr, nullptr);
    wsu_element_insert_child(board, nonzero, -1);

    Pixels p = co_await Render{board, 400};
    check(close_to(p.at(50, 50), 0, 255, 0), "fill: inside is green: %s", describe(p.at(50, 50)).c_str());
    check(close_to(p.at(15, 50), 255, 255, 255), "fill: outside is white: %s", describe(p.at(15, 50)).c_str());
    check(close_to(p.at(120, 50), 0, 0, 255), "stroke: on the outline: %s", describe(p.at(120, 50)).c_str());
    check(close_to(p.at(116, 50), 0, 0, 255), "stroke: 4 points outside the outline: %s", describe(p.at(116, 50)).c_str());
    check(close_to(p.at(124, 50), 0, 0, 255), "stroke: 4 points inside the outline: %s", describe(p.at(124, 50)).c_str());
    check(close_to(p.at(113, 50), 255, 255, 255), "stroke: 7 points outside is clear: %s", describe(p.at(113, 50)).c_str());
    check(close_to(p.at(127, 50), 255, 255, 255), "stroke: 7 points inside is clear: %s", describe(p.at(127, 50)).c_str());
    check(close_to(p.at(150, 50), 255, 255, 255), "stroke: no fill in the middle: %s", describe(p.at(150, 50)).c_str());
    check(close_to(p.at(220, 50), 0, 0, 0), "even-odd: the ring is filled: %s", describe(p.at(220, 50)).c_str());
    check(close_to(p.at(250, 50), 255, 255, 255), "even-odd: the hole is empty: %s", describe(p.at(250, 50)).c_str());
    check(close_to(p.at(350, 50), 0, 0, 0), "non-zero: the same path has no hole: %s", describe(p.at(350, 50)).c_str());

    // A two-stop linear gradient from red at the left to blue at the right.
    WSUGradientStop stops[2] = {{red, 0}, {blue, 1}};
    WSUPaint gradient{};
    gradient.kind = WSUPaintLinearGradient;
    gradient.stops = stops;
    gradient.stop_count = 2;
    gradient.start = {0, 0.5};
    gradient.end = {1, 0.5};
    WSUPath whole = rect_path({0, 0, 100, 100});
    wsu_shape_set(filled, whole, &gradient, false, nullptr, nullptr);
    p = co_await Render{board, 400};
    auto left = p.at(1, 50), right = p.at(98.5, 50), middle = p.at(50, 50);
    check(close_to(left, 255, 0, 0, 255, 10), "gradient: red at the start: %s", describe(left).c_str());
    check(close_to(right, 0, 0, 255, 255, 10), "gradient: blue at the end: %s", describe(right).c_str());
    check(middle.r > 90 && middle.r < 165 && middle.b > 90 && middle.b < 165, "gradient: a mix in the middle: %s",
          describe(middle).c_str());

    // The gradient's unit points span the frame: a vertical one in a shape
    // whose path covers only the lower half still starts red at the top.
    gradient.start = {0.5, 0};
    gradient.end = {0.5, 1};
    WSUPath lower = rect_path({0, 50, 100, 50});
    wsu_shape_set(filled, lower, &gradient, false, nullptr, nullptr);
    p = co_await Render{board, 400};
    auto top_of_lower = p.at(50, 51), bottom = p.at(50, 99);
    check(top_of_lower.r > 100 && top_of_lower.b > 100, "gradient maps to the frame, not the path: %s at y=51",
          describe(top_of_lower).c_str());
    check(close_to(bottom, 0, 0, 255, 255, 12), "gradient: blue at the frame's bottom: %s", describe(bottom).c_str());

    // Radial and angular gradients draw something sensible.
    WSUPaint radial{};
    radial.kind = WSUPaintRadialGradient;
    radial.stops = stops;
    radial.stop_count = 2;
    radial.start = radial.end = {0.5, 0.5};
    radial.end_radius = 50;
    wsu_shape_set(stroked, whole, &radial, false, nullptr, nullptr);
    WSUPaint angular{};
    angular.kind = WSUPaintAngularGradient;
    angular.stops = stops;
    angular.stop_count = 2;
    angular.start = {0.5, 0.5};
    angular.end = {1, 0.5};
    wsu_shape_set(even, whole, &angular, false, nullptr, nullptr);
    WSUPaint material{};
    material.kind = WSUPaintMaterial;
    material.material_thickness = 2;
    wsu_shape_set(nonzero, whole, &material, false, nullptr, nullptr);
    p = co_await Render{board, 400};
    check(close_to(p.at(150, 50), 255, 0, 0, 255, 20), "radial: red at the centre: %s", describe(p.at(150, 50)).c_str());
    check(close_to(p.at(150, 99), 0, 0, 255, 255, 25), "radial: blue at the radius: %s", describe(p.at(150, 99)).c_str());
    check(close_to(p.at(298, 51), 255, 0, 0, 255, 25), "angular: red just past zero degrees: %s", describe(p.at(298, 51)).c_str());
    check(close_to(p.at(298, 49), 0, 0, 255, 255, 25), "angular: blue just before a full turn: %s", describe(p.at(298, 49)).c_str());
    auto m = p.at(350, 50);
    check(m.a == 255 && m.r > 200 && m.r < 255, "material falls back to a translucent solid: %s", describe(m).c_str());

    // Dashes.
    double dashes[2] = {10, 10};
    WSUStrokeStyle dashed{4, WSULineCapButt, WSULineJoinMiter, 10, dashes, 2, 0};
    WSUPath line = wsu_path_create();
    wsu_path_move_to(line, {0, 50});
    wsu_path_line_to(line, {100, 50});
    wsu_shape_set(stroked, line, &none, false, &stroke, &dashed);
    p = co_await Render{board, 400};
    check(close_to(p.at(105, 50), 0, 0, 255) && close_to(p.at(115, 50), 255, 255, 255) && close_to(p.at(125, 50), 0, 0, 255),
          "dashes alternate every 10 points: %s %s %s", describe(p.at(105, 50)).c_str(), describe(p.at(115, 50)).c_str(),
          describe(p.at(125, 50)).c_str());

    wsu_release(line);
    wsu_release(lower);
    wsu_release(whole);
    wsu_release(nested);
    wsu_release(square);
    wsu_release(filled);
    wsu_release(stroked);
    wsu_release(even);
    wsu_release(nonzero);
    stage_clear(board);
}

int ink_outside(Pixels const &p, double x0, double y0, double x1, double y1, int *inside_count)
{
    // Ink is any pixel noticeably darker than the white background.
    int outside = 0, inside = 0;
    for (int y = 0; y < p.height; ++y)
    {
        for (int x = 0; x < p.width; ++x)
        {
            auto c = p.at_pixel(x, y);
            if (c.r > 200 && c.g > 200 && c.b > 200) continue;
            const double px = (x + 0.5) / p.scale, py = (y + 0.5) / p.scale;
            if (px >= x0 && px <= x1 && py >= y0 && py <= y1) ++inside;
            else ++outside;
        }
    }
    if (inside_count) *inside_count = inside;
    return outside;
}

Task scenario_text()
{
    WSUFontDescription description{};
    description.size = 15;
    description.weight = 400;
    WSUFont font = wsu_font_create(&description);
    description.size = 30;
    WSUFont large = wsu_font_create(&description);
    check(font && large, "fonts are created: %s", wsu_last_error_message());
    WSUFontMetrics metrics{};
    wsu_font_metrics(font, &metrics);
    check(metrics.ascent > 10 && metrics.descent > 2 && metrics.line_height >= metrics.ascent + metrics.descent - 0.01 &&
              metrics.cap_height > 5 && metrics.x_height > 4,
          "font metrics: ascent %.2f descent %.2f line %.2f cap %.2f x %.2f", metrics.ascent, metrics.descent,
          metrics.line_height, metrics.cap_height, metrics.x_height);

    auto run_for = [](const char *text, WSUFont f) {
        WSUTextRun run{};
        run.length = std::strlen(text);
        run.font = f;
        run.color = black;
        return run;
    };
    WSUTextLayoutOptions options{};
    options.minimum_scale_factor = 1;
    const WSUSize unlimited{INFINITY, INFINITY};

    const char *short_text = "Hello";
    const char *long_text = "Hello, world";
    WSUTextRun r1 = run_for(short_text, font), r2 = run_for(long_text, font);
    WSUSize s1 = wsu_text_measure(short_text, &r1, 1, &options, unlimited);
    WSUSize s2 = wsu_text_measure(long_text, &r2, 1, &options, unlimited);
    check(s1.width > 0 && s1.height > 0, "measured size is positive: %.3f x %.3f", s1.width, s1.height);
    check(s2.width > s1.width && std::abs(s2.height - s1.height) < 0.01, "a longer string is wider: %.3f > %.3f", s2.width,
          s1.width);
    WSUTextRun r3 = run_for(long_text, large);
    WSUSize s3 = wsu_text_measure(long_text, &r3, 1, &options, unlimited);
    check(s3.width > s2.width * 1.8 && s3.height > s2.height * 1.8,
          "a 30-point font measures about twice a 15-point one: %.2f x %.2f vs %.2f x %.2f", s3.width, s3.height, s2.width,
          s2.height);

    // Drawn at its measured size, the text's ink lies inside that rectangle.
    WSUElement board = container({0, 0, 400, 200}, white);
    stage_add(board);
    WSUElement label = wsu_element_create(WSUElementText);
    wsu_text_set(label, long_text, &r3, 1, &options);
    const WSURect frame{20, 30, s3.width, s3.height};
    wsu_element_set_frame(label, frame);
    wsu_element_insert_child(board, label, -1);
    Pixels p = co_await Render{board, 400};
    int inside = 0;
    int outside = ink_outside(p, frame.x, frame.y, frame.x + frame.width, frame.y + frame.height, &inside);
    check(inside > 200, "the text has ink inside its measured rectangle (%d pixels)", inside);
    check(outside == 0, "no ink outside the measured rectangle (%d pixels)", outside);
    // Its rightmost ink is near the measured right edge: no wrapping, no
    // ellipsis, nothing cut off.
    int rightmost = -1;
    for (int y = 0; y < p.height; ++y)
        for (int x = 0; x < p.width; ++x)
            if (p.at_pixel(x, y).r < 128) rightmost = std::max(rightmost, x);
    const double right_edge = rightmost / p.scale;
    check(right_edge > frame.x + frame.width - 4 && right_edge <= frame.x + frame.width,
          "the last glyph ends at the measured width (ink to %.2f, frame to %.2f)", right_edge, frame.x + frame.width);

    // A line limit truncates: one line, and no ink below it.
    const char *paragraph = "The quick brown fox jumps over the lazy dog and keeps on running far away";
    WSUTextRun rp = run_for(paragraph, font);
    WSUSize wrapped = wsu_text_measure(paragraph, &rp, 1, &options, {150, INFINITY});
    WSUTextLayoutOptions one_line = options;
    one_line.line_limit = 1;
    WSUSize limited = wsu_text_measure(paragraph, &rp, 1, &one_line, {150, INFINITY});
    check(wrapped.height > s1.height * 2.5, "without a limit the paragraph wraps to several lines (%.2f high)", wrapped.height);
    check(std::abs(limited.height - s1.height) < 0.5 && limited.width <= 150,
          "a line limit of 1 gives one line (%.2f x %.2f)", limited.width, limited.height);
    WSUElement truncated = wsu_element_create(WSUElementText);
    wsu_text_set(truncated, paragraph, &rp, 1, &one_line);
    const WSURect tframe{20, 100, limited.width, limited.height};
    wsu_element_set_frame(truncated, tframe);
    wsu_element_insert_child(board, truncated, -1);
    wsu_element_set_hidden(label, true);
    p = co_await Render{board, 400};
    outside = ink_outside(p, tframe.x, tframe.y, tframe.x + tframe.width, tframe.y + tframe.height, &inside);
    check(inside > 100 && outside == 0, "the truncated line draws only inside its rectangle (%d in, %d out)", inside, outside);

    WSUTextLayoutOptions two_lines = options;
    two_lines.line_limit = 2;
    WSUSize limited2 = wsu_text_measure(paragraph, &rp, 1, &two_lines, {150, INFINITY});
    check(std::abs(limited2.height - 2 * s1.height) < 1, "a line limit of 2 gives two lines (%.2f)", limited2.height);

    // Head and middle truncation keep the end of the text.
    WSUTextLayoutOptions head = one_line;
    head.truncation = WSUTruncationHead;
    WSUSize head_size = wsu_text_measure(paragraph, &rp, 1, &head, {150, INFINITY});
    check(head_size.width <= 150 && head_size.width > 100, "head truncation fits the width (%.2f)", head_size.width);

    // Shrinking to fit.
    WSUTextLayoutOptions shrink = one_line;
    shrink.minimum_scale_factor = 0.5;
    WSUSize natural = wsu_text_measure(long_text, &r2, 1, &options, unlimited);
    WSUSize shrunk = wsu_text_measure(long_text, &r2, 1, &shrink, {natural.width * 0.75, INFINITY});
    check(shrunk.width <= natural.width * 0.75 && shrunk.height < natural.height,
          "minimum_scale_factor shrinks the text to fit (%.2f x %.2f)", shrunk.width, shrunk.height);

    // Several runs: the measured size grows with the larger run.
    const char *mixed = "small LARGE";
    WSUTextRun runs[2] = {run_for("small ", font), run_for("LARGE", large)};
    WSUSize mixed_size = wsu_text_measure(mixed, runs, 2, &options, unlimited);
    check(mixed_size.height > s1.height * 1.5, "a run in a larger font makes the line taller (%.2f)", mixed_size.height);

    wsu_release(label);
    wsu_release(truncated);
    wsu_release(font);
    wsu_release(large);
    stage_clear(board);
}

Task scenario_images()
{
    // Four 8x8 blocks of distinct colours, with partial alpha in one.
    const int w = 16, h = 16;
    std::vector<uint8_t> source(w * h * 4);
    for (int y = 0; y < h; ++y)
    {
        for (int x = 0; x < w; ++x)
        {
            uint8_t *p = source.data() + (y * w + x) * 4; // BGRA premultiplied
            const int block = (y / 8) * 2 + (x / 8);
            const uint8_t colours[4][4] = {{0, 0, 255, 255}, {0, 255, 0, 255}, {255, 0, 0, 255}, {64, 32, 16, 128}};
            std::memcpy(p, colours[block], 4);
        }
    }
    // Pixels per point matching the render scale, so one image pixel is one
    // rendered pixel.
    double scale = wsu_window_scale(g_stage);
    WSUImage image = wsu_image_create_pixels(source.data(), w, h, w * 4, WSUPixelFormatBGRA8Premultiplied, scale);
    check(image != nullptr, "an image is created from pixels");
    WSUSize size = wsu_image_size(image);
    check(std::abs(size.width - w / scale) < 1e-9 && std::abs(size.height - h / scale) < 1e-9,
          "its size in points is pixels over scale (%.3f x %.3f)", size.width, size.height);

    std::vector<uint8_t> read;
    wsu_image_read_pixels(
        image,
        [](void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride) {
            auto out = static_cast<std::vector<uint8_t> *>(context);
            for (int y = 0; y < height; ++y) out->insert(out->end(), pixels + y * stride, pixels + y * stride + width * 4);
        },
        &read);
    check(read == source, "read_pixels returns the same bytes");

    // RGBA input is converted.
    std::vector<uint8_t> rgba(source.size());
    for (size_t i = 0; i < source.size(); i += 4)
    {
        rgba[i] = source[i + 2];
        rgba[i + 1] = source[i + 1];
        rgba[i + 2] = source[i];
        rgba[i + 3] = source[i + 3];
    }
    WSUImage converted = wsu_image_create_pixels(rgba.data(), w, h, w * 4, WSUPixelFormatRGBA8Premultiplied, 1);
    std::vector<uint8_t> read_converted;
    wsu_image_read_pixels(
        converted,
        [](void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t) {
            static_cast<std::vector<uint8_t> *>(context)->assign(pixels, pixels + width * height * 4);
        },
        &read_converted);
    check(read_converted == source, "RGBA pixels are stored as BGRA");

    // Encode to PNG and decode again.
    std::vector<uint8_t> png;
    WSUStatus status = wsu_image_encode(
        image, "public.png", 1,
        [](void *context, const uint8_t *bytes, size_t length) {
            static_cast<std::vector<uint8_t> *>(context)->assign(bytes, bytes + length);
        },
        &png);
    check(status == 0 && png.size() > 8 && png[1] == 'P', "PNG encoding (%zu bytes)", png.size());
    WSUImage decoded = wsu_image_create_encoded(png.data(), png.size());
    std::vector<uint8_t> read_decoded;
    if (decoded)
    {
        wsu_image_read_pixels(
            decoded,
            [](void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t) {
                static_cast<std::vector<uint8_t> *>(context)->assign(pixels, pixels + width * height * 4);
            },
            &read_decoded);
    }
    bool same = read_decoded.size() == source.size();
    for (size_t i = 0; same && i < source.size(); ++i) same = std::abs(read_decoded[i] - source[i]) <= 1;
    check(decoded && same, "PNG round trip gives the same pixels");
    WSUImage bad = wsu_image_create_encoded(reinterpret_cast<const uint8_t *>("not an image"), 12);
    check(bad == nullptr && std::strlen(wsu_last_error_message()) > 0, "undecodable data gives NULL: %s", wsu_last_error_message());

    // Pixels in, render, same pixels out.
    WSUElement board = container({0, 0, 40, 40}, {0, 0, 0, 0});
    stage_add(board);
    WSUElement view = wsu_element_create(WSUElementImage);
    // A frame on whole pixels at this scale.
    const double origin = 4 / scale;
    wsu_element_set_frame(view, {origin, origin, size.width, size.height});
    wsu_image_set(view, image, WSUImageInterpolationDefault, {0, 0, 0, 0});
    wsu_element_insert_child(board, view, -1);
    Pixels p = co_await Render{board, 40};
    int mismatches = 0, worst = 0;
    for (int y = 0; y < h; ++y)
    {
        for (int x = 0; x < w; ++x)
        {
            auto c = p.at_pixel(4 + x, 4 + y);
            const uint8_t *s = source.data() + (y * w + x) * 4;
            const int diff = std::max({std::abs(c.b - s[0]), std::abs(c.g - s[1]), std::abs(c.r - s[2]), std::abs(c.a - s[3])});
            worst = std::max(worst, diff);
            if (diff > 2) ++mismatches;
        }
    }
    check(p.ok && mismatches == 0, "rendered pixels equal the source (%d differ, worst by %d)", mismatches, worst);

    // A symbol image is a template: the tint colours it.
    WSUImage symbol = wsu_image_create_symbol("Add", 16, 400);
    check(symbol != nullptr, "a Segoe Fluent Icons symbol is created: %s", symbol ? "" : wsu_last_error_message());
    WSUImage by_code = wsu_image_create_symbol("U+E710", 16, 400);
    check(by_code != nullptr, "a symbol by code point is created");
    WSUImage unknown_symbol = wsu_image_create_symbol("NoSuchSymbolName", 16, 400);
    check(unknown_symbol == nullptr, "an unknown symbol name fails: %s", wsu_last_error_message());
    wsu_image_set(view, symbol, WSUImageInterpolationDefault, red);
    wsu_element_set_frame(view, {0, 0, 16, 16});
    p = co_await Render{board, 40};
    int tinted = 0, other = 0;
    for (int y = 0; y < p.height; ++y)
    {
        for (int x = 0; x < p.width; ++x)
        {
            auto c = p.at_pixel(x, y);
            if (c.a < 128) continue;
            if (c.r > 150 && c.g < 60 && c.b < 60) ++tinted;
            else ++other;
        }
    }
    check(tinted > 20 && other == 0, "the symbol draws in its tint (%d red pixels, %d other)", tinted, other);

    // Nearest-neighbour interpolation keeps hard block edges when enlarged.
    wsu_image_set(view, image, WSUImageInterpolationNone, {0, 0, 0, 0});
    wsu_element_set_frame(view, {0, 0, 32, 32});
    p = co_await Render{board, 40};
    auto edge_left = p.at(15.5, 4), edge_right = p.at(16.5, 4);
    check(close_to(edge_left, 255, 0, 0, 255, 3) && close_to(edge_right, 0, 255, 0, 255, 3),
          "no interpolation: the block edge stays sharp (%s | %s)", describe(edge_left).c_str(), describe(edge_right).c_str());

    wsu_release(view);
    wsu_release(image);
    wsu_release(converted);
    wsu_release(decoded);
    wsu_release(symbol);
    wsu_release(by_code);
    stage_clear(board);
}

struct Usage
{
    DWORD handles;
    SIZE_T private_bytes;
};

Usage usage()
{
    Usage result{};
    GetProcessHandleCount(GetCurrentProcess(), &result.handles);
    PROCESS_MEMORY_COUNTERS_EX counters{};
    counters.cb = sizeof counters;
    GetProcessMemoryInfo(GetCurrentProcess(), reinterpret_cast<PROCESS_MEMORY_COUNTERS *>(&counters), sizeof counters);
    result.private_bytes = counters.PrivateUsage;
    return result;
}

Task churn(int count, WSUElement parent)
{
    WSUTextRun run{};
    run.length = 4;
    run.color = black;
    WSUPath square = rect_path({0, 0, 10, 10});
    WSUPaint fill = solid(green);
    for (int i = 0; i < count; ++i)
    {
        WSUElement element = nullptr;
        switch (i % 4)
        {
        case 0:
            element = container({1, 1, 10, 10}, red);
            break;
        case 1:
            element = wsu_element_create(WSUElementText);
            wsu_text_set(element, "text", &run, 1, nullptr);
            break;
        case 2:
            element = wsu_element_create(WSUElementShape);
            wsu_shape_set(element, square, &fill, false, nullptr, nullptr);
            break;
        default: {
            element = container({0, 0, 5, 5}, blue);
            WSUInputCallbacks callbacks{};
            callbacks.pointer_down = [](void *, const WSUPointerEvent *) { return true; };
            wsu_element_set_input_callbacks(element, &callbacks);
            break;
        }
        }
        wsu_element_set_frame(element, {0, 0, 10, 10});
        // Half go through a parent and back out.
        if (i % 2 == 0)
        {
            wsu_element_insert_child(parent, element, -1);
            wsu_element_remove_from_parent(element);
        }
        wsu_release(element);
        if (i % 500 == 499) co_await NextTurn{};
    }
    wsu_release(square);
}

Task scenario_handles()
{
    WSUElement parent = container({0, 0, 50, 50}, white);
    stage_add(parent);
    // Warm up caches, then measure ten thousand more.
    co_await churn(2000, parent);
    for (int i = 0; i < 5; ++i) co_await NextTurn{};
    co_await Delay{300};
    Usage before = usage();
    co_await churn(10000, parent);
    for (int i = 0; i < 5; ++i) co_await NextTurn{};
    co_await Delay{300};
    Usage after = usage();
    const long long handle_growth = static_cast<long long>(after.handles) - before.handles;
    const double memory_growth = (static_cast<double>(after.private_bytes) - before.private_bytes) / (1024.0 * 1024.0);
    check(handle_growth < 20, "10,000 elements created and released: handles %lu -> %lu", before.handles, after.handles);
    check(memory_growth < 4, "10,000 elements created and released: private memory grew %.2f MB", memory_growth);

    // An element whose last handle is released while in the tree stays and draws.
    WSUElement board = container({0, 0, 50, 50}, white);
    stage_add(board);
    WSUElement orphan = container({10, 10, 20, 20}, red);
    wsu_element_insert_child(board, orphan, -1);
    wsu_release(orphan);
    co_await NextTurn{};
    Pixels p = co_await Render{board, 50};
    check(close_to(p.at(20, 20), 255, 0, 0), "a released element still in the tree renders: %s", describe(p.at(20, 20)).c_str());

    // Retain and release balance.
    WSUPath path = wsu_path_create();
    wsu_retain(path);
    wsu_release(path);
    wsu_path_add_rect(path, {0, 0, 1, 1});
    check(std::strstr(wsu_last_error_message(), "not a live") == nullptr, "a retained handle survives one release");
    wsu_release(path);
    wsu_release(nullptr);

    stage_clear(board);
    stage_clear(parent);
}

struct WindowProbe
{
    int closed = 0;
    int should_close = 0;
    bool allow_close = false;
    int resized = 0;
    WSUSize last_size{};
    int activated = 0;
};

HWND find_window(const wchar_t *title)
{
    return FindWindowW(nullptr, title);
}

Task scenario_windows()
{
    static WindowProbe probe;
    WSUWindowCallbacks callbacks{};
    callbacks.context = &probe;
    callbacks.closed = [](void *c) { static_cast<WindowProbe *>(c)->closed++; };
    callbacks.should_close = [](void *c) {
        auto p = static_cast<WindowProbe *>(c);
        p->should_close++;
        return p->allow_close;
    };
    callbacks.resized = [](void *c, WSUSize size) {
        auto p = static_cast<WindowProbe *>(c);
        p->resized++;
        p->last_size = size;
    };
    callbacks.activation_changed = [](void *c, bool) { static_cast<WindowProbe *>(c)->activated++; };

    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleResizable, &callbacks);
    check(window != nullptr, "a window is created: %s", window ? "" : wsu_last_error_message());
    if (!window) co_return;
    check(!wsu_window_is_visible(window), "a new window is hidden");
    check(wsu_window_root(window) != nullptr, "it has a root element");
    wsu_window_set_title(window, "WSU bridge test window");
    wsu_window_set_content_size(window, {320, 200});
    WSUSize size = wsu_window_content_size(window);
    check(std::abs(size.width - 320) < 1 && std::abs(size.height - 200) < 1, "content size reads back as set: %.2f x %.2f",
          size.width, size.height);
    wsu_window_set_frame(window, {40, 40, wsu_window_frame(window).width, wsu_window_frame(window).height});
    WSURect frame = wsu_window_frame(window);
    check(std::abs(frame.x - 40) < 1 && std::abs(frame.y - 40) < 1 && frame.width >= 320 && frame.height >= 200,
          "frame: (%.1f, %.1f) %.1f x %.1f", frame.x, frame.y, frame.width, frame.height);
    check(wsu_window_scale(window) >= 1, "scale %.2f", wsu_window_scale(window));
    wsu_window_set_min_content_size(window, {200, 100});
    wsu_window_set_content_size(window, {100, 50});
    co_await NextTurn{};
    size = wsu_window_content_size(window);
    check(size.width >= 199 && size.height >= 99, "the minimum content size holds: %.1f x %.1f", size.width, size.height);
    wsu_window_set_content_size(window, {320, 200});

    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, {0.2f, 0.4f, 0.6f, 1});
    wsu_window_show(window, false);
    co_await Delay{400};
    check(wsu_window_is_visible(window), "shown without activation, the window is visible");
    Pixels p = co_await Render{root, 320};
    check(p.ok && close_to(p.at(100, 100), 51, 102, 153), "the shown window's content renders: %s", describe(p.at(100, 100)).c_str());
    check(probe.resized > 0, "resized was called (%d times, last %.1f x %.1f)", probe.resized, probe.last_size.width,
          probe.last_size.height);

    // The user asks to close (WM_CLOSE, as the caption button sends); the
    // callback refuses.
    HWND hwnd = find_window(L"WSU bridge test window");
    check(hwnd != nullptr, "the window's title is set (found by title)");
    wsu_window_set_document_edited(window, true);
    co_await NextTurn{};
    check(find_window(L"*WSU bridge test window") != nullptr, "an edited document is marked in the title");
    wsu_window_set_document_edited(window, false);
    PostMessageW(hwnd, WM_CLOSE, 0, 0);
    co_await Delay{300};
    check(probe.should_close == 1, "should_close was asked (%d)", probe.should_close);
    check(probe.closed == 0 && wsu_window_is_visible(window), "returning false keeps the window open");

    wsu_window_hide(window);
    co_await NextTurn{};
    check(!wsu_window_is_visible(window), "hide hides it");
    wsu_window_show(window, false);
    co_await NextTurn{};

    probe.allow_close = true;
    PostMessageW(hwnd, WM_CLOSE, 0, 0);
    co_await Delay{300};
    check(probe.should_close == 2 && probe.closed == 1, "returning true lets it close, and closed is called (%d, %d)",
          probe.should_close, probe.closed);
    check(!wsu_window_is_visible(window), "a closed window is not visible");
    wsu_release(window);

    // wsu_window_close closes without asking.
    static WindowProbe second;
    callbacks.context = &second;
    WSUWindow other = wsu_window_create(WSUWindowStyleTitled, &callbacks);
    wsu_window_close(other);
    check(second.closed == 1 && second.should_close == 0, "wsu_window_close skips should_close and calls closed");
    wsu_release(other);

    // A window may be released while open; it stays until closed.
    WSUWindow kept = wsu_window_create(WSUWindowStyleTitled, nullptr);
    WSUElement kept_root = wsu_window_root(kept);
    wsu_release(kept);
    wsu_element_set_background(kept_root, red);
    check(std::strlen(wsu_last_error_message()) == 0 || std::strstr(wsu_last_error_message(), "not a live") == nullptr,
          "a released open window's root is still usable");
    wsu_window_close(kept);

    // Styles, checked on the Win32 window underneath. These windows stay hidden.
    static WindowProbe owned_probe;
    WSUWindowCallbacks owned_callbacks{};
    owned_callbacks.context = &owned_probe;
    owned_callbacks.closed = [](void *c) { static_cast<WindowProbe *>(c)->closed++; };
    WSUWindow owner = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleResizable, nullptr);
    wsu_window_set_title(owner, "WSU owner window");
    WSUWindow tool = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleUtility, &owned_callbacks);
    wsu_window_set_title(tool, "WSU tool window");
    co_await NextTurn{};
    HWND owner_hwnd = find_window(L"WSU owner window"), tool_hwnd = find_window(L"WSU tool window");
    check(owner_hwnd && tool_hwnd, "style test windows found");
    const LONG_PTR owner_style = GetWindowLongPtrW(owner_hwnd, GWL_STYLE);
    check((owner_style & WS_CAPTION) == WS_CAPTION && (owner_style & WS_THICKFRAME) && !(owner_style & WS_MINIMIZEBOX),
          "titled, resizable, not minimizable: style 0x%08llX", static_cast<unsigned long long>(owner_style));
    HMENU menu = GetSystemMenu(owner_hwnd, FALSE);
    check(menu && !(GetMenuState(menu, SC_CLOSE, MF_BYCOMMAND) & MF_GRAYED), "closable: Close is enabled in the system menu");
    wsu_window_set_style(owner, WSUWindowStyleTitled);
    menu = GetSystemMenu(owner_hwnd, FALSE);
    check(menu && (GetMenuState(menu, SC_CLOSE, MF_BYCOMMAND) & MF_GRAYED), "not closable: Close is greyed out");
    check(!(GetWindowLongPtrW(owner_hwnd, GWL_STYLE) & WS_THICKFRAME), "not resizable: no sizing frame");
    wsu_window_set_style(owner, WSUWindowStyleBorderless);
    RECT outer{}, inner{};
    GetWindowRect(owner_hwnd, &outer);
    GetClientRect(owner_hwnd, &inner);
    check(outer.right - outer.left == inner.right && outer.bottom - outer.top == inner.bottom,
          "borderless: no frame at all (window %ldx%ld, client %ldx%ld)", outer.right - outer.left, outer.bottom - outer.top,
          inner.right, inner.bottom);
    wsu_window_set_style(owner, WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleFullSizeContent);
    check((GetWindowLongPtrW(owner_hwnd, GWL_STYLE) & WS_CAPTION) == WS_CAPTION, "full-size content keeps the frame");
    check(GetWindowLongPtrW(tool_hwnd, GWL_EXSTYLE) & WS_EX_TOOLWINDOW, "utility: a tool window");

    wsu_window_set_always_on_top(tool, true);
    check(GetWindowLongPtrW(tool_hwnd, GWL_EXSTYLE) & WS_EX_TOPMOST, "always on top sets WS_EX_TOPMOST");
    wsu_window_set_always_on_top(tool, false);
    check(!(GetWindowLongPtrW(tool_hwnd, GWL_EXSTYLE) & WS_EX_TOPMOST), "and clears it");
    wsu_window_set_opacity(tool, 0.5);
    BYTE alpha = 0;
    DWORD flags = 0;
    GetLayeredWindowAttributes(tool_hwnd, nullptr, &alpha, &flags);
    check((flags & LWA_ALPHA) && alpha == 128, "opacity 0.5 makes the window layered at alpha %u", alpha);
    wsu_window_set_opacity(tool, 1);
    check(!(GetWindowLongPtrW(tool_hwnd, GWL_EXSTYLE) & WS_EX_LAYERED), "opacity 1 makes it opaque again");

    wsu_window_set_owner(tool, owner);
    check(GetWindow(tool_hwnd, GW_OWNER) == owner_hwnd, "set_owner makes the owner the Win32 owner");
    check(wsu_window_root(tool) && wsu_element_window(wsu_window_root(tool)) == tool, "the root's window is the window");
    wsu_window_close(owner);
    check(owned_probe.closed == 1, "an owned window closes with its owner (%d)", owned_probe.closed);
    wsu_release(owner);
    wsu_release(tool);

    // Minimise and restore a small window shown without activation.
    WSUWindow mini = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleMinimizable, nullptr);
    wsu_window_set_title(mini, "WSU minimise test");
    wsu_window_set_content_size(mini, {160, 80});
    wsu_window_show(mini, false);
    co_await Delay{200};
    wsu_window_minimize(mini);
    co_await Delay{200};
    check(wsu_window_is_minimized(mini), "minimize minimises");
    wsu_window_restore(mini);
    co_await Delay{200};
    check(!wsu_window_is_minimized(mini), "restore restores");
    wsu_window_close(mini);

    // Operations on a closed window fail cleanly.
    wsu_window_set_title(mini, "x");
    check(std::strstr(wsu_last_error_message(), "closed") != nullptr, "a closed window is rejected: %s",
          wsu_last_error_message());
    check(!wsu_window_is_visible(mini), "a closed window is not visible");
    wsu_release(mini);
}

struct AccessibilityProbe
{
    int activated = 0;
    std::string name;
    std::string control_type;
    std::string value;
    bool found = false;
    bool invoked = false;
    bool secret_found = false;
    std::string error;
    std::coroutine_handle<> resume;
};

std::string utf8(BSTR text)
{
    if (!text) return {};
    char buffer[512] = {};
    WideCharToMultiByte(CP_UTF8, 0, text, -1, buffer, sizeof buffer, nullptr, nullptr);
    return buffer;
}

/// Runs `body` with a UI Automation client on a thread of its own (a client
/// must not run on the provider's UI thread), then resumes on the UI thread.
struct AwaitAutomation
{
    std::function<void(IUIAutomation *)> body;
    bool await_ready() { return false; }
    void await_suspend(std::coroutine_handle<> handle)
    {
        std::thread([body = body, handle] {
            CoInitializeEx(nullptr, COINIT_MULTITHREADED);
            IUIAutomation *automation = nullptr;
            if (SUCCEEDED(CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&automation))))
            {
                body(automation);
                automation->Release();
            }
            CoUninitialize();
            wsu_post(resume_from_post, handle.address());
        }).detach();
    }
    void await_resume() {}
};

IUIAutomationElement *find_by_id(IUIAutomation *automation, HWND hwnd, const wchar_t *identifier)
{
    IUIAutomationElement *window = nullptr, *found = nullptr;
    IUIAutomationCondition *condition = nullptr;
    VARIANT id;
    VariantInit(&id);
    id.vt = VT_BSTR;
    id.bstrVal = SysAllocString(identifier);
    if (SUCCEEDED(automation->ElementFromHandle(hwnd, &window)) &&
        SUCCEEDED(automation->CreatePropertyCondition(UIA_AutomationIdPropertyId, id, &condition)))
        window->FindFirst(TreeScope_Descendants, condition, &found);
    VariantClear(&id);
    if (condition) condition->Release();
    if (window) window->Release();
    return found;
}

void uia_query(IUIAutomation *automation, HWND hwnd, AccessibilityProbe *probe)
{
    IUIAutomationElement *found = find_by_id(automation, hwnd, L"acceptButton");
    if (!found)
    {
        probe->error = "(not found)";
        return;
    }
    probe->found = true;
    BSTR name = nullptr;
    if (SUCCEEDED(found->get_CurrentName(&name)))
    {
        probe->name = utf8(name);
        SysFreeString(name);
    }
    CONTROLTYPEID type = 0;
    found->get_CurrentControlType(&type);
    probe->control_type = type == UIA_ButtonControlTypeId ? "button" : std::to_string(type);
    IUIAutomationValuePattern *value = nullptr;
    if (SUCCEEDED(found->GetCurrentPatternAs(UIA_ValuePatternId, IID_PPV_ARGS(&value))) && value)
    {
        BSTR text = nullptr;
        if (SUCCEEDED(value->get_CurrentValue(&text)))
        {
            probe->value = utf8(text);
            SysFreeString(text);
        }
        value->Release();
    }
    IUIAutomationInvokePattern *invoke = nullptr;
    if (SUCCEEDED(found->GetCurrentPatternAs(UIA_InvokePatternId, IID_PPV_ARGS(&invoke))) && invoke)
    {
        probe->invoked = SUCCEEDED(invoke->Invoke());
        invoke->Release();
    }
    found->Release();
    if (IUIAutomationElement *secret = find_by_id(automation, hwnd, L"secret"))
    {
        probe->secret_found = true;
        secret->Release();
    }
}

Task scenario_accessibility()
{
    static AccessibilityProbe probe;
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, "WSU bridge accessibility test");
    wsu_window_set_content_size(window, {200, 100});
    wsu_window_set_frame(window, {60, 60, wsu_window_frame(window).width, wsu_window_frame(window).height});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, white);
    WSUElement button = container({20, 20, 120, 30}, {0.9f, 0.9f, 0.9f, 1});
    WSUAccessibility info{};
    info.role = WSUAccessibilityRoleButton;
    info.label = "Accept the terms";
    info.value = "unchecked";
    info.identifier = "acceptButton";
    info.has_action = true;
    wsu_element_set_accessibility(button, &info);
    WSUInputCallbacks callbacks{};
    callbacks.context = &probe;
    callbacks.accessibility_activated = [](void *c) { static_cast<AccessibilityProbe *>(c)->activated++; };
    wsu_element_set_input_callbacks(button, &callbacks);
    wsu_element_insert_child(root, button, -1);

    // A hidden element's subtree is not reported.
    WSUElement secret = container({150, 20, 20, 20}, red);
    WSUAccessibility hidden{};
    hidden.role = WSUAccessibilityRoleButton;
    hidden.label = "Secret";
    hidden.identifier = "secret";
    hidden.hidden = true;
    wsu_element_set_accessibility(secret, &hidden);
    wsu_element_insert_child(root, secret, -1);

    wsu_window_show(window, false);
    co_await Delay{500};
    HWND hwnd = find_window(L"WSU bridge accessibility test");
    check(hwnd != nullptr, "the accessibility window is up");
    co_await AwaitAutomation{[hwnd](IUIAutomation *automation) { uia_query(automation, hwnd, &probe); }};
    co_await Delay{200};
    check(probe.found, "UI Automation finds the element by its identifier %s", probe.error.c_str());
    check(probe.name == "Accept the terms", "UI Automation reports the label as its name: \"%s\"", probe.name.c_str());
    check(probe.control_type == "button", "UI Automation reports the role as a button: %s", probe.control_type.c_str());
    check(probe.value == "unchecked", "UI Automation reports the value: \"%s\"", probe.value.c_str());
    check(probe.invoked && probe.activated == 1, "invoking it through UI Automation calls accessibility_activated (%d)",
          probe.activated);
    check(!probe.secret_found, "an element hidden from accessibility is not reported");

    // Hit testing: an empty container with input callbacks takes pointer
    // input over its whole frame. UI Automation's ElementFromPoint asks
    // XAML's own hit test, so it shows what the pointer would reach, with no
    // input synthesized.
    WSUElement empty = container({20, 60, 120, 30}, {0, 0, 0, 0});
    WSUAccessibility empty_info{};
    empty_info.role = WSUAccessibilityRoleGroup;
    empty_info.label = "Empty target";
    empty_info.identifier = "emptyTarget";
    wsu_element_set_accessibility(empty, &empty_info);
    WSUInputCallbacks empty_callbacks{};
    empty_callbacks.pointer_down = [](void *, const WSUPointerEvent *) { return true; };
    wsu_element_insert_child(root, empty, -1);
    POINT origin{0, 0};
    ClientToScreen(hwnd, &origin);
    const double scale = wsu_window_scale(window);
    const POINT target{origin.x + static_cast<LONG>(80 * scale), origin.y + static_cast<LONG>(75 * scale)};
    static std::string hit_without, hit_with;
    auto hit_test = [target](std::string *out) {
        return AwaitAutomation{[target, out](IUIAutomation *automation) {
            IUIAutomationElement *element = nullptr;
            *out = "(nothing)";
            if (SUCCEEDED(automation->ElementFromPoint(target, &element)) && element)
            {
                BSTR id = nullptr;
                element->get_CurrentAutomationId(&id);
                *out = utf8(id);
                SysFreeString(id);
                element->Release();
            }
        }};
    };
    wsu_window_set_content_size(window, {200, 100});
    co_await Delay{200};
    if (WindowFromPoint(target) != hwnd && GetAncestor(WindowFromPoint(target), GA_ROOT) != hwnd)
    {
        log("  note: another window covers the test window; hit-test checks skipped\n");
    }
    else
    {
        co_await hit_test(&hit_without);
        wsu_element_set_input_callbacks(empty, &empty_callbacks);
        co_await Delay{100};
        co_await hit_test(&hit_with);
        check(hit_without != "emptyTarget", "without input callbacks an empty container is not hit (\"%s\" is)",
              hit_without.c_str());
        check(hit_with == "emptyTarget", "with input callbacks it is hit over its frame (\"%s\")", hit_with.c_str());
        Pixels p = co_await Render{root, 200};
        check(close_to(p.at(80, 75), 255, 255, 255), "and it still draws nothing: %s", describe(p.at(80, 75)).c_str());
    }
    wsu_release(empty);

    wsu_window_close(window);
    wsu_release(window);
    wsu_release(button);
    wsu_release(secret);
}

struct InputProbe
{
    int focus_in = 0, focus_out = 0;
    int key_down = 0, key_up = 0;
    uint32_t last_key = 0;
    std::string characters;
    int parent_key_down = 0;
    int preview = 0;
    bool handle = true;
};

Task scenario_input()
{
    static InputProbe probe;
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, "WSU bridge input test");
    wsu_window_set_content_size(window, {200, 100});
    WSUElement root = wsu_window_root(window);
    WSUElement parent = container({0, 0, 200, 100}, {0, 0, 0, 0});
    WSUElement field = container({20, 20, 100, 30}, {0.9f, 0.9f, 0.9f, 1});
    wsu_element_insert_child(root, parent, -1);
    wsu_element_insert_child(parent, field, -1);

    WSUInputCallbacks callbacks{};
    callbacks.context = &probe;
    callbacks.focus_changed = [](void *c, bool has_focus) {
        auto p = static_cast<InputProbe *>(c);
        (has_focus ? p->focus_in : p->focus_out)++;
    };
    callbacks.key_down = [](void *c, const WSUKeyEvent *event) {
        auto p = static_cast<InputProbe *>(c);
        p->key_down++;
        p->last_key = event->virtual_key;
        p->characters = event->characters;
        return p->handle;
    };
    callbacks.key_up = [](void *c, const WSUKeyEvent *) {
        static_cast<InputProbe *>(c)->key_up++;
        return true;
    };
    wsu_element_set_input_callbacks(field, &callbacks);
    WSUInputCallbacks parent_callbacks{};
    parent_callbacks.context = &probe;
    parent_callbacks.key_down = [](void *c, const WSUKeyEvent *) {
        static_cast<InputProbe *>(c)->parent_key_down++;
        return true;
    };
    wsu_element_set_input_callbacks(parent, &parent_callbacks);
    wsu_window_set_key_preview(
        window, [](void *c, const WSUKeyEvent *, bool) {
            static_cast<InputProbe *>(c)->preview++;
            return false;
        },
        &probe);

    // Focus cannot move to an element that is not focusable.
    check(!wsu_element_focus(field), "an element that is not focusable refuses focus");
    wsu_element_set_focusable(field, true);
    wsu_window_show(window, false);
    co_await Delay{400};
    const bool focused = wsu_element_focus(field);
    check(focused, "wsu_element_focus succeeds in a shown window");
    // WinUI raises focus events asynchronously.
    co_await Delay{300};
    check(probe.focus_in == 1, "programmatic focus calls focus_changed(true) once (%d)", probe.focus_in);
    check(wsu_window_focused_element(window) == field, "the window reports the focused element");

    // Keys reach the focused element through the window's own input window.
    // These are messages posted to this process's own window, not system input.
    HWND top = find_window(L"WSU bridge input test");
    HWND input = nullptr;
    EnumChildWindows(
        top,
        [](HWND child, LPARAM data) -> BOOL {
            wchar_t name[64];
            GetClassNameW(child, name, 64);
            if (std::wcscmp(name, L"InputSiteWindowClass") != 0) return TRUE;
            *reinterpret_cast<HWND *>(data) = child;
            return FALSE;
        },
        reinterpret_cast<LPARAM>(&input));
    check(input != nullptr, "the window's input site is found");
    PostMessageW(input, WM_KEYDOWN, 'A', 0x001E0001);
    PostMessageW(input, WM_KEYUP, 'A', 0xC01E0001);
    co_await Delay{300};
    check(probe.key_down == 1 && probe.last_key == 'A', "key_down arrives with the virtual key (%d, %u)", probe.key_down,
          probe.last_key);
    check(probe.characters == "a" || probe.characters == "A", "with the characters it types: \"%s\"", probe.characters.c_str());
    check(probe.key_up == 1, "key_up arrives (%d)", probe.key_up);
    check(probe.parent_key_down == 0, "a handled key does not reach the parent (%d)", probe.parent_key_down);
    check(probe.preview == 2, "the window's key preview sees down and up first (%d)", probe.preview);
    probe.handle = false;
    PostMessageW(input, WM_KEYDOWN, 'B', 0x00300001);
    co_await Delay{300};
    check(probe.key_down == 2 && probe.parent_key_down == 1, "an unhandled key continues to the parent (%d)",
          probe.parent_key_down);

    // The preview hook can consume a key before any element sees it.
    wsu_window_set_key_preview(
        window, [](void *c, const WSUKeyEvent *, bool) {
            static_cast<InputProbe *>(c)->preview++;
            return true;
        },
        &probe);
    PostMessageW(input, WM_KEYDOWN, 'C', 0x002E0001);
    co_await Delay{300};
    check(probe.key_down == 2, "a key the preview consumes reaches no element (%d)", probe.key_down);
    wsu_window_set_key_preview(window, nullptr, nullptr);

    // Modifier keys report the modifier state.
    static int modifier_calls = 0;
    callbacks.modifiers_changed = [](void *, uint32_t) { modifier_calls++; };
    wsu_element_set_input_callbacks(field, &callbacks);
    PostMessageW(input, WM_KEYDOWN, VK_SHIFT, 0x002A0001);
    PostMessageW(input, WM_KEYUP, VK_SHIFT, 0xC02A0001);
    co_await Delay{300};
    check(modifier_calls == 2, "modifiers_changed is called for a modifier key going down and up (%d)", modifier_calls);

    // A disabled element takes no input.
    wsu_element_set_enabled(field, false);
    PostMessageW(input, WM_KEYDOWN, 'D', 0x00200001);
    co_await Delay{300};
    check(probe.key_down == 2, "a disabled element gets no key events (%d)", probe.key_down);
    wsu_element_set_enabled(field, true);

    // Focus leaves when another element takes it.
    WSUElement other = container({20, 60, 100, 30}, {0.8f, 0.8f, 0.8f, 1});
    wsu_element_set_focusable(other, true);
    wsu_element_insert_child(parent, other, -1);
    wsu_element_focus(other);
    co_await Delay{300};
    check(probe.focus_out == 1, "focus_changed(false) when focus moves away (%d)", probe.focus_out);
    wsu_release(other);

    wsu_element_set_focusable(field, false);
    wsu_window_close(window);
    wsu_release(window);
    wsu_release(parent);
    wsu_release(field);
}

Task scenario_appearance()
{
    // A drop shadow follows what the element draws, offset and blurred.
    WSUElement board = container({0, 0, 120, 80}, white);
    stage_add(board);
    WSUElement card = container({20, 20, 40, 30}, blue);
    WSUShadow shadow{{0, 0, 0, 0.8f}, 2, {10, 10}};
    wsu_element_set_shadow(card, &shadow);
    wsu_element_insert_child(board, card, -1);
    WSUElement disc = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(disc, {75, 20, 30, 30});
    WSUPath circle = wsu_path_create();
    wsu_path_add_ellipse(circle, {0, 0, 30, 30});
    WSUPaint fill = solid(red);
    wsu_shape_set(disc, circle, &fill, false, nullptr, nullptr);
    wsu_element_set_shadow(disc, &shadow);
    wsu_element_insert_child(board, disc, -1);
    Pixels p = co_await Render{board, 120};
    auto under = p.at(65, 55), beside = p.at(5, 5), body = p.at(40, 35), disc_shadow = p.at(100, 55);
    check(under.r < 200 && under.r == under.g, "a container's shadow darkens below and to the right: %s",
          describe(under).c_str());
    check(close_to(beside, 255, 255, 255) && close_to(body, 0, 0, 255), "and does not cover the element or the far side: %s %s",
          describe(beside).c_str(), describe(body).c_str());
    check(disc_shadow.r < 200 && disc_shadow.r == disc_shadow.g, "a shape's shadow follows the shape: %s",
          describe(disc_shadow).c_str());
    auto corner_shadow = p.at(106, 22);
    check(close_to(corner_shadow, 255, 255, 255, 255, 12), "but not its bounding box: %s", describe(corner_shadow).c_str());
    // A container's shadow takes the shape of its clip.
    WSUShadow sharp{{0, 0, 0, 1}, 0, {10, 10}};
    wsu_element_set_shadow(card, &sharp);
    p = co_await Render{board, 120};
    check(p.at(68, 58).r < 30, "a sharp shadow's offset corner is dark: %s", describe(p.at(68, 58)).c_str());
    WSUPath rounded = wsu_path_create();
    wsu_path_add_rounded_rect(rounded, {0, 0, 40, 30}, {14, 14}, false);
    wsu_element_set_clip(card, rounded);
    wsu_release(rounded);
    p = co_await Render{board, 120};
    check(close_to(p.at(68, 58), 255, 255, 255) && p.at(50, 50).r < 30,
          "with a rounded clip the shadow's corner is rounded: %s at the corner, %s inside", describe(p.at(68, 58)).c_str(),
          describe(p.at(50, 50)).c_str());
    wsu_element_set_shadow(card, nullptr);
    p = co_await Render{board, 120};
    check(close_to(p.at(65, 55), 255, 255, 255), "removing the shadow removes it: %s", describe(p.at(65, 55)).c_str());
    wsu_release(card);
    wsu_release(disc);
    wsu_release(circle);

    // The theme reaches what the bridge draws for the shim: the material
    // fallback and default text colour follow it.
    WSUElement material = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(material, {0, 0, 20, 20});
    WSUPath square = rect_path({0, 0, 20, 20});
    WSUPaint thick{};
    thick.kind = WSUPaintMaterial;
    thick.material_thickness = 4;
    wsu_shape_set(material, square, &thick, false, nullptr, nullptr);
    wsu_element_insert_child(board, material, -1);
    p = co_await Render{board, 120};
    auto light = p.at(10, 10);
    wsu_application_set_theme(WSUThemeDark);
    wsu_shape_set(material, square, &thick, false, nullptr, nullptr);
    p = co_await Render{board, 120};
    auto dark = p.at(10, 10);
    check(light.r > 200 && dark.r < 100, "the material fallback is light in the light theme and dark in the dark: %s, %s",
          describe(light).c_str(), describe(dark).c_str());
    WSUElement label = wsu_element_create(WSUElementText);
    wsu_text_set(label, "Hi", nullptr, 0, nullptr);
    wsu_element_set_frame(label, {0, 50, 60, 30});
    WSUElement dark_board = container({0, 0, 60, 80}, black);
    wsu_element_insert_child(dark_board, label, -1);
    stage_add(dark_board);
    p = co_await Render{dark_board, 60};
    int bright = 0;
    for (int y = 0; y < p.height; ++y)
        for (int x = 0; x < p.width; ++x)
            if (p.at_pixel(x, y).r > 200) ++bright;
    check(bright > 10, "text with no runs is drawn in the dark theme's light colour (%d bright pixels)", bright);
    wsu_application_set_theme(WSUThemeLight);
    wsu_release(label);
    wsu_release(material);
    wsu_release(square);
    stage_clear(dark_board);
    stage_clear(board);
}

Task scenario_system()
{
    WSUSystemAppearance appearance{};
    wsu_system_appearance(&appearance);
    check(appearance.accent.alpha > 0, "system appearance: dark=%d high-contrast=%d reduce-motion=%d accent=(%.2f,%.2f,%.2f)",
          appearance.is_dark, appearance.is_high_contrast, appearance.reduces_motion, appearance.accent.red,
          appearance.accent.green, appearance.accent.blue);
    const int screens = wsu_screen_count();
    check(screens >= 1, "%d screen(s)", screens);
    WSUScreenInfo info{};
    check(wsu_screen_info(0, &info) == 0 && info.is_primary && info.scale >= 1 && info.frame.width > 0 &&
              info.work_area.height <= info.frame.height,
          "screen 0 is primary: %.0f x %.0f points at %.2f", info.frame.width, info.frame.height, info.scale);
    const WSUStatus out_of_range = wsu_screen_info(screens, &info);
    check(out_of_range != 0, "an out-of-range screen fails: %s", wsu_last_error_message());
    WSUPoint pointer = wsu_pointer_location();
    log("  pointer at (%.1f, %.1f), modifiers 0x%x, buttons 0x%x\n", pointer.x, pointer.y, wsu_current_modifiers(),
        wsu_current_pointer_buttons());
    check(wsu_open_url("") != 0, "open_url with an empty URL fails");

    // wsu_post from another thread runs on the UI thread.
    static DWORD ui_thread = GetCurrentThreadId();
    static DWORD ran_on = 0;
    struct Waiter
    {
        bool await_ready() { return false; }
        void await_suspend(std::coroutine_handle<> handle)
        {
            std::thread([handle] {
                wsu_post(
                    [](void *context) {
                        ran_on = GetCurrentThreadId();
                        std::coroutine_handle<>::from_address(context).resume();
                    },
                    handle.address());
            }).detach();
        }
        void await_resume() {}
    };
    co_await Waiter{};
    check(ran_on == ui_thread, "wsu_post from another thread runs on the UI thread");

    // wsu_watch_event drains on the UI thread when the event is signalled.
    static HANDLE event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    static int drained = 0;
    static DWORD drained_on = 0;
    wsu_watch_event(
        event,
        [](void *) {
            drained++;
            drained_on = GetCurrentThreadId();
        },
        nullptr);
    std::thread([] { SetEvent(event); }).detach();
    co_await Delay{200};
    check(drained == 1 && drained_on == ui_thread, "a watched event drains once on the UI thread (%d)", drained);
    SetEvent(event);
    co_await Delay{200};
    check(drained == 2, "and again when signalled again (%d)", drained);

    // A theme change arrives as a WM_SETTINGCHANGE broadcast; send one to
    // the bridge's own notification window (not a real settings change).
    const int before = g_appearance_changes;
    HWND notifications = FindWindowW(L"WSUBridgeNotifications", nullptr);
    check(notifications != nullptr, "the bridge listens for system setting changes");
    SendMessageW(notifications, WM_SETTINGCHANGE, 0, reinterpret_cast<LPARAM>(L"ImmersiveColorSet"));
    SendMessageW(notifications, WM_SETTINGCHANGE, SPI_SETHIGHCONTRAST, 0);
    co_await Delay{100};
    check(g_appearance_changes == before + 1, "appearance_changed is called once for a burst of changes (%d)",
          g_appearance_changes - before);
}

Task scenario_errors()
{
    // Invalid handles fail cleanly with a message.
    wsu_element_set_frame(nullptr, {0, 0, 1, 1});
    check(std::strstr(wsu_last_error_message(), "NULL") != nullptr, "a NULL element is reported: %s", wsu_last_error_message());
    WSUPath path = wsu_path_create();
    wsu_element_set_frame(reinterpret_cast<WSUElement>(path), {0, 0, 1, 1});
    check(std::strstr(wsu_last_error_message(), "not a live element") != nullptr, "a path passed as an element is reported: %s",
          wsu_last_error_message());
    wsu_release(path);

    // Element kinds of later slices.
    WSUElement button = wsu_element_create(WSUElementButton);
    check(button == nullptr && std::strstr(wsu_last_error_message(), "not implemented"),
          "an unimplemented element kind gives NULL: %s", wsu_last_error_message());

    // Every unimplemented function fails and says so.
    int failures = 0;
    auto expect = [&](const char *name, bool failed) {
        const bool said = std::strstr(wsu_last_error_message(), "not implemented") != nullptr &&
                          std::strstr(wsu_last_error_message(), name) != nullptr;
        if (!failed || !said)
        {
            ++failures;
            log("  FAIL %s: failed=%d message=%s\n", name, failed, wsu_last_error_message());
        }
    };
    uint8_t byte = 0;
    WSUDataItem item{"public.utf8-plain-text", &byte, 1};
    expect("wsu_clipboard_set", wsu_clipboard_set(&item, 1) != 0);
    expect("wsu_clipboard_change_count", wsu_clipboard_change_count() == 0);
    expect("wsu_clipboard_has_type", !wsu_clipboard_has_type("public.png"));
    expect("wsu_clipboard_read", wsu_clipboard_read("public.png", [](void *, const uint8_t *, size_t) {}, nullptr) != 0);
    expect("wsu_image_create_file_icon", wsu_image_create_file_icon("C:\\Windows", 16) == nullptr);
    wsu_canvas_begin(nullptr, {1, 1}); expect("wsu_canvas_begin", true);
    wsu_canvas_end(nullptr); expect("wsu_canvas_end", true);
    wsu_canvas_save(nullptr); expect("wsu_canvas_save", true);
    wsu_canvas_restore(nullptr); expect("wsu_canvas_restore", true);
    wsu_canvas_concat_transform(nullptr, {1, 0, 0, 1, 0, 0}); expect("wsu_canvas_concat_transform", true);
    wsu_canvas_clip(nullptr, nullptr, false); expect("wsu_canvas_clip", true);
    wsu_canvas_set_opacity(nullptr, 1); expect("wsu_canvas_set_opacity", true);
    wsu_canvas_fill(nullptr, nullptr, nullptr, false); expect("wsu_canvas_fill", true);
    wsu_canvas_stroke(nullptr, nullptr, nullptr, nullptr); expect("wsu_canvas_stroke", true);
    wsu_canvas_draw_image(nullptr, nullptr, {}, WSUImageInterpolationDefault, {}); expect("wsu_canvas_draw_image", true);
    wsu_canvas_draw_text(nullptr, "", nullptr, 0, nullptr, {}); expect("wsu_canvas_draw_text", true);
    expect("wsu_canvas_snapshot", wsu_canvas_snapshot(nullptr, 1) == nullptr);
    expect("wsu_graphics_device", wsu_graphics_device() == nullptr);
    expect("wsu_swap_chain_configure", wsu_swap_chain_configure(nullptr, 1, 1, 87) != 0);
    expect("wsu_swap_chain_native", wsu_swap_chain_native(nullptr) == nullptr);
    wsu_scroll_set_callbacks(nullptr, nullptr); expect("wsu_scroll_set_callbacks", true);
    wsu_scroll_set_axes(nullptr, true, true); expect("wsu_scroll_set_axes", true);
    wsu_scroll_set_indicators_visible(nullptr, true); expect("wsu_scroll_set_indicators_visible", true);
    wsu_scroll_offset(nullptr); expect("wsu_scroll_offset", true);
    wsu_scroll_set_offset(nullptr, {}, false); expect("wsu_scroll_set_offset", true);
    wsu_control_set_callbacks(nullptr, nullptr); expect("wsu_control_set_callbacks", true);
    wsu_control_set_title(nullptr, ""); expect("wsu_control_set_title", true);
    wsu_control_set_image(nullptr, nullptr); expect("wsu_control_set_image", true);
    wsu_control_set_size(nullptr, WSUControlSizeRegular); expect("wsu_control_set_size", true);
    wsu_control_set_prominence(nullptr, WSUControlProminenceStandard); expect("wsu_control_set_prominence", true);
    wsu_control_set_value(nullptr, 0); expect("wsu_control_set_value", true);
    wsu_control_value(nullptr); expect("wsu_control_value", true);
    wsu_control_set_range(nullptr, 0, 1, 0); expect("wsu_control_set_range", true);
    wsu_control_set_items(nullptr, nullptr, 0); expect("wsu_control_set_items", true);
    wsu_progress_set_style(nullptr, false, false); expect("wsu_progress_set_style", true);
    wsu_color_well_set(nullptr, {}, false); expect("wsu_color_well_set", true);
    wsu_control_measure(nullptr, {}); expect("wsu_control_measure", true);
    wsu_field_set_text(nullptr, ""); expect("wsu_field_set_text", true);
    wsu_field_read_text(nullptr, [](void *, const char *) {}, nullptr); expect("wsu_field_read_text", true);
    wsu_field_set_placeholder(nullptr, ""); expect("wsu_field_set_placeholder", true);
    wsu_field_set_font(nullptr, nullptr, {}); expect("wsu_field_set_font", true);
    wsu_field_set_editable(nullptr, true); expect("wsu_field_set_editable", true);
    wsu_field_set_plain(nullptr, true); expect("wsu_field_set_plain", true);
    wsu_field_set_alignment(nullptr, WSUTextAlignmentLeading); expect("wsu_field_set_alignment", true);
    wsu_field_set_selection(nullptr, 0, 0); expect("wsu_field_set_selection", true);
    int32_t location = 5, length = 5;
    wsu_field_selection(nullptr, &location, &length); expect("wsu_field_selection", location == 0 && length == 0);
    wsu_field_insert(nullptr, ""); expect("wsu_field_insert", true);
    wsu_field_content_height(nullptr, 10); expect("wsu_field_content_height", true);
    wsu_field_scroll_selection_to_visible(nullptr); expect("wsu_field_scroll_selection_to_visible", true);
    expect("wsu_menu_create", wsu_menu_create("File", nullptr) == nullptr);
    wsu_menu_set_items(nullptr, nullptr, 0); expect("wsu_menu_set_items", true);
    wsu_menu_update_item(nullptr, 0, nullptr); expect("wsu_menu_update_item", true);
    wsu_menu_popup(nullptr, nullptr, {}); expect("wsu_menu_popup", true);
    wsu_element_set_context_menu(nullptr, nullptr); expect("wsu_element_set_context_menu", true);
    wsu_button_set_menu(nullptr, nullptr); expect("wsu_button_set_menu", true);
    expect("wsu_popover_show", wsu_popover_show(nullptr, {}, nullptr, {}, WSUEdgeTop, nullptr, nullptr) != 0);
    wsu_popover_dismiss(nullptr); expect("wsu_popover_dismiss", true);
    wsu_popover_set_content_size(nullptr, {}); expect("wsu_popover_set_content_size", true);
    expect("wsu_sheet_show", wsu_sheet_show(nullptr, nullptr, {}) != 0);
    wsu_sheet_dismiss(nullptr); expect("wsu_sheet_dismiss", true);
    WSUAlert alert{};
    expect("wsu_alert_show", wsu_alert_show(nullptr, &alert, nullptr, nullptr) != 0);
    bool suppressed = true;
    expect("wsu_alert_run_modal", wsu_alert_run_modal(nullptr, &alert, &suppressed) < 0 && !suppressed);
    WSUFileDialog dialog{};
    expect("wsu_file_dialog_run", !wsu_file_dialog_run(nullptr, &dialog, nullptr, nullptr));
    wsu_color_panel_show({}, false, nullptr, nullptr); expect("wsu_color_panel_show", true);
    wsu_color_panel_hide(); expect("wsu_color_panel_hide", true);
    expect("wsu_drag_type_count", wsu_drag_type_count(nullptr) == 0);
    expect("wsu_drag_type", wsu_drag_type(nullptr, 0) == nullptr);
    expect("wsu_drag_read", wsu_drag_read(nullptr, "public.png", nullptr, nullptr) != 0);
    wsu_element_set_drop_callbacks(nullptr, nullptr); expect("wsu_element_set_drop_callbacks", true);
    expect("wsu_drag_begin", wsu_drag_begin(nullptr, nullptr, 0, nullptr, 0, nullptr, nullptr) != 0);
    check(failures == 0, "every unimplemented function fails and says it is not implemented (%d wrong)", failures);
    co_return;
}

void check_exports()
{
    // Every function the header declares is exported.
    char path[MAX_PATH];
    GetModuleFileNameA(nullptr, path, MAX_PATH);
    std::string header = path;
    header = header.substr(0, header.find_last_of('\\'));
    header += "\\..\\..\\include\\WSUBridge.h";
    FILE *file = std::fopen(header.c_str(), "rb");
    if (!check(file != nullptr, "the header is readable at %s", header.c_str())) return;
    std::string text;
    char buffer[4096];
    size_t count;
    while ((count = std::fread(buffer, 1, sizeof buffer, file)) > 0) text.append(buffer, count);
    std::fclose(file);
    HMODULE bridge = GetModuleHandleW(L"WSUBridge.dll");
    int declared = 0, missing = 0;
    size_t at = 0;
    while ((at = text.find("WSU_API ", at)) != std::string::npos)
    {
        at += 8;
        const size_t paren = text.find('(', at);
        if (paren == std::string::npos) break;
        size_t end = paren;
        while (end > at && (std::isalnum(static_cast<unsigned char>(text[end - 1])) || text[end - 1] == '_')) --end;
        const std::string name = text.substr(end, paren - end);
        if (name.rfind("wsu_", 0) != 0) continue;
        ++declared;
        if (!GetProcAddress(bridge, name.c_str()))
        {
            ++missing;
            log("  missing export: %s\n", name.c_str());
        }
    }
    check(declared > 150 && missing == 0, "all %d functions in the header are exported (%d missing)", declared, missing);
}

Task scenario_probe()
{
    // Not part of the suite: questions about WinUI, answered by running.
    {
        WSUWindow shown = wsu_window_create(WSUWindowStyleTitled, nullptr);
        wsu_window_set_title(shown, "WSU shadow probe");
        wsu_window_set_content_size(shown, {120, 80});
        WSUElement root = wsu_window_root(shown);
        wsu_element_set_background(root, white);
        WSUElement disc = wsu_element_create(WSUElementShape);
        wsu_element_set_frame(disc, {20, 20, 30, 30});
        WSUPath circle = wsu_path_create();
        wsu_path_add_ellipse(circle, {0, 0, 30, 30});
        WSUPaint fill = solid(red);
        wsu_shape_set(disc, circle, &fill, false, nullptr, nullptr);
        WSUShadow shadow{{0, 0, 0, 0.8f}, 2, {10, 10}};
        wsu_element_set_shadow(disc, &shadow);
        wsu_element_insert_child(root, disc, -1);
        wsu_window_show(shown, false);
        co_await Delay{500};
        Pixels p = co_await Render{root, 120};
        log("  shape shadow in a shown window: %s\n", describe(p.at(45, 55)).c_str());
        HWND hwnd = FindWindowW(nullptr, L"WSU shadow probe");
        log("  style 0x%08llX ex 0x%08llX\n", static_cast<unsigned long long>(GetWindowLongPtrW(hwnd, GWL_STYLE)),
            static_cast<unsigned long long>(GetWindowLongPtrW(hwnd, GWL_EXSTYLE)));
        wsu_window_set_style(shown, WSUWindowStyleBorderless);
        co_await Delay{200};
        RECT w{}, c{};
        GetWindowRect(hwnd, &w);
        GetClientRect(hwnd, &c);
        log("  borderless: style 0x%08llX window %ldx%ld client %ldx%ld\n",
            static_cast<unsigned long long>(GetWindowLongPtrW(hwnd, GWL_STYLE)), w.right - w.left, w.bottom - w.top, c.right,
            c.bottom);
        wsu_window_close(shown);
        wsu_release(shown);
        wsu_release(disc);
        wsu_release(circle);
    }
    WSUElement detached = container({0, 0, 20, 20}, red);
    Pixels p = co_await Render{detached, 20};
    log("  detached element: ok=%d %dx%d %s\n", p.ok, p.width, p.height, describe(p.at(10, 10)).c_str());
    wsu_release(detached);

    WSUElement clear_board = container({0, 0, 40, 40}, {0, 0, 0, 0});
    WSUElement child = container({10, 10, 10, 10}, green);
    wsu_element_insert_child(clear_board, child, -1);
    wsu_release(child);
    stage_add(clear_board);
    p = co_await Render{clear_board, 40};
    log("  transparent board with a child: ok=%d %dx%d %s\n", p.ok, p.width, p.height, describe(p.at(15, 15)).c_str());
    stage_clear(clear_board);

    for (int round = 0; round < 7; ++round)
    {
        // A capture of a single image element.
        std::vector<uint8_t> pixels(16 * 16 * 4, 255);
        WSUImage image = wsu_image_create_pixels(pixels.data(), 16, 16, 64, WSUPixelFormatBGRA8Premultiplied, 1);
        WSUElement view = wsu_element_create(WSUElementImage);
        wsu_element_set_frame(view, {0, 0, 16, 16});
        wsu_image_set(view, image, WSUImageInterpolationDefault, {0, 0, 0, 0});
        stage_add(view);
        const char *how = "at once";
        if (round == 1) { co_await NextTurn{}; how = "after a turn"; }
        if (round == 2) { co_await Delay{16}; how = "after 16 ms"; }
        if (round == 3) { co_await Delay{50}; how = "after 50 ms"; }
        if (round == 4) { co_await Delay{100}; how = "after 100 ms"; }
        if (round == 5) { co_await Render{view, 16}; how = "after a first render"; }
        if (round == 6) { co_await Render{view, 16}; co_await Render{view, 16}; how = "after two renders"; }
        p = co_await Render{view, 16};
        log("  image element %s: ok=%d %dx%d %s\n", how, p.ok, p.width, p.height, describe(p.at(8, 8)).c_str());
        stage_clear(view);
        wsu_release(image);
    }

    // Focus in a window shown without activation.
    static int focus_events = 0;
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU probe");
    WSUElement target = container({10, 10, 50, 50}, red);
    WSUInputCallbacks callbacks{};
    callbacks.focus_changed = [](void *, bool has) { focus_events += has ? 1 : 100; };
    wsu_element_set_input_callbacks(target, &callbacks);
    wsu_element_set_focusable(target, true);
    wsu_element_insert_child(wsu_window_root(window), target, -1);
    log("  focus before showing: %d (%s)\n", wsu_element_focus(target), wsu_last_error_message());
    wsu_window_show(window, false);
    co_await Delay{300};
    const bool focused = wsu_element_focus(target);
    log("  focus after showing: returned %d, events %d, focused element %p\n", focused, focus_events,
        static_cast<void *>(wsu_window_focused_element(window)));
    co_await Delay{300};
    log("  focus 300 ms later: events %d, focused element is target: %d\n", focus_events,
        wsu_window_focused_element(window) == target);
    HWND top = FindWindowW(nullptr, L"WSU probe");
    static HWND input = nullptr;
    EnumChildWindows(
        top,
        [](HWND child, LPARAM) -> BOOL {
            wchar_t name[128];
            GetClassNameW(child, name, 128);
            log("  child window %p class %ls parent %p\n", static_cast<void *>(child), name, static_cast<void *>(GetParent(child)));
            if (std::wcscmp(name, L"InputSiteWindowClass") == 0) input = child;
            return TRUE;
        },
        0);

    // Do window messages posted to the input site reach XAML's pointer and
    // key events? (Messages to this process's own window, not system input.)
    static int downs = 0, keys = 0;
    callbacks.pointer_down = [](void *, const WSUPointerEvent *e) {
        log("  pointer_down at (%.1f, %.1f) buttons %u\n", e->location.x, e->location.y, e->buttons);
        downs++;
        return true;
    };
    callbacks.key_down = [](void *, const WSUKeyEvent *e) {
        log("  key_down vk %u chars \"%s\"\n", e->virtual_key, e->characters);
        keys++;
        return true;
    };
    wsu_element_set_input_callbacks(target, &callbacks);
    const double scale = wsu_window_scale(window);
    const LPARAM where = MAKELPARAM(static_cast<int>(30 * scale), static_cast<int>(30 * scale));
    PostMessageW(input, WM_MOUSEMOVE, 0, where);
    PostMessageW(input, WM_LBUTTONDOWN, MK_LBUTTON, where);
    PostMessageW(input, WM_LBUTTONUP, 0, where);
    PostMessageW(input, WM_KEYDOWN, 'A', 0x001E0001);
    PostMessageW(input, WM_CHAR, 'a', 0x001E0001);
    PostMessageW(input, WM_KEYUP, 'A', 0xC01E0001);
    co_await Delay{400};
    log("  posted messages: %d pointer downs, %d key downs\n", downs, keys);
    wsu_window_close(window);
    wsu_release(window);
    wsu_release(target);
}

// MARK: Runner

struct Scenario
{
    const char *name;
    Task (*run)();
};

const Scenario scenarios[] = {
    {"frames", scenario_frames},       {"stacking", scenario_stacking}, {"clip", scenario_clip},
    {"shapes", scenario_shapes},       {"text", scenario_text},         {"images", scenario_images},
    {"handles", scenario_handles},     {"windows", scenario_windows},   {"accessibility", scenario_accessibility},
    {"input", scenario_input},         {"appearance", scenario_appearance}, {"system", scenario_system},
    {"errors", scenario_errors},       {"probe", scenario_probe},
};

std::vector<std::string> g_selected;
bool g_refuse_termination = false;
int g_should_terminate_calls = 0;
int g_will_terminate_calls = 0;
double g_started = 0;

bool selected(const char *name)
{
    if (g_selected.empty()) return std::strcmp(name, "probe") != 0;
    for (auto const &s : g_selected)
        if (s == name) return true;
    return false;
}

Task run_all()
{
    const double started = GetTickCount64() / 1000.0;
    g_stage = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_content_size(g_stage, {400, 300});
    g_scenario = "exports";
    log("exports\n");
    check_exports();
    for (auto const &scenario : scenarios)
    {
        if (!selected(scenario.name)) continue;
        g_scenario = scenario.name;
        log("%s\n", scenario.name);
        co_await scenario.run();
    }
    g_started = started;

    // The run ends as a macOS app does: asked to quit, the app consults
    // should_terminate, and after will_terminate the process exits. The
    // summary is printed from will_terminate, which exits with the result.
    g_scenario = "termination";
    log("termination\n");
    g_refuse_termination = true;
    wsu_application_terminate(false);
    check(g_should_terminate_calls == 1 && g_will_terminate_calls == 0, "should_terminate can refuse to quit (asked %d)",
          g_should_terminate_calls);
    co_await NextTurn{};
    g_refuse_termination = false;
    wsu_application_terminate(false);
    log("  FAIL wsu_application_terminate returned instead of ending the process\n");
    ExitProcess(1);
}

void finish(void *)
{
    ++g_will_terminate_calls;
    check(g_should_terminate_calls == 2 && g_will_terminate_calls == 1,
          "will_terminate is the last call before the process exits (asked %d)", g_should_terminate_calls);
    log("\n%d checks, %d failed, %.1f s\n", g_checks, g_failures, GetTickCount64() / 1000.0 - g_started);
    std::fflush(stdout);
    ExitProcess(g_failures == 0 ? 0 : 1);
}

Task *g_main_task = nullptr;

} // namespace

int main(int argc, char **argv)
{
    bool thread_violation = false;
    for (int i = 1; i < argc; ++i)
    {
        if (std::strcmp(argv[i], "--thread-violation") == 0) thread_violation = true;
        else g_selected.push_back(argv[i]);
    }
    WSUApplicationOptions options{};
    options.theme = WSUThemeLight;
    options.display_name = "WSU bridge tests";
    options.keeps_running_without_windows = true;
    WSUApplicationCallbacks callbacks{};
    if (thread_violation)
    {
        callbacks.launched = [](void *) {
            std::thread([] {
                log("calling wsu_element_create off the UI thread\n");
                WSUElement element = wsu_element_create(WSUElementContainer);
                log("returned %p: no thread check (a Release build)\n", static_cast<void *>(element));
                ExitProcess(3);
            }).join();
        };
    }
    else
    {
        callbacks.launched = [](void *) {
            g_main_task = new Task(run_all());
            g_main_task->start();
        };
        callbacks.appearance_changed = [](void *) { g_appearance_changes++; };
        callbacks.should_terminate = [](void *) {
            ++g_should_terminate_calls;
            return !g_refuse_termination;
        };
        callbacks.will_terminate = finish;
    }
    const WSUStatus status = wsu_application_run(&options, &callbacks);
    log("wsu_application_run returned 0x%08X: %s\n", static_cast<unsigned>(status), wsu_last_error_message());
    return 2;
}
