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
#include "TestSupport.h"

#include <psapi.h>
#include <UIAutomation.h>

namespace {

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
    check(std::abs(p.reported_scale - p.scale) < 1e-9 && std::abs(p.reported_scale - wsu_window_scale(g_stage)) < 1e-9,
          "render reports its scale: %.2f pixels per point", p.reported_scale);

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

    // Angular gradients spread their stops from start_angle to end_angle.
    WSUPaint half_turn{};
    half_turn.kind = WSUPaintAngularGradient;
    half_turn.stops = stops;
    half_turn.stop_count = 2;
    half_turn.start = {0.5, 0.5};
    half_turn.start_angle = 0;
    half_turn.end_angle = 3.14159265358979;
    wsu_shape_set(even, whole, &half_turn, false, nullptr, nullptr);
    p = co_await Render{board, 400};
    auto below = p.at(250, 95), left_side = p.at(203, 51), above_left = p.at(215, 15), above_right = p.at(285, 15);
    check(below.r > 90 && below.r < 165 && below.b > 90 && below.b < 165,
          "half a turn: a quarter turn from the start is halfway between the colours: %s", describe(below).c_str());
    check(close_to(left_side, 0, 0, 255, 255, 30), "half a turn: blue at the end angle: %s", describe(left_side).c_str());
    check(close_to(above_left, 0, 0, 255, 255, 30) && close_to(above_right, 255, 0, 0, 255, 30),
          "beyond the end the end colours hold, meeting halfway: %s %s", describe(above_left).c_str(),
          describe(above_right).c_str());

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

    // Line spacing goes between lines only: one line is no taller for it,
    // two lines are taller by it once.
    WSUTextLayoutOptions spaced = options;
    spaced.line_spacing = 10;
    WSUSize one_spaced = wsu_text_measure(short_text, &r1, 1, &spaced, unlimited);
    check(std::abs(one_spaced.height - s1.height) < 0.01, "line spacing leaves a single line's height alone (%.2f, %.2f)",
          one_spaced.height, s1.height);
    WSUTextLayoutOptions spaced_two = spaced;
    spaced_two.line_limit = 2;
    WSUTextLayoutOptions plain_two = options;
    plain_two.line_limit = 2;
    WSUSize two_plain = wsu_text_measure(paragraph, &rp, 1, &plain_two, {150, INFINITY});
    WSUSize two_spaced = wsu_text_measure(paragraph, &rp, 1, &spaced_two, {150, INFINITY});
    check(std::abs(two_spaced.height - (two_plain.height + 10)) < 0.05,
          "two lines with 10 points of spacing are 10 points taller (%.2f vs %.2f)", two_spaced.height, two_plain.height);
    // Drawn, the first line starts at the frame's top as without spacing.
    WSUElement spaced_label = wsu_element_create(WSUElementText);
    wsu_text_set(spaced_label, paragraph, &rp, 1, &spaced_two);
    wsu_element_set_frame(spaced_label, {20, 20, two_spaced.width, two_spaced.height});
    WSUElement plain_label = wsu_element_create(WSUElementText);
    wsu_text_set(plain_label, paragraph, &rp, 1, &plain_two);
    wsu_element_set_frame(plain_label, {200, 20, two_plain.width, two_plain.height});
    wsu_element_set_hidden(truncated, true);
    wsu_element_insert_child(board, spaced_label, -1);
    wsu_element_insert_child(board, plain_label, -1);
    p = co_await Render{board, 400};
    auto ink_rows = [&](double x0, double x1) {
        int top = -1, bottom = -1;
        for (int y = 0; y < p.height; ++y)
            for (int x = static_cast<int>(x0 * p.scale); x < static_cast<int>(x1 * p.scale); ++x)
                if (p.at_pixel(x, y).r < 160)
                {
                    if (top < 0) top = y;
                    bottom = y;
                }
        return std::make_pair(top / p.scale, bottom / p.scale);
    };
    auto spaced_ink = ink_rows(20, 20 + two_spaced.width);
    auto plain_ink = ink_rows(200, 200 + two_plain.width);
    check(std::abs(spaced_ink.first - plain_ink.first) < 0.7,
          "with spacing the first line's ink starts where it does without (%.2f vs %.2f)", spaced_ink.first, plain_ink.first);
    check(spaced_ink.second <= 20 + two_spaced.height && std::abs((spaced_ink.second - spaced_ink.first) -
                                                                   (plain_ink.second - plain_ink.first) - 10) < 0.8,
          "and its last line's ink is 10 points lower, inside the frame (%.2f to %.2f)", spaced_ink.first, spaced_ink.second);

    // Baselines, as the text is drawn.
    double first_baseline = 0, last_baseline = 0;
    WSUStatus status = wsu_text_baselines(short_text, &r1, 1, &options, unlimited, &first_baseline, &last_baseline);
    WSUFontMetrics m15{};
    wsu_font_metrics(font, &m15);
    check(status == 0 && first_baseline > s1.height * 0.5 && first_baseline < s1.height && last_baseline == first_baseline,
          "one line: first and last baselines are the same, inside the line (%.2f of %.2f)", first_baseline, s1.height);
    double first2 = 0, last2 = 0, spaced_first = 0, spaced_last = 0;
    wsu_text_baselines(paragraph, &rp, 1, &plain_two, {150, INFINITY}, &first2, &last2);
    wsu_text_baselines(paragraph, &rp, 1, &spaced_two, {150, INFINITY}, &spaced_first, &spaced_last);
    check(std::abs(first2 - first_baseline) < 0.01 && std::abs((last2 - first2) - two_plain.height / 2) < 0.05,
          "two lines: the last baseline is one line below the first (%.2f, %.2f)", first2, last2);
    check(std::abs(spaced_first - first2) < 0.05 && std::abs((spaced_last - spaced_first) - (last2 - first2) - 10) < 0.05,
          "with spacing: the first baseline stays and the last moves down by the spacing (%.2f, %.2f)", spaced_first,
          spaced_last);
    // The drawn glyphs of "Hello" sit on the first baseline.
    WSUElement hello = wsu_element_create(WSUElementText);
    wsu_text_set(hello, short_text, &r1, 1, &options);
    wsu_element_set_frame(hello, {20, 150, s1.width, s1.height});
    wsu_element_set_hidden(spaced_label, true);
    wsu_element_set_hidden(plain_label, true);
    wsu_element_insert_child(board, hello, -1);
    p = co_await Render{board, 400};
    int bottom_row = -1;
    for (int y = 0; y < p.height; ++y)
        for (int x = 0; x < p.width; ++x)
            if (p.at_pixel(x, y).r < 128) bottom_row = y;
    const double ink_bottom = (bottom_row + 1) / p.scale - 150;
    check(std::abs(ink_bottom - first_baseline) < 1.0, "the glyphs' bottom meets the first baseline (%.2f vs %.2f)", ink_bottom,
          first_baseline);
    double unused = 0;
    check(wsu_text_baselines(short_text, &r1, 1, &options, unlimited, nullptr, &unused) != 0, "baselines need outputs");
    wsu_release(hello);
    wsu_release(spaced_label);
    wsu_release(plain_label);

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
    WSUImage decoded = wsu_image_create_encoded(png.data(), png.size(), 2);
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
    WSUSize decoded_size = decoded ? wsu_image_size(decoded) : WSUSize{};
    check(decoded_size.width == w / 2.0 && decoded_size.height == h / 2.0,
          "a decoded image's size follows the scale given (%.1f x %.1f points at 2)", decoded_size.width, decoded_size.height);
    WSUImage no_scale = wsu_image_create_encoded(png.data(), png.size(), 0);
    check(no_scale == nullptr, "a decoded image needs a positive scale: %s", wsu_last_error_message());
    WSUImage bad = wsu_image_create_encoded(reinterpret_cast<const uint8_t *>("not an image"), 12, 1);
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

    // A tint fills a template's coverage; an image that is not a template is
    // drawn as it is, whatever the tint.
    wsu_image_set(view, image, WSUImageInterpolationDefault, green);
    wsu_element_set_frame(view, {0, 0, size.width, size.height});
    p = co_await Render{board, 40};
    check(close_to(p.at(1, 1), 255, 0, 0, 255, 8), "a tint leaves an image that is not a template alone: %s",
          describe(p.at(1, 1)).c_str());
    wsu_image_set_template(image, true);
    co_await NextTurn{};
    p = co_await Render{board, 40};
    check(close_to(p.at(1, 1), 0, 255, 0, 255, 8) && close_to(p.at(size.width - 1, 1), 0, 255, 0, 255, 8),
          "made a template, the image shown is filled with the tint at once: %s", describe(p.at(1, 1)).c_str());
    wsu_image_set_template(image, false);
    co_await NextTurn{};
    p = co_await Render{board, 40};
    check(close_to(p.at(1, 1), 255, 0, 0, 255, 8), "and no longer a template, drawn as it is again: %s",
          describe(p.at(1, 1)).c_str());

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

/// A window of this process by its title; never another process's.
HWND find_window(const wchar_t *title)
{
    return find_own_window(nullptr, title);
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
    // Version 2: the minimum limits the user's resizing, not a call's.
    check(std::abs(size.width - 100) < 1 && std::abs(size.height - 50) < 1,
          "a size set by a call below the minimum is applied as given: %.1f x %.1f", size.width, size.height);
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
    post_to_own(hwnd, WM_CLOSE, 0, 0);
    co_await Delay{300};
    check(probe.should_close == 1, "should_close was asked (%d)", probe.should_close);
    check(probe.closed == 0 && wsu_window_is_visible(window), "returning false keeps the window open");

    wsu_window_hide(window);
    co_await NextTurn{};
    check(!wsu_window_is_visible(window), "hide hides it");
    wsu_window_show(window, false);
    co_await NextTurn{};

    probe.allow_close = true;
    post_to_own(hwnd, WM_CLOSE, 0, 0);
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

    // A window without a title bar, or whose content runs under it, has no
    // title bar height.
    WSUWindow untitled = wsu_window_create(0, nullptr);
    WSUWindow full = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleFullSizeContent, nullptr);
    WSUWindow titled = wsu_window_create(WSUWindowStyleTitled, nullptr);
    check(wsu_window_title_bar_height(untitled) == 0 && wsu_window_title_bar_height(full) == 0 &&
              wsu_window_title_bar_height(titled) > 20,
          "title bar heights: none %.1f, full-size content %.1f, titled %.1f (hidden windows)",
          wsu_window_title_bar_height(untitled), wsu_window_title_bar_height(full), wsu_window_title_bar_height(titled));
    // A hidden window's frame excludes the resize border too.
    wsu_window_set_frame(titled, {50, 60, 400, 250});
    WSURect hidden_frame = wsu_window_frame(titled);
    check(std::abs(hidden_frame.x - 50) < 1 && std::abs(hidden_frame.width - 400) < 1 && std::abs(hidden_frame.height - 250) < 1,
          "a hidden window's frame reads back as set: (%.1f, %.1f) %.1f x %.1f", hidden_frame.x, hidden_frame.y,
          hidden_frame.width, hidden_frame.height);
    check(!wsu_window_is_maximized(titled), "a new window is not maximized");
    // Shown, it lands where its frame said, as Windows draws it.
    wsu_window_set_title(titled, "WSU hidden frame test");
    wsu_window_show(titled, false);
    co_await Delay{250};
    RECT drawn{};
    DwmGetWindowAttribute(find_window(L"WSU hidden frame test"), DWMWA_EXTENDED_FRAME_BOUNDS, &drawn, sizeof drawn);
    const double titled_scale = wsu_window_scale(titled);
    check(std::abs(drawn.left / titled_scale - 50) < 1 && std::abs(drawn.top / titled_scale - 60) < 1 &&
              std::abs((drawn.right - drawn.left) / titled_scale - 400) < 1 &&
              std::abs((drawn.bottom - drawn.top) / titled_scale - 250) < 1,
          "a frame set while hidden is where the window shows: (%.1f, %.1f) %.1f x %.1f", drawn.left / titled_scale,
          drawn.top / titled_scale, (drawn.right - drawn.left) / titled_scale, (drawn.bottom - drawn.top) / titled_scale);
    for (WSUWindow w : {untitled, full, titled})
    {
        wsu_window_close(w);
        wsu_release(w);
    }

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

    // A custom header's drag region: Windows asks the window what is under a
    // point with WM_NCHITTEST, which can be sent without moving the pointer.
    WSUWindow header = wsu_window_create(WSUWindowStyleTitled | WSUWindowStyleClosable | WSUWindowStyleFullSizeContent, nullptr);
    wsu_window_set_title(header, "WSU drag region test");
    wsu_window_set_content_size(header, {240, 120});
    wsu_window_set_frame(header, {80, 80, wsu_window_frame(header).width, wsu_window_frame(header).height});
    wsu_window_show(header, false);
    co_await Delay{300};
    WSURect drag{0, 0, 120, 32};
    wsu_window_set_drag_region(header, &drag, 1);
    co_await Delay{100};
    HWND header_hwnd = find_window(L"WSU drag region test");
    POINT client_origin{0, 0};
    ClientToScreen(header_hwnd, &client_origin);
    const double header_scale = wsu_window_scale(header);
    auto hit = [&](double x, double y) {
        const LONG sx = client_origin.x + static_cast<LONG>(x * header_scale);
        const LONG sy = client_origin.y + static_cast<LONG>(y * header_scale);
        return static_cast<int>(send_to_own(header_hwnd, WM_NCHITTEST, 0, MAKELPARAM(sx, sy)));
    };
    const int in_region = hit(60, 16), outside_region = hit(200, 16), below = hit(60, 80);
    check(in_region == HTCAPTION, "a point in the drag region is caption (%d)", in_region);
    check(outside_region != HTCAPTION && below != HTCAPTION,
          "points outside it stay interactive (%d beside, %d below)", outside_region, below);
    wsu_window_close(header);
    wsu_release(header);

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

    // The frame is the visible window, without the invisible resize border,
    // both read and set.
    HWND mini_hwnd = find_window(L"WSU minimise test");
    RECT visible{};
    DwmGetWindowAttribute(mini_hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &visible, sizeof visible);
    const double mini_scale = wsu_window_scale(mini);
    WSURect seen = wsu_window_frame(mini);
    check(std::abs(seen.x - visible.left / mini_scale) < 0.01 && std::abs(seen.y - visible.top / mini_scale) < 0.01 &&
              std::abs(seen.width - (visible.right - visible.left) / mini_scale) < 0.01 &&
              std::abs(seen.height - (visible.bottom - visible.top) / mini_scale) < 0.01,
          "the frame is the visible bounds Windows reports: (%.1f, %.1f) %.1f x %.1f", seen.x, seen.y, seen.width,
          seen.height);
    wsu_window_set_frame(mini, {100, 120, 300, 180});
    co_await Delay{100};
    DwmGetWindowAttribute(mini_hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &visible, sizeof visible);
    check(std::abs(visible.left / mini_scale - 100) < 1 && std::abs(visible.top / mini_scale - 120) < 1 &&
              std::abs((visible.right - visible.left) / mini_scale - 300) < 1 &&
              std::abs((visible.bottom - visible.top) / mini_scale - 180) < 1,
          "setting the frame places the visible window there: (%.1f, %.1f) %.1f x %.1f", visible.left / mini_scale,
          visible.top / mini_scale, (visible.right - visible.left) / mini_scale, (visible.bottom - visible.top) / mini_scale);
    seen = wsu_window_frame(mini);
    check(std::abs(seen.x - 100) < 1 && std::abs(seen.width - 300) < 1, "and reads back as set");
    const double bar = wsu_window_title_bar_height(mini);
    POINT content_origin{0, 0};
    ClientToScreen(mini_hwnd, &content_origin);
    check(bar > 20 && std::abs(bar - (content_origin.y - visible.top) / mini_scale) < 0.01 &&
              std::abs(seen.height - bar - wsu_window_content_size(mini).height) < 1.5,
          "the title bar is the visible frame above the content: %.2f points", bar);
    // The window cannot be resized, so the user cannot maximize it: the
    // system menu's Maximize is greyed out and the command is refused. The
    // app can.
    HMENU system_menu = GetSystemMenu(mini_hwnd, FALSE);
    check(system_menu && (GetMenuState(system_menu, SC_MAXIMIZE, MF_BYCOMMAND) & MF_GRAYED),
          "a window that cannot be resized has its system menu's Maximize greyed out");
    send_to_own(mini_hwnd, WM_SYSCOMMAND, SC_MAXIMIZE, 0);
    co_await Delay{250};
    check(!wsu_window_is_maximized(mini), "and the user's maximize command is refused");
    wsu_window_toggle_maximize(mini);
    co_await Delay{250};
    check(wsu_window_is_maximized(mini), "toggle_maximize maximizes");
    wsu_window_toggle_maximize(mini);
    co_await Delay{250};
    check(!wsu_window_is_maximized(mini), "and toggles back");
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
    if ((window = own_automation_root(automation, hwnd)) != nullptr &&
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
        AssistiveCall acting;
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

    // A toggle's state through the Toggle pattern, and a slider's range
    // through a read-only RangeValue pattern.
    static int toggled = 0;
    WSUElement toggle = container({150, 20, 40, 15}, {0.8f, 0.8f, 0.8f, 1});
    WSUAccessibility toggle_info{};
    toggle_info.role = WSUAccessibilityRoleToggle;
    toggle_info.label = "Wrap lines";
    toggle_info.identifier = "toggle1";
    toggle_info.has_action = true;
    toggle_info.toggle_state = WSUAccessibilityToggleOn;
    wsu_element_set_accessibility(toggle, &toggle_info);
    WSUInputCallbacks toggle_callbacks{};
    toggle_callbacks.accessibility_activated = [](void *) { toggled++; };
    wsu_element_set_input_callbacks(toggle, &toggle_callbacks);
    wsu_element_insert_child(root, toggle, -1);
    WSUElement slider = container({150, 40, 40, 15}, {0.8f, 0.8f, 0.8f, 1});
    WSUAccessibility slider_info{};
    slider_info.role = WSUAccessibilityRoleSlider;
    slider_info.label = "Volume";
    slider_info.identifier = "slider1";
    slider_info.has_range = true;
    slider_info.range_value = 30;
    slider_info.range_minimum = 0;
    slider_info.range_maximum = 120;
    wsu_element_set_accessibility(slider, &slider_info);
    wsu_element_insert_child(root, slider, -1);
    co_await Delay{200};
    static ToggleState state = ToggleState_Off;
    static bool toggle_invoked = false;
    static double range[3] = {-1, -1, -1};
    static BOOL range_read_only = FALSE;
    static HRESULT set_result = S_OK;
    co_await AwaitAutomation{[hwnd](IUIAutomation *automation) {
        if (IUIAutomationElement *found = find_by_id(automation, hwnd, L"toggle1"))
        {
            IUIAutomationTogglePattern *pattern = nullptr;
            if (SUCCEEDED(found->GetCurrentPatternAs(UIA_TogglePatternId, IID_PPV_ARGS(&pattern))) && pattern)
            {
                pattern->get_CurrentToggleState(&state);
                AssistiveCall acting;
                toggle_invoked = SUCCEEDED(pattern->Toggle());
                pattern->Release();
            }
            found->Release();
        }
        if (IUIAutomationElement *found = find_by_id(automation, hwnd, L"slider1"))
        {
            IUIAutomationRangeValuePattern *pattern = nullptr;
            if (SUCCEEDED(found->GetCurrentPatternAs(UIA_RangeValuePatternId, IID_PPV_ARGS(&pattern))) && pattern)
            {
                pattern->get_CurrentValue(&range[0]);
                pattern->get_CurrentMinimum(&range[1]);
                pattern->get_CurrentMaximum(&range[2]);
                pattern->get_CurrentIsReadOnly(&range_read_only);
                AssistiveCall acting;
                set_result = pattern->SetValue(50);
                pattern->Release();
            }
            found->Release();
        }
    }};
    co_await Delay{200};
    check(state == ToggleState_On, "UI Automation reads the toggle's state (%d)", static_cast<int>(state));
    check(toggle_invoked && toggled == 1, "toggling it through UI Automation calls accessibility_activated (%d)", toggled);
    check(range[0] == 30 && range[1] == 0 && range[2] == 120 && range_read_only,
          "UI Automation reads the range, read-only: %.0f in %.0f-%.0f", range[0], range[1], range[2]);
    check(FAILED(set_result), "setting the range from assistive technology is refused (0x%08lX)",
          static_cast<unsigned long>(set_result));
    wsu_release(toggle);
    wsu_release(slider);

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
            // Only an element of this process is read: another app's window
            // could be in front of the test's at that point.
            if (SUCCEEDED(automation->ElementFromPoint(target, &element)) && (element = own_automation_element(element)) != nullptr)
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
    HWND input = own_input_site(top);

    check(input != nullptr, "the window's input site is found");
    post_to_own(input, WM_KEYDOWN, 'A', 0x001E0001);
    post_to_own(input, WM_KEYUP, 'A', 0xC01E0001);
    co_await Delay{300};
    check(probe.key_down == 1 && probe.last_key == 'A', "key_down arrives with the virtual key (%d, %u)", probe.key_down,
          probe.last_key);
    check(probe.characters == "a" || probe.characters == "A", "with the characters it types: \"%s\"", probe.characters.c_str());
    check(probe.key_up == 1, "key_up arrives (%d)", probe.key_up);
    check(probe.parent_key_down == 0, "a handled key does not reach the parent (%d)", probe.parent_key_down);
    check(probe.preview == 2, "the window's key preview sees down and up first (%d)", probe.preview);
    probe.handle = false;
    post_to_own(input, WM_KEYDOWN, 'B', 0x00300001);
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
    post_to_own(input, WM_KEYDOWN, 'C', 0x002E0001);
    co_await Delay{300};
    check(probe.key_down == 2, "a key the preview consumes reaches no element (%d)", probe.key_down);
    wsu_window_set_key_preview(window, nullptr, nullptr);

    // Modifier keys report the modifier state.
    static int modifier_calls = 0;
    callbacks.modifiers_changed = [](void *, uint32_t) { modifier_calls++; };
    wsu_element_set_input_callbacks(field, &callbacks);
    post_to_own(input, WM_KEYDOWN, VK_SHIFT, 0x002A0001);
    post_to_own(input, WM_KEYUP, VK_SHIFT, 0xC02A0001);
    co_await Delay{300};
    check(modifier_calls == 2, "modifiers_changed is called for a modifier key going down and up (%d)", modifier_calls);

    // A disabled element takes no input.
    wsu_element_set_enabled(field, false);
    post_to_own(input, WM_KEYDOWN, 'D', 0x00200001);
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
    check(wsu_window_focused_element(window) == other, "the window reports the new focus at once");

    // With nothing focused, keys go to the window's root element.
    static int root_keys = 0;
    WSUInputCallbacks root_callbacks{};
    root_callbacks.key_down = [](void *, const WSUKeyEvent *) {
        root_keys++;
        return true;
    };
    wsu_element_set_input_callbacks(root, &root_callbacks);
    wsu_element_set_focusable(other, false);
    check(wsu_window_focused_element(window) == nullptr, "made unfocusable, the focused element leaves nothing focused");
    co_await Delay{200};
    const int parent_before = probe.parent_key_down;
    post_to_own(input, WM_KEYDOWN, 'E', 0x00120001);
    co_await Delay{300};
    check(root_keys == 1 && probe.parent_key_down == parent_before, "a key with nothing focused reaches the root (%d)",
          root_keys);
    wsu_element_set_input_callbacks(root, nullptr);
    wsu_release(other);

    wsu_element_set_focusable(field, false);
    wsu_window_close(window);
    wsu_release(window);
    wsu_release(parent);
    wsu_release(field);
}

/// Runs `body` and reports whether it set no error: the last-error message
/// is not cleared by success, so a sentinel failure goes first.
bool quietly(std::function<void()> const &body)
{
    wsu_path_move_to(nullptr, {0, 0});
    const std::string sentinel = wsu_last_error_message();
    body();
    return sentinel == wsu_last_error_message();
}

Task scenario_appearance()
{
    // Cursors: the system's, the bridge's own open and closed hands, and
    // cursors made from images.
    WSUElement pointer_target = container({0, 0, 20, 20}, red);
    stage_add(pointer_target);
    check(quietly([&] {
              for (int c = WSUCursorArrow; c <= WSUCursorNotAllowed; ++c)
                  wsu_element_set_cursor(pointer_target, static_cast<WSUCursor>(c));
          }),
          "every cursor can be set, the open and closed hands included");
    std::vector<uint8_t> arrow(24 * 24 * 4, 0);
    for (int i = 0; i < 24; ++i) std::memset(arrow.data() + (i * 24 + i) * 4, 255, 4);
    WSUImage cursor_image = wsu_image_create_pixels(arrow.data(), 24, 24, 24 * 4, WSUPixelFormatBGRA8Premultiplied, 1);
    check(quietly([&] { wsu_element_set_cursor_image(pointer_target, cursor_image, {2, 2}); }),
          "a cursor is made from an image");
    check(quietly([&] { wsu_element_set_cursor_image(pointer_target, nullptr, {0, 0}); }),
          "NULL goes back to the element's cursor");
    WSUPath not_an_image = wsu_path_create();
    wsu_element_set_cursor_image(pointer_target, reinterpret_cast<WSUImage>(not_an_image), {0, 0});
    check(std::strstr(wsu_last_error_message(), "not a live image") != nullptr, "a cursor image must be an image: %s",
          wsu_last_error_message());
    wsu_release(not_an_image);
    wsu_release(cursor_image);
    stage_clear(pointer_target);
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
    HWND notifications = find_own_window(L"WSUBridgeNotifications", nullptr);
    check(notifications != nullptr, "the bridge listens for system setting changes");
    send_to_own(notifications, WM_SETTINGCHANGE, 0, reinterpret_cast<LPARAM>(L"ImmersiveColorSet"));
    send_to_own(notifications, WM_SETTINGCHANGE, SPI_SETHIGHCONTRAST, 0);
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

    // An element kind outside the enumeration.
    WSUElement unknown = wsu_element_create(static_cast<WSUElementKind>(42));
    check(unknown == nullptr && std::strstr(wsu_last_error_message(), "unknown element kind 42"),
          "an unknown element kind gives NULL: %s", wsu_last_error_message());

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
    expect("wsu_graphics_device", wsu_graphics_device() == nullptr);
    expect("wsu_swap_chain_configure", wsu_swap_chain_configure(nullptr, 1, 1, 87) != 0);
    expect("wsu_swap_chain_native", wsu_swap_chain_native(nullptr) == nullptr);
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
    FILE *file = nullptr;
    fopen_s(&file, header.c_str(), "rb");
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

} // namespace

// MARK: Runner

// Scenarios defined in other files of this program (build.ps1 compiles every
// .cpp in this folder but ManualInput.cpp into it). A new scenario file
// declares its scenarios here and adds them to the table, one per line.
namespace bridge_tests {
Task scenario_application();
Task scenario_canvas();
Task scenario_canvas_agreement();
Task scenario_canvas_text();
Task scenario_canvas_snapshot();
Task scenario_swap_chain();
Task scenario_surfaces_in_scroll();
Task scenario_threads();
Task scenario_pointer();
Task scenario_clipboard();
Task scenario_controls();
Task scenario_cursor_tooltip();
Task scenario_fields();
Task scenario_scroll();
Task scenario_measure();
Task scenario_own_windows();
void measure_alone_and_exit();
Task scenario_menus();
Task scenario_presentations();
Task scenario_alerts();
Task scenario_file_dialogs();
Task scenario_file_packages();
Task scenario_color_panel();
Task scenario_dialog_popovers();
Task scenario_file_icons();
Task scenario_drag_and_drop();
// WindowRevisionTests.cpp (3.16A)
Task scenario_hit_tests();
Task scenario_window_geometry();
Task scenario_live_resize();
Task scenario_activation();
Task scenario_clear_focus();
Task scenario_context_menu_key();
Task scenario_gesture_phases();
Task scenario_window_theme();
Task scenario_material_theme();
Task scenario_app_icon();
Task scenario_window_callbacks();
void application_active_changed(void *context, bool active);
Task scenario_drawing_v2();
Task scenario_controls_v2();
Task scenario_fields_v2();
Task scenario_text_v2();
Task scenario_menus_v2();
Task scenario_alerts_v2();
Task scenario_accessibility_v2();
Task scenario_render_image();
// ElementAtTests.cpp (3.18C, the amendment to version 2)
Task scenario_element_at();
// FullScreenTests.cpp (3.19, the second amendment to version 2)
Task scenario_full_screen();
// AutomationExportTests.cpp (the automation channel's exports)
Task scenario_automation_exports();
// ForegroundTests.cpp: only `activate` and the user activate a window;
// occlusion_changed. MeasureTests.cpp: a slider's height by control size.
Task scenario_foreground();
Task scenario_background();
Task scenario_occlusion();
Task scenario_slider_size();
// TransparencyTests.cpp: windows that are not opaque, and pointer pass-through.
Task scenario_transparency();
// PointerVisibilityTests.cpp: hiding the pointer.
Task scenario_pointer_hiding();
// FilePromiseTests.cpp: file promises in drags the app starts.
Task scenario_file_promises();
// AttentionTests.cpp: a window's asking for the user's attention.
Task scenario_attention();
} // namespace bridge_tests

namespace {

struct Scenario
{
    const char *name;
    Task (*run)();
};

const Scenario scenarios[] = {
    {"application", scenario_application},
    {"frames", scenario_frames},
    {"stacking", scenario_stacking},
    {"clip", scenario_clip},
    {"shapes", scenario_shapes},
    {"text", scenario_text},
    {"images", scenario_images},
    {"canvas", scenario_canvas},
    {"canvas-agreement", scenario_canvas_agreement},
    {"canvas-text", scenario_canvas_text},
    {"canvas-snapshot", scenario_canvas_snapshot},
    {"swap-chain", scenario_swap_chain},
    {"handles", scenario_handles},
    {"threads", scenario_threads},
    {"windows", scenario_windows},
    {"accessibility", scenario_accessibility},
    {"input", scenario_input},
    {"pointer", scenario_pointer},
    {"appearance", scenario_appearance},
    {"system", scenario_system},
    {"clipboard", scenario_clipboard},
    {"controls", scenario_controls},
    {"cursor-tooltip", scenario_cursor_tooltip},
    {"fields", scenario_fields},
    {"scroll", scenario_scroll},
    {"measure", scenario_measure},
    {"own-windows", scenario_own_windows},
    {"surfaces-in-scroll", scenario_surfaces_in_scroll},
    {"menus", scenario_menus},
    {"presentations", scenario_presentations},
    {"alerts", scenario_alerts},
    {"file-dialogs", scenario_file_dialogs},
    {"file-packages", scenario_file_packages},
    {"color-panel", scenario_color_panel},
    {"dialog-popovers", scenario_dialog_popovers},
    {"file-icons", scenario_file_icons},
    {"drag-and-drop", scenario_drag_and_drop},
    {"file-promises", scenario_file_promises},
    {"hit-tests", scenario_hit_tests},
    {"window-geometry", scenario_window_geometry},
    {"live-resize", scenario_live_resize},
    {"activation", scenario_activation},
    {"clear-focus", scenario_clear_focus},
    {"context-menu-key", scenario_context_menu_key},
    {"gesture-phases", scenario_gesture_phases},
    {"window-theme", scenario_window_theme},
    {"material-theme", scenario_material_theme},
    {"app-icon", scenario_app_icon},
    {"window-callbacks", scenario_window_callbacks},
    {"drawing-2", scenario_drawing_v2},
    {"controls-2", scenario_controls_v2},
    {"fields-2", scenario_fields_v2},
    {"text-2", scenario_text_v2},
    {"menus-2", scenario_menus_v2},
    {"alerts-2", scenario_alerts_v2},
    {"accessibility-2", scenario_accessibility_v2},
    {"render-image", scenario_render_image},
    {"element-at", scenario_element_at},
    {"full-screen", scenario_full_screen},
    {"automation-exports", scenario_automation_exports},
    {"foreground", scenario_foreground},
    {"background", scenario_background},
    {"occlusion", scenario_occlusion},
    {"slider-size", scenario_slider_size},
    {"transparency", scenario_transparency},
    {"pointer-hiding", scenario_pointer_hiding},
    {"attention", scenario_attention},
    {"errors", scenario_errors},
};

std::vector<std::string> g_selected;
bool g_refuse_termination = false;
int g_should_terminate_calls = 0;
int g_will_terminate_calls = 0;
double g_started = 0;

bool selected(const char *name)
{
    if (g_selected.empty()) return true;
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
    // The foreground window is only read: no scenario may move it to a
    // window of the test, or to none.
    int foreground_taken = 0;
    auto own = [](HWND hwnd) {
        DWORD process = 0;
        return hwnd && GetWindowThreadProcessId(hwnd, &process) && process == GetCurrentProcessId();
    };
    for (auto const &scenario : scenarios)
    {
        if (!selected(scenario.name)) continue;
        g_scenario = scenario.name;
        log("%s\n", scenario.name);
        const HWND foreground = GetForegroundWindow();
        co_await scenario.run();
        const HWND after = GetForegroundWindow();
        if (after != foreground && (!after || own(after)))
        {
            ++foreground_taken;
            log("  FAIL [%s] the foreground moved to %s\n", scenario.name, after ? "a window of the test" : "no window");
        }
    }
    g_started = started;
    g_scenario = "own windows";
    check(g_foreign_windows == 0, "no test asked for a window of another process (%d refused)", static_cast<int>(g_foreign_windows));
    g_scenario = "foreground";
    check(foreground_taken == 0, "no scenario moved the foreground to a window of the test, or to none (%d did)",
          foreground_taken);
    check(g_unasked_activations == 0,
          "the bridge activated no window, and set focus in none that was not active, without being asked (%d refused)",
          static_cast<int>(g_unasked_activations));
    log("  (the system's own dialogs were refused activation or focus %d times)\n", static_cast<int>(g_dialog_activations));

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

// MARK: The run-wide guard (TestSupport.h)

bool class_named(HWND hwnd, const wchar_t *name, bool prefix = false)
{
    wchar_t text[96] = {};
    if (!hwnd || !GetClassNameW(hwnd, text, 96)) return false;
    return prefix ? std::wcsncmp(text, name, std::wcslen(name)) == 0 : std::wcscmp(text, name) == 0;
}

/// No window of the test takes activation, or Win32 focus while it is not
/// active: no test asks for either, and either would take the user's
/// foreground whenever Windows lets this process have it.
LRESULT CALLBACK foreground_guard(int code, WPARAM wparam, LPARAM lparam)
{
    HWND hwnd = reinterpret_cast<HWND>(wparam);
    if (code == HCBT_CREATEWND && hwnd)
    {
        // The test's own file dialogs are answered through UI Automation,
        // which needs no activation: made unable to take the foreground, as
        // they would otherwise when Windows lets them.
        auto create = reinterpret_cast<CBT_CREATEWNDW *>(lparam);
        if (create && create->lpcs && !(create->lpcs->style & WS_CHILD) && class_named(hwnd, L"#32770"))
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, GetWindowLongPtrW(hwnd, GWL_EXSTYLE) | WS_EX_NOACTIVATE);
    }
    else if ((code == HCBT_ACTIVATE || code == HCBT_SETFOCUS) && hwnd)
    {
        HWND top = GetAncestor(hwnd, GA_ROOT);
        if (top && top != GetActiveWindow())
        {
            wchar_t name[96] = {};
            GetClassNameW(top, name, 96);
            const bool click = code == HCBT_ACTIVATE && lparam && reinterpret_cast<CBTACTIVATESTRUCT *>(lparam)->fMouse;
            const bool winui = class_named(top, L"WinUIDesktopWin32WindowClass") || class_named(top, L"Microsoft.UI.", true);
            const char *what = code == HCBT_ACTIVATE ? "the activation of" : "focus in";
            if (click)
                log("  note: refused %s a window of the test (%ls) that the user clicked\n", what, name);
            else if (winui && g_assistive_calls > 0)
                log("  note: refused %s a window of the test (%ls) for the test's assistive technology\n", what, name);
            else if (winui)
            {
                ++g_unasked_activations;
                log("  FAIL [%s] refused %s an inactive window of the test (%ls) that the bridge did not ask for\n",
                    g_scenario.c_str(), what, name);
            }
            else
            {
                ++g_dialog_activations;
                if (class_named(GetWindow(top, GW_OWNER), L"#32770")) ++g_owned_dialog_activations;
                log("  note: refused %s the system's own window (%ls)\n", what, name);
            }
            return 1;
        }
    }
    return CallNextHookEx(nullptr, code, wparam, lparam);
}

} // namespace

int main(int argc, char **argv)
{
    bool thread_violation = false;
    bool measure_alone = false;
    bool opens_at_launch = false;
    const char *second_instance_key = nullptr;
    for (int i = 1; i < argc; ++i)
    {
        if (std::strcmp(argv[i], "--thread-violation") == 0) thread_violation = true;
        else if (std::strcmp(argv[i], "--second-instance") == 0 && i + 1 < argc) second_instance_key = argv[++i];
        else if (std::strcmp(argv[i], "--measure-alone") == 0) measure_alone = true;
        else if (std::strcmp(argv[i], "--opens-at-launch") == 0) opens_at_launch = true;
        else g_selected.push_back(argv[i]);
    }
    WSUApplicationOptions options{};
    options.theme = WSUThemeLight;
    options.display_name = "WSU bridge tests";
    options.keeps_running_without_windows = true;
    WSUApplicationCallbacks callbacks{};
    if (second_instance_key)
    {
        // Started by the application scenario: with the first run's key this
        // launch must hand over its arguments and exit without launching.
        options.single_instance_key = second_instance_key;
        callbacks.launched = [](void *) { ExitProcess(5); };
    }
    else if (opens_at_launch)
    {
        // Started by the application scenario with things to open: says how
        // often it was told of them, and how many there were, by the time it
        // has launched.
        static int calls = 0, urls = 0;
        callbacks.open_urls = [](void *, const char *const *, int32_t count) { ++calls, urls += count; };
        callbacks.launched = [](void *) { ExitProcess(100 + 10 * calls + urls); };
    }
    else if (measure_alone)
    {
        // Started by the measure scenario: measures controls with no window open.
        callbacks.launched = [](void *) { measure_alone_and_exit(); };
    }
    else if (thread_violation)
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
        // Before the bridge's own guard, so that it sees what that lets through.
        SetWindowsHookExW(WH_CBT, foreground_guard, nullptr, GetCurrentThreadId());
        g_instance_key = "WSUBridgeTests." + std::to_string(GetCurrentProcessId());
        options.single_instance_key = g_instance_key.c_str();
        callbacks.launched = [](void *) {
            g_launch_order += g_launch_order.empty() ? "launched" : ",launched";
            g_main_task = new Task(run_all());
            g_main_task->start();
        };
        callbacks.will_wait = [](void *) { g_will_wait_calls++; };
        callbacks.open_urls = [](void *, const char *const *urls, int32_t count) {
            for (int32_t i = 0; i < count; ++i) g_opened_urls.push_back(urls[i]);
        };
        callbacks.reopen = [](void *) { g_reopen_calls++; };
        callbacks.active_changed = application_active_changed;
        // Posted before the loop runs: it must run after `launched`.
        wsu_post([](void *) { g_launch_order += g_launch_order.empty() ? "early post" : ",early post"; }, nullptr);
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
