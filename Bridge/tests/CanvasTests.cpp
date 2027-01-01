// CanvasTests.cpp: canvas elements (drawing commands, snapshots, agreement
// with shape, image and text elements) and swap-chain elements.
//
// Canvas output is checked with wsu_element_render and wsu_canvas_snapshot.
// Swap-chain content does not appear in a render; the swap-chain scenario
// checks references, layout and presenting from another thread, and with
// WSU_TEST_HOLD set to a number of seconds keeps its window up that long so
// a person can see the swap chain's colours.
#include "TestSupport.h"

#include <d3d11.h>
#include <dxgi1_3.h>

#include <algorithm>
#include <chrono>
#include <optional>

namespace bridge_tests {

namespace {

WSUElement make_canvas(WSURect frame)
{
    WSUElement canvas = wsu_element_create(WSUElementCanvas);
    wsu_element_set_frame(canvas, frame);
    return canvas;
}

void fill_rect(WSUElement canvas, WSURect rect, WSUColor color)
{
    WSUPath path = rect_path(rect);
    WSUPaint paint = solid(color);
    wsu_canvas_fill(canvas, path, &paint, false);
    wsu_release(path);
}

/// The bounding box of ink (pixels darker than the white background) in a
/// region of a render, in points relative to the region's origin.
struct Ink
{
    double x0 = 0, y0 = 0, x1 = 0, y1 = 0;
    int count = 0;
    double darkness = 0;
};

Ink ink_in(Pixels const &p, WSURect region)
{
    Ink ink;
    int min_x = INT32_MAX, min_y = INT32_MAX, max_x = -1, max_y = -1;
    const int px0 = static_cast<int>(std::floor(region.x * p.scale));
    const int py0 = static_cast<int>(std::floor(region.y * p.scale));
    const int px1 = static_cast<int>(std::ceil((region.x + region.width) * p.scale));
    const int py1 = static_cast<int>(std::ceil((region.y + region.height) * p.scale));
    for (int y = std::max(0, py0); y < std::min(p.height, py1); ++y)
    {
        for (int x = std::max(0, px0); x < std::min(p.width, px1); ++x)
        {
            auto c = p.at_pixel(x, y);
            const int dark = 255 - std::min({c.r, c.g, c.b});
            if (dark < 60) continue;
            ++ink.count;
            ink.darkness += dark / 255.0;
            min_x = std::min(min_x, x);
            min_y = std::min(min_y, y);
            max_x = std::max(max_x, x);
            max_y = std::max(max_y, y);
        }
    }
    if (ink.count == 0) return ink;
    ink.x0 = min_x / p.scale - region.x;
    ink.y0 = min_y / p.scale - region.y;
    ink.x1 = (max_x + 1) / p.scale - region.x;
    ink.y1 = (max_y + 1) / p.scale - region.y;
    return ink;
}

/// An image's pixels over white, as an element rendered on a white board
/// shows them, at `scale` pixels per point.
Pixels image_on_white(WSUImage image, double scale)
{
    static Pixels out;
    out = Pixels{};
    if (!image) return out;
    wsu_image_read_pixels(
        image,
        [](void *, const uint8_t *pixels, int32_t w, int32_t h, int32_t stride) {
            out.width = w;
            out.height = h;
            out.stride = w * 4;
            out.data.resize(static_cast<size_t>(w) * h * 4);
            for (int32_t y = 0; y < h; ++y)
                for (int32_t x = 0; x < w; ++x)
                {
                    const uint8_t *s = pixels + static_cast<size_t>(y) * stride + static_cast<size_t>(x) * 4;
                    uint8_t *d = out.data.data() + (static_cast<size_t>(y) * w + x) * 4;
                    for (int c = 0; c < 3; ++c) d[c] = static_cast<uint8_t>(std::min(255, s[c] + 255 - s[3]));
                    d[3] = 255;
                }
            out.ok = true;
        },
        nullptr);
    out.scale = scale;
    return out;
}

/// The bands of rows that have ink in a region of a render, each from its
/// top to its bottom in points from the region's top.
std::vector<std::pair<double, double>> ink_rows(Pixels const &p, WSURect region)
{
    std::vector<std::pair<double, double>> bands;
    const int px0 = std::max(0, static_cast<int>(std::floor(region.x * p.scale)));
    const int px1 = std::min(p.width, static_cast<int>(std::ceil((region.x + region.width) * p.scale)));
    const int py0 = std::max(0, static_cast<int>(std::floor(region.y * p.scale)));
    const int py1 = std::min(p.height, static_cast<int>(std::ceil((region.y + region.height) * p.scale)));
    int start = -1;
    for (int y = py0; y <= py1; ++y)
    {
        bool any = false;
        for (int x = px0; y < py1 && x < px1 && !any; ++x)
        {
            auto c = p.at_pixel(x, y);
            any = 255 - std::min({c.r, c.g, c.b}) >= 60;
        }
        if (any && start < 0) start = y;
        if (!any && start >= 0)
        {
            bands.push_back({start / p.scale - region.y, y / p.scale - region.y});
            start = -1;
        }
    }
    return bands;
}

std::string describe(Ink const &ink)
{
    char text[128];
    std::snprintf(text, sizeof text, "(%.2f, %.2f)-(%.2f, %.2f) %d px", ink.x0, ink.y0, ink.x1, ink.y1, ink.count);
    return text;
}

/// How far two equal-sized regions of a render differ: the largest channel
/// difference, and how many pixels differ by more than `tolerance`.
struct Difference
{
    int worst = 0;
    int over = 0;
    int pixels = 0;
};

Difference compare(Pixels const &p, WSURect a, WSURect b, int tolerance)
{
    Difference d;
    const int w = static_cast<int>(std::floor(a.width * p.scale)), h = static_cast<int>(std::floor(a.height * p.scale));
    const int ax = static_cast<int>(std::lround(a.x * p.scale)), ay = static_cast<int>(std::lround(a.y * p.scale));
    const int bx = static_cast<int>(std::lround(b.x * p.scale)), by = static_cast<int>(std::lround(b.y * p.scale));
    for (int y = 0; y < h; ++y)
    {
        for (int x = 0; x < w; ++x)
        {
            auto c1 = p.at_pixel(ax + x, ay + y), c2 = p.at_pixel(bx + x, by + y);
            const int diff = std::max({std::abs(c1.r - c2.r), std::abs(c1.g - c2.g), std::abs(c1.b - c2.b), std::abs(c1.a - c2.a)});
            d.worst = std::max(d.worst, diff);
            if (diff > tolerance) ++d.over;
            ++d.pixels;
        }
    }
    return d;
}

struct ImagePixels
{
    std::vector<uint8_t> data;
    int width = 0, height = 0;
    Pixels::Color at(int x, int y) const
    {
        if (x < 0 || y < 0 || x >= width || y >= height) return {-1, -1, -1, -1};
        const uint8_t *p = data.data() + (static_cast<size_t>(y) * width + x) * 4;
        return {p[0], p[1], p[2], p[3]};
    }
};

ImagePixels read_image(WSUImage image)
{
    ImagePixels result;
    if (!image) return result;
    wsu_image_read_pixels(
        image,
        [](void *context, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride) {
            auto out = static_cast<ImagePixels *>(context);
            out->width = width;
            out->height = height;
            for (int y = 0; y < height; ++y) out->data.insert(out->data.end(), pixels + y * stride, pixels + y * stride + width * 4);
        },
        &result);
    return result;
}

} // namespace

// MARK: Canvas

Task scenario_canvas()
{
    WSUElement board = container({0, 0, 400, 200}, white);
    stage_add(board);

    WSUElement canvas = make_canvas({10, 10, 100, 80});
    check(canvas != nullptr && wsu_element_kind(canvas) == WSUElementCanvas, "a canvas element is created: %s",
          canvas ? "" : wsu_last_error_message());
    wsu_element_insert_child(board, canvas, -1);

    // A fill, shown in the render of its parent and of itself.
    wsu_canvas_begin(canvas, {100, 80});
    fill_rect(canvas, {0, 0, 50, 40}, red);
    wsu_canvas_end(canvas);
    Pixels p = co_await Render{board, 400};
    check(close_to(p.at(20, 20), 255, 0, 0) && close_to(p.at(58, 48), 255, 0, 0),
          "a filled rectangle shows in the parent's render: %s %s", describe(p.at(20, 20)).c_str(),
          describe(p.at(58, 48)).c_str());
    check(close_to(p.at(61, 30), 255, 255, 255) && close_to(p.at(30, 51), 255, 255, 255) && close_to(p.at(9, 9), 255, 255, 255),
          "and only where it was drawn: %s %s %s", describe(p.at(61, 30)).c_str(), describe(p.at(30, 51)).c_str(),
          describe(p.at(9, 9)).c_str());
    p = co_await Render{canvas, 100};
    check(p.ok && p.width == static_cast<int>(std::lround(100 * p.scale)) && close_to(p.at(10, 10), 255, 0, 0) &&
              p.at(80, 70).a == 0,
          "the canvas renders by itself, transparent where nothing was drawn: %s %s", describe(p.at(10, 10)).c_str(),
          describe(p.at(80, 70)).c_str());

    // Transforms: a translation and a scale, undone by restore.
    wsu_canvas_begin(canvas, {100, 80});
    wsu_canvas_save(canvas);
    wsu_canvas_concat_transform(canvas, {1, 0, 0, 1, 50, 0});
    wsu_canvas_concat_transform(canvas, {2, 0, 0, 2, 0, 0});
    fill_rect(canvas, {0, 0, 10, 10}, green);
    wsu_canvas_restore(canvas);
    fill_rect(canvas, {0, 50, 10, 10}, blue);
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(60 + 1, 10 + 1), 0, 255, 0) && close_to(p.at(60 + 19, 10 + 19), 0, 255, 0) &&
              close_to(p.at(60 + 21, 10 + 10), 255, 255, 255) && close_to(p.at(30, 30), 255, 255, 255),
          "a new list replaces the old; the later transform applies first (scale, then move): %s %s %s %s",
          describe(p.at(61, 11)).c_str(), describe(p.at(79, 29)).c_str(), describe(p.at(81, 20)).c_str(),
          describe(p.at(30, 30)).c_str());
    check(close_to(p.at(15, 65), 0, 0, 255), "restore undoes the transform: %s", describe(p.at(15, 65)).c_str());

    // Clips: the non-zero and even-odd rules, undone by restore.
    WSUPath nested = wsu_path_create();
    wsu_path_add_rect(nested, {10, 10, 60, 60});
    wsu_path_add_rect(nested, {30, 30, 20, 20});
    WSUPath everything = rect_path({0, 0, 100, 80});
    WSUPaint dark = solid(black);
    wsu_canvas_begin(canvas, {100, 80});
    wsu_canvas_save(canvas);
    wsu_canvas_clip(canvas, nested, true);
    wsu_canvas_fill(canvas, everything, &dark, false);
    wsu_canvas_restore(canvas);
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 20, 10 + 20), 0, 0, 0) && close_to(p.at(10 + 40, 10 + 40), 255, 255, 255) &&
              close_to(p.at(10 + 5, 10 + 5), 255, 255, 255),
          "an even-odd clip leaves a hole: ring %s, hole %s, outside %s", describe(p.at(30, 30)).c_str(),
          describe(p.at(50, 50)).c_str(), describe(p.at(15, 15)).c_str());
    wsu_canvas_begin(canvas, {100, 80});
    wsu_canvas_save(canvas);
    wsu_canvas_clip(canvas, nested, false);
    wsu_canvas_fill(canvas, everything, &dark, false);
    wsu_canvas_restore(canvas);
    fill_rect(canvas, {80, 0, 20, 20}, blue);
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 40, 10 + 40), 0, 0, 0) && close_to(p.at(10 + 5, 10 + 5), 255, 255, 255),
          "a non-zero clip of the same path has no hole: %s, outside %s", describe(p.at(50, 50)).c_str(),
          describe(p.at(15, 15)).c_str());
    check(close_to(p.at(10 + 90, 10 + 10), 0, 0, 255), "restore removes the clip: %s", describe(p.at(100, 20)).c_str());

    // Opacity applies to each drawing, and restore puts it back.
    wsu_canvas_begin(canvas, {100, 80});
    wsu_canvas_save(canvas);
    wsu_canvas_set_opacity(canvas, 0.5);
    fill_rect(canvas, {0, 0, 40, 40}, black);
    fill_rect(canvas, {20, 20, 40, 40}, black);
    wsu_canvas_restore(canvas);
    fill_rect(canvas, {70, 0, 20, 20}, black);
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 10, 10 + 10), 128, 128, 128, 255, 8), "black at opacity 0.5 over white is mid grey: %s",
          describe(p.at(20, 20)).c_str());
    check(close_to(p.at(10 + 30, 10 + 30), 64, 64, 64, 255, 8),
          "each drawing takes the opacity by itself, so overlaps are darker: %s", describe(p.at(40, 40)).c_str());
    check(close_to(p.at(10 + 80, 10 + 10), 0, 0, 0), "restore puts the opacity back: %s", describe(p.at(90, 20)).c_str());

    // Strokes and dashes.
    WSUPath square = rect_path({20, 20, 40, 40});
    WSUPaint stroke = solid(blue);
    WSUStrokeStyle style{10, WSULineCapButt, WSULineJoinMiter, 10, nullptr, 0, 0};
    double dashes[2] = {10, 10};
    WSUStrokeStyle dashed{4, WSULineCapButt, WSULineJoinMiter, 10, dashes, 2, 0};
    WSUPath line = wsu_path_create();
    wsu_path_move_to(line, {0, 75});
    wsu_path_line_to(line, {100, 75});
    wsu_canvas_begin(canvas, {100, 80});
    wsu_canvas_stroke(canvas, square, &stroke, &style);
    wsu_canvas_stroke(canvas, line, &stroke, &dashed);
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 16, 10 + 40), 0, 0, 255) && close_to(p.at(10 + 24, 10 + 40), 0, 0, 255) &&
              close_to(p.at(10 + 13, 10 + 40), 255, 255, 255) && close_to(p.at(10 + 27, 10 + 40), 255, 255, 255) &&
              close_to(p.at(10 + 40, 10 + 40), 255, 255, 255),
          "a stroke 10 points wide is centred on the outline: %s %s | %s %s | %s", describe(p.at(26, 50)).c_str(),
          describe(p.at(34, 50)).c_str(), describe(p.at(23, 50)).c_str(), describe(p.at(37, 50)).c_str(),
          describe(p.at(50, 50)).c_str());
    check(close_to(p.at(10 + 5, 10 + 75), 0, 0, 255) && close_to(p.at(10 + 15, 10 + 75), 255, 255, 255) &&
              close_to(p.at(10 + 25, 10 + 75), 0, 0, 255),
          "dashes alternate every 10 points: %s %s %s", describe(p.at(15, 85)).c_str(), describe(p.at(25, 85)).c_str(),
          describe(p.at(35, 85)).c_str());

    // A list being recorded does not show until it ends.
    wsu_canvas_begin(canvas, {100, 80});
    fill_rect(canvas, {0, 0, 100, 80}, green);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 40, 10 + 40), 255, 255, 255) && close_to(p.at(10 + 16, 10 + 40), 0, 0, 255),
          "until the new list ends the old one shows: %s %s", describe(p.at(50, 50)).c_str(), describe(p.at(26, 50)).c_str());
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 40, 10 + 40), 0, 255, 0), "and then the new one: %s", describe(p.at(50, 50)).c_str());

    // The canvas draws at its own size from the frame's corner, whatever
    // the frame's size.
    wsu_element_set_frame(canvas, {10, 10, 50, 40});
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 80, 10 + 60), 0, 255, 0), "a smaller frame does not cut or squeeze the canvas: %s",
          describe(p.at(90, 70)).c_str());
    wsu_element_set_frame(canvas, {10, 10, 100, 80});

    // A shadow is of what the canvas draws, and follows a new list.
    WSUShadow shadow{{0, 0, 0, 1}, 0, {6, 6}};
    wsu_canvas_begin(canvas, {100, 80});
    fill_rect(canvas, {0, 0, 50, 40}, green);
    wsu_canvas_end(canvas);
    wsu_element_set_shadow(canvas, &shadow);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 53, 10 + 43), 0, 0, 0) && close_to(p.at(10 + 80, 10 + 60), 255, 255, 255) &&
              close_to(p.at(10 + 25, 10 + 20), 0, 255, 0),
          "a canvas's shadow is the shape of its drawing: %s %s %s", describe(p.at(63, 53)).c_str(),
          describe(p.at(90, 70)).c_str(), describe(p.at(35, 30)).c_str());
    wsu_canvas_begin(canvas, {100, 80});
    fill_rect(canvas, {0, 0, 80, 60}, green);
    wsu_canvas_end(canvas);
    p = co_await Render{board, 400};
    check(close_to(p.at(10 + 83, 10 + 63), 0, 0, 0), "and follows a new list: %s", describe(p.at(93, 73)).c_str());
    wsu_element_set_shadow(canvas, nullptr);

    // Errors.
    wsu_canvas_save(canvas);
    check(std::strstr(wsu_last_error_message(), "wsu_canvas_begin") != nullptr, "drawing outside begin and end fails: %s",
          wsu_last_error_message());
    WSUElement box = container({0, 0, 10, 10}, red);
    wsu_canvas_begin(box, {10, 10});
    check(std::strstr(wsu_last_error_message(), "not a canvas") != nullptr, "a container is not a canvas: %s",
          wsu_last_error_message());
    WSUImage not_canvas = wsu_canvas_snapshot(box, 1);
    check(not_canvas == nullptr && std::strstr(wsu_last_error_message(), "wsu_canvas_snapshot") != nullptr,
          "nor can it be snapshotted: %s", wsu_last_error_message());
    wsu_canvas_begin(canvas, {100, 80});
    wsu_canvas_restore(canvas);
    check(std::strstr(wsu_last_error_message(), "no saved state") != nullptr, "a restore without a save fails: %s",
          wsu_last_error_message());
    wsu_canvas_fill(canvas, nullptr, &dark, false);
    check(std::strstr(wsu_last_error_message(), "wsu_canvas_fill") != nullptr, "a fill needs a path: %s",
          wsu_last_error_message());
    wsu_canvas_draw_image(canvas, nullptr, {0, 0, 1, 1}, WSUImageInterpolationDefault, {});
    check(std::strstr(wsu_last_error_message(), "wsu_canvas_draw_image") != nullptr, "an image draw needs an image: %s",
          wsu_last_error_message());
    wsu_canvas_end(canvas);
    wsu_release(box);

    wsu_release(nested);
    wsu_release(everything);
    wsu_release(square);
    wsu_release(line);
    wsu_release(canvas);
    stage_clear(board);
}

Task scenario_canvas_agreement()
{
    // A shape element and a canvas side by side, drawing the same path with
    // the same paint, on frames that start on whole pixels.
    WSUElement board = container({0, 0, 240, 100}, white);
    stage_add(board);
    WSUElement shape = wsu_element_create(WSUElementShape);
    wsu_element_set_frame(shape, {0, 0, 100, 100});
    wsu_element_insert_child(board, shape, -1);
    WSUElement canvas = make_canvas({120, 0, 100, 100});
    wsu_element_insert_child(board, canvas, -1);

    WSUGradientStop stops[2] = {{red, 0}, {blue, 1}};
    WSUGradientStop fading[3] = {{red, 0}, {{0, 0, 1, 0}, 0.6}, {green, 1}};
    WSUGradientStop three[3] = {{red, 0}, {green, 0.5}, {blue, 1}};
    auto gradient = [](WSUPaintKind kind, WSUGradientStop *list, int count) {
        WSUPaint paint{};
        paint.kind = kind;
        paint.stops = list;
        paint.stop_count = count;
        return paint;
    };
    WSUPaint linear = gradient(WSUPaintLinearGradient, stops, 2);
    linear.start = {0, 0.5};
    linear.end = {1, 0.5};
    WSUPaint diagonal = gradient(WSUPaintLinearGradient, fading, 3);
    diagonal.start = {0.1, 0.1};
    diagonal.end = {0.9, 0.8};
    WSUPaint radial = gradient(WSUPaintRadialGradient, three, 3);
    radial.start = radial.end = {0.5, 0.5};
    radial.end_radius = 50;
    WSUPaint steep = gradient(WSUPaintRadialGradient, three, 3);
    steep.start = steep.end = {0.45, 0.55};
    steep.end_radius = 30;
    WSUPaint focal = gradient(WSUPaintRadialGradient, stops, 2);
    focal.start = {0.35, 0.4};
    focal.end = {0.5, 0.5};
    focal.start_radius = 10;
    focal.end_radius = 45;
    WSUPaint angular = gradient(WSUPaintAngularGradient, three, 3);
    angular.start = {0.5, 0.5};
    WSUPaint half_turn = gradient(WSUPaintAngularGradient, stops, 2);
    half_turn.start = {0.4, 0.6};
    half_turn.start_angle = 0.5;
    half_turn.end_angle = 3.5;
    WSUPaint material{};
    material.kind = WSUPaintMaterial;
    material.material_thickness = 3;
    WSUPaint translucent = solid({0.2f, 0.4f, 0.8f, 0.5f});
    WSUPaint none{};

    WSUPath ellipse = wsu_path_create();
    wsu_path_add_ellipse(ellipse, {10, 15, 80, 70});
    WSUPath whole = rect_path({0, 0, 100, 100});
    WSUPath lower = rect_path({0, 50, 100, 50});
    WSUPath rounded = wsu_path_create();
    wsu_path_add_rounded_rect(rounded, {8, 8, 84, 84}, {20, 20}, true);
    WSUPath zigzag = wsu_path_create();
    wsu_path_move_to(zigzag, {10, 90});
    wsu_path_line_to(zigzag, {30, 20});
    wsu_path_line_to(zigzag, {50, 90});
    wsu_path_line_to(zigzag, {70, 30});
    wsu_path_quad_to(zigzag, {95, 50}, {80, 90});
    WSUPath nested = wsu_path_create();
    wsu_path_add_rect(nested, {10, 10, 80, 80});
    wsu_path_add_ellipse(nested, {25, 25, 50, 50});
    WSUPath arc = wsu_path_create();
    wsu_path_add_arc(arc, {50, 50}, 35, 0.3, 4.0, false);

    double dash_pattern[3] = {12, 6, 3};
    WSUStrokeStyle thick{8, WSULineCapButt, WSULineJoinMiter, 10, nullptr, 0, 0};
    WSUStrokeStyle sharp{6, WSULineCapSquare, WSULineJoinMiter, 2, nullptr, 0, 0};
    WSUStrokeStyle rounds{7, WSULineCapRound, WSULineJoinRound, 10, dash_pattern, 3, 4};
    WSUStrokeStyle bevel{5, WSULineCapButt, WSULineJoinBevel, 10, nullptr, 0, 0};

    struct Case
    {
        const char *name;
        WSUPath path;
        WSUPaint *fill;
        bool even_odd;
        WSUPaint *stroke;
        WSUStrokeStyle *style;
    };
    const Case cases[] = {
        {"a solid ellipse", ellipse, &translucent, false, nullptr, nullptr},
        {"a linear gradient", whole, &linear, false, nullptr, nullptr},
        {"a diagonal gradient through a transparent stop", rounded, &diagonal, false, nullptr, nullptr},
        {"a gradient over the frame, not the path", lower, &linear, false, nullptr, nullptr},
        {"a radial gradient", whole, &radial, false, nullptr, nullptr},
        {"a radial gradient with a focal point and inner radius", ellipse, &focal, false, nullptr, nullptr},
        {"an angular gradient", whole, &angular, false, nullptr, nullptr},
        {"an angular gradient over part of a turn", ellipse, &half_turn, false, nullptr, nullptr},
        {"a material", rounded, &material, false, nullptr, nullptr},
        {"an even-odd fill", nested, &translucent, true, nullptr, nullptr},
        {"a non-zero fill of the same path", nested, &translucent, false, nullptr, nullptr},
        {"a thick stroke", ellipse, &none, false, &linear, &thick},
        {"sharp miter joins past their limit", zigzag, &none, false, &translucent, &sharp},
        {"round dashes with a phase", arc, &none, false, &radial, &rounds},
        {"bevel joins over a fill", zigzag, &angular, false, &translucent, &bevel},
        {"a gradient stroke with long miters", zigzag, &none, false, &steep, &thick},
        {"a filled open arc", arc, &steep, false, nullptr, nullptr},
        {"a gradient fill under a wide stroke", ellipse, &steep, false, &translucent, &thick},
        {"an angular fill under a wide stroke", rounded, &half_turn, false, &translucent, &thick},
    };
    for (auto const &c : cases)
    {
        wsu_shape_set(shape, c.path, c.fill, c.even_odd, c.stroke, c.style);
        wsu_canvas_begin(canvas, {100, 100});
        if (c.fill && c.fill->kind != WSUPaintNone) wsu_canvas_fill(canvas, c.path, c.fill, c.even_odd);
        if (c.stroke) wsu_canvas_stroke(canvas, c.path, c.stroke, c.style);
        wsu_canvas_end(canvas);
        Pixels p = co_await Render{board, 240};
        const Difference d = compare(p, {0, 0, 100, 100}, {120, 0, 100, 100}, 24);
        check(p.ok && d.over * 100 <= d.pixels, "%s looks the same in a shape and a canvas (%d of %d pixels differ by more than 24, worst %d)",
              c.name, d.over, d.pixels, d.worst);
    }

    // An image element and a canvas drawing the same image in the same
    // rectangle: as it is, stretched, without interpolation, and tinted.
    const int w = 16, h = 16;
    std::vector<uint8_t> source(w * h * 4);
    for (int y = 0; y < h; ++y)
    {
        for (int x = 0; x < w; ++x)
        {
            uint8_t *px = source.data() + (y * w + x) * 4;
            const int block = (y / 8) * 2 + (x / 8);
            const uint8_t colours[4][4] = {{0, 0, 255, 255}, {0, 255, 0, 255}, {255, 0, 0, 255}, {64, 32, 16, 128}};
            std::memcpy(px, colours[block], 4);
        }
    }
    const double scale = wsu_window_scale(g_stage);
    WSUImage image = wsu_image_create_pixels(source.data(), w, h, w * 4, WSUPixelFormatBGRA8Premultiplied, scale);
    WSUImage symbol = wsu_image_create_symbol("Add", 24, 400);
    WSUElement view = wsu_element_create(WSUElementImage);
    wsu_element_set_hidden(shape, true);
    wsu_element_insert_child(board, view, -1);
    struct ImageCase
    {
        const char *name;
        WSUImage image;
        WSURect rect;
        WSUImageInterpolation interpolation;
        WSUColor tint;
        int tolerance;
    };
    const ImageCase image_cases[] = {
        {"an image at its own size", image, {8, 8, w / scale, h / scale}, WSUImageInterpolationDefault, {}, 2},
        {"an image enlarged without interpolation", image, {4, 4, 64, 64}, WSUImageInterpolationNone, {}, 2},
        {"an image enlarged with interpolation", image, {4, 4, 64, 80}, WSUImageInterpolationDefault, {}, 40},
        {"a tinted template", symbol, {20, 20, 24, 24}, WSUImageInterpolationDefault, {1, 0, 0, 1}, 40},
    };
    for (auto const &c : image_cases)
    {
        wsu_element_set_frame(view, c.rect);
        wsu_image_set(view, c.image, c.interpolation, c.tint);
        wsu_canvas_begin(canvas, {100, 100});
        wsu_canvas_draw_image(canvas, c.image, c.rect, c.interpolation, c.tint);
        wsu_canvas_end(canvas);
        Pixels p = co_await Render{board, 240};
        const Difference d = compare(p, {0, 0, 100, 100}, {120, 0, 100, 100}, c.tolerance);
        check(p.ok && d.over * 100 <= d.pixels, "%s looks the same in an image element and a canvas (%d of %d pixels differ by more than %d, worst %d)",
              c.name, d.over, d.pixels, c.tolerance, d.worst);
    }
    // An image that is not a template ignores the tint, as in an image element.
    wsu_canvas_begin(canvas, {100, 100});
    wsu_canvas_draw_image(canvas, image, {0, 0, 32, 32}, WSUImageInterpolationNone, green);
    wsu_canvas_end(canvas);
    Pixels p = co_await Render{board, 240};
    check(close_to(p.at(120 + 4, 4), 255, 0, 0, 255, 4) && close_to(p.at(120 + 20, 4), 0, 255, 0, 255, 4),
          "a tint leaves an image that is not a template alone: %s %s", describe(p.at(124, 4)).c_str(),
          describe(p.at(140, 4)).c_str());

    wsu_release(view);
    wsu_release(image);
    wsu_release(symbol);
    for (WSUPath path : {ellipse, whole, lower, rounded, zigzag, nested, arc}) wsu_release(path);
    wsu_release(shape);
    wsu_release(canvas);
    stage_clear(board);
}

Task scenario_canvas_text()
{
    // A text element on the left, and on the right a canvas drawing the same
    // text in the same rectangle; their ink must match.
    WSUElement board = container({0, 0, 440, 160}, white);
    stage_add(board);
    WSUElement canvas = make_canvas({220, 0, 220, 160});
    wsu_element_insert_child(board, canvas, -1);
    WSUElement label = wsu_element_create(WSUElementText);
    wsu_element_insert_child(board, label, -1);

    WSUFontDescription description{};
    description.size = 15;
    description.weight = 400;
    WSUFont font = wsu_font_create(&description);
    description.size = 26;
    description.weight = 700;
    WSUFont large = wsu_font_create(&description);
    description.size = 13;
    description.weight = 400;
    description.italic = true;
    description.family = "Cambria";
    WSUFont serif = wsu_font_create(&description);
    if (!serif)
    {
        description.family = nullptr;
        description.design = WSUFontDesignSerif;
        serif = wsu_font_create(&description);
    }
    auto run_for = [](const char *text, WSUFont f, WSUColor color = black) {
        WSUTextRun run{};
        run.length = std::strlen(text);
        run.font = f;
        run.color = color;
        return run;
    };
    WSUTextLayoutOptions plain{};
    plain.minimum_scale_factor = 1;
    const WSUSize unlimited{INFINITY, INFINITY};
    const char *hello = "Hello, world";
    const char *paragraph = "The quick brown fox jumps over the lazy dog and keeps on running far away";

    struct Case
    {
        const char *name;
        const char *text;
        std::vector<WSUTextRun> runs;
        WSUTextLayoutOptions options;
        /// The frame: a measured size when the width or height is zero.
        WSURect frame;
        WSUSize proposed;
    };
    WSUTextLayoutOptions two_lines = plain;
    two_lines.line_limit = 2;
    WSUTextLayoutOptions centred = plain;
    centred.alignment = WSUTextAlignmentCenter;
    WSUTextLayoutOptions trailing = plain;
    trailing.alignment = WSUTextAlignmentTrailing;
    WSUTextLayoutOptions spaced = plain;
    spaced.line_spacing = 10;
    spaced.line_limit = 3;
    WSUTextLayoutOptions head = plain;
    head.line_limit = 1;
    head.truncation = WSUTruncationHead;
    WSUTextLayoutOptions middle = head;
    middle.truncation = WSUTruncationMiddle;
    WSUTextLayoutOptions shrink = plain;
    shrink.line_limit = 1;
    shrink.minimum_scale_factor = 0.5;
    WSUTextRun decorated = run_for(hello, font, {0.1f, 0.2f, 0.7f, 1});
    decorated.underline = true;
    decorated.tracking = 2;
    WSUTextRun struck = run_for("struck through", font);
    struck.strikethrough = true;
    // Lines of different sizes: a text element makes each line as high as
    // its own fonts need, and the canvas must too.
    const char *sized = "small\nLARGE\nsmall";
    const char *mixed = "small words that wrap LARGE then small again to the end";
    const std::vector<WSUTextRun> sized_runs = {run_for("small\n", font), run_for("LARGE\n", large), run_for("small", font)};
    const std::vector<WSUTextRun> mixed_runs = {run_for("small words that wrap ", font), run_for("LARGE", large),
                                                run_for(" then small again to the end", font)};
    // Runs with a background (version 14): the fill is ink like the text.
    const WSUColor marker{1, 0.85f, 0, 1};
    auto marked = [&](const char *text, WSUFont f) {
        WSUTextRun run = run_for(text, f);
        run.background = marker;
        return run;
    };
    WSUTextLayoutOptions clipped = plain;
    clipped.line_limit = 1;
    clipped.truncation = WSUTruncationClip;
    WSUTextLayoutOptions one_line = plain;
    one_line.line_limit = 1;
    const std::vector<WSUTextRun> marked_middle = {run_for("The quick brown ", font), marked("fox jumps over", font),
                                                   run_for(" the lazy dog and keeps on running far away", font)};
    const std::vector<Case> cases = {
        {"a background behind one of three runs", "aaa bbb ccc", {run_for("aaa ", font), marked("bbb", font), run_for(" ccc", font)},
         plain, {10, 10, 0, 0}, unlimited},
        {"a background across a line's end", paragraph, marked_middle, plain, {10, 10, 0, 0}, {150, INFINITY}},
        {"a background with line spacing", paragraph, {marked(paragraph, font)}, spaced, {10, 10, 0, 0}, {150, INFINITY}},
        {"a background behind the small run of two sizes", "small LARGE", {marked("small ", font), run_for("LARGE", large)}, plain,
         {10, 10, 0, 0}, unlimited},
        {"a background behind wrapped lines of two sizes", mixed,
         {marked("small words that wrap ", font), run_for("LARGE", large), marked(" then small again to the end", font)}, plain,
         {10, 10, 0, 0}, {150, INFINITY}},
        {"a background cut by an ellipsis", paragraph, {marked(paragraph, font)}, two_lines, {10, 10, 0, 0}, {150, INFINITY}},
        {"a background, one line cut at its tail", paragraph, {marked(paragraph, font)}, one_line, {10, 10, 160, 0}, {160, INFINITY}},
        {"a background before the cut of one line", paragraph,
         {marked("The quick ", font), run_for("brown fox jumps over the lazy dog and keeps on running far away", font)}, one_line,
         {10, 10, 160, 0}, {160, INFINITY}},
        {"a background before the cut in the middle of one line", paragraph,
         {marked("The quick ", font), run_for("brown fox jumps over the lazy dog and keeps on running far ", font), marked("away", font)},
         middle, {10, 10, 160, 0}, {160, INFINITY}},
        {"a background, head truncation", paragraph, {marked(paragraph, font)}, head, {10, 10, 160, 0}, {160, INFINITY}},
        {"a background, clipped at the frame", paragraph, {marked(paragraph, font)}, clipped, {10, 10, 160, 0}, {160, INFINITY}},
        {"a background, centred", hello, {marked(hello, font)}, centred, {10, 10, 190, 30}, {}},
        {"lines of different sizes", sized, sized_runs, plain, {10, 10, 0, 0}, unlimited},
        {"a wrapped paragraph of two sizes", mixed, mixed_runs, plain, {10, 10, 0, 0}, {150, INFINITY}},
        {"two sizes, two lines with an ellipsis", mixed, mixed_runs, two_lines, {10, 10, 0, 0}, {150, INFINITY}},
        {"one line", hello, {run_for(hello, font)}, plain, {10, 10, 0, 0}, unlimited},
        {"a wrapped paragraph", paragraph, {run_for(paragraph, font)}, plain, {10, 10, 0, 0}, {150, INFINITY}},
        {"two lines with an ellipsis", paragraph, {run_for(paragraph, font)}, two_lines, {10, 10, 0, 0}, {150, INFINITY}},
        {"a height that fits two lines", paragraph, {run_for(paragraph, font)}, plain, {10, 10, 150, 45}, {}},
        {"centred", hello, {run_for(hello, font)}, centred, {10, 10, 190, 30}, {}},
        {"trailing", hello, {run_for(hello, font)}, trailing, {10, 10, 190, 30}, {}},
        {"line spacing", paragraph, {run_for(paragraph, font)}, spaced, {10, 10, 0, 0}, {150, INFINITY}},
        {"head truncation", paragraph, {run_for(paragraph, font)}, head, {10, 10, 160, 0}, {160, INFINITY}},
        {"middle truncation", paragraph, {run_for(paragraph, font)}, middle, {10, 10, 160, 0}, {160, INFINITY}},
        {"shrinking to fit", hello, {run_for(hello, font)}, shrink, {10, 10, 60, 0}, {60, INFINITY}},
        {"runs in several fonts", "small LARGE serif", {run_for("small ", font), run_for("LARGE ", large), run_for("serif", serif)},
         plain, {10, 10, 0, 0}, unlimited},
        {"underline and tracking", hello, {decorated}, plain, {10, 10, 0, 0}, unlimited},
        {"strikethrough", "struck through", {struck}, plain, {10, 10, 0, 0}, unlimited},
        {"no runs: the system font in the theme's colour", hello, {}, plain, {10, 10, 0, 0}, unlimited},
    };
    for (auto const &c : cases)
    {
        const WSUTextRun *runs = c.runs.empty() ? nullptr : c.runs.data();
        const int32_t count = static_cast<int32_t>(c.runs.size());
        WSURect frame = c.frame;
        if (frame.width == 0 || frame.height == 0)
        {
            const WSUSize measured = wsu_text_measure(c.text, runs, count, &c.options, c.proposed);
            if (frame.width == 0) frame.width = measured.width;
            if (frame.height == 0) frame.height = measured.height;
        }
        wsu_text_set(label, c.text, runs, count, &c.options);
        wsu_element_set_frame(label, frame);
        wsu_canvas_begin(canvas, {220, 160});
        wsu_canvas_draw_text(canvas, c.text, runs, count, &c.options, frame);
        wsu_canvas_end(canvas);
        Pixels p = co_await Render{board, 440};
        const Ink element_ink = ink_in(p, {0, 0, 220, 160}), canvas_ink = ink_in(p, {220, 0, 220, 160});
        const double slack = 1.01 / p.scale;
        const bool same_box = std::abs(element_ink.x0 - canvas_ink.x0) <= slack && std::abs(element_ink.x1 - canvas_ink.x1) <= slack &&
                              std::abs(element_ink.y0 - canvas_ink.y0) <= slack && std::abs(element_ink.y1 - canvas_ink.y1) <= slack;
        const bool same_amount = element_ink.count > 0 && std::abs(element_ink.darkness - canvas_ink.darkness) <= 0.12 * element_ink.darkness;
        check(same_box && same_amount, "%s: the canvas draws the text element's ink (%s vs %s, darkness %.0f vs %.0f)", c.name,
              describe(element_ink).c_str(), describe(canvas_ink).c_str(), element_ink.darkness, canvas_ink.darkness);
        if (std::strstr(c.name, "sizes") == nullptr) continue;
        // The synchronous render of the text element draws the same ink.
        WSUImage image = wsu_element_render_image(label, p.scale);
        Pixels drawn = image_on_white(image, p.scale);
        wsu_release(image);
        const Ink rendered = ink_in(drawn, {0, 0, frame.width, frame.height});
        const double slack_r = 1.01 / drawn.scale;
        const bool same_render = rendered.count > 0 && std::abs(rendered.x0 - (element_ink.x0 - frame.x)) <= slack_r &&
                                 std::abs(rendered.x1 - (element_ink.x1 - frame.x)) <= slack_r &&
                                 std::abs(rendered.y0 - (element_ink.y0 - frame.y)) <= slack_r &&
                                 std::abs(rendered.y1 - (element_ink.y1 - frame.y)) <= slack_r;
        check(same_render, "%s: the synchronous render draws the text element's ink (%s vs %s at its frame)", c.name,
              describe(rendered).c_str(), describe(element_ink).c_str());
    }

    // Where a run's background is (version 14). The text is in the colour
    // of what is behind it, so the backgrounds are all the ink there is: the
    // text element's on the left, the canvas's on the right.
    {
        auto white = [&](const char *text, WSUFont f, bool mark) {
            WSUTextRun run = run_for(text, f, mark ? marker : WSUColor{1, 1, 1, 1});
            if (mark) run.background = marker;
            return run;
        };
        auto width_of = [&](const char *text) {
            WSUTextRun run = run_for(text, font);
            return wsu_text_measure(text, &run, 1, &plain, unlimited).width;
        };
        struct Shown
        {
            WSUSize measured;
            Pixels pixels;
        };
        // Sets the text in both, the frame at (10, 10) as large as it measures, and renders.
        std::optional<Shown> shown;
        auto show = [&](const char *text, std::vector<WSUTextRun> const &runs, WSUTextLayoutOptions const &options,
                        WSUSize proposed) -> Render {
            const int32_t count = static_cast<int32_t>(runs.size());
            const WSUSize measured = wsu_text_measure(text, runs.data(), count, &options, proposed);
            const WSURect frame{10, 10, measured.width, measured.height};
            wsu_text_set(label, text, runs.data(), count, &options);
            wsu_element_set_frame(label, frame);
            wsu_canvas_begin(canvas, {220, 160});
            wsu_canvas_draw_text(canvas, text, runs.data(), count, &options, frame);
            wsu_canvas_end(canvas);
            shown = Shown{measured, {}};
            return Render{board, 440};
        };
        const WSURect left{10, 10, 210, 150}, right{230, 10, 210, 150};
        const std::pair<const char *, WSURect> sides[] = {{"the text element", left}, {"the canvas", right}};
        auto both = [&](const char *name, double x0, double x1, double y0, double y1, double slack) {
            for (auto const &side : sides)
            {
                const Ink ink = ink_in(shown->pixels, side.second);
                const bool there = ink.count > 0 && std::abs(ink.x0 - x0) <= slack && std::abs(ink.x1 - x1) <= slack &&
                                   std::abs(ink.y0 - y0) <= slack && std::abs(ink.y1 - y1) <= slack;
                check(there, "%s: %s's background is (%.2f, %.2f)-(%.2f, %.2f): %s", name, side.first, x0, y0, x1, y1,
                      describe(ink).c_str());
            }
        };

        // One run of three: as wide as the run, as high as the line.
        const std::vector<WSUTextRun> three = {white("aaa ", font, false), white("bbb", font, true), white(" ccc", font, false)};
        shown->pixels = co_await show("aaa bbb ccc", three, plain, unlimited);
        const double pixel = 1.01 / shown->pixels.scale;
        both("one run of three", width_of("aaa bbb") - width_of("bbb"), width_of("aaa bbb"), 0, shown->measured.height, 1.5 * pixel);
        {
            // It changes no measurement.
            const std::vector<WSUTextRun> unmarked = {white("aaa ", font, false), white("bbb", font, false), white(" ccc", font, false)};
            const WSUSize plain_size = wsu_text_measure("aaa bbb ccc", unmarked.data(), 3, &plain, unlimited);
            check(plain_size.width == shown->measured.width && plain_size.height == shown->measured.height,
                  "a background changes no measurement (%.3f x %.3f, %.3f x %.3f with it)", plain_size.width, plain_size.height,
                  shown->measured.width, shown->measured.height);
        }

        // A tracked run: the space after each of its characters is the run's.
        std::vector<WSUTextRun> tracked = three;
        tracked[1].tracking = 4;
        shown->pixels = co_await show("aaa bbb ccc", tracked, plain, unlimited);
        both("a tracked run", width_of("aaa bbb") - width_of("bbb"), width_of("aaa bbb") + 12, 0, shown->measured.height, 1.5 * pixel);

        // A small run beside a large one: as high as the line, not as its own font.
        const std::vector<WSUTextRun> two_sizes = {white("small ", font, true), white("LARGE", large, false)};
        shown->pixels = co_await show("small LARGE", two_sizes, plain, unlimited);
        {
            const Ink ink = ink_in(shown->pixels, left);
            check(ink.count > 0 && std::abs(ink.y0) <= pixel && std::abs(ink.y1 - shown->measured.height) <= pixel &&
                      ink.x0 <= pixel && ink.x1 < shown->measured.width / 2,
                  "a small run beside a large one has a background as high as the line (%s of %.2f)", describe(ink).c_str(),
                  shown->measured.height);
        }

        // Wrapped lines with line spacing: each line's background is as high as the line without the spacing, none
        // is above the first line or below the last, and none is wider than the text, whose lines end in spaces.
        const std::vector<WSUTextRun> all = {white(paragraph, font, true)};
        shown->pixels = co_await show(paragraph, all, spaced, {150, INFINITY});
        for (auto const &side : sides)
        {
            const auto bands = ink_rows(shown->pixels, side.second);
            const Ink ink = ink_in(shown->pixels, side.second);
            WSURect first{};
            wsu_text_line_rect(paragraph, all.data(), 1, &spaced, {150, INFINITY}, 0, &first);
            bool apart = bands.size() == 3;
            for (size_t i = 0; apart && i < bands.size(); ++i)
            {
                const double top = static_cast<double>(i) * (first.height + 10);
                apart = std::abs(bands[i].first - top) <= pixel && std::abs(bands[i].second - (top + first.height)) <= pixel;
            }
            check(apart && std::abs(ink.y1 - shown->measured.height) <= pixel && ink.x0 <= pixel &&
                      ink.x1 <= shown->measured.width + pixel,
                  "%s: three lines' backgrounds, each %.2f high and 10 apart, inside the text's %.2f x %.2f (%zu bands, first "
                  "%.2f-%.2f, ink %s)",
                  side.first, first.height, shown->measured.width, shown->measured.height, bands.size(),
                  bands.empty() ? 0.0 : bands.front().first, bands.empty() ? 0.0 : bands.front().second, describe(ink).c_str());
        }

        // A line that is cut in a run: the ellipsis has the run's background too. The same text in black, with no
        // background, shows how far the ellipsis reaches.
        const std::vector<WSUTextRun> black_text = {run_for(paragraph, font)};
        shown->pixels = co_await show(paragraph, black_text, two_lines, {150, INFINITY});
        // The second line by itself: the rows below the first line's.
        auto second_line = [&](WSURect side) {
            return ink_in(shown->pixels, {side.x, side.y + shown->measured.height / 2 + 2, side.width, shown->measured.height / 2 - 2});
        };
        const Ink glyphs[] = {second_line(left), second_line(right)};
        shown->pixels = co_await show(paragraph, all, two_lines, {150, INFINITY});
        for (int which = 0; which < 2; ++which)
        {
            const Ink ink = ink_in(shown->pixels, sides[which].second);
            const Ink last = second_line(sides[which].second);
            check(ink.count > 0 && last.count > 0 && glyphs[which].count > 0 && last.x1 >= glyphs[which].x1 - pixel &&
                      ink.x1 <= shown->measured.width + pixel && std::abs(ink.y1 - shown->measured.height) <= pixel,
                  "%s: a cut line's background reaches under its ellipsis (the line's to %.2f, its text's ink to %.2f, of %.2f)",
                  sides[which].first, last.x1, glyphs[which].x1, shown->measured.width);
        }

        // A line that is cut where a run with a background ends, or begins: the ellipsis has the background of the
        // text it stands for, not of the text beside it.
        const double word = width_of("The quick"), sign = width_of("\xE2\x80\xA6");
        const WSUSize room{word + sign + 2, INFINITY};
        // All of the text in white. A text element draws its ellipsis in the text block's own colour, black, so what
        // is behind it is looked for above its dots, in the upper half of the line.
        auto upper = [&](const char *name, double x0, double x1) {
            for (auto const &side : sides)
            {
                const Ink ink = ink_in(shown->pixels, {side.second.x, side.second.y, side.second.width, shown->measured.height / 2});
                check(ink.count > 0 && std::abs(ink.x0 - x0) <= 1.5 * pixel && std::abs(ink.x1 - x1) <= 1.5 * pixel,
                      "%s: %s's background is from %.2f to %.2f: %s", name, side.first, x0, x1, describe(ink).c_str());
            }
        };
        auto behind = [&](const char *text, bool mark) {
            WSUTextRun run = white(text, font, false);
            if (mark) run.background = marker;
            return run;
        };
        const std::vector<WSUTextRun> before_cut = {behind("The quick", true), behind(" brown fox jumps", false)};
        shown->pixels = co_await show("The quick brown fox jumps", before_cut, one_line, room);
        upper("a run that ends at the cut", 0, word);
        const std::vector<WSUTextRun> after_cut = {behind("The quick", false), behind(" brown fox jumps", true)};
        shown->pixels = co_await show("The quick brown fox jumps", after_cut, one_line, room);
        upper("a run that begins at the cut", word, word + sign);
        const std::vector<WSUTextRun> after_head = {behind("jumps over the ", false), behind("The quick", true)};
        shown->pixels = co_await show("jumps over the The quick", after_head, head, room);
        upper("a run that begins after an ellipsis at the head", sign, sign + word);

        // Text that runs from right to left, cut: its ellipsis is where that text ends for a reader, at its left,
        // and the ellipsis' background with it, not over the last letters shown. The later words are marked,
        // those that are cut among them; the same text in black shows how far text and ellipsis reach.
        {
            // "shalom olam ze mishpat arokh meod shenekhtakh besofo", in Hebrew letters.
            static const char hebrew[] = "\xD7" "\xA9" "\xD7" "\x9C" "\xD7" "\x95" "\xD7" "\x9D" " " "\xD7" "\xA2" "\xD7" "\x95" "\xD7" "\x9C" "\xD7" "\x9D" " " "\xD7" "\x96" "\xD7" "\x94" " " "\xD7" "\x9E" "\xD7" "\xA9" "\xD7" "\xA4" "\xD7" "\x98" " " "\xD7" "\x90" "\xD7" "\xA8" "\xD7" "\x95" "\xD7" "\x9A" " " "\xD7" "\x9E" "\xD7" "\x90" "\xD7" "\x95" "\xD7" "\x93" " " "\xD7" "\xA9" "\xD7" "\xA0" "\xD7" "\x97" "\xD7" "\xAA" "\xD7" "\x9A" " " "\xD7" "\x91" "\xD7" "\xA1" "\xD7" "\x95" "\xD7" "\xA4" "\xD7" "\x95";
            WSUTextLayoutOptions one_line = plain;
            one_line.line_limit = 1;
            const std::vector<WSUTextRun> letters = {run_for(hebrew, font)};
            shown->pixels = co_await show(hebrew, letters, one_line, {150, INFINITY});
            const Ink written[] = {ink_in(shown->pixels, left), ink_in(shown->pixels, right)};
            // The first eleven letters and spaces, 20 bytes of the text, are not marked.
            std::vector<WSUTextRun> behind = {white(hebrew, font, false), white(hebrew, font, true)};
            behind[0].length = 20;
            behind[1].length = std::strlen(hebrew) - 20;
            shown->pixels = co_await show(hebrew, behind, one_line, {150, INFINITY});
            for (int which = 0; which < 2; ++which)
            {
                // The line's top rows, above any letter and above the ellipsis' dots: a background is all there is.
                const WSURect side = sides[which].second;
                const Ink ink = ink_in(shown->pixels, {side.x, side.y, side.width, 1.5});
                check(ink.count > 0 && written[which].count > 0 && ink.x0 <= written[which].x0 + pixel &&
                          ink.x1 < written[which].x1 - 20,
                      "%s: cut text from right to left has its background under its ellipsis, at the left (%s, the text's ink %s)",
                      sides[which].first, describe(ink).c_str(), describe(written[which]).c_str());
            }
        }

        // Two runs in one colour that touch show no seam between them: every row of the line is ink all the way.
        const std::vector<WSUTextRun> touching = {white("aaa ", font, true), white("bbb", large, true)};
        shown->pixels = co_await show("aaa bbb", touching, plain, unlimited);
        for (auto const &side : sides)
        {
            const Ink ink = ink_in(shown->pixels, side.second);
            int gaps = 0;
            const double y = side.second.y + shown->measured.height / 2;
            for (double x = ink.x0 + 1; x < ink.x1 - 1; x += 1 / shown->pixels.scale)
            {
                auto c = shown->pixels.at(side.second.x + x, y);
                if (255 - std::min({c.r, c.g, c.b}) < 200) ++gaps;
            }
            check(ink.count > 0 && gaps == 0 && std::abs(ink.x1 - shown->measured.width) <= 1.5 * pixel,
                  "%s: two runs' backgrounds in one colour are one, with no seam (%d paler pixels across, ink %s)", side.first, gaps,
                  describe(ink).c_str());
        }
    }

    // The rectangles of lines of different sizes: each as high as its own
    // fonts, stacked, as tall in all as the text measures.
    {
        const int32_t count = static_cast<int32_t>(sized_runs.size());
        WSURect line[3]{};
        const int32_t indexes[3] = {0, 6, 12};
        for (int i = 0; i < 3; ++i) wsu_text_line_rect(sized, sized_runs.data(), count, &plain, unlimited, indexes[i], &line[i]);
        const WSUSize measured = wsu_text_measure(sized, sized_runs.data(), count, &plain, unlimited);
        check(line[1].height > line[0].height + 5 && std::abs(line[2].height - line[0].height) < 0.01 &&
                  std::abs(line[1].y - (line[0].y + line[0].height)) < 0.01 &&
                  std::abs(line[2].y - (line[1].y + line[1].height)) < 0.01 &&
                  std::abs(line[2].y + line[2].height - measured.height) <= 0.5,
              "lines of different sizes have rectangles as high as their own fonts, stacked (%.2f+%.2f, %.2f+%.2f, %.2f+%.2f; "
              "measured %.2f)",
              line[0].y, line[0].height, line[1].y, line[1].height, line[2].y, line[2].height, measured.height);
    }

    // Opacity and transforms apply to text too.
    WSUTextRun r = run_for(hello, font);
    const WSUSize size = wsu_text_measure(hello, &r, 1, &plain, unlimited);
    wsu_element_set_hidden(label, true);
    wsu_canvas_begin(canvas, {220, 160});
    wsu_canvas_save(canvas);
    wsu_canvas_concat_transform(canvas, {1, 0, 0, 1, 0, 100});
    wsu_canvas_concat_transform(canvas, {2, 0, 0, 2, 0, 0});
    wsu_canvas_draw_text(canvas, hello, &r, 1, &plain, {5, 0, size.width, size.height});
    wsu_canvas_restore(canvas);
    wsu_canvas_set_opacity(canvas, 0.3);
    wsu_canvas_draw_text(canvas, hello, &r, 1, &plain, {10, 10, size.width, size.height});
    wsu_canvas_end(canvas);
    Pixels p = co_await Render{board, 440};
    const Ink big = ink_in(p, {220, 90, 220, 70}), faint = ink_in(p, {220, 0, 220, 60});
    check(big.count > 0 && big.x0 > 9 && std::abs((big.x1 - big.x0) - 2 * (faint.x1 - faint.x0)) < 3,
          "a scale draws the text twice as large: %s vs %s", describe(big).c_str(), describe(faint).c_str());
    int darkest = 255;
    for (int y = static_cast<int>(10 * p.scale); y < static_cast<int>(40 * p.scale); ++y)
        for (int x = static_cast<int>(230 * p.scale); x < static_cast<int>(330 * p.scale); ++x)
            darkest = std::min(darkest, p.at_pixel(x, y).r);
    check(darkest > 150 && darkest < 240, "text at opacity 0.3 is faint (darkest %d)", darkest);

    wsu_release(font);
    wsu_release(large);
    wsu_release(serif);
    wsu_release(label);
    wsu_release(canvas);
    stage_clear(board);
}

// MARK: Snapshots

Task scenario_canvas_snapshot()
{
    WSUElement canvas = make_canvas({0, 0, 40, 30});
    wsu_canvas_begin(canvas, {40, 30});
    fill_rect(canvas, {0, 0, 20, 30}, red);
    fill_rect(canvas, {20, 0, 20, 15}, {0, 0, 1, 0.5f});
    wsu_canvas_end(canvas);

    // In no window, at two scales.
    WSUImage at2 = wsu_canvas_snapshot(canvas, 2);
    WSUSize size = at2 ? wsu_image_size(at2) : WSUSize{};
    check(at2 && size.width == 40 && size.height == 30, "a snapshot of a canvas in no window has the canvas's size (%.1f x %.1f)",
          size.width, size.height);
    ImagePixels pixels = read_image(at2);
    check(pixels.width == 80 && pixels.height == 60, "at scale 2 it has twice the pixels (%d x %d)", pixels.width, pixels.height);
    check(close_to(pixels.at(10, 10), 255, 0, 0) && close_to(pixels.at(70, 10), 0, 0, 128, 128, 2) && pixels.at(70, 50).a == 0,
          "its pixels are the drawing, premultiplied, transparent where nothing was drawn: %s %s %s",
          describe(pixels.at(10, 10)).c_str(), describe(pixels.at(70, 10)).c_str(), describe(pixels.at(70, 50)).c_str());
    WSUImage at1 = wsu_canvas_snapshot(canvas, 1.5);
    ImagePixels smaller = read_image(at1);
    check(smaller.width == 60 && smaller.height == 45 && close_to(smaller.at(5, 5), 255, 0, 0),
          "at scale 1.5: %d x %d, %s", smaller.width, smaller.height, describe(smaller.at(5, 5)).c_str());

    // The same pixels as the canvas shows.
    WSUElement board = container({0, 0, 40, 30}, {0, 0, 0, 0});
    stage_add(board);
    wsu_element_insert_child(board, canvas, -1);
    Pixels p = co_await Render{canvas, 40};
    WSUImage same = wsu_canvas_snapshot(canvas, p.scale);
    ImagePixels shot = read_image(same);
    int worst = 0;
    for (int y = 0; y < std::min(p.height, shot.height); ++y)
        for (int x = 0; x < std::min(p.width, shot.width); ++x)
        {
            auto a = p.at_pixel(x, y), b = shot.at(x, y);
            worst = std::max({worst, std::abs(a.r - b.r), std::abs(a.g - b.g), std::abs(a.b - b.b), std::abs(a.a - b.a)});
        }
    check(shot.width == p.width && shot.height == p.height && worst <= 2,
          "a snapshot at the window's scale is the rendered canvas (%dx%d vs %dx%d, worst difference %d)", shot.width,
          shot.height, p.width, p.height, worst);

    // A snapshot is an image like any other: shown, encoded, not a template.
    WSUElement view = wsu_element_create(WSUElementImage);
    wsu_element_set_frame(view, {0, 0, 40, 30});
    wsu_image_set(view, at2, WSUImageInterpolationDefault, green);
    wsu_element_set_hidden(canvas, true);
    wsu_element_insert_child(board, view, -1);
    p = co_await Render{board, 40};
    check(close_to(p.at(5, 5), 255, 0, 0), "a snapshot shown in an image element is not a template: %s", describe(p.at(5, 5)).c_str());
    std::vector<uint8_t> png;
    const WSUStatus status = wsu_image_encode(
        at2, "public.png", 1,
        [](void *context, const uint8_t *bytes, size_t length) {
            static_cast<std::vector<uint8_t> *>(context)->assign(bytes, bytes + length);
        },
        &png);
    check(status == 0 && png.size() > 8, "a snapshot encodes as PNG (%zu bytes)", png.size());

    // Errors: no list drawn yet, a bad scale.
    WSUElement empty = make_canvas({0, 0, 10, 10});
    WSUImage none = wsu_canvas_snapshot(empty, 1);
    check(none == nullptr && std::strstr(wsu_last_error_message(), "no area") != nullptr,
          "a canvas never drawn has nothing to snapshot: %s", wsu_last_error_message());
    WSUImage bad = wsu_canvas_snapshot(canvas, 0);
    check(bad == nullptr && std::strstr(wsu_last_error_message(), "scale") != nullptr, "the scale must be positive: %s",
          wsu_last_error_message());

    wsu_release(empty);
    wsu_release(view);
    wsu_release(at2);
    wsu_release(at1);
    wsu_release(same);
    wsu_release(canvas);
    stage_clear(board);
}

// MARK: Swap chains

namespace {

template <typename T> struct Com
{
    T *p = nullptr;
    Com() = default;
    Com(Com const &) = delete;
    Com &operator=(Com const &) = delete;
    ~Com() { reset(); }
    void reset()
    {
        if (p) p->Release();
        p = nullptr;
    }
    T **put()
    {
        reset();
        return &p;
    }
    T *operator->() const { return p; }
    explicit operator bool() const { return p != nullptr; }
};

/// The reference count of a COM object, read by taking and giving back one.
ULONG references(IUnknown *object)
{
    object->AddRef();
    return object->Release();
}

/// What the test makes for itself, as the Metal shim does: a WARP device and
/// a small swap chain for composition on it. d3d11.dll and dxgi.dll are
/// loaded by name, so the test program needs no import libraries for them.
struct Owner
{
    Com<ID3D11Device> device;
    Com<ID3D11DeviceContext> context;
    Com<IDXGIFactory2> factory;

    bool make()
    {
        using CreateDevice = HRESULT(WINAPI *)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT, const D3D_FEATURE_LEVEL *, UINT,
                                               UINT, ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);
        using CreateFactory = HRESULT(WINAPI *)(UINT, REFIID, void **);
        auto create_device = reinterpret_cast<CreateDevice>(GetProcAddress(LoadLibraryW(L"d3d11.dll"), "D3D11CreateDevice"));
        auto create_factory = reinterpret_cast<CreateFactory>(GetProcAddress(LoadLibraryW(L"dxgi.dll"), "CreateDXGIFactory2"));
        if (!create_device || !create_factory) return false;
        if (FAILED(create_device(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                                 D3D11_SDK_VERSION, device.put(), nullptr, context.put())))
            return false;
        return SUCCEEDED(create_factory(0, __uuidof(IDXGIFactory2), reinterpret_cast<void **>(factory.put())));
    }

    IDXGISwapChain1 *swap_chain(UINT width, UINT height)
    {
        DXGI_SWAP_CHAIN_DESC1 desc{};
        desc.Width = width;
        desc.Height = height;
        desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        desc.SampleDesc.Count = 1;
        desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
        desc.BufferCount = 2;
        desc.Scaling = DXGI_SCALING_STRETCH;
        desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
        desc.AlphaMode = DXGI_ALPHA_MODE_IGNORE;
        IDXGISwapChain1 *chain = nullptr;
        if (FAILED(factory->CreateSwapChainForComposition(device.p, &desc, nullptr, &chain))) return nullptr;
        return chain;
    }
};

/// Clears the swap chain's back buffer to a colour and presents it: what the
/// owner does on its own thread.
bool present(ID3D11Device *device, ID3D11DeviceContext *context, IDXGISwapChain1 *chain, float r, float g, float b)
{
    Com<ID3D11Texture2D> buffer;
    if (FAILED(chain->GetBuffer(0, __uuidof(ID3D11Texture2D), reinterpret_cast<void **>(buffer.put())))) return false;
    Com<ID3D11RenderTargetView> view;
    if (FAILED(device->CreateRenderTargetView(buffer.p, nullptr, view.put()))) return false;
    const float colour[4] = {r, g, b, 1};
    context->ClearRenderTargetView(view.p, colour);
    view.reset();
    buffer.reset();
    context->Flush();
    return SUCCEEDED(chain->Present(1, 0));
}

using SwapChainFit = bool (*)(WSUElement, WSUSize *, WSUSize *);

SwapChainFit swap_chain_fit()
{
    static auto function =
        reinterpret_cast<SwapChainFit>(GetProcAddress(GetModuleHandleW(L"WSUBridge.dll"), "wsu_testing_swap_chain_fit"));
    return function;
}

bool about(WSUSize a, double width, double height)
{
    return std::abs(a.width - width) < 1e-6 && std::abs(a.height - height) < 1e-6;
}

} // namespace

Task scenario_swap_chain()
{
    Owner owner;
    if (!check(owner.make(), "the test makes a WARP device and a DXGI factory")) co_return;
    IDXGISwapChain1 *chain = owner.swap_chain(64, 48);
    if (!check(chain != nullptr, "and a 64 x 48 swap chain for composition")) co_return;
    if (!check(swap_chain_fit() != nullptr, "the bridge exports its test probe")) co_return;
    const ULONG baseline = references(chain);

    // A small window, shown without being activated, with a swap-chain
    // element in it.
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable, nullptr);
    wsu_window_set_title(window, "WSU bridge tests: swap chain");
    wsu_window_set_content_size(window, {200, 140});
    WSUElement element = wsu_element_create(WSUElementSwapChain);
    check(element != nullptr && wsu_element_kind(element) == WSUElementSwapChain, "a swap-chain element is created: %s",
          element ? "" : wsu_last_error_message());
    wsu_element_set_frame(element, {10, 10, 128, 96});
    wsu_element_insert_child(wsu_window_root(window), element, -1);
    wsu_window_show(window, false);

    WSUStatus status = wsu_swap_chain_set(element, chain);
    check(status == 0, "wsu_swap_chain_set shows it: 0x%08X %s", static_cast<unsigned>(status), status ? wsu_last_error_message() : "");
    check(references(chain) > baseline, "the element holds references of its own (%lu, the test's own %lu)", references(chain),
          baseline);
    WSUSize content{}, stretch{};
    bool shown = swap_chain_fit()(element, &content, &stretch);
    check(shown && about(content, 64, 48) && about(stretch, 2, 2),
          "it is stretched to the frame: 64 x 48 buffer pixels shown at %.2f x %.2f, scaled %.3f x %.3f", content.width,
          content.height, stretch.width, stretch.height);

    // The owner presents from its own thread.
    std::atomic<int> presented{0};
    std::thread([&] {
        for (int i = 0; i < 6; ++i)
            if (present(owner.device.p, owner.context.p, chain, 0.1f * i, 0.5f, 1 - 0.1f * i)) ++presented;
    }).join();
    check(presented == 6, "the owner renders and presents on its own thread (%d of 6 presents)", presented.load());

    // A new frame stretches it again.
    wsu_element_set_frame(element, {10, 10, 160, 48});
    swap_chain_fit()(element, &content, &stretch);
    check(about(stretch, 2.5, 1), "a new frame stretches it again: %.3f x %.3f", stretch.width, stretch.height);

    // The owner resizes the buffers on its own thread; the bridge notices.
    bool resized = false;
    std::thread([&] {
        resized = SUCCEEDED(chain->ResizeBuffers(0, 80, 24, DXGI_FORMAT_UNKNOWN, 0)) &&
                  present(owner.device.p, owner.context.p, chain, 1, 0.5f, 0);
    }).join();
    check(resized, "the owner resizes its buffers to 80 x 24");
    for (int i = 0; i < 20 && !about(content, 80, 24); ++i)
    {
        co_await Delay{50};
        swap_chain_fit()(element, &content, &stretch);
    }
    check(about(content, 80, 24) && about(stretch, 2, 2), "the bridge follows: %.2f x %.2f scaled %.3f x %.3f", content.width,
          content.height, stretch.width, stretch.height);

    // A matrix the owner sets (the inverse of its scale) counts too.
    Com<IDXGISwapChain2> chain2;
    chain->QueryInterface(__uuidof(IDXGISwapChain2), reinterpret_cast<void **>(chain2.put()));
    if (chain2)
    {
        const DXGI_MATRIX_3X2_F half{0.5f, 0, 0, 0.5f, 0, 0};
        std::thread([&] {
            chain2->SetMatrixTransform(&half);
            present(owner.device.p, owner.context.p, chain, 0, 1, 0);
        }).join();
        for (int i = 0; i < 20 && !about(content, 40, 12); ++i)
        {
            co_await Delay{50};
            swap_chain_fit()(element, &content, &stretch);
        }
        check(about(content, 40, 12) && about(stretch, 4, 4), "with the owner's matrix of 0.5: %.2f x %.2f scaled %.3f x %.3f",
              content.width, content.height, stretch.width, stretch.height);
        chain2.reset();
    }

    // A person can look: WSU_TEST_HOLD keeps the window up, changing colour.
    char hold[16] = {};
    if (GetEnvironmentVariableA("WSU_TEST_HOLD", hold, sizeof hold))
    {
        const int seconds = std::atoi(hold);
        log("  holding the swap-chain window for %d s: it should show a frame-filling colour cycling through red, green and blue\n",
            seconds);
        std::atomic<bool> stop{false};
        std::thread painter([&] {
            for (int i = 0; !stop; ++i)
            {
                const int phase = (i / 30) % 3;
                present(owner.device.p, owner.context.p, chain, phase == 0, phase == 1, phase == 2);
            }
        });
        co_await Delay{seconds * 1000};
        stop = true;
        painter.join();
    }

    // Setting it again changes nothing; NULL lets go of it.
    check(wsu_swap_chain_set(element, chain) == 0, "setting the same swap chain again succeeds");
    status = wsu_swap_chain_set(element, nullptr);
    shown = swap_chain_fit()(element, &content, &stretch);
    check(status == 0 && !shown, "NULL shows nothing (%d)", static_cast<int>(shown));
    ULONG count = references(chain);
    for (int i = 0; i < 40 && count != baseline; ++i)
    {
        co_await Delay{50};
        count = references(chain);
    }
    check(count == baseline, "and releases the element's references (%lu, the test's own %lu)", count, baseline);

    // A second swap chain replaces the first, and the element going releases it.
    IDXGISwapChain1 *second = owner.swap_chain(32, 32);
    const ULONG second_baseline = second ? references(second) : 0;
    check(wsu_swap_chain_set(element, chain) == 0 && wsu_swap_chain_set(element, second) == 0, "a second swap chain replaces the first");
    count = references(chain);
    for (int i = 0; i < 40 && count != baseline; ++i)
    {
        co_await Delay{50};
        count = references(chain);
    }
    check(count == baseline, "which is released (%lu, the test's own %lu)", count, baseline);
    wsu_element_remove_from_parent(element);
    wsu_release(element);
    count = second ? references(second) : 0;
    for (int i = 0; i < 40 && count != second_baseline; ++i)
    {
        co_await Delay{50};
        count = references(second);
    }
    check(second && count == second_baseline, "the element going releases its swap chain (%lu, the test's own %lu)", count,
          second_baseline);

    // Errors.
    WSUElement canvas = make_canvas({0, 0, 10, 10});
    status = wsu_swap_chain_set(canvas, chain);
    check(status != 0 && std::strstr(wsu_last_error_message(), "not a swap-chain element") != nullptr,
          "a canvas is not a swap-chain element: %s", wsu_last_error_message());
    WSUElement other = wsu_element_create(WSUElementSwapChain);
    status = wsu_swap_chain_set(other, owner.device.p);
    check(status != 0 && std::strstr(wsu_last_error_message(), "IDXGISwapChain1") != nullptr,
          "a Direct3D device is not a swap chain: %s", wsu_last_error_message());
    status = wsu_swap_chain_set(nullptr, chain);
    check(status != 0 && std::strstr(wsu_last_error_message(), "NULL") != nullptr, "a NULL element fails: %s",
          wsu_last_error_message());
    wsu_release(other);
    wsu_release(canvas);

    wsu_window_close(window);
    wsu_release(window);
    co_await NextTurn{};
    if (second) second->Release();
    chain->Release();
}

// MARK: Inside a scroll element

Task scenario_surfaces_in_scroll()
{
    // A canvas and a swap chain in a scroll element's content: both move with
    // the offset, and the canvas is cut at the viewport.
    WSUWindow window = wsu_window_create(WSUWindowStyleTitled, nullptr);
    wsu_window_set_title(window, "WSU bridge tests: surfaces in a scroll element");
    wsu_window_set_content_size(window, {200, 200});
    WSUElement root = wsu_window_root(window);
    wsu_element_set_background(root, white);
    wsu_window_show(window, false);
    co_await Delay{300};

    WSUElement scroll = wsu_element_create(WSUElementScroll);
    wsu_element_set_frame(scroll, {20, 20, 100, 100});
    wsu_element_insert_child(root, scroll, -1);
    WSUElement content = container({0, 0, 100, 500}, white);
    wsu_element_insert_child(scroll, content, -1);
    WSUElement canvas = make_canvas({0, 150, 100, 200});
    wsu_element_insert_child(content, canvas, -1);
    wsu_canvas_begin(canvas, {100, 200});
    fill_rect(canvas, {0, 0, 100, 100}, green);
    fill_rect(canvas, {0, 100, 100, 100}, blue);
    wsu_canvas_end(canvas);
    WSUElement surface = wsu_element_create(WSUElementSwapChain);
    wsu_element_set_frame(surface, {0, 400, 100, 100});
    wsu_element_insert_child(content, surface, -1);

    Pixels p = co_await Render{root, 200};
    check(close_to(p.at(70, 70), 255, 255, 255) && close_to(p.at(70, 125), 255, 255, 255),
          "at offset 0 the canvas lies below the viewport and does not show: %s %s", describe(p.at(70, 70)).c_str(),
          describe(p.at(70, 125)).c_str());
    wsu_scroll_set_offset(scroll, {0, 200}, false);
    p = co_await Render{root, 200};
    check(close_to(p.at(70, 25), 0, 255, 0) && close_to(p.at(70, 115), 0, 0, 255),
          "at offset 200 it moves up with the content: %s %s", describe(p.at(70, 25)).c_str(), describe(p.at(70, 115)).c_str());
    check(close_to(p.at(70, 130), 255, 255, 255) && close_to(p.at(70, 160), 255, 255, 255),
          "and is cut at the viewport's bottom: %s %s", describe(p.at(70, 130)).c_str(), describe(p.at(70, 160)).c_str());
    WSUPoint at = wsu_element_convert_to_window(canvas, {0, 0});
    check(at.x == 20 && at.y == -30, "its corner converts with the offset (%.0f, %.0f)", at.x, at.y);

    Owner owner;
    IDXGISwapChain1 *chain = owner.make() ? owner.swap_chain(50, 50) : nullptr;
    if (chain && swap_chain_fit())
    {
        check(wsu_swap_chain_set(surface, chain) == 0, "a swap chain is shown in the scroll element's content");
        present(owner.device.p, owner.context.p, chain, 1, 0, 1);
        wsu_scroll_set_offset(scroll, {0, 400}, false);
        at = wsu_element_convert_to_window(surface, {0, 0});
        WSUSize content_size{}, stretch{};
        swap_chain_fit()(surface, &content_size, &stretch);
        check(at.x == 20 && at.y == 20 && about(stretch, 2, 2),
              "it moves with the offset (%.0f, %.0f) and stays stretched to its frame (%.2f x %.2f)", at.x, at.y,
              stretch.width, stretch.height);
        // Its panel is inside the scroll element's own XAML, which clips the
        // viewport; swap-chain content does not appear in a render, so a
        // person checks the clipping with WSU_TEST_HOLD.
        char hold[16] = {};
        if (GetEnvironmentVariableA("WSU_TEST_HOLD", hold, sizeof hold))
        {
            wsu_scroll_set_offset(scroll, {0, 350}, false);
            log("  holding for %d s: the magenta swap chain fills the lower half of the 100-point viewport, cut at its bottom edge\n",
                std::atoi(hold));
            co_await Delay{std::atoi(hold) * 1000};
        }
        wsu_swap_chain_set(surface, nullptr);
    }
    else
    {
        check(false, "the test could not make a swap chain");
    }

    wsu_release(surface);
    wsu_release(canvas);
    wsu_release(content);
    wsu_release(scroll);
    wsu_window_close(window);
    wsu_release(window);
    co_await NextTurn{};
    if (chain) chain->Release();
}

} // namespace bridge_tests
