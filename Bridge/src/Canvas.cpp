// Canvas.cpp: canvas elements, which show a list of drawing commands.
//
// The shim records commands between wsu_canvas_begin and wsu_canvas_end. The
// bridge keeps the list and replays it with Direct2D whenever the canvas needs
// painting: when a new list ends, when the scale it is shown at changes, and
// when the surface's contents are lost. The canvas shows a XAML
// SurfaceImageSource drawn through Direct2D on the bridge's own Direct3D
// device; RenderTargetBitmap captures that, so wsu_element_render includes
// canvas content. A snapshot replays the same list into a Direct2D bitmap on
// the same device, so a snapshot and the canvas on screen are the same pixels.
//
// Agreement with the other elements. Paths become the same Direct2D geometry
// a clip or a shadow uses (make_d2d_geometry). Paints are mapped from the same
// PaintSpec with the same rules as make_brush: colours quantised to 8 bits as
// XAML's are, gradients interpolated in sRGB, radial gradients with XAML's
// centre and origin, angular gradients from the same pixels, materials from
// the same colour. Strokes take XAML's units (dashes in line widths, the same
// miter limit). Text is laid out by the text element's own decision
// (plan_text: shrinking, line limits, truncation, spacing, measured with
// XAML) and drawn with DirectWrite from the same fonts, its first baseline put
// where the text element's is.
//
// Units. Paint coordinates are unit coordinates of the canvas size given to
// wsu_canvas_begin, in the coordinates current when the paint is used, as a
// shape's are of its frame. The canvas is drawn at its own size from the
// element's top-left corner, at the scale of the window showing it.
#include "pch.h"
#include "Drawing.h"

#include <d3d11.h>
#include <dxgi1_2.h>
#include <microsoft.ui.xaml.media.dxinterop.h>

using namespace winrt;

namespace wsu {

namespace {

// MARK: Device

/// The Direct3D and Direct2D devices canvases draw with. Made on first use,
/// and made again after the device is lost.
struct Device
{
    com_ptr<ID3D11Device> d3d;
    com_ptr<ID2D1Device> d2d;
    /// For snapshots. A surface's drawing gets its own context from XAML.
    com_ptr<ID2D1DeviceContext> context;
    bool software = false;
};

/// Never destroyed at exit: Direct3D may be gone by the time statics are.
Device *g_device = nullptr;
/// Increases each time a device is made, so that resources made on an older
/// device are made again.
uint64_t g_device_generation = 0;

Device &device()
{
    if (g_device) return *g_device;
    // Direct3D is loaded when the first canvas draws, not with the bridge: a
    // process that never shows a canvas never loads it.
    using CreateDevice = HRESULT(WINAPI *)(IDXGIAdapter *, D3D_DRIVER_TYPE, HMODULE, UINT, const D3D_FEATURE_LEVEL *, UINT,
                                           UINT, ID3D11Device **, D3D_FEATURE_LEVEL *, ID3D11DeviceContext **);
    static const auto create = [] {
        HMODULE module = LoadLibraryExW(L"d3d11.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
        return module ? reinterpret_cast<CreateDevice>(GetProcAddress(module, "D3D11CreateDevice")) : nullptr;
    }();
    if (!create) throw hresult_error(HRESULT_FROM_WIN32(ERROR_MOD_NOT_FOUND), L"Direct3D 11 is not available");
    auto made = std::make_unique<Device>();
    const UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
    HRESULT hr = create(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, nullptr, 0, D3D11_SDK_VERSION, made->d3d.put(),
                        nullptr, nullptr);
    if (FAILED(hr))
    {
        // No usable adapter: the software rasterizer draws the same commands.
        made->software = true;
        check_hresult(create(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags, nullptr, 0, D3D11_SDK_VERSION, made->d3d.put(),
                             nullptr, nullptr));
    }
    check_hresult(d2d_factory()->CreateDevice(made->d3d.as<IDXGIDevice>().get(), made->d2d.put()));
    check_hresult(made->d2d->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, made->context.put()));
    ++g_device_generation;
    g_device = made.release();
    return *g_device;
}

bool is_device_lost(HRESULT hr)
{
    return hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET || hr == D2DERR_RECREATE_TARGET;
}

void device_lost();

} // namespace

// MARK: Command lists

D2D1_COLOR_F d2d_color(WSUColor color)
{
    // Quantised as XAML's colours are, so that the same colour draws the same.
    const auto c = to_color(color);
    return {c.R / 255.0f, c.G / 255.0f, c.B / 255.0f, c.A / 255.0f};
}

static D2D1::Matrix3x2F matrix(D2D1_MATRIX_3X2_F const &m)
{
    return D2D1::Matrix3x2F(m._11, m._12, m._21, m._22, m._31, m._32);
}

D2D1_MATRIX_3X2_F d2d_matrix(WSUTransform const &t)
{
    // x' = a*x + c*y + tx; Direct2D multiplies row vectors.
    return D2D1::Matrix3x2F(static_cast<float>(t.a), static_cast<float>(t.b), static_cast<float>(t.c),
                            static_cast<float>(t.d), static_cast<float>(t.tx), static_cast<float>(t.ty));
}

namespace {

struct Command
{
    enum Op : uint8_t { Save, Restore, Concat, Clip, Opacity, Fill, Stroke, DrawImage, DrawText } op;
    D2D1_MATRIX_3X2_F matrix{};
    float opacity = 1;
    com_ptr<ID2D1Geometry> geometry;
    PaintSpec paint;
    float line_width = 0;
    com_ptr<ID2D1StrokeStyle1> stroke_style;
    Ref<Image> image;
    /// A template image's coverage filled with its tint, BGRA8 premultiplied.
    std::shared_ptr<std::vector<uint8_t>> tinted;
    D2D1_RECT_F rect{};
    D2D1_INTERPOLATION_MODE interpolation = D2D1_INTERPOLATION_MODE_LINEAR;
    std::shared_ptr<TextDrawing> text;
    /// The thickness of the material `paint` stands for, resolved in the
    /// canvas's theme; -1 for any other paint (V10).
    int32_t material = -1;
    // Device resources, made on first use on the current device.
    uint64_t generation = 0;
    com_ptr<ID2D1Brush> brush;
    com_ptr<ID2D1Bitmap1> bitmap;
};

struct CommandList
{
    WSUSize size{};
    std::vector<Command> commands;
};

} // namespace

// MARK: Paints

static com_ptr<ID2D1GradientStopCollection1> gradient_stops(ID2D1DeviceContext *context, std::vector<WSUGradientStop> const &stops,
                                                     std::function<double(double)> remap = nullptr)
{
    std::vector<D2D1_GRADIENT_STOP> list;
    for (auto const &stop : stops)
        list.push_back({static_cast<float>(remap ? remap(stop.location) : stop.location), d2d_color(stop.color)});
    com_ptr<ID2D1GradientStopCollection1> collection;
    // Interpolated in sRGB, as make_brush asks XAML to, with straight alpha,
    // as XAML's gradient brushes interpolate.
    check_hresult(context->CreateGradientStopCollection(list.data(), static_cast<UINT32>(list.size()), D2D1_COLOR_SPACE_SRGB,
                                                        D2D1_COLOR_SPACE_SRGB, D2D1_BUFFER_PRECISION_8BPC_UNORM,
                                                        D2D1_EXTEND_MODE_CLAMP, D2D1_COLOR_INTERPOLATION_MODE_STRAIGHT,
                                                        collection.put()));
    return collection;
}

/// A brush for `paint` over a canvas of `bounds`, in the coordinates of the
/// drawing it paints: make_brush's rules, in Direct2D.
com_ptr<ID2D1Brush> make_d2d_brush(ID2D1DeviceContext *context, PaintSpec const &paint, WSUSize bounds)
{
    auto point = [&](WSUPoint unit) {
        return D2D1::Point2F(static_cast<float>(unit.x * bounds.width), static_cast<float>(unit.y * bounds.height));
    };
    switch (paint.kind)
    {
    case WSUPaintColor:
    case WSUPaintMaterial: {
        com_ptr<ID2D1SolidColorBrush> brush;
        const WSUColor color = paint.kind == WSUPaintColor ? paint.color : material_color(paint.material_thickness);
        check_hresult(context->CreateSolidColorBrush(d2d_color(color), brush.put()));
        return brush;
    }
    case WSUPaintLinearGradient: {
        if (paint.stops.empty()) return nullptr;
        com_ptr<ID2D1LinearGradientBrush> brush;
        check_hresult(context->CreateLinearGradientBrush({point(paint.start), point(paint.end)},
                                                         gradient_stops(context, paint.stops).get(), brush.put()));
        return brush;
    }
    case WSUPaintRadialGradient: {
        if (paint.stops.empty()) return nullptr;
        // As make_brush: `end` is the outer circle's centre and `start` the
        // focal point, the inner radius moving the stops out.
        const double outer = std::max(paint.end_radius, 1e-3);
        const double inner = std::clamp(paint.start_radius, 0.0, outer);
        const auto center = point(paint.end), origin = point(paint.start);
        com_ptr<ID2D1RadialGradientBrush> brush;
        check_hresult(context->CreateRadialGradientBrush(
            {center, {origin.x - center.x, origin.y - center.y}, static_cast<float>(outer), static_cast<float>(outer)},
            gradient_stops(context, paint.stops, [&](double t) { return (inner + t * (outer - inner)) / outer; }).get(),
            brush.put()));
        return brush;
    }
    case WSUPaintAngularGradient: {
        // The same pixels a shape element shows, stretched over the canvas.
        int32_t width = 0, height = 0;
        auto pixels = angular_gradient_pixels(paint, bounds, angular_gradient_scale, width, height);
        com_ptr<ID2D1Bitmap1> bitmap;
        check_hresult(context->CreateBitmap(
            D2D1::SizeU(width, height), pixels.data(), width * 4,
            D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE,
                                    D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED)),
            bitmap.put()));
        const auto properties = D2D1::BitmapBrushProperties1(D2D1_EXTEND_MODE_CLAMP, D2D1_EXTEND_MODE_CLAMP,
                                                             D2D1_INTERPOLATION_MODE_LINEAR);
        const auto stretch = D2D1::BrushProperties(
            1.0f, D2D1::Matrix3x2F::Scale(static_cast<float>(bounds.width / width), static_cast<float>(bounds.height / height)));
        com_ptr<ID2D1BitmapBrush1> brush;
        check_hresult(context->CreateBitmapBrush(bitmap.get(), &properties, &stretch, brush.put()));
        return brush;
    }
    default:
        return nullptr;
    }
}

com_ptr<ID2D1StrokeStyle1> make_d2d_stroke_style(WSUStrokeStyle const &style, std::vector<double> const &dash_lengths)
{
    const double width = std::isfinite(style.line_width) ? std::max(0.0, style.line_width) : 0;
    if (width <= 0) return nullptr;
    D2D1_CAP_STYLE cap = D2D1_CAP_STYLE_FLAT;
    if (style.cap == WSULineCapRound) cap = D2D1_CAP_STYLE_ROUND;
    if (style.cap == WSULineCapSquare) cap = D2D1_CAP_STYLE_SQUARE;
    // XAML cuts a miter off at the limit, rather than bevelling it.
    D2D1_LINE_JOIN join = D2D1_LINE_JOIN_MITER;
    if (style.join == WSULineJoinRound) join = D2D1_LINE_JOIN_ROUND;
    if (style.join == WSULineJoinBevel) join = D2D1_LINE_JOIN_BEVEL;
    // Dashes in multiples of the line width, as XAML takes them.
    std::vector<float> dashes;
    bool any = false;
    for (double length : dash_lengths)
    {
        const double dash = std::isfinite(length) ? std::max(0.0, length) : 0;
        dashes.push_back(static_cast<float>(dash / width));
        any = any || dash > 0;
    }
    if (!any) dashes.clear();
    // The limit is Core Graphics's (default 10). Direct2D's ratio is the
    // same number (note 155): passed unchanged, a join is cut off exactly
    // when Core Graphics would stop drawing its miter.
    const double limit = style.miter_limit > 0 ? style.miter_limit : 10.0;
    const auto properties = D2D1::StrokeStyleProperties1(
        cap, cap, cap, join, static_cast<float>(limit), dashes.empty() ? D2D1_DASH_STYLE_SOLID : D2D1_DASH_STYLE_CUSTOM,
        dashes.empty() ? 0.0f : static_cast<float>((std::isfinite(style.dash_phase) ? style.dash_phase : 0) / width));
    com_ptr<ID2D1StrokeStyle1> result;
    check_hresult(d2d_factory()->CreateStrokeStyle(properties, dashes.empty() ? nullptr : dashes.data(),
                                                   static_cast<UINT32>(dashes.size()), result.put()));
    return result;
}

// MARK: Replay

namespace {

struct DrawState
{
    D2D1_MATRIX_3X2_F transform;
    float opacity;
    /// Layers this state pushed for its clips.
    int32_t layers;
};

ID2D1Bitmap1 *command_bitmap(ID2D1DeviceContext *context, Command &command, bool cache)
{
    if (command.bitmap && command.generation == g_device_generation && cache) return command.bitmap.get();
    auto &image = *command.image.get();
    const uint8_t *pixels = command.tinted ? command.tinted->data() : image.pixels.data();
    com_ptr<ID2D1Bitmap1> bitmap;
    const HRESULT hr = context->CreateBitmap(
        D2D1::SizeU(image.width, image.height), pixels, image.width * 4,
        D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED)),
        bitmap.put());
    if (FAILED(hr)) return nullptr; // larger than the device takes: not drawn
    command.bitmap = bitmap;
    command.generation = g_device_generation;
    return command.bitmap.get();
}

ID2D1Brush *command_brush(ID2D1DeviceContext *context, Command &command, WSUSize bounds)
{
    if (!command.brush || command.generation != g_device_generation)
    {
        command.brush = make_d2d_brush(context, command.paint, bounds);
        command.generation = g_device_generation;
    }
    return command.brush.get();
}

/// Draws `list` into `context`, whose current target is cleared already.
/// `base` maps the canvas's points to the target's pixels. Resources are kept
/// on the commands for the next replay when `cache` is set (the bridge's own
/// device); otherwise they are made for this replay only.
void replay(ID2D1DeviceContext *context, CommandList &list, D2D1_MATRIX_3X2_F const &base, bool cache)
{
    context->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    context->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    std::vector<DrawState> states{{D2D1::Matrix3x2F::Identity(), 1.0f, 0}};
    auto pop_layers = [&](DrawState &state) {
        for (; state.layers > 0; --state.layers) context->PopLayer();
    };
    auto apply = [&] { context->SetTransform(matrix(states.back().transform) * matrix(base)); };
    for (auto &command : list.commands)
    {
        auto &state = states.back();
        switch (command.op)
        {
        case Command::Save:
            states.push_back({state.transform, state.opacity, 0});
            break;
        case Command::Restore:
            if (states.size() > 1)
            {
                pop_layers(state);
                states.pop_back();
            }
            break;
        case Command::Concat:
            // The new transform applies first, as CGContextConcatCTM's does.
            state.transform = matrix(command.matrix) * matrix(state.transform);
            break;
        case Command::Opacity:
            state.opacity = command.opacity;
            break;
        case Command::Clip:
            apply();
            context->PushLayer(D2D1::LayerParameters1(D2D1::InfiniteRect(), command.geometry.get(),
                                                      D2D1_ANTIALIAS_MODE_PER_PRIMITIVE),
                               nullptr);
            ++state.layers;
            break;
        case Command::Fill:
        case Command::Stroke: {
            com_ptr<ID2D1Brush> owned;
            ID2D1Brush *brush = nullptr;
            if (cache) brush = command_brush(context, command, list.size);
            else brush = (owned = make_d2d_brush(context, command.paint, list.size)).get();
            if (!brush) break;
            brush->SetOpacity(state.opacity);
            apply();
            if (command.op == Command::Fill) context->FillGeometry(command.geometry.get(), brush);
            else context->DrawGeometry(command.geometry.get(), brush, command.line_width, command.stroke_style.get());
            break;
        }
        case Command::DrawImage: {
            com_ptr<ID2D1Bitmap1> owned;
            ID2D1Bitmap1 *bitmap = nullptr;
            if (cache) bitmap = command_bitmap(context, command, true);
            else
            {
                Command scratch;
                scratch.image = command.image;
                scratch.tinted = command.tinted;
                bitmap = command_bitmap(context, scratch, false);
                owned = scratch.bitmap;
            }
            if (!bitmap) break;
            apply();
            context->DrawBitmap(bitmap, command.rect, state.opacity, command.interpolation, nullptr, nullptr);
            break;
        }
        case Command::DrawText:
            apply();
            text_draw(context, *command.text, state.opacity, cache);
            break;
        }
    }
    for (auto it = states.rbegin(); it != states.rend(); ++it) pop_layers(*it);
    context->SetTransform(D2D1::Matrix3x2F::Identity());
}

} // namespace

void text_draw(ID2D1DeviceContext *context, TextDrawing &text, float opacity, bool cache)
{
    std::vector<com_ptr<ID2D1SolidColorBrush>> made, made_behind;
    auto &brushes = cache ? text.brushes : made;
    auto &behind = cache ? text.background_brushes : made_behind;
    if (brushes.size() != text.spans.size() || behind.size() != text.backgrounds.size() ||
        (cache && text.generation != g_device_generation))
    {
        brushes.clear();
        for (auto const &span : text.spans)
        {
            com_ptr<ID2D1SolidColorBrush> brush;
            check_hresult(context->CreateSolidColorBrush(d2d_color(span.color), brush.put()));
            brushes.push_back(brush);
        }
        behind.clear();
        for (auto const &background : text.backgrounds)
        {
            com_ptr<ID2D1SolidColorBrush> brush;
            check_hresult(context->CreateSolidColorBrush(d2d_color(background.color), brush.put()));
            behind.push_back(brush);
        }
        if (cache) text.generation = g_device_generation;
    }
    for (size_t i = 0; i < text.spans.size(); ++i)
    {
        brushes[i]->SetOpacity(opacity);
        text.layout->SetDrawingEffect(brushes[i].get(), text.spans[i].range);
    }
    if (brushes.empty()) return;
    // Clipping truncation cuts the text off at its bounds.
    if (text.clip) context->PushAxisAlignedClip(text.clip_rect, D2D1_ANTIALIAS_MODE_ALIASED);
    // The runs' backgrounds, under all of the text.
    for (size_t i = 0; i < text.backgrounds.size(); ++i)
    {
        auto const &rect = text.backgrounds[i].rect;
        behind[i]->SetOpacity(opacity);
        context->FillRectangle(D2D1::RectF(text.corner.x + rect.left, text.corner.y + rect.top, text.corner.x + rect.right,
                                           text.corner.y + rect.bottom),
                               behind[i].get());
    }
    if (text.lines.empty())
    {
        context->DrawTextLayout(text.origin, text.layout.get(), brushes.front().get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
    }
    else
    {
        // Lines of different heights: each line is drawn from its band of
        // the layout to where the text element puts it, the rest masked off
        // (a geometric mask, which holds under any transform).
        for (size_t i = 0; i < text.lines.size(); ++i)
        {
            const double band_top = static_cast<double>(i) * text.pitch;
            const double offset = text.origin.y + text.lines[i].baseline - (band_top + text.baseline);
            com_ptr<ID2D1RectangleGeometry> band;
            check_hresult(d2d_factory()->CreateRectangleGeometry(
                D2D1::RectF(-1.0e6f, static_cast<float>(band_top + offset), 1.0e6f,
                            static_cast<float>(band_top + text.pitch + offset)),
                band.put()));
            context->PushLayer(D2D1::LayerParameters1(D2D1::InfiniteRect(), band.get(), D2D1_ANTIALIAS_MODE_ALIASED),
                               nullptr);
            context->DrawTextLayout(D2D1::Point2F(text.origin.x, static_cast<float>(offset)), text.layout.get(),
                                   brushes.front().get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
            context->PopLayer();
        }
    }
    if (text.clip) context->PopAxisAlignedClip();
    // The effects point at brushes of this drawing only while it lasts.
    if (!cache)
        for (auto const &span : text.spans) text.layout->SetDrawingEffect(nullptr, span.range);
}

// MARK: Text

static std::wstring user_locale()
{
    wchar_t name[LOCALE_NAME_MAX_LENGTH] = {};
    if (!GetUserDefaultLocaleName(name, LOCALE_NAME_MAX_LENGTH)) return L"en-US";
    return name;
}

/// Where a text element without line spacing puts each of the first `count`
/// lines of the layout: each as high as its own fonts need, the tallest part
/// above the baseline and the tallest below (text_line_box), stacked from
/// the top, the first baseline where XAML puts it. Sets the drawing's
/// lines, and its layout's pitch and baseline, and returns true, unless the
/// layout's own lines (at the text's natural line height) are those already.
static bool place_lines(TextDrawing &drawing, std::vector<DWRITE_LINE_METRICS> const &lines, size_t count)
{
    auto const &runs = drawing.plan.shown.runs;
    if (runs.empty() || count == 0) return false;
    // In one font every line is alike.
    auto same_font = [](TextRunSpec const &a, TextRunSpec const &b) {
        Font const &f = *a.font.get(), &g = *b.font.get();
        return f.family == g.family && f.description.size == g.description.size &&
               f.description.weight == g.description.weight && f.description.italic == g.description.italic;
    };
    bool mixed = false;
    for (size_t r = 1; r < runs.size() && !mixed; ++r) mixed = !same_font(runs[r], runs.front());
    if (!mixed) return false;
    // Each run's place in the layout's text, and its font's line box.
    std::vector<std::pair<UINT32, UINT32>> ranges;
    std::vector<LineBox> boxes;
    UINT32 position = 0;
    double tallest_ascent = 0, tallest_descent = 0;
    for (auto const &run : runs)
    {
        const UINT32 length = static_cast<UINT32>(run.text.size());
        ranges.push_back({position, position + length});
        position += length;
        Font &font = *run.font.get();
        const LineBox box = text_line_box(font, font.description.size * drawing.plan.scale);
        boxes.push_back(box);
        tallest_ascent = std::max(tallest_ascent, box.ascent);
        tallest_descent = std::max(tallest_descent, box.height - box.ascent);
    }
    const UINT32 total = position;
    std::vector<TextDrawing::Line> placed;
    UINT32 start = 0;
    double top = 0;
    bool alike = true;
    for (size_t i = 0; i < count && i < lines.size(); ++i)
    {
        // The runs on the line, its break included; an empty last line has
        // the last character's.
        const UINT32 end = std::max(start + lines[i].length, start + 1);
        const UINT32 from = std::min(start, total > 0 ? total - 1 : 0);
        double ascent = 0, descent = 0;
        for (size_t r = 0; r < runs.size(); ++r)
        {
            if (!(ranges[r].first < end && ranges[r].second > from)) continue;
            ascent = std::max(ascent, boxes[r].ascent);
            descent = std::max(descent, boxes[r].height - boxes[r].ascent);
        }
        const double height = ascent + descent;
        if (std::abs(height - drawing.plan.line_height) > 0.01 ||
            (!placed.empty() && std::abs(ascent - (placed.front().baseline - placed.front().top)) > 0.01))
            alike = false;
        placed.push_back({top, top + ascent, height});
        top += height;
        start += lines[i].length;
    }
    if (alike) return false;
    // The first baseline is XAML's own, the others as far below it as the
    // lines between put them.
    const double shift = drawing.plan.first_baseline - placed.front().baseline;
    for (auto &line : placed) line.baseline += shift;
    drawing.lines = std::move(placed);
    // The layout's lines twice the tallest line apart, each baseline half a
    // line below its band's top line box: no glyph reaches another band.
    const double natural = tallest_ascent + tallest_descent;
    drawing.pitch = 2 * natural;
    drawing.baseline = tallest_ascent + natural / 2;
    return true;
}

/// Where the backgrounds of the drawing's runs go, once its layout is as it
/// is drawn: on each of the first `count` lines a rectangle as wide as the
/// run is there, without the white space a line ends in, which takes no
/// room in the text's width either, and as high as the line where a text
/// element puts it, without the line spacing. DirectWrite says where a
/// run's characters are across; how high a line is and where its top is,
/// is the text element's (place_lines, plan_text), which the layout's own
/// lines are not always. `ellipsis` is the width of the sign a cut line ends
/// in: it has the background of the text it stands for, the first character
/// cut. That is what an app's test requires of a line cut just after a run
/// with a background; for a cut inside one nothing was compared with a Mac.
static void place_backgrounds(TextDrawing &drawing, size_t count, double ellipsis)
{
    auto const &runs = drawing.plan.shown.runs;
    if (std::none_of(runs.begin(), runs.end(), [](TextRunSpec const &run) { return run.background.alpha > 0; })) return;
    auto &layout = drawing.layout;
    UINT32 line_count = 0;
    layout->GetLineMetrics(nullptr, 0, &line_count);
    std::vector<DWRITE_LINE_METRICS> lines(line_count);
    if (line_count) check_hresult(layout->GetLineMetrics(lines.data(), line_count, &line_count));
    const double spacing = std::max(0.0, drawing.plan.shown.options.line_spacing);
    // The run each character is in.
    std::vector<UINT32> ends;
    UINT32 total = 0;
    for (auto const &run : runs) ends.push_back(total += static_cast<UINT32>(run.text.size()));
    auto run_at = [&](UINT32 position) {
        size_t run = 0;
        while (run + 1 < ends.size() && position >= ends[run]) ++run;
        return run;
    };
    auto trimmed = [&](UINT32 position) {
        FLOAT x = 0, y = 0;
        DWRITE_HIT_TEST_METRICS metrics{};
        return SUCCEEDED(layout->HitTestTextPosition(position, FALSE, &x, &y, &metrics)) && metrics.isTrimmed;
    };
    UINT32 start = 0;
    double top = 0;
    for (size_t i = 0; i < count && i < lines.size(); ++i)
    {
        auto const &metrics = lines[i];
        double line_top = top, height = std::max(0.0, metrics.height - spacing);
        if (i < drawing.lines.size())
        {
            line_top = drawing.lines[i].top;
            height = drawing.lines[i].height;
        }
        // What of the line is shown: up to the white space it ends in, or to where it is cut.
        UINT32 end = start + metrics.length - std::min(metrics.length, metrics.trailingWhitespaceLength);
        bool cut = false;
        if (metrics.isTrimmed && end > start && trimmed(end - 1))
        {
            cut = true;
            UINT32 low = start, high = end - 1;
            while (low < high)
            {
                const UINT32 middle = low + (high - low) / 2;
                if (trimmed(middle)) high = middle;
                else low = middle + 1;
            }
            end = low;
        }
        // The rectangles of the line, from its start to its end; two that touch in one colour are one, so that no
        // seam shows between them.
        const size_t first = drawing.backgrounds.size();
        auto add = [&](double left, double right, WSUColor color) {
            if (!(right > left)) return;
            if (drawing.backgrounds.size() > first)
            {
                auto &last = drawing.backgrounds.back();
                if (std::abs(last.rect.right - left) < 0.02 && std::memcmp(&last.color, &color, sizeof color) == 0)
                {
                    last.rect.right = static_cast<float>(right);
                    return;
                }
            }
            drawing.backgrounds.push_back({D2D1::RectF(static_cast<float>(left), static_cast<float>(line_top),
                                                       static_cast<float>(right), static_cast<float>(line_top + height)),
                                           color});
        };
        struct Piece
        {
            double left, right;
            WSUColor color;
        };
        std::vector<Piece> pieces;
        UINT32 run_start = 0;
        for (size_t r = 0; r < runs.size(); ++r)
        {
            const UINT32 run_end = ends[r];
            const UINT32 from = std::max(run_start, start), to = std::min(run_end, end);
            run_start = run_end;
            if (!(runs[r].background.alpha > 0) || from >= to) continue;
            UINT32 hits = 0;
            layout->HitTestTextRange(from, to - from, 0, 0, nullptr, 0, &hits);
            std::vector<DWRITE_HIT_TEST_METRICS> ranges(hits);
            if (hits) check_hresult(layout->HitTestTextRange(from, to - from, 0, 0, ranges.data(), hits, &hits));
            for (auto const &range : ranges) pieces.push_back({range.left, static_cast<double>(range.left) + range.width, runs[r].background});
        }
        if (cut && ellipsis > 0)
        {
            // The sign stands for what is cut from `end` on, and the layout has the first character cut where the
            // sign is: after the last one shown, on the side its text runs to, which for text from right to left
            // is the left.
            const size_t cut_run = run_at(end);
            if (runs[cut_run].background.alpha > 0)
            {
                FLOAT x = 0, y = 0;
                DWRITE_HIT_TEST_METRICS sign{};
                check_hresult(layout->HitTestTextPosition(end, FALSE, &x, &y, &sign));
                pieces.push_back({sign.left, static_cast<double>(sign.left) + ellipsis, runs[cut_run].background});
            }
        }
        std::sort(pieces.begin(), pieces.end(), [](Piece const &a, Piece const &b) { return a.left < b.left; });
        for (auto const &piece : pieces) add(piece.left, piece.right, piece.color);
        start += metrics.length;
        top += metrics.height;
    }
}

/// Lays text out as a text element with the frame `bounds` shows it.
std::shared_ptr<TextDrawing> text_layout(TextSpec const &spec, WSURect bounds)
{
    const TextPlan plan = plan_text(spec, {bounds.width, bounds.height});
    auto const &shown = plan.shown;
    if (shown.empty()) return nullptr;
    auto drawing = std::make_shared<TextDrawing>();
    drawing->plan = plan;
    drawing->corner = D2D1::Point2F(static_cast<float>(bounds.x), static_cast<float>(bounds.y));
    if (spec.options.truncation == WSUTruncationClip)
    {
        drawing->clip = true;
        drawing->clip_rect = D2D1::RectF(static_cast<float>(bounds.x), static_cast<float>(bounds.y),
                                         static_cast<float>(bounds.x + bounds.width),
                                         static_cast<float>(bounds.y + bounds.height));
    }
    std::wstring text;
    for (auto const &run : shown.runs) text += run.text;
    if (text.empty()) return nullptr;

    static const std::wstring locale = user_locale();
    auto factory = dwrite_factory();
    auto weight = [](Font const &font) { return static_cast<DWRITE_FONT_WEIGHT>(std::clamp(font.description.weight, 1, 999)); };
    auto style = [](Font const &font) { return font.description.italic ? DWRITE_FONT_STYLE_ITALIC : DWRITE_FONT_STYLE_NORMAL; };
    Font const &first = *shown.runs.front().font.get();
    com_ptr<IDWriteTextFormat> format;
    check_hresult(factory->CreateTextFormat(first.family.c_str(), nullptr, weight(first), style(first),
                                            DWRITE_FONT_STRETCH_NORMAL,
                                            static_cast<float>(first.description.size * plan.scale), locale.c_str(),
                                            format.put()));
    switch (shown.options.alignment)
    {
    case WSUTextAlignmentCenter: format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER); break;
    case WSUTextAlignmentTrailing: format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_TRAILING); break;
    default: format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING); break;
    }
    // XAML's Wrap breaks a word that does not fit a line by itself.
    format->SetWordWrapping(plan.single_line ? DWRITE_WORD_WRAPPING_NO_WRAP : DWRITE_WORD_WRAPPING_EMERGENCY_BREAK);
    const float max_width = static_cast<float>(plan.width);
    check_hresult(factory->CreateTextLayout(text.c_str(), static_cast<UINT32>(text.size()), format.get(), max_width,
                                            std::numeric_limits<float>::max(), drawing->layout.put()));
    auto &layout = drawing->layout;
    auto layout1 = layout.try_as<IDWriteTextLayout1>();
    UINT32 position = 0;
    const UINT32 total = static_cast<UINT32>(text.size());
    for (auto const &run : shown.runs)
    {
        const DWRITE_TEXT_RANGE range{position, static_cast<UINT32>(run.text.size())};
        position += range.length;
        if (range.length == 0) continue;
        Font const &font = *run.font.get();
        const double size = font.description.size * plan.scale;
        layout->SetFontFamilyName(font.family.c_str(), range);
        layout->SetFontSize(static_cast<float>(size), range);
        layout->SetFontWeight(weight(font), range);
        layout->SetFontStyle(style(font), range);
        if (run.underline) layout->SetUnderline(TRUE, range);
        if (run.strikethrough) layout->SetStrikethrough(TRUE, range);
        // XAML spaces characters in whole thousandths of an em, and puts no
        // space after the text's last character.
        const double spacing = std::lround(run.tracking / size * 1000.0) / 1000.0 * size;
        DWRITE_TEXT_RANGE spaced = range;
        if (spaced.startPosition + spaced.length == total) --spaced.length;
        if (spacing != 0 && layout1 && spaced.length > 0)
            layout1->SetCharacterSpacing(0, static_cast<float>(spacing), 0, spaced);
        if (font.description.monospaced_digits)
        {
            com_ptr<IDWriteTypography> typography;
            check_hresult(factory->CreateTypography(typography.put()));
            typography->AddFontFeature({DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES, 1});
            layout->SetTypography(typography.get(), range);
        }
        drawing->spans.push_back({range, run.color});
    }
    if (plan.line_height > 0)
    {
        // Lines as the text element stacks them: XAML's line height (which
        // is less than DirectWrite's default for the same font) plus the
        // spacing apart, the first baseline where XAML puts it. A line in
        // smaller fonts than the tallest is as tall as the tallest here.
        layout->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM,
                               static_cast<float>(plan.line_height + shown.options.line_spacing),
                               static_cast<float>(plan.first_baseline));
    }
    double ellipsis_width = 0;
    if (plan.trim)
    {
        com_ptr<IDWriteInlineObject> ellipsis;
        check_hresult(factory->CreateEllipsisTrimmingSign(format.get(), ellipsis.put()));
        DWRITE_TRIMMING trimming{DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
        layout->SetTrimming(&trimming, ellipsis.get());
        DWRITE_INLINE_OBJECT_METRICS sign{};
        if (SUCCEEDED(ellipsis->GetMetrics(&sign))) ellipsis_width = sign.width;
    }
    UINT32 line_count = 0;
    layout->GetLineMetrics(nullptr, 0, &line_count);
    std::vector<DWRITE_LINE_METRICS> lines(line_count);
    if (line_count) check_hresult(layout->GetLineMetrics(lines.data(), line_count, &line_count));
    const bool cut = plan.max_lines > 0 && line_count > static_cast<UINT32>(plan.max_lines);
    const size_t shown_lines = cut ? static_cast<size_t>(plan.max_lines) : lines.size();
    if (!(shown.options.line_spacing > 0) && shown_lines > 1 && place_lines(*drawing, lines, shown_lines))
    {
        // Lines of different heights, each drawn from a band of its own.
        layout->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, static_cast<float>(drawing->pitch),
                               static_cast<float>(drawing->baseline));
        if (cut) layout->SetMaxHeight(static_cast<float>(shown_lines * drawing->pitch + 0.01));
        drawing->origin = D2D1::Point2F(static_cast<float>(bounds.x), static_cast<float>(bounds.y));
        place_backgrounds(*drawing, shown_lines, ellipsis_width);
        return drawing;
    }
    if (cut)
    {
        // The lines past the limit go, and the last line shown is trimmed.
        double height = 0;
        for (int32_t i = 0; i < plan.max_lines; ++i) height += lines[static_cast<size_t>(i)].height;
        layout->SetMaxHeight(static_cast<float>(height + 0.01));
    }
    // The first baseline goes where the text element draws it.
    const double baseline = line_count ? lines.front().baseline : 0;
    drawing->origin = D2D1::Point2F(static_cast<float>(bounds.x),
                                    static_cast<float>(bounds.y + plan.first_baseline - baseline));
    place_backgrounds(*drawing, shown_lines, ellipsis_width);
    return drawing;
}

namespace {

// MARK: Canvas state

double device_scale(Element const *element, muxc::Image const &view)
{
    // As wsu_element_render chooses its scale.
    double scale = GetDpiForSystem() / 96.0;
    if (auto window = element_window(element)) scale = window_scale(window);
    if (view)
    {
        if (auto root = view.XamlRoot()) scale = root.RasterizationScale();
    }
    return scale > 0 ? scale : 1;
}

int32_t pixels_for(double points, double scale)
{
    return std::max(0, static_cast<int32_t>(std::ceil(points * scale - 1e-6)));
}

} // namespace

struct CanvasState
{
    explicit CanvasState(Element *element) : element(element) {}
    ~CanvasState();

    Element *element;
    /// The list shown, and the one being recorded between begin and end.
    std::shared_ptr<CommandList> shown;
    std::shared_ptr<CommandList> recording;
    /// Saves minus restores in the list being recorded.
    int32_t depth = 0;

    muxc::Image view{nullptr};
    muxm::Imaging::SurfaceImageSource surface{nullptr};
    com_ptr<ISurfaceImageSourceNativeWithD2D> native;
    int32_t surface_width = 0, surface_height = 0;
    uint64_t surface_generation = 0;
    double painted_scale = 0;
    mux::FrameworkElement::Loaded_revoker loaded;
    mux::FrameworkElement::Unloaded_revoker unloaded;
    mux::XamlRoot::Changed_revoker root_changed;

    void paint();
    void paint_guarded() noexcept;
    void watch_scale();
};

namespace {

/// Live canvases, for painting again after the device or the surfaces'
/// contents are lost. UI thread only.
std::vector<CanvasState *> g_canvases;
bool g_repaint_posted = false;

void repaint_all()
{
    g_repaint_posted = false;
    for (auto canvas : std::vector<CanvasState *>(g_canvases)) canvas->paint_guarded();
}

void device_lost()
{
    delete g_device;
    g_device = nullptr;
    if (g_repaint_posted) return;
    g_repaint_posted = true;
    post_to_ui(repaint_all);
}

void watch_surfaces_lost()
{
    static bool watching = false;
    if (watching) return;
    watching = true;
    // XAML loses SurfaceImageSource contents with the device, and after the
    // display is turned off and on: paint every canvas again.
    muxm::CompositionTarget::SurfaceContentsLost(wf::EventHandler<wf::IInspectable>(
        [](wf::IInspectable const &, wf::IInspectable const &) {
            if (g_repaint_posted) return;
            g_repaint_posted = true;
            post_to_ui(repaint_all);
        }));
}

} // namespace

CanvasState::~CanvasState()
{
    g_canvases.erase(std::remove(g_canvases.begin(), g_canvases.end(), this), g_canvases.end());
}

void CanvasState::paint_guarded() noexcept
{
    try
    {
        paint();
    }
    catch (...)
    {
        report_exception("canvas painting");
    }
}

void CanvasState::watch_scale()
{
    root_changed.revoke();
    auto root = view.XamlRoot();
    if (!root) return;
    root_changed = root.Changed(auto_revoke, [this](mux::XamlRoot const &, mux::XamlRootChangedEventArgs const &) {
        if (device_scale(element, view) != painted_scale) paint_guarded();
    });
}

void CanvasState::paint()
{
    const double scale = device_scale(element, view);
    const WSUSize size = shown ? shown->size : WSUSize{};
    const int32_t width = pixels_for(size.width, scale), height = pixels_for(size.height, scale);
    painted_scale = scale;
    if (width <= 0 || height <= 0)
    {
        view.Source(nullptr);
        surface = nullptr;
        native = nullptr;
        surface_width = surface_height = 0;
        return;
    }
    Device &d = device();
    UINT32 limit = d.context->GetMaximumBitmapSize();
    if (static_cast<UINT32>(width) > limit || static_cast<UINT32>(height) > limit)
        throw hresult_error(E_INVALIDARG, L"the canvas is larger than the graphics device can draw");
    if (!surface || width != surface_width || height != surface_height)
    {
        surface = muxm::Imaging::SurfaceImageSource(width, height, false);
        native = surface.as<ISurfaceImageSourceNativeWithD2D>();
        surface_width = width;
        surface_height = height;
        surface_generation = 0;
        view.Source(surface);
    }
    // Shown one pixel to one pixel: the image is the surface's pixel size.
    view.Width(width / scale);
    view.Height(height / scale);
    if (surface_generation != g_device_generation)
    {
        check_hresult(native->SetDevice(d.d2d.get()));
        surface_generation = g_device_generation;
    }
    com_ptr<ID2D1DeviceContext> context;
    POINT offset{};
    const RECT whole{0, 0, width, height};
    HRESULT hr = native->BeginDraw(whole, __uuidof(ID2D1DeviceContext), context.put_void(), &offset);
    if (is_device_lost(hr)) return device_lost();
    check_hresult(hr);
    context->SetDpi(96, 96);
    context->SetTransform(D2D1::Matrix3x2F::Identity());
    // The surface is a region of a shared atlas: nothing may draw outside it.
    const auto region = D2D1::RectF(static_cast<float>(offset.x), static_cast<float>(offset.y),
                                    static_cast<float>(offset.x + width), static_cast<float>(offset.y + height));
    context->PushAxisAlignedClip(region, D2D1_ANTIALIAS_MODE_ALIASED);
    context->Clear(D2D1::ColorF(0, 0, 0, 0));
    try
    {
        replay(context.get(), *shown,
               D2D1::Matrix3x2F::Scale(static_cast<float>(scale), static_cast<float>(scale)) *
                   D2D1::Matrix3x2F::Translation(static_cast<float>(offset.x), static_cast<float>(offset.y)),
               true);
    }
    catch (...)
    {
        context->PopAxisAlignedClip();
        native->EndDraw();
        throw;
    }
    context->PopAxisAlignedClip();
    context = nullptr;
    hr = native->EndDraw();
    if (is_device_lost(hr)) return device_lost();
    check_hresult(hr);
}

void canvas_draw_coverage(Element *element, ID2D1RenderTarget *target)
{
    if (!element->canvas || !element->canvas->shown) return;
    // Another device's target: nothing made for the bridge's device is used.
    com_ptr<ID2D1DeviceContext> context;
    if (FAILED(target->QueryInterface(IID_PPV_ARGS(context.put())))) return;
    D2D1_MATRIX_3X2_F base{};
    context->GetTransform(&base);
    replay(context.get(), *element->canvas->shown, base, false);
    context->SetTransform(base);
}

bool canvas_draws_at(Element *element, WSUPoint point)
{
    if (!element->canvas || !element->canvas->shown) return false;
    auto const &list = *element->canvas->shown;
    // Nothing outside the canvas size is drawn (note 102).
    if (!(point.x >= 0 && point.y >= 0 && point.x < list.size.width && point.y < list.size.height)) return false;
    const D2D1_POINT_2F p{static_cast<float>(point.x), static_cast<float>(point.y)};
    // The drawing state as `replay` keeps it, with the clips in force and the
    // transforms they were set in.
    struct State
    {
        D2D1::Matrix3x2F transform;
        float opacity;
        size_t clips;
    };
    std::vector<State> states{{D2D1::Matrix3x2F::Identity(), 1.0f, 0}};
    std::vector<std::pair<ID2D1Geometry *, D2D1::Matrix3x2F>> clips;
    auto in_clips = [&] {
        for (auto const &[geometry, transform] : clips)
        {
            BOOL inside = FALSE;
            geometry->FillContainsPoint(p, transform, &inside);
            if (!inside) return false;
        }
        return true;
    };
    // The point in the coordinates of the drawing, inside `rect`.
    auto in_rect = [&](D2D1::Matrix3x2F transform, D2D1_RECT_F const &rect, D2D1_POINT_2F *local) {
        if (!transform.Invert()) return false;
        *local = transform.TransformPoint(p);
        return local->x >= rect.left && local->y >= rect.top && local->x < rect.right && local->y < rect.bottom;
    };
    for (auto const &command : list.commands)
    {
        auto &state = states.back();
        BOOL inside = FALSE;
        D2D1_POINT_2F local{};
        switch (command.op)
        {
        case Command::Save: states.push_back({state.transform, state.opacity, clips.size()}); break;
        case Command::Restore:
            if (states.size() > 1)
            {
                clips.resize(states.back().clips);
                states.pop_back();
            }
            break;
        case Command::Concat: state.transform = matrix(command.matrix) * state.transform; break;
        case Command::Opacity: state.opacity = command.opacity; break;
        case Command::Clip: clips.emplace_back(command.geometry.get(), state.transform); break;
        case Command::Fill:
            if (!(state.opacity > 0) || !paint_can_draw(command.paint)) break;
            command.geometry->FillContainsPoint(p, state.transform, &inside);
            if (inside && in_clips()) return true;
            break;
        case Command::Stroke:
            if (!(state.opacity > 0) || !paint_can_draw(command.paint)) break;
            command.geometry->StrokeContainsPoint(p, command.line_width, command.stroke_style.get(), state.transform, &inside);
            if (inside && in_clips()) return true;
            break;
        case Command::DrawImage: {
            if (!(state.opacity > 0) || !command.image) break;
            if (!in_rect(state.transform, command.rect, &local)) break;
            const WSURect rect{command.rect.left, command.rect.top, command.rect.right - command.rect.left,
                               command.rect.bottom - command.rect.top};
            if (image_has_alpha_at(*command.image.get(), rect, {local.x, local.y}) && in_clips()) return true;
            break;
        }
        case Command::DrawText:
            if (!(state.opacity > 0)) break;
            if (in_rect(state.transform, command.rect, &local) && in_clips()) return true;
            break;
        }
    }
    return false;
}

void canvas_replay_into(ID2D1DeviceContext *context, Element *element)
{
    if (!element->canvas || !element->canvas->shown) return;
    auto &list = *element->canvas->shown;
    D2D1_MATRIX_3X2_F base{};
    context->GetTransform(&base);
    // Nothing outside the canvas size is drawn (note 102).
    context->PushAxisAlignedClip(D2D1::RectF(0, 0, static_cast<float>(list.size.width), static_cast<float>(list.size.height)),
                                 D2D1_ANTIALIAS_MODE_ALIASED);
    replay(context, list, base, false);
    context->SetTransform(base);
    context->PopAxisAlignedClip();
}

Image *draw_image(int32_t width, int32_t height, double scale, std::function<void(ID2D1DeviceContext *)> const &draw)
{
    for (int attempt = 0;; ++attempt)
    {
        Device &d = device();
        // A context of its own: the canvases' snapshot context may be in use
        // by a caller up the stack.
        com_ptr<ID2D1DeviceContext> context;
        check_hresult(d.d2d->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, context.put()));
        const UINT32 limit = context->GetMaximumBitmapSize();
        if (static_cast<UINT32>(width) > limit || static_cast<UINT32>(height) > limit)
            throw hresult_error(E_INVALIDARG, L"the image is larger than the graphics device can draw");
        const auto format = D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED);
        com_ptr<ID2D1Bitmap1> target, readable;
        check_hresult(context->CreateBitmap(D2D1::SizeU(width, height), nullptr, 0,
                                            D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET, format), target.put()));
        check_hresult(context->CreateBitmap(
            D2D1::SizeU(width, height), nullptr, 0,
            D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_CPU_READ | D2D1_BITMAP_OPTIONS_CANNOT_DRAW, format), readable.put()));
        context->SetTarget(target.get());
        context->SetDpi(96, 96);
        context->BeginDraw();
        context->Clear(D2D1::ColorF(0, 0, 0, 0));
        context->SetTransform(D2D1::Matrix3x2F::Identity());
        try
        {
            draw(context.get());
        }
        catch (...)
        {
            context->EndDraw();
            context->SetTarget(nullptr);
            throw;
        }
        HRESULT hr = context->EndDraw();
        context->SetTarget(nullptr);
        if (is_device_lost(hr) && attempt == 0)
        {
            device_lost();
            continue;
        }
        check_hresult(hr);
        check_hresult(readable->CopyFromBitmap(nullptr, target.get(), nullptr));
        D2D1_MAPPED_RECT mapped{};
        check_hresult(readable->Map(D2D1_MAP_OPTIONS_READ, &mapped));
        std::unique_ptr<Image> image(new Image());
        image->width = width;
        image->height = height;
        image->scale = scale;
        image->pixels.resize(static_cast<size_t>(width) * height * 4);
        for (int32_t y = 0; y < height; ++y)
            std::memcpy(image->pixels.data() + static_cast<size_t>(y) * width * 4,
                        mapped.bits + static_cast<size_t>(y) * mapped.pitch, static_cast<size_t>(width) * 4);
        readable->Unmap();
        return image.release();
    }
}

void canvas_element_create(Element *element)
{
    auto state = std::make_shared<CanvasState>(element);
    muxc::Image view;
    view.Stretch(muxm::Stretch::Fill);
    view.IsHitTestVisible(false);
    view.UseLayoutRounding(false);
    state->view = view;
    CanvasState *self = state.get();
    // Entering a window may change the scale the canvas is shown at.
    state->loaded = view.Loaded(auto_revoke, [self](wf::IInspectable const &, mux::RoutedEventArgs const &) {
        self->watch_scale();
        if (device_scale(self->element, self->view) != self->painted_scale) self->paint_guarded();
    });
    state->unloaded = view.Unloaded(auto_revoke, [self](wf::IInspectable const &, mux::RoutedEventArgs const &) {
        self->root_changed.revoke();
    });
    element->content = view;
    element->canvas = state;
    g_canvases.push_back(self);
    watch_surfaces_lost();
}

} // namespace wsu

using namespace wsu;

// MARK: Recording

namespace {

CanvasState *checked_canvas(WSUElement handle, const char *function)
{
    auto element = from_handle<Element>(handle, function);
    if (!element) return nullptr;
    if (element->kind != WSUElementCanvas || !element->canvas)
    {
        set_error(E_INVALIDARG, "%s: the element is not a canvas element", function);
        return nullptr;
    }
    return element->canvas.get();
}

/// The canvas's list being recorded, or nullptr with an error.
CommandList *recording(WSUElement handle, const char *function, CanvasState **state_out = nullptr)
{
    auto state = checked_canvas(handle, function);
    if (!state) return nullptr;
    if (!state->recording)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "%s: no command list is being recorded; call wsu_canvas_begin first", function);
        return nullptr;
    }
    if (state_out) *state_out = state;
    return state->recording.get();
}

Path *checked_path(WSUPath handle, const char *function)
{
    return from_handle<Path>(handle, function);
}

bool finite(WSURect r)
{
    return std::isfinite(r.x) && std::isfinite(r.y) && std::isfinite(r.width) && std::isfinite(r.height);
}

void add(CommandList *list, Command &&command)
{
    list->commands.push_back(std::move(command));
}

/// A command's paint: a material resolved in the theme of the canvas's
/// window (note 149), remembered so that it follows that theme (V10).
void set_command_paint(Command &command, const WSUPaint *paint, Element *element)
{
    const PaintSpec spec = make_paint_spec(paint);
    command.material = spec.kind == WSUPaintMaterial ? spec.material_thickness : -1;
    command.paint = paint_for(spec, element);
}

/// Whether the list has a command whose paint is a material.
bool has_material(CommandList const *list)
{
    return list && std::any_of(list->commands.begin(), list->commands.end(),
                               [](Command const &command) { return command.material >= 0; });
}

/// Notes whether the canvas shows a material, and in which theme.
void note_material(Element *element)
{
    const bool shows = has_material(element->canvas ? element->canvas->shown.get() : nullptr);
    element_note_material(element, shows, shows && element_is_dark(element));
}

} // namespace

void wsu::canvas_materials_changed(Element *element)
{
    auto state = element->canvas;
    if (!state) return;
    for (auto const &list : {state->shown, state->recording})
    {
        if (!list) continue;
        for (auto &command : list->commands)
        {
            if (command.material < 0) continue;
            command.paint.color = material_color_for(command.material, element);
            command.brush = nullptr;
        }
    }
    note_material(element);
    if (has_material(state->shown.get())) state->paint();
}

extern "C" WSU_API void wsu_canvas_begin(WSUElement handle, WSUSize size)
{
    WSU_UI_THREAD();
    auto state = checked_canvas(handle, __func__);
    if (!state) return;
    if (!std::isfinite(size.width) || !std::isfinite(size.height))
    {
        set_error(E_INVALIDARG, "wsu_canvas_begin: the size is not finite");
        return;
    }
    guarded_void(__func__, [&] {
        // The list shown stays until the new one ends.
        state->recording = std::make_shared<CommandList>();
        state->recording->size = {std::max(0.0, size.width), std::max(0.0, size.height)};
        state->depth = 0;
    });
}

extern "C" WSU_API void wsu_canvas_end(WSUElement handle)
{
    WSU_UI_THREAD();
    CanvasState *state = nullptr;
    if (!recording(handle, __func__, &state)) return;
    guarded_void(__func__, [&] {
        state->shown = std::move(state->recording);
        state->recording = nullptr;
        state->depth = 0;
        note_material(state->element);
        state->paint();
        // A shadow follows what the canvas draws.
        if (state->element->has_shadow) element_update_shadow(state->element);
    });
}

extern "C" WSU_API void wsu_canvas_save(WSUElement handle)
{
    WSU_UI_THREAD();
    CanvasState *state = nullptr;
    auto list = recording(handle, __func__, &state);
    if (!list) return;
    guarded_void(__func__, [&] {
        add(list, Command{Command::Save});
        ++state->depth;
    });
}

extern "C" WSU_API void wsu_canvas_restore(WSUElement handle)
{
    WSU_UI_THREAD();
    CanvasState *state = nullptr;
    auto list = recording(handle, __func__, &state);
    if (!list) return;
    if (state->depth <= 0)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_canvas_restore: there is no saved state to restore");
        return;
    }
    guarded_void(__func__, [&] {
        add(list, Command{Command::Restore});
        --state->depth;
    });
}

extern "C" WSU_API void wsu_canvas_concat_transform(WSUElement handle, WSUTransform transform)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    if (!std::isfinite(transform.a) || !std::isfinite(transform.b) || !std::isfinite(transform.c) ||
        !std::isfinite(transform.d) || !std::isfinite(transform.tx) || !std::isfinite(transform.ty))
    {
        set_error(E_INVALIDARG, "wsu_canvas_concat_transform: the transform is not finite");
        return;
    }
    guarded_void(__func__, [&] {
        Command command{Command::Concat};
        command.matrix = d2d_matrix(transform);
        add(list, std::move(command));
    });
}

extern "C" WSU_API void wsu_canvas_clip(WSUElement handle, WSUPath path_handle, bool even_odd)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    auto path = checked_path(path_handle, __func__);
    if (!path) return;
    guarded_void(__func__, [&] {
        Command command{Command::Clip};
        command.geometry = make_d2d_geometry(*path, even_odd);
        add(list, std::move(command));
    });
}

extern "C" WSU_API void wsu_canvas_set_opacity(WSUElement handle, double opacity)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    guarded_void(__func__, [&] {
        Command command{Command::Opacity};
        command.opacity = static_cast<float>(std::clamp(std::isfinite(opacity) ? opacity : 1.0, 0.0, 1.0));
        add(list, std::move(command));
    });
}

extern "C" WSU_API void wsu_canvas_fill(WSUElement handle, WSUPath path_handle, const WSUPaint *paint, bool even_odd)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    auto path = checked_path(path_handle, __func__);
    if (!path) return;
    guarded_void(__func__, [&] {
        Command command{Command::Fill};
        set_command_paint(command, paint, from_handle<Element>(handle, __func__));
        if (command.paint.kind == WSUPaintNone) return;
        command.geometry = make_d2d_geometry(*path, even_odd);
        add(list, std::move(command));
    });
}

extern "C" WSU_API void wsu_canvas_stroke(WSUElement handle, WSUPath path_handle, const WSUPaint *paint,
                                         const WSUStrokeStyle *style_in)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    auto path = checked_path(path_handle, __func__);
    if (!path) return;
    guarded_void(__func__, [&] {
        // A shape element's rules: no style is a solid line 1 point wide.
        const WSUStrokeStyle style = style_in ? *style_in : WSUStrokeStyle{1, WSULineCapButt, WSULineJoinMiter, 10, nullptr, 0, 0};
        Command command{Command::Stroke};
        set_command_paint(command, paint, from_handle<Element>(handle, __func__));
        const double width = std::isfinite(style.line_width) ? std::max(0.0, style.line_width) : 0;
        if (command.paint.kind == WSUPaintNone || width <= 0) return;
        command.line_width = static_cast<float>(width);
        std::vector<double> dashes;
        if (style.dashes && style.dash_count > 0) dashes.assign(style.dashes, style.dashes + style.dash_count);
        command.stroke_style = make_d2d_stroke_style(style, dashes);
        command.geometry = make_d2d_geometry(*path, false);
        add(list, std::move(command));
    });
}

extern "C" WSU_API void wsu_canvas_draw_image(WSUElement handle, WSUImage image_handle, WSURect destination,
                                             WSUImageInterpolation interpolation, WSUColor tint)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    auto image = from_handle<Image>(image_handle, __func__);
    if (!image) return;
    if (!finite(destination))
    {
        set_error(E_INVALIDARG, "wsu_canvas_draw_image: the destination is not finite");
        return;
    }
    guarded_void(__func__, [&] {
        Command command{Command::DrawImage};
        command.image = Ref<Image>(image);
        command.rect = D2D1::RectF(static_cast<float>(destination.x), static_cast<float>(destination.y),
                                   static_cast<float>(destination.x + destination.width),
                                   static_cast<float>(destination.y + destination.height));
        switch (interpolation)
        {
        case WSUImageInterpolationNone: command.interpolation = D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR; break;
        case WSUImageInterpolationHigh: command.interpolation = D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC; break;
        default: command.interpolation = D2D1_INTERPOLATION_MODE_LINEAR; break;
        }
        // As an image element: a tint fills a template's coverage; other
        // images are drawn as they are. Whether the image is a template is
        // read now, as the shim's drawing reads it.
        if (tint.alpha > 0 && image->is_template)
        {
            const auto t = to_color(tint);
            auto pixels = std::make_shared<std::vector<uint8_t>>(image->pixels.size());
            for (size_t i = 0; i + 3 < image->pixels.size(); i += 4)
            {
                const unsigned a = image->pixels[i + 3] * t.A / 255;
                (*pixels)[i + 0] = static_cast<uint8_t>(t.B * a / 255);
                (*pixels)[i + 1] = static_cast<uint8_t>(t.G * a / 255);
                (*pixels)[i + 2] = static_cast<uint8_t>(t.R * a / 255);
                (*pixels)[i + 3] = static_cast<uint8_t>(a);
            }
            command.tinted = std::move(pixels);
        }
        add(list, std::move(command));
    });
}

extern "C" WSU_API void wsu_canvas_draw_text(WSUElement handle, const char *text, const WSUTextRun *runs, int32_t run_count,
                                            const WSUTextLayoutOptions *options, WSURect bounds)
{
    WSU_UI_THREAD();
    auto list = recording(handle, __func__);
    if (!list) return;
    if (!finite(bounds))
    {
        set_error(E_INVALIDARG, "wsu_canvas_draw_text: the bounds are not finite");
        return;
    }
    guarded_void(__func__, [&] {
        auto spec = make_text_spec(text, runs, run_count, options);
        if (spec.empty()) return;
        // Text with no runs is in its window's text colour (note 149).
        if ((!runs || run_count <= 0) && spec.runs.size() == 1)
            spec.runs[0].color = element_is_dark(from_handle<Element>(handle, __func__)) ? WSUColor{1, 1, 1, 1}
                                                                                       : WSUColor{0, 0, 0, 1};
        auto drawing = text_layout(spec, bounds);
        if (!drawing) return;
        Command command{Command::DrawText};
        command.text = std::move(drawing);
        // Where the text is, for what the canvas covers (canvas_draws_at).
        command.rect = D2D1::RectF(static_cast<float>(bounds.x), static_cast<float>(bounds.y),
                                   static_cast<float>(bounds.x + bounds.width), static_cast<float>(bounds.y + bounds.height));
        add(list, std::move(command));
    });
}

// MARK: Snapshots

extern "C" WSU_API WSUImage wsu_canvas_snapshot(WSUElement handle, double scale)
{
    WSU_UI_THREAD();
    auto state = checked_canvas(handle, __func__);
    if (!state) return nullptr;
    if (!(scale > 0) || !std::isfinite(scale))
    {
        set_error(E_INVALIDARG, "wsu_canvas_snapshot: the scale must be positive");
        return nullptr;
    }
    const WSUSize size = state->shown ? state->shown->size : WSUSize{};
    const int32_t width = pixels_for(size.width, scale), height = pixels_for(size.height, scale);
    if (width <= 0 || height <= 0)
    {
        set_error(E_INVALIDARG, "wsu_canvas_snapshot: the canvas has no area; draw it with a size first");
        return nullptr;
    }
    return guarded(__func__, WSUImage(nullptr), [&]() -> WSUImage {
        for (int attempt = 0;; ++attempt)
        {
            Device &d = device();
            auto context = d.context;
            const UINT32 limit = context->GetMaximumBitmapSize();
            if (static_cast<UINT32>(width) > limit || static_cast<UINT32>(height) > limit)
                throw hresult_error(E_INVALIDARG, L"the snapshot is larger than the graphics device can draw");
            const auto format = D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED);
            com_ptr<ID2D1Bitmap1> target, readable;
            check_hresult(context->CreateBitmap(D2D1::SizeU(width, height), nullptr, 0,
                                                D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET, format), target.put()));
            check_hresult(context->CreateBitmap(
                D2D1::SizeU(width, height), nullptr, 0,
                D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_CPU_READ | D2D1_BITMAP_OPTIONS_CANNOT_DRAW, format),
                readable.put()));
            context->SetTarget(target.get());
            context->SetDpi(96, 96);
            context->BeginDraw();
            context->Clear(D2D1::ColorF(0, 0, 0, 0));
            try
            {
                replay(context.get(), *state->shown,
                       D2D1::Matrix3x2F::Scale(static_cast<float>(scale), static_cast<float>(scale)), true);
            }
            catch (...)
            {
                context->EndDraw();
                context->SetTarget(nullptr);
                throw;
            }
            HRESULT hr = context->EndDraw();
            context->SetTarget(nullptr);
            if (is_device_lost(hr) && attempt == 0)
            {
                device_lost();
                continue;
            }
            check_hresult(hr);
            check_hresult(readable->CopyFromBitmap(nullptr, target.get(), nullptr));
            D2D1_MAPPED_RECT mapped{};
            check_hresult(readable->Map(D2D1_MAP_OPTIONS_READ, &mapped));
            std::unique_ptr<Image> image(new Image());
            image->width = width;
            image->height = height;
            image->scale = scale;
            image->pixels.resize(static_cast<size_t>(width) * height * 4);
            for (int32_t y = 0; y < height; ++y)
                std::memcpy(image->pixels.data() + static_cast<size_t>(y) * width * 4,
                            mapped.bits + static_cast<size_t>(y) * mapped.pitch, static_cast<size_t>(width) * 4);
            readable->Unmap();
            return to_handle<WSUImage>(image.release());
        }
    });
}
