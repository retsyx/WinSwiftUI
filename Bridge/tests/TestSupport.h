// TestSupport.h: what every bridge test scenario shares: checks, coroutines
// that wait for the UI loop, rendering and pixel helpers, and the stage
// window. A scenario file includes this, defines its scenarios in namespace
// bridge_tests, and lists them in the table in BridgeTests.cpp.
#pragma once

#include <windows.h>
#include <psapi.h>
#include <UIAutomation.h>
#include <shlwapi.h>
#include <dwmapi.h>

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

namespace bridge_tests {

/// How often appearance_changed was called.
inline int g_appearance_changes = 0;
/// How often will_wait was called.
inline int g_will_wait_calls = 0;
/// What happened at launch, in order.
inline std::string g_launch_order;
/// This run's single-instance key, and what open_urls received.
inline std::string g_instance_key;
inline std::vector<std::string> g_opened_urls;
/// How often reopen was called.
inline int g_reopen_calls = 0;

// MARK: Checks

inline int g_failures = 0;
inline int g_checks = 0;
inline std::string g_scenario;

inline void log(const char *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    std::vfprintf(stdout, format, arguments);
    va_end(arguments);
    std::fflush(stdout);
}

inline bool check(bool condition, const char *format, ...)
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

inline void resume_from_post(void *context)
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
    /// The scale wsu_element_render reported.
    double reported_scale = 0;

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

inline std::string describe(Pixels::Color c)
{
    char text[64];
    std::snprintf(text, sizeof text, "rgba(%d,%d,%d,%d)", c.r, c.g, c.b, c.a);
    return text;
}

/// With WSU_TEST_DUMP set to a directory, every render is saved there as a
/// numbered BMP, for looking at failures.
inline void dump(Pixels const &p)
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

inline bool close_to(Pixels::Color c, int r, int g, int b, int a = 255, int tolerance = 6)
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

    static void receive(void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride, double scale)
    {
        auto self = static_cast<Render *>(context);
        self->result.reported_scale = scale;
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

inline constexpr WSUColor red{1, 0, 0, 1}, green{0, 1, 0, 1}, blue{0, 0, 1, 1}, white{1, 1, 1, 1}, black{0, 0, 0, 1};

/// A hidden window that hosts elements for rendering. Never shown.
inline WSUWindow g_stage = nullptr;

inline WSUElement container(WSURect frame, WSUColor background)
{
    WSUElement element = wsu_element_create(WSUElementContainer);
    wsu_element_set_frame(element, frame);
    wsu_element_set_background(element, background);
    return element;
}

/// Adds `element` to the stage's root, taking over the caller's reference.
inline void stage_add(WSUElement element)
{
    wsu_element_insert_child(wsu_window_root(g_stage), element, -1);
    wsu_release(element);
}

inline void stage_clear(WSUElement element)
{
    wsu_element_remove_from_parent(element);
}

inline WSUPath rect_path(WSURect rect)
{
    WSUPath path = wsu_path_create();
    wsu_path_add_rect(path, rect);
    return path;
}

inline WSUPaint solid(WSUColor color)
{
    WSUPaint paint{};
    paint.kind = WSUPaintColor;
    paint.color = color;
    return paint;
}

} // namespace bridge_tests

using namespace bridge_tests;
