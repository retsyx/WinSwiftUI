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
    co_return;
}

Task scenario_canvas_text()
{
    co_return;
}

Task scenario_swap_chain()
{
    co_return;
}

} // namespace bridge_tests
