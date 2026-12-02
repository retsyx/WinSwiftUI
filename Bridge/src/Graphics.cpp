// Graphics.cpp: paths, paints, shape elements, shadows and images.
//
// A path is kept as a list of commands. It becomes a XAML PathGeometry for a
// shape element and a Direct2D geometry for a clip, so each consumer gets an
// exact copy of the same outline.
#include "pch.h"
#include "Drawing.h"

using namespace winrt;

namespace wsu {

namespace {

constexpr double pi = 3.14159265358979323846;

void mark_other(Path *path)
{
    path->simple = Path::Simple::Other;
}

void push(Path *path, PathCommand::Op op, WSUPoint a = {}, WSUPoint b = {}, WSUPoint c = {})
{
    path->commands.push_back({op, {a, b, c}});
}

void move_to(Path *path, WSUPoint p)
{
    push(path, PathCommand::Move, p);
    path->current = path->figure_start = p;
    path->has_current = true;
}

void ensure_current(Path *path, WSUPoint p)
{
    // As in Core Graphics, drawing with no current point starts a figure there.
    if (!path->has_current) move_to(path, p);
}

void line_to(Path *path, WSUPoint p)
{
    ensure_current(path, p);
    push(path, PathCommand::Line, p);
    path->current = p;
}

void cubic_to(Path *path, WSUPoint c1, WSUPoint c2, WSUPoint end)
{
    ensure_current(path, c1);
    push(path, PathCommand::Cubic, c1, c2, end);
    path->current = end;
}

void close_figure(Path *path)
{
    if (!path->has_current) return;
    push(path, PathCommand::Close);
    path->current = path->figure_start;
}

/// Appends an arc as cubic Béziers of at most a quarter turn each. Angles
/// increase from +x towards +y.
void append_arc(Path *path, WSUPoint center, double rx, double ry, double start, double sweep, bool connect)
{
    const WSUPoint first{center.x + rx * std::cos(start), center.y + ry * std::sin(start)};
    if (connect && path->has_current) line_to(path, first);
    else move_to(path, first);
    const int segments = std::max(1, static_cast<int>(std::ceil(std::abs(sweep) / (pi / 2) - 1e-9)));
    const double step = sweep / segments;
    const double k = 4.0 / 3.0 * std::tan(step / 4);
    double angle = start;
    for (int i = 0; i < segments; ++i)
    {
        const double a0 = angle, a1 = angle + step;
        const double c0 = std::cos(a0), s0 = std::sin(a0), c1 = std::cos(a1), s1 = std::sin(a1);
        cubic_to(path, {center.x + rx * (c0 - k * s0), center.y + ry * (s0 + k * c0)},
                 {center.x + rx * (c1 + k * s1), center.y + ry * (s1 - k * c1)},
                 {center.x + rx * c1, center.y + ry * s1});
        angle = a1;
    }
}

/// Apple's continuous ("squircle") corner, after the widely used
/// reconstruction of UIBezierPath's rounded rectangle. Each corner spans
/// 1.52866 radii along each edge. `corner` maps unit offsets from the corner
/// (along the two edges) to points.
template <typename Map> void continuous_corner(Path *path, Map corner)
{
    cubic_to(path, corner(1.08849323, 0.0), corner(0.86840689, 0.0), corner(0.66993427, 0.06549600));
    line_to(path, corner(0.63149399, 0.07491100));
    cubic_to(path, corner(0.37282392, 0.16905899), corner(0.16906013, 0.37282401), corner(0.07491100, 0.63149399));
    line_to(path, corner(0.06549600, 0.66993427));
    cubic_to(path, corner(0.0, 0.86840689), corner(0.0, 1.08849323), corner(0.0, 1.52866483));
}

void add_continuous_rounded_rect(Path *path, WSURect r, double rx, double ry)
{
    constexpr double extent = 1.52866483;
    rx = std::min(rx, r.width / 2 / extent);
    ry = std::min(ry, r.height / 2 / extent);
    const double left = r.x, top = r.y, right = r.x + r.width, bottom = r.y + r.height;
    move_to(path, {left + extent * rx, top});
    line_to(path, {right - extent * rx, top});
    continuous_corner(path, [&](double u, double v) { return WSUPoint{right - u * rx, top + v * ry}; });
    line_to(path, {right, bottom - extent * ry});
    continuous_corner(path, [&](double u, double v) { return WSUPoint{right - v * rx, bottom - u * ry}; });
    line_to(path, {left + extent * rx, bottom});
    continuous_corner(path, [&](double u, double v) { return WSUPoint{left + u * rx, bottom - v * ry}; });
    line_to(path, {left, top + extent * ry});
    continuous_corner(path, [&](double u, double v) { return WSUPoint{left + v * rx, top + u * ry}; });
    close_figure(path);
}

Path *checked_path(WSUPath handle, const char *function)
{
    return from_handle<Path>(handle, function);
}

bool finite(WSUPoint p) { return std::isfinite(p.x) && std::isfinite(p.y); }
bool finite(WSURect r) { return std::isfinite(r.x) && std::isfinite(r.y) && std::isfinite(r.width) && std::isfinite(r.height); }

wf::Point xaml_point(WSUPoint p) { return {static_cast<float>(p.x), static_cast<float>(p.y)}; }
D2D1_POINT_2F d2d_point(WSUPoint p) { return {static_cast<float>(p.x), static_cast<float>(p.y)}; }

} // namespace

// MARK: Factories

ID2D1Factory1 *d2d_factory()
{
    static com_ptr<ID2D1Factory1> factory = [] {
        com_ptr<ID2D1Factory1> result;
        D2D1_FACTORY_OPTIONS options{};
        check_hresult(D2D1CreateFactory(D2D1_FACTORY_TYPE_MULTI_THREADED, __uuidof(ID2D1Factory1), &options,
                                        result.put_void()));
        return result;
    }();
    return factory.get();
}

void ensure_com_for_any_thread()
{
    // A thread that never initialised COM joins the process's multithreaded
    // apartment while this cookie is held, so WIC works there too.
    static const bool done = [] {
        CO_MTA_USAGE_COOKIE cookie{};
        return SUCCEEDED(CoIncrementMTAUsage(&cookie));
    }();
    (void)done;
}

IWICImagingFactory *wic_factory()
{
    ensure_com_for_any_thread();
    static com_ptr<IWICImagingFactory> factory = [] {
        com_ptr<IWICImagingFactory> result;
        check_hresult(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(result.put())));
        return result;
    }();
    return factory.get();
}

// MARK: Geometry conversion

com_ptr<ID2D1Geometry> make_d2d_geometry(Path const &path, bool even_odd)
{
    com_ptr<ID2D1PathGeometry> geometry;
    check_hresult(d2d_factory()->CreatePathGeometry(geometry.put()));
    com_ptr<ID2D1GeometrySink> sink;
    check_hresult(geometry->Open(sink.put()));
    sink->SetFillMode(even_odd ? D2D1_FILL_MODE_ALTERNATE : D2D1_FILL_MODE_WINDING);
    bool open = false;
    for (auto const &command : path.commands)
    {
        switch (command.op)
        {
        case PathCommand::Move:
            if (open) sink->EndFigure(D2D1_FIGURE_END_OPEN);
            sink->BeginFigure(d2d_point(command.p[0]), D2D1_FIGURE_BEGIN_FILLED);
            open = true;
            break;
        case PathCommand::Line:
            sink->AddLine(d2d_point(command.p[0]));
            break;
        case PathCommand::Quad:
            sink->AddQuadraticBezier({d2d_point(command.p[0]), d2d_point(command.p[1])});
            break;
        case PathCommand::Cubic:
            sink->AddBezier({d2d_point(command.p[0]), d2d_point(command.p[1]), d2d_point(command.p[2])});
            break;
        case PathCommand::Close:
            if (open) sink->EndFigure(D2D1_FIGURE_END_CLOSED);
            open = false;
            break;
        }
    }
    if (open) sink->EndFigure(D2D1_FIGURE_END_OPEN);
    check_hresult(sink->Close());
    return geometry.as<ID2D1Geometry>();
}

muxm::Geometry make_xaml_geometry(Path const &path, bool even_odd)
{
    muxm::PathGeometry geometry;
    geometry.FillRule(even_odd ? muxm::FillRule::EvenOdd : muxm::FillRule::Nonzero);
    auto figures = geometry.Figures();
    muxm::PathFigure figure{nullptr};
    for (auto const &command : path.commands)
    {
        switch (command.op)
        {
        case PathCommand::Move:
            figure = muxm::PathFigure();
            figure.StartPoint(xaml_point(command.p[0]));
            figure.IsFilled(true);
            figures.Append(figure);
            break;
        case PathCommand::Line: {
            muxm::LineSegment segment;
            segment.Point(xaml_point(command.p[0]));
            figure.Segments().Append(segment);
            break;
        }
        case PathCommand::Quad: {
            muxm::QuadraticBezierSegment segment;
            segment.Point1(xaml_point(command.p[0]));
            segment.Point2(xaml_point(command.p[1]));
            figure.Segments().Append(segment);
            break;
        }
        case PathCommand::Cubic: {
            muxm::BezierSegment segment;
            segment.Point1(xaml_point(command.p[0]));
            segment.Point2(xaml_point(command.p[1]));
            segment.Point3(xaml_point(command.p[2]));
            figure.Segments().Append(segment);
            break;
        }
        case PathCommand::Close:
            if (figure) figure.IsClosed(true);
            break;
        }
    }
    return geometry;
}

WSURect path_bounds(Path const &path)
{
    if (path.commands.empty()) return {};
    D2D1_RECT_F bounds{};
    check_hresult(make_d2d_geometry(path, false)->GetBounds(nullptr, &bounds));
    if (bounds.left > bounds.right) return {};
    return {bounds.left, bounds.top, bounds.right - bounds.left, bounds.bottom - bounds.top};
}

// MARK: Paints

PaintSpec make_paint_spec(const WSUPaint *paint)
{
    PaintSpec spec;
    if (!paint) return spec;
    spec.kind = paint->kind;
    spec.color = paint->color;
    if (paint->stops && paint->stop_count > 0) spec.stops.assign(paint->stops, paint->stops + paint->stop_count);
    std::stable_sort(spec.stops.begin(), spec.stops.end(),
                     [](WSUGradientStop const &a, WSUGradientStop const &b) { return a.location < b.location; });
    spec.start = paint->start;
    spec.end = paint->end;
    spec.start_radius = paint->start_radius;
    spec.end_radius = paint->end_radius;
    spec.start_angle = std::isfinite(paint->start_angle) ? paint->start_angle : 0;
    spec.end_angle = std::isfinite(paint->end_angle) ? paint->end_angle : 0;
    spec.material_thickness = std::clamp(paint->material_thickness, 0, 4);
    return spec;
}

namespace {

WSUColor straight_mix(WSUColor a, WSUColor b, double t)
{
    // Every channel apart, alpha too, as Core Graphics and XAML interpolate
    // gradients: a transparent stop still tints its neighbours (note 108).
    auto channel = [&](float ca, float cb) { return static_cast<float>(ca + (cb - ca) * t); };
    return {channel(a.red, b.red), channel(a.green, b.green), channel(a.blue, b.blue), channel(a.alpha, b.alpha)};
}

WSUColor gradient_color(std::vector<WSUGradientStop> const &stops, double location)
{
    if (stops.empty()) return {};
    if (location <= stops.front().location) return stops.front().color;
    if (location >= stops.back().location) return stops.back().color;
    for (size_t i = 1; i < stops.size(); ++i)
    {
        if (location <= stops[i].location)
        {
            auto const &a = stops[i - 1], &b = stops[i];
            const double span = b.location - a.location;
            return straight_mix(a.color, b.color, span > 0 ? (location - a.location) / span : 1);
        }
    }
    return stops.back().color;
}

muxm::GradientStopCollection gradient_stops(std::vector<WSUGradientStop> const &stops,
                                            std::function<double(double)> remap = nullptr)
{
    muxm::GradientStopCollection collection;
    for (auto const &stop : stops)
    {
        muxm::GradientStop xaml;
        xaml.Color(to_color(stop.color));
        xaml.Offset(remap ? remap(stop.location) : stop.location);
        collection.Append(xaml);
    }
    return collection;
}

muxm::Brush angular_brush(PaintSpec const &paint, WSUSize bounds)
{
    // XAML has no conic gradient; draw one into a bitmap that covers the
    // shape's frame at twice its size.
    int32_t width = 0, height = 0;
    auto pixels = angular_gradient_pixels(paint, bounds, angular_gradient_scale, width, height);
    muxm::Imaging::WriteableBitmap bitmap(width, height);
    std::memcpy(bitmap.PixelBuffer().data(), pixels.data(), pixels.size());
    bitmap.Invalidate();
    muxm::ImageBrush brush;
    brush.ImageSource(bitmap);
    brush.Stretch(muxm::Stretch::Fill);
    return brush;
}

} // namespace

std::vector<uint8_t> angular_gradient_pixels(PaintSpec const &paint, WSUSize bounds, double scale, int32_t &width,
                                             int32_t &height)
{
    width = std::max(1, static_cast<int32_t>(std::ceil(bounds.width * scale)));
    height = std::max(1, static_cast<int32_t>(std::ceil(bounds.height * scale)));
    std::vector<uint8_t> result(static_cast<size_t>(width) * height * 4);
    uint8_t *pixels = result.data();
    // `start` is the centre. The stops run from `start_angle` to `end_angle`,
    // measured as arcs are (from +x towards +y); both zero is one full turn
    // from +x. Beyond the end the last colour holds, as before the start the
    // first does, meeting halfway round the rest of the circle.
    const double cx = paint.start.x * bounds.width * scale, cy = paint.start.y * bounds.height * scale;
    double from = paint.start_angle, span = paint.end_angle - paint.start_angle;
    if (paint.start_angle == 0 && paint.end_angle == 0) span = 2 * pi;
    const double direction = span < 0 ? -1 : 1;
    span = std::min(std::abs(span), 2 * pi);
    for (int32_t y = 0; y < height; ++y)
    {
        for (int32_t x = 0; x < width; ++x)
        {
            double angle = direction * (std::atan2(y + 0.5 - cy, x + 0.5 - cx) - from);
            angle = std::fmod(angle, 2 * pi);
            if (angle < 0) angle += 2 * pi;
            double t = span > 0 ? angle / span : 0;
            if (t > 1) t = angle - span < (2 * pi - span) / 2 ? 1 : 0;
            const WSUColor color = gradient_color(paint.stops, t);
            uint8_t *p = pixels + (static_cast<size_t>(y) * width + x) * 4;
            const double a = std::clamp(static_cast<double>(color.alpha), 0.0, 1.0);
            p[0] = static_cast<uint8_t>(std::lround(std::clamp(static_cast<double>(color.blue), 0.0, 1.0) * a * 255));
            p[1] = static_cast<uint8_t>(std::lround(std::clamp(static_cast<double>(color.green), 0.0, 1.0) * a * 255));
            p[2] = static_cast<uint8_t>(std::lround(std::clamp(static_cast<double>(color.red), 0.0, 1.0) * a * 255));
            p[3] = static_cast<uint8_t>(std::lround(a * 255));
        }
    }
    return result;
}

bool element_is_dark(Element const *element)
{
    // A window's theme is the one it shows: its own, or the application's.
    WSUTheme theme = app().theme;
    if (Window *window = element ? element_window(element) : nullptr) theme = window->theme;
    if (theme == WSUThemeDark) return true;
    if (theme == WSUThemeLight) return false;
    return system_is_dark();
}

WSUColor material_color_for(int32_t thickness, Element const *element)
{
    // Fallback until materials are implemented: a translucent solid in
    // the theme's background colour, thicker materials more opaque.
    static const float alphas[] = {0.45f, 0.6f, 0.72f, 0.82f, 0.9f};
    const bool dark = element_is_dark(element);
    const float alpha = alphas[std::clamp(thickness, 0, 4)];
    return dark ? WSUColor{0.13f, 0.13f, 0.14f, alpha} : WSUColor{0.97f, 0.97f, 0.97f, alpha};
}

WSUColor material_color(int32_t thickness)
{
    return material_color_for(thickness, nullptr);
}

PaintSpec paint_for(PaintSpec const &paint, Element const *element)
{
    if (paint.kind != WSUPaintMaterial) return paint;
    PaintSpec solid;
    solid.kind = WSUPaintColor;
    solid.color = material_color_for(paint.material_thickness, element);
    return solid;
}

// MARK: Materials and themes

namespace {

/// The shape and canvas elements that show a material paint, with whether it
/// was resolved dark. UI thread only.
std::vector<std::pair<Element *, bool>> g_material_elements;

} // namespace

void element_note_material(Element *element, bool shows, bool dark)
{
    auto found = std::find_if(g_material_elements.begin(), g_material_elements.end(),
                              [&](auto const &entry) { return entry.first == element; });
    if (!shows)
    {
        if (found != g_material_elements.end()) g_material_elements.erase(found);
        return;
    }
    if (found != g_material_elements.end()) found->second = dark;
    else g_material_elements.emplace_back(element, dark);
}

void materials_follow_themes()
{
    for (auto [element, dark] : std::vector<std::pair<Element *, bool>>(g_material_elements))
    {
        if (element_is_dark(element) == dark) continue;
        Ref<Element> keep(element);
        guarded_void("following a theme", [&] {
            if (element->kind == WSUElementShape) shape_element_update(element);
            else if (element->canvas) canvas_materials_changed(element);
        });
    }
}

muxm::Brush make_brush(PaintSpec const &paint, WSUSize bounds, WSUPoint origin)
{
    // Unit points of the frame, in the brush's absolute coordinates.
    auto point = [&](WSUPoint unit) {
        return wf::Point{static_cast<float>(unit.x * bounds.width - origin.x),
                         static_cast<float>(unit.y * bounds.height - origin.y)};
    };
    switch (paint.kind)
    {
    case WSUPaintColor:
        return muxm::SolidColorBrush(to_color(paint.color));
    case WSUPaintLinearGradient: {
        muxm::LinearGradientBrush brush;
        brush.MappingMode(muxm::BrushMappingMode::Absolute);
        brush.StartPoint(point(paint.start));
        brush.EndPoint(point(paint.end));
        brush.GradientStops(gradient_stops(paint.stops));
        brush.ColorInterpolationMode(muxm::ColorInterpolationMode::SRgbLinearInterpolation);
        return brush;
    }
    case WSUPaintRadialGradient: {
        // Core Graphics's two circles: end is the outer circle's centre and
        // start the focal point, with the inner radius moving the stops
        // out. Exact for a zero start radius and close otherwise; exact
        // two-circle gradients are not done.
        muxm::RadialGradientBrush brush;
        brush.MappingMode(muxm::BrushMappingMode::Absolute);
        brush.Center(point(paint.end));
        brush.GradientOrigin(point(paint.start));
        const double outer = std::max(paint.end_radius, 1e-3);
        brush.RadiusX(outer);
        brush.RadiusY(outer);
        // XAML gradients start at the centre; an inner radius moves the stops out.
        const double inner = std::clamp(paint.start_radius, 0.0, outer);
        for (auto const &stop : gradient_stops(paint.stops, [&](double t) { return (inner + t * (outer - inner)) / outer; }))
            brush.GradientStops().Append(stop);
        return brush;
    }
    case WSUPaintAngularGradient:
        return angular_brush(paint, bounds);
    case WSUPaintMaterial:
        return muxm::SolidColorBrush(to_color(material_color(paint.material_thickness)));
    default:
        return nullptr;
    }
}

// MARK: Shape elements

void shape_element_update(Element *element)
{
    auto shape = element->content.as<muxs::Path>();
    if (!element->shape_path)
    {
        element_note_material(element, false, false);
        shape.Data(nullptr);
        shape.Fill(nullptr);
        shape.Stroke(nullptr);
        return;
    }
    const WSUSize bounds{std::max(0.0, element->frame.width), std::max(0.0, element->frame.height)};
    auto geometry = make_xaml_geometry(*element->shape_path.get(), element->even_odd);
    shape.Data(geometry);
    auto const &style = element->stroke_style;
    const double width = element->stroke.kind == WSUPaintNone ? 0 : std::max(0.0, style.line_width);
    // Paints are in unit coordinates of the frame, but XAML maps both of a
    // shape's brushes from the bounds of what it draws: its geometry, widened
    // by the stroke when there is one.
    const auto bounds_rect = geometry.Bounds();
    WSURect box{bounds_rect.X, bounds_rect.Y, bounds_rect.Width, bounds_rect.Height};
    if (width > 0)
    {
        D2D1_CAP_STYLE d2d_cap = D2D1_CAP_STYLE_FLAT;
        if (style.cap == WSULineCapRound) d2d_cap = D2D1_CAP_STYLE_ROUND;
        if (style.cap == WSULineCapSquare) d2d_cap = D2D1_CAP_STYLE_SQUARE;
        D2D1_LINE_JOIN d2d_join = D2D1_LINE_JOIN_MITER;
        if (style.join == WSULineJoinRound) d2d_join = D2D1_LINE_JOIN_ROUND;
        if (style.join == WSULineJoinBevel) d2d_join = D2D1_LINE_JOIN_BEVEL;
        com_ptr<ID2D1StrokeStyle> pen;
        check_hresult(d2d_factory()->CreateStrokeStyle(
            D2D1::StrokeStyleProperties(d2d_cap, d2d_cap, d2d_cap, d2d_join,
                                        static_cast<float>(style.miter_limit > 0 ? style.miter_limit : 10.0)),
            nullptr, 0, pen.put()));
        D2D1_RECT_F widened{};
        check_hresult(make_d2d_geometry(*element->shape_path.get(), element->even_odd)
                          ->GetWidenedBounds(static_cast<float>(width), pen.get(), nullptr, &widened));
        if (widened.left <= widened.right && widened.top <= widened.bottom)
            box = {widened.left, widened.top, widened.right - widened.left, widened.bottom - widened.top};
    }
    // A material in its window's theme (note 149), followed when it changes (V10).
    const bool material = element->fill.kind == WSUPaintMaterial || element->stroke.kind == WSUPaintMaterial;
    element_note_material(element, material, material && element_is_dark(element));
    shape.Fill(make_brush(paint_for(element->fill, element), bounds, {box.x, box.y}));
    auto stroke_brush = make_brush(paint_for(element->stroke, element), bounds, {box.x, box.y});
    for (auto brush : {shape.Fill(), stroke_brush})
    {
        // An image brush stretches over the geometry's bounds; scale and
        // move it back over the frame.
        auto image = brush ? brush.try_as<muxm::ImageBrush>() : nullptr;
        if (image && box.width > 0 && box.height > 0)
        {
            muxm::MatrixTransform transform;
            transform.Matrix({bounds.width / box.width, 0, 0, bounds.height / box.height, -box.x, -box.y});
            image.Transform(transform);
        }
    }
    shape.Stroke(stroke_brush);
    shape.StrokeThickness(width);
    muxm::PenLineCap cap = muxm::PenLineCap::Flat;
    if (style.cap == WSULineCapRound) cap = muxm::PenLineCap::Round;
    if (style.cap == WSULineCapSquare) cap = muxm::PenLineCap::Square;
    shape.StrokeStartLineCap(cap);
    shape.StrokeEndLineCap(cap);
    shape.StrokeDashCap(cap);
    muxm::PenLineJoin join = muxm::PenLineJoin::Miter;
    if (style.join == WSULineJoinRound) join = muxm::PenLineJoin::Round;
    if (style.join == WSULineJoinBevel) join = muxm::PenLineJoin::Bevel;
    shape.StrokeLineJoin(join);
    // Core Graphics's limit, which XAML's and Direct2D's ratio equals: a
    // join is cut off where Core Graphics stops drawing its miter (note 155).
    shape.StrokeMiterLimit(style.miter_limit > 0 ? style.miter_limit : 10.0);
    // XAML dashes are in multiples of the stroke width.
    muxm::DoubleCollection dashes;
    if (width > 0)
    {
        for (double dash : element->dashes) dashes.Append(dash / width);
        shape.StrokeDashOffset(style.dash_phase / width);
    }
    shape.StrokeDashArray(dashes);
}

// MARK: Shadows

namespace {

/// Blurs an 8-bit coverage map in place with three box blurs, which
/// approximate a Gaussian of standard deviation `sigma` pixels.
void blur(std::vector<uint8_t> &alpha, int32_t width, int32_t height, double sigma)
{
    if (sigma < 0.5) return;
    // Box widths for three passes (after Kovesi, "Fast almost-Gaussian filtering").
    const double ideal = std::sqrt(12 * sigma * sigma / 3 + 1);
    int lower = static_cast<int>(std::floor(ideal));
    if (lower % 2 == 0) --lower;
    const int upper = lower + 2;
    const int m = static_cast<int>(std::lround((12 * sigma * sigma - 3 * lower * lower - 12 * lower - 9) / (-4.0 * lower - 4)));
    std::vector<uint8_t> scratch(alpha.size());
    auto pass = [&](std::vector<uint8_t> &from, std::vector<uint8_t> &to, int radius, bool horizontal) {
        const int lines = horizontal ? height : width, length = horizontal ? width : height;
        for (int line = 0; line < lines; ++line)
        {
            auto at = [&](int i) -> uint8_t & {
                return horizontal ? from[static_cast<size_t>(line) * width + i] : from[static_cast<size_t>(i) * width + line];
            };
            auto out = [&](int i) -> uint8_t & {
                return horizontal ? to[static_cast<size_t>(line) * width + i] : to[static_cast<size_t>(i) * width + line];
            };
            int sum = 0;
            for (int i = -radius; i <= radius; ++i) sum += (i >= 0 && i < length) ? at(i) : 0;
            for (int i = 0; i < length; ++i)
            {
                out(i) = static_cast<uint8_t>(sum / (2 * radius + 1));
                const int leaving = i - radius, entering = i + radius + 1;
                if (leaving >= 0) sum -= at(leaving);
                if (entering < length) sum += at(entering);
            }
        }
    };
    for (int i = 0; i < 3; ++i)
    {
        const int radius = ((i < m) ? lower : upper) / 2;
        if (radius <= 0) continue;
        pass(alpha, scratch, radius, true);
        pass(scratch, alpha, radius, false);
    }
}

/// Draws what a shape or image element covers, as coverage, at `scale`
/// pixels per point, into a map whose top-left corner is `origin` points.
std::vector<uint8_t> coverage(Element *element, double scale, WSURect area, int32_t width, int32_t height)
{
    com_ptr<IWICBitmap> bitmap;
    check_hresult(wic_factory()->CreateBitmap(width, height, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnDemand, bitmap.put()));
    com_ptr<ID2D1RenderTarget> target;
    auto properties = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                                                   D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
    check_hresult(d2d_factory()->CreateWicBitmapRenderTarget(bitmap.get(), properties, target.put()));
    target->BeginDraw();
    target->Clear(D2D1::ColorF(0, 0, 0, 0));
    target->SetTransform(D2D1::Matrix3x2F::Translation(static_cast<float>(-area.x), static_cast<float>(-area.y)) *
                         D2D1::Matrix3x2F::Scale(static_cast<float>(scale), static_cast<float>(scale)));
    if (element->kind == WSUElementShape && element->shape_path)
    {
        auto geometry = make_d2d_geometry(*element->shape_path.get(), element->even_odd);
        com_ptr<ID2D1SolidColorBrush> brush;
        if (element->fill.kind != WSUPaintNone)
        {
            const float alpha = element->fill.kind == WSUPaintColor ? element->fill.color.alpha : 1.0f;
            check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, alpha), brush.put()));
            target->FillGeometry(geometry.get(), brush.get());
        }
        if (element->stroke.kind != WSUPaintNone && element->stroke_style.line_width > 0)
        {
            brush = nullptr;
            const float alpha = element->stroke.kind == WSUPaintColor ? element->stroke.color.alpha : 1.0f;
            check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, alpha), brush.put()));
            target->DrawGeometry(geometry.get(), brush.get(), static_cast<float>(element->stroke_style.line_width));
        }
    }
    else if (element->kind == WSUElementContainer)
    {
        // A container's shadow takes its clip's shape, or its frame's, as
        // dense as its background.
        const float alpha = element->background.alpha > 0 ? element->background.alpha : 1.0f;
        com_ptr<ID2D1SolidColorBrush> brush;
        check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, alpha), brush.put()));
        if (element->clip && element->clip->simple != Path::Simple::Empty)
            target->FillGeometry(make_d2d_geometry(*element->clip.get(), false).get(), brush.get());
        else if (!element->clip)
            target->FillRectangle(D2D1::RectF(0, 0, static_cast<float>(element->frame.width),
                                              static_cast<float>(element->frame.height)),
                                  brush.get());
    }
    else if (element->kind == WSUElementImage && element->image)
    {
        auto &image = *element->image.get();
        com_ptr<ID2D1Bitmap> source;
        check_hresult(target->CreateBitmap(D2D1::SizeU(image.width, image.height), image.pixels.data(), image.width * 4,
                                           D2D1::BitmapProperties(D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                                                                                    D2D1_ALPHA_MODE_PREMULTIPLIED)),
                                           source.put()));
        target->DrawBitmap(source.get(), D2D1::RectF(0, 0, static_cast<float>(element->frame.width),
                                                     static_cast<float>(element->frame.height)));
    }
    else if (element->kind == WSUElementCanvas)
    {
        canvas_draw_coverage(element, target.get());
    }
    check_hresult(target->EndDraw());
    std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
    check_hresult(bitmap->CopyPixels(nullptr, width * 4, static_cast<UINT>(pixels.size()), pixels.data()));
    std::vector<uint8_t> alpha(static_cast<size_t>(width) * height);
    for (size_t i = 0; i < alpha.size(); ++i) alpha[i] = pixels[i * 4 + 3];
    return alpha;
}

} // namespace

std::vector<uint8_t> element_shadow_pixels(Element *element, double scale, WSUPoint &origin, int32_t &width,
                                           int32_t &height)
{
    auto const &s = element->shadow;
    WSURect area{0, 0, std::max(0.0, element->frame.width), std::max(0.0, element->frame.height)};
    if (element->kind == WSUElementContainer && element->clip && element->clip->simple != Path::Simple::Empty)
        area = path_bounds(*element->clip.get());
    if (element->kind == WSUElementShape && element->shape_path)
    {
        area = path_bounds(*element->shape_path.get());
        const double half = element->stroke.kind != WSUPaintNone ? element->stroke_style.line_width / 2 : 0;
        area = {area.x - half, area.y - half, area.width + 2 * half, area.height + 2 * half};
    }
    // Room for the blur: three standard deviations either side.
    const double sigma = std::max(0.0, s.radius) / 2;
    const double reach = std::ceil(3 * sigma + 1);
    area = {area.x - reach, area.y - reach, area.width + 2 * reach, area.height + 2 * reach};
    width = std::max(1, static_cast<int32_t>(std::ceil(area.width * scale)));
    height = std::max(1, static_cast<int32_t>(std::ceil(area.height * scale)));
    auto alpha = coverage(element, scale, area, width, height);
    blur(alpha, width, height, sigma * scale);
    std::vector<uint8_t> pixels(alpha.size() * 4);
    const auto color = to_color(s.color);
    for (size_t i = 0; i < alpha.size(); ++i)
    {
        const unsigned a = alpha[i] * color.A / 255;
        pixels[i * 4 + 0] = static_cast<uint8_t>(color.B * a / 255);
        pixels[i * 4 + 1] = static_cast<uint8_t>(color.G * a / 255);
        pixels[i * 4 + 2] = static_cast<uint8_t>(color.R * a / 255);
        pixels[i * 4 + 3] = static_cast<uint8_t>(a);
    }
    origin = {area.x + s.offset.x, area.y + s.offset.y};
    return pixels;
}

namespace {

/// A shape's or image's shadow, drawn by the bridge: its exact coverage,
/// blurred and tinted, shown as an image behind the content. (XAML's own
/// alpha masks do not appear in RenderTargetBitmap captures, so a shadow
/// built on them could not be verified.)
void software_shadow(Element *element)
{
    double scale = GetDpiForSystem() / 96.0;
    if (auto window = element_window(element)) scale = window_scale(window);
    WSUPoint origin{};
    int32_t width = 0, height = 0;
    auto pixels = element_shadow_pixels(element, scale, origin, width, height);
    muxm::Imaging::WriteableBitmap bitmap(width, height);
    std::memcpy(bitmap.PixelBuffer().data(), pixels.data(), pixels.size());
    bitmap.Invalidate();
    muxc::Image view;
    view.Source(bitmap);
    view.Stretch(muxm::Stretch::Fill);
    view.Width(width / scale);
    view.Height(height / scale);
    view.IsHitTestVisible(false);
    view.UseLayoutRounding(false);
    muxc::Canvas::SetLeft(view, origin.x);
    muxc::Canvas::SetTop(view, origin.y);
    element->shadow_layer.Children().Clear();
    element->shadow_layer.Children().Append(view);
}

} // namespace

void element_update_shadow(Element *element)
{
    if (!element->has_shadow)
    {
        if (element->shadow_layer)
        {
            shadow_layer_detach(element);
            element->shadow_layer = nullptr;
        }
        return;
    }
    // The shadow lives in the parent, just below the element: behind the
    // element's own background, and outside the element's clip.
    if (!element->shadow_layer)
    {
        element->shadow_layer = muxc::Canvas();
        element->shadow_layer.IsHitTestVisible(false);
        element->shadow_layer.UseLayoutRounding(false);
        shadow_layer_attach(element);
    }
    shadow_layer_sync(element);
    if (element->kind != WSUElementText)
    {
        mux::Hosting::ElementCompositionPreview::SetElementChildVisual(element->shadow_layer, nullptr);
        software_shadow(element);
        return;
    }
    // Text: the shadow follows the glyphs through XAML's alpha mask. It
    // cannot be checked with wsu_element_render: RenderTargetBitmap leaves
    // alpha-masked shadows out.
    element->shadow_layer.Children().Clear();
    auto compositor = mux::Hosting::ElementCompositionPreview::GetElementVisual(element->host).Compositor();
    auto sprite = compositor.CreateSpriteVisual();
    sprite.Size({static_cast<float>(std::max(0.0, element->frame.width)), static_cast<float>(std::max(0.0, element->frame.height))});
    auto shadow = compositor.CreateDropShadow();
    auto const &s = element->shadow;
    shadow.Color(to_color({s.color.red, s.color.green, s.color.blue, 1}));
    shadow.Opacity(std::clamp(s.color.alpha, 0.0f, 1.0f));
    shadow.BlurRadius(static_cast<float>(std::max(0.0, s.radius)));
    shadow.Offset({static_cast<float>(s.offset.x), static_cast<float>(s.offset.y), 0});
    shadow.Mask(element->content.as<muxc::TextBlock>().GetAlphaMask());
    sprite.Shadow(shadow);
    mux::Hosting::ElementCompositionPreview::SetElementChildVisual(element->shadow_layer, sprite);
}

// MARK: Images

namespace {

Image *make_image(int32_t width, int32_t height, double scale)
{
    auto image = new Image();
    image->width = width;
    image->height = height;
    image->scale = scale > 0 && std::isfinite(scale) ? scale : 1;
    image->pixels.resize(static_cast<size_t>(width) * height * 4);
    return image;
}

Image *decode(const uint8_t *bytes, size_t length)
{
    auto factory = wic_factory();
    com_ptr<IWICStream> stream;
    check_hresult(factory->CreateStream(stream.put()));
    check_hresult(stream->InitializeFromMemory(const_cast<uint8_t *>(bytes), static_cast<DWORD>(length)));
    com_ptr<IWICBitmapDecoder> decoder;
    check_hresult(factory->CreateDecoderFromStream(stream.get(), nullptr, WICDecodeMetadataCacheOnDemand, decoder.put()));
    com_ptr<IWICBitmapFrameDecode> frame;
    check_hresult(decoder->GetFrame(0, frame.put()));
    com_ptr<IWICFormatConverter> converter;
    check_hresult(factory->CreateFormatConverter(converter.put()));
    check_hresult(converter->Initialize(frame.get(), GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone, nullptr, 0,
                                        WICBitmapPaletteTypeMedianCut));
    UINT width = 0, height = 0;
    check_hresult(converter->GetSize(&width, &height));
    std::unique_ptr<Image> image(make_image(static_cast<int32_t>(width), static_cast<int32_t>(height), 1));
    check_hresult(converter->CopyPixels(nullptr, width * 4, static_cast<UINT>(image->pixels.size()), image->pixels.data()));
    return image.release();
}

struct SymbolName { const char *name; uint32_t code; };

// Segoe Fluent Icons names, from Microsoft's published glyph list.
constexpr SymbolName symbol_names[] = {
    {"GlobalNavigationButton", 0xE700}, {"Wifi", 0xE701}, {"Bluetooth", 0xE702}, {"Connect", 0xE703},
    {"ChevronDown", 0xE70D}, {"ChevronUp", 0xE70E}, {"Edit", 0xE70F}, {"Add", 0xE710}, {"Cancel", 0xE711},
    {"More", 0xE712}, {"Settings", 0xE713}, {"Setting", 0xE713}, {"Video", 0xE714}, {"Mail", 0xE715},
    {"People", 0xE716}, {"Phone", 0xE717}, {"Pin", 0xE718}, {"Shop", 0xE719}, {"Stop", 0xE71A}, {"Link", 0xE71B},
    {"Filter", 0xE71C}, {"ZoomOut", 0xE71F}, {"Search", 0xE721}, {"Camera", 0xE722}, {"Attach", 0xE723},
    {"Send", 0xE724}, {"Forward", 0xE72A}, {"Back", 0xE72B}, {"Refresh", 0xE72C}, {"Share", 0xE72D},
    {"Lock", 0xE72E}, {"FavoriteStar", 0xE734}, {"FavoriteStarFill", 0xE735}, {"Remove", 0xE738},
    {"Checkbox", 0xE739}, {"CheckboxComposite", 0xE73A}, {"CheckMark", 0xE73E}, {"Checkmark", 0xE73E},
    {"BackToWindow", 0xE73F}, {"FullScreen", 0xE740}, {"Print", 0xE749}, {"Delete", 0xE74D}, {"Save", 0xE74E},
    {"Mute", 0xE74F}, {"Up", 0xE74A}, {"Down", 0xE74B}, {"Volume", 0xE767}, {"Play", 0xE768}, {"Pause", 0xE769},
    {"ChevronLeft", 0xE76B}, {"ChevronRight", 0xE76C}, {"Emoji", 0xE76E}, {"Paste", 0xE77F}, {"Contact", 0xE77B},
    {"Unpin", 0xE77A}, {"Error", 0xE783}, {"Unlock", 0xE785}, {"Calendar", 0xE787}, {"Font", 0xE8D2},
    {"Light", 0xE793}, {"Undo", 0xE7A7}, {"Redo", 0xE7A6}, {"Warning", 0xE7BA}, {"Home", 0xE80F},
    {"View", 0xE890}, {"Sync", 0xE895}, {"Download", 0xE896}, {"Help", 0xE897}, {"Upload", 0xE898},
    {"Clear", 0xE894}, {"ZoomIn", 0xE8A3}, {"Zoom", 0xE71E}, {"Document", 0xE8A5}, {"Folder", 0xE8B7},
    {"Message", 0xE8BD}, {"Cut", 0xE8C6}, {"Copy", 0xE8C8}, {"Important", 0xE8C9}, {"OpenFile", 0xE8E5},
    {"Accept", 0xE8FB}, {"List", 0xE8FD}, {"Info", 0xE946}, {"Code", 0xE943}, {"Tag", 0xE8EC},
    {"Library", 0xE8F1}, {"NewFolder", 0xE8F4}, {"Rename", 0xE8AC}, {"SelectAll", 0xE8B3}, {"Crop", 0xE7A8},
    {"Rotate", 0xE7AD}, {"Bold", 0xE8DD}, {"Italic", 0xE8DB}, {"Underline", 0xE8DC}, {"Color", 0xE790},
};

bool parse_symbol(const char *name, uint32_t &code)
{
    if ((name[0] == 'U' || name[0] == 'u') && name[1] == '+')
    {
        char *end = nullptr;
        const unsigned long value = std::strtoul(name + 2, &end, 16);
        if (end && *end == 0 && value > 0 && value <= 0x10FFFF)
        {
            code = static_cast<uint32_t>(value);
            return true;
        }
        return false;
    }
    for (auto const &entry : symbol_names)
    {
        if (_stricmp(entry.name, name) == 0)
        {
            code = entry.code;
            return true;
        }
    }
    return false;
}

Image *render_symbol(uint32_t code, double point_size)
{
    // Drawn at twice the point size, enough for 100% to 200% displays.
    const double scale = 2;
    const int32_t side = std::max(1, static_cast<int32_t>(std::ceil(point_size * scale)));
    auto collection = [] {
        com_ptr<IDWriteFontCollection> c;
        check_hresult(dwrite_factory()->GetSystemFontCollection(c.put()));
        return c;
    }();
    std::wstring family;
    for (auto name : {L"Segoe Fluent Icons", L"Segoe MDL2 Assets"})
    {
        UINT32 index = 0;
        BOOL exists = FALSE;
        if (SUCCEEDED(collection->FindFamilyName(name, &index, &exists)) && exists)
        {
            family = name;
            break;
        }
    }
    if (family.empty()) throw hresult_error(E_FAIL, L"no system icon font is installed");

    com_ptr<IWICBitmap> bitmap;
    check_hresult(wic_factory()->CreateBitmap(side, side, GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnDemand, bitmap.put()));
    com_ptr<ID2D1RenderTarget> target;
    auto properties = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                                                   D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
                                                   96.0f * static_cast<float>(scale), 96.0f * static_cast<float>(scale));
    check_hresult(d2d_factory()->CreateWicBitmapRenderTarget(bitmap.get(), properties, target.put()));
    com_ptr<IDWriteTextFormat> format;
    check_hresult(dwrite_factory()->CreateTextFormat(family.c_str(), nullptr, DWRITE_FONT_WEIGHT_NORMAL,
                                                     DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                                     static_cast<float>(point_size), L"", format.put()));
    format->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
    format->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    // Icon fonts fill their em square; make one line exactly that tall.
    format->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, static_cast<float>(point_size),
                           static_cast<float>(point_size));
    wchar_t text[3] = {};
    UINT32 length = 1;
    if (code > 0xFFFF)
    {
        text[0] = static_cast<wchar_t>(0xD800 + ((code - 0x10000) >> 10));
        text[1] = static_cast<wchar_t>(0xDC00 + ((code - 0x10000) & 0x3FF));
        length = 2;
    }
    else
    {
        text[0] = static_cast<wchar_t>(code);
    }
    com_ptr<ID2D1SolidColorBrush> brush;
    check_hresult(target->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 1), brush.put()));
    target->BeginDraw();
    target->Clear(D2D1::ColorF(0, 0, 0, 0));
    target->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    target->DrawText(text, length, format.get(),
                     D2D1::RectF(0, 0, static_cast<float>(point_size), static_cast<float>(point_size)), brush.get());
    check_hresult(target->EndDraw());

    std::unique_ptr<Image> image(make_image(side, side, scale));
    image->is_template = true;
    check_hresult(bitmap->CopyPixels(nullptr, side * 4, static_cast<UINT>(image->pixels.size()), image->pixels.data()));
    return image.release();
}

void put_pixels(muxm::Imaging::WriteableBitmap const &bitmap, std::vector<uint8_t> const &pixels)
{
    auto buffer = bitmap.PixelBuffer();
    std::memcpy(buffer.data(), pixels.data(), std::min<size_t>(pixels.size(), buffer.Capacity()));
    bitmap.Invalidate();
}

} // namespace

muxm::ImageSource image_source(Image &image, WSUColor tint, bool nearest, int32_t target_width, int32_t target_height)
{
    // A tint fills a template's coverage; other images are drawn as they are.
    const bool tinted = tint.alpha > 0 && image.is_template;
    const bool resample = nearest && target_width > 0 && target_height > 0 &&
                          (target_width != image.width || target_height != image.height);
    if (!tinted && !resample)
    {
        if (!image.bitmap)
        {
            image.bitmap = muxm::Imaging::WriteableBitmap(image.width, image.height);
            put_pixels(image.bitmap, image.pixels);
        }
        return image.bitmap;
    }
    const int32_t width = resample ? target_width : image.width;
    const int32_t height = resample ? target_height : image.height;
    std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
    const auto t = to_color(tint);
    for (int32_t y = 0; y < height; ++y)
    {
        const int32_t sy = resample ? std::min(image.height - 1, static_cast<int32_t>((y + 0.5) * image.height / height)) : y;
        for (int32_t x = 0; x < width; ++x)
        {
            const int32_t sx = resample ? std::min(image.width - 1, static_cast<int32_t>((x + 0.5) * image.width / width)) : x;
            const uint8_t *s = image.pixels.data() + (static_cast<size_t>(sy) * image.width + sx) * 4;
            uint8_t *d = pixels.data() + (static_cast<size_t>(y) * width + x) * 4;
            if (tinted)
            {
                // A template: the image's coverage, filled with the tint.
                const unsigned a = s[3] * t.A / 255;
                d[0] = static_cast<uint8_t>(t.B * a / 255);
                d[1] = static_cast<uint8_t>(t.G * a / 255);
                d[2] = static_cast<uint8_t>(t.R * a / 255);
                d[3] = static_cast<uint8_t>(a);
            }
            else
            {
                std::memcpy(d, s, 4);
            }
        }
    }
    muxm::Imaging::WriteableBitmap bitmap(width, height);
    put_pixels(bitmap, pixels);
    return bitmap;
}

std::vector<uint8_t> image_pixels_at(Image &image, int32_t width, int32_t height)
{
    if (width == image.width && height == image.height) return image.pixels;
    ensure_com_for_any_thread();
    com_ptr<IWICBitmap> source;
    check_hresult(wic_factory()->CreateBitmapFromMemory(image.width, image.height, GUID_WICPixelFormat32bppPBGRA,
                                                        image.width * 4, static_cast<UINT>(image.pixels.size()),
                                                        image.pixels.data(), source.put()));
    com_ptr<IWICBitmapScaler> scaler;
    check_hresult(wic_factory()->CreateBitmapScaler(scaler.put()));
    check_hresult(scaler->Initialize(source.get(), width, height, WICBitmapInterpolationModeHighQualityCubic));
    std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
    check_hresult(scaler->CopyPixels(nullptr, width * 4, static_cast<UINT>(pixels.size()), pixels.data()));
    return pixels;
}

void image_element_update(Element *element)
{
    auto view = element->content.as<muxc::Image>();
    view.Width(std::max(0.0, element->frame.width));
    view.Height(std::max(0.0, element->frame.height));
    if (!element->image)
    {
        view.Source(nullptr);
        return;
    }
    double scale = 1;
    if (auto window = element_window(element)) scale = window_scale(window);
    else scale = GetDpiForSystem() / 96.0;
    const auto target_width = static_cast<int32_t>(std::lround(element->frame.width * scale));
    const auto target_height = static_cast<int32_t>(std::lround(element->frame.height * scale));
    view.Source(image_source(*element->image.get(), element->tint,
                             element->interpolation == WSUImageInterpolationNone, target_width, target_height));
}

} // namespace wsu

using namespace wsu;

// MARK: Paths

extern "C" WSU_API WSUPath wsu_path_create(void)
{
    return guarded(__func__, WSUPath(nullptr), [] { return to_handle<WSUPath>(new Path()); });
}

extern "C" WSU_API void wsu_path_move_to(WSUPath handle, WSUPoint point)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(point)) return set_error(E_INVALIDARG, "wsu_path_move_to: the point is not finite");
    guarded_void(__func__, [&] { mark_other(path); move_to(path, point); });
}

extern "C" WSU_API void wsu_path_line_to(WSUPath handle, WSUPoint point)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(point)) return set_error(E_INVALIDARG, "wsu_path_line_to: the point is not finite");
    guarded_void(__func__, [&] { mark_other(path); line_to(path, point); });
}

extern "C" WSU_API void wsu_path_quad_to(WSUPath handle, WSUPoint control, WSUPoint end)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(control) || !finite(end)) return set_error(E_INVALIDARG, "wsu_path_quad_to: a point is not finite");
    guarded_void(__func__, [&] {
        mark_other(path);
        ensure_current(path, control);
        push(path, PathCommand::Quad, control, end);
        path->current = end;
    });
}

extern "C" WSU_API void wsu_path_cubic_to(WSUPath handle, WSUPoint control1, WSUPoint control2, WSUPoint end)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(control1) || !finite(control2) || !finite(end))
        return set_error(E_INVALIDARG, "wsu_path_cubic_to: a point is not finite");
    guarded_void(__func__, [&] { mark_other(path); cubic_to(path, control1, control2, end); });
}

extern "C" WSU_API void wsu_path_close(WSUPath handle)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    guarded_void(__func__, [&] { close_figure(path); });
}

extern "C" WSU_API void wsu_path_add_rect(WSUPath handle, WSURect rect)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(rect)) return set_error(E_INVALIDARG, "wsu_path_add_rect: the rectangle is not finite");
    guarded_void(__func__, [&] {
        const bool first = path->simple == Path::Simple::Empty;
        move_to(path, {rect.x, rect.y});
        line_to(path, {rect.x + rect.width, rect.y});
        line_to(path, {rect.x + rect.width, rect.y + rect.height});
        line_to(path, {rect.x, rect.y + rect.height});
        close_figure(path);
        if (first && rect.width >= 0 && rect.height >= 0)
        {
            path->simple = Path::Simple::Rect;
            path->simple_rect = rect;
        }
        else
        {
            mark_other(path);
        }
    });
}

extern "C" WSU_API void wsu_path_add_rounded_rect(WSUPath handle, WSURect rect, WSUSize corner_radii, bool continuous)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(rect) || !std::isfinite(corner_radii.width) || !std::isfinite(corner_radii.height))
        return set_error(E_INVALIDARG, "wsu_path_add_rounded_rect: an argument is not finite");
    guarded_void(__func__, [&] {
        const double rx = std::clamp(corner_radii.width, 0.0, std::abs(rect.width) / 2);
        const double ry = std::clamp(corner_radii.height, 0.0, std::abs(rect.height) / 2);
        if (rx <= 0 || ry <= 0)
        {
            wsu_path_add_rect(handle, rect);
            return;
        }
        const bool first = path->simple == Path::Simple::Empty;
        if (continuous)
        {
            add_continuous_rounded_rect(path, rect, rx, ry);
            mark_other(path);
            return;
        }
        const double left = rect.x, top = rect.y, right = rect.x + rect.width, bottom = rect.y + rect.height;
        move_to(path, {left + rx, top});
        line_to(path, {right - rx, top});
        append_arc(path, {right - rx, top + ry}, rx, ry, -pi / 2, pi / 2, true);
        line_to(path, {right, bottom - ry});
        append_arc(path, {right - rx, bottom - ry}, rx, ry, 0, pi / 2, true);
        line_to(path, {left + rx, bottom});
        append_arc(path, {left + rx, bottom - ry}, rx, ry, pi / 2, pi / 2, true);
        line_to(path, {left, top + ry});
        append_arc(path, {left + rx, top + ry}, rx, ry, pi, pi / 2, true);
        close_figure(path);
        if (first && rect.width >= 0 && rect.height >= 0)
        {
            path->simple = Path::Simple::RoundedRect;
            path->simple_rect = rect;
            path->simple_radii = {rx, ry};
        }
        else
        {
            mark_other(path);
        }
    });
}

extern "C" WSU_API void wsu_path_add_ellipse(WSUPath handle, WSURect bounds)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(bounds)) return set_error(E_INVALIDARG, "wsu_path_add_ellipse: the bounds are not finite");
    guarded_void(__func__, [&] {
        mark_other(path);
        const WSUPoint center{bounds.x + bounds.width / 2, bounds.y + bounds.height / 2};
        append_arc(path, center, bounds.width / 2, bounds.height / 2, 0, 2 * pi, false);
        close_figure(path);
    });
}

extern "C" WSU_API void wsu_path_add_arc(WSUPath handle, WSUPoint center, double radius, double start_radians,
                                         double end_radians, bool clockwise)
{
    auto path = checked_path(handle, __func__);
    if (!path) return;
    if (!finite(center) || !std::isfinite(radius) || !std::isfinite(start_radians) || !std::isfinite(end_radians))
        return set_error(E_INVALIDARG, "wsu_path_add_arc: an argument is not finite");
    guarded_void(__func__, [&] {
        mark_other(path);
        // Angles grow from +x towards +y. As in SwiftUI's Path, whose y axis
        // points down too, `clockwise` sweeps towards decreasing angles.
        const double delta = end_radians - start_radians;
        double sweep;
        if (std::abs(delta) >= 2 * pi) sweep = clockwise ? -2 * pi : 2 * pi;
        else if (clockwise) sweep = -std::fmod(std::fmod(-delta, 2 * pi) + 2 * pi, 2 * pi);
        else sweep = std::fmod(std::fmod(delta, 2 * pi) + 2 * pi, 2 * pi);
        append_arc(path, center, std::abs(radius), std::abs(radius), start_radians, sweep, true);
    });
}

// MARK: Shapes

extern "C" WSU_API void wsu_shape_set(WSUElement handle, WSUPath path_handle, const WSUPaint *fill, bool even_odd,
                                      const WSUPaint *stroke, const WSUStrokeStyle *stroke_style)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    if (element->kind != WSUElementShape)
    {
        set_error(E_INVALIDARG, "wsu_shape_set: the element is not a shape element");
        return;
    }
    Path *path = nullptr;
    if (path_handle)
    {
        path = checked_path(path_handle, __func__);
        if (!path) return;
    }
    guarded_void(__func__, [&] {
        if (path)
        {
            // Copied, so later edits to the path do not reach the element.
            auto copy = new Path();
            copy->commands = path->commands;
            copy->simple = path->simple;
            copy->simple_rect = path->simple_rect;
            copy->simple_radii = path->simple_radii;
            element->shape_path = Ref<Path>(copy);
            copy->release();
        }
        else
        {
            element->shape_path = Ref<Path>();
        }
        element->fill = make_paint_spec(fill);
        element->stroke = make_paint_spec(stroke);
        element->even_odd = even_odd;
        element->stroke_style = stroke_style ? *stroke_style : WSUStrokeStyle{1, WSULineCapButt, WSULineJoinMiter, 10, nullptr, 0, 0};
        element->dashes.clear();
        if (stroke_style && stroke_style->dashes && stroke_style->dash_count > 0)
            element->dashes.assign(stroke_style->dashes, stroke_style->dashes + stroke_style->dash_count);
        element->stroke_style.dashes = nullptr;
        shape_element_update(element);
        if (element->has_shadow) element_update_shadow(element);
    });
}

extern "C" WSU_API void wsu_element_set_shadow(WSUElement handle, const WSUShadow *shadow)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    guarded_void(__func__, [&] {
        element->has_shadow = shadow != nullptr;
        if (shadow) element->shadow = *shadow;
        element_update_shadow(element);
    });
}

// MARK: Images

extern "C" WSU_API WSUImage wsu_image_create_pixels(const uint8_t *pixels, int32_t width, int32_t height,
                                                   int32_t bytes_per_row, WSUPixelFormat format, double scale)
{
    if (!pixels || width <= 0 || height <= 0 || bytes_per_row < width * 4)
    {
        set_error(E_INVALIDARG, "wsu_image_create_pixels: invalid pixels, size or row length");
        return nullptr;
    }
    if (format != WSUPixelFormatBGRA8Premultiplied && format != WSUPixelFormatRGBA8Premultiplied)
    {
        set_error(E_INVALIDARG, "wsu_image_create_pixels: unknown pixel format %d", static_cast<int>(format));
        return nullptr;
    }
    return guarded(__func__, WSUImage(nullptr), [&]() -> WSUImage {
        std::unique_ptr<Image> image(make_image(width, height, scale));
        for (int32_t y = 0; y < height; ++y)
        {
            const uint8_t *source = pixels + static_cast<size_t>(y) * bytes_per_row;
            uint8_t *target = image->pixels.data() + static_cast<size_t>(y) * width * 4;
            if (format == WSUPixelFormatBGRA8Premultiplied)
            {
                std::memcpy(target, source, static_cast<size_t>(width) * 4);
            }
            else
            {
                for (int32_t x = 0; x < width; ++x)
                {
                    target[x * 4 + 0] = source[x * 4 + 2];
                    target[x * 4 + 1] = source[x * 4 + 1];
                    target[x * 4 + 2] = source[x * 4 + 0];
                    target[x * 4 + 3] = source[x * 4 + 3];
                }
            }
        }
        return to_handle<WSUImage>(image.release());
    });
}

extern "C" WSU_API WSUImage wsu_image_create_encoded(const uint8_t *bytes, size_t length, double scale)
{
    if (!bytes || length == 0 || length > 0xFFFFFFFFu)
    {
        set_error(E_INVALIDARG, "wsu_image_create_encoded: no data");
        return nullptr;
    }
    if (!(scale > 0) || !std::isfinite(scale))
    {
        set_error(E_INVALIDARG, "wsu_image_create_encoded: the scale must be positive");
        return nullptr;
    }
    try
    {
        ensure_com_for_any_thread();
        // The resolution recorded in the file is ignored.
        Image *image = decode(bytes, length);
        image->scale = scale;
        return to_handle<WSUImage>(image);
    }
    catch (...)
    {
        report_exception("wsu_image_create_encoded: the data could not be decoded");
        return nullptr;
    }
}

extern "C" WSU_API WSUImage wsu_image_create_symbol(const char *name, double point_size, int32_t weight)
{
    (void)weight; // Segoe Fluent Icons has a single weight.
    if (!name || !*name || !(point_size > 0) || !std::isfinite(point_size))
    {
        set_error(E_INVALIDARG, "wsu_image_create_symbol: a name and a positive size are required");
        return nullptr;
    }
    uint32_t code = 0;
    if (!parse_symbol(name, code))
    {
        set_error(E_INVALIDARG, "wsu_image_create_symbol: unknown symbol \"%s\"; use a Segoe Fluent Icons name or U+XXXX",
                  name);
        return nullptr;
    }
    return guarded(__func__, WSUImage(nullptr), [&] {
        ensure_com_for_any_thread();
        return to_handle<WSUImage>(render_symbol(code, point_size));
    });
}

extern "C" WSU_API void wsu_image_set_template(WSUImage handle, bool is_template)
{
    auto image = from_handle<Image>(handle, __func__);
    if (!image) return;
    if (image->is_template.exchange(is_template) == is_template) return;
    // Elements showing the image draw it again, on the UI thread.
    image->retain();
    post_to_ui([image] {
        image_elements_refresh(image);
        image->release();
    });
}

extern "C" WSU_API WSUSize wsu_image_size(WSUImage handle)
{
    auto image = from_handle<Image>(handle, __func__);
    if (!image) return {};
    return {image->width / image->scale, image->height / image->scale};
}

extern "C" WSU_API WSUStatus wsu_image_read_pixels(WSUImage handle,
                                                   void (*receive)(void *context, const uint8_t *pixels, int32_t width,
                                                                   int32_t height, int32_t bytes_per_row),
                                                   void *context)
{
    auto image = from_handle<Image>(handle, __func__);
    if (!image) return E_INVALIDARG;
    if (!receive)
    {
        set_error(E_INVALIDARG, "wsu_image_read_pixels: receive is NULL");
        return E_INVALIDARG;
    }
    receive(context, image->pixels.data(), image->width, image->height, image->width * 4);
    return 0;
}

extern "C" WSU_API WSUStatus wsu_image_encode(WSUImage handle, const char *type, double quality,
                                              void (*receive)(void *context, const uint8_t *bytes, size_t length),
                                              void *context)
{
    auto image = from_handle<Image>(handle, __func__);
    if (!image) return E_INVALIDARG;
    if (!receive || !type)
    {
        set_error(E_INVALIDARG, "wsu_image_encode: the type and receive must not be NULL");
        return E_INVALIDARG;
    }
    GUID container{};
    bool jpeg = false;
    if (std::strcmp(type, "public.png") == 0) container = GUID_ContainerFormatPng;
    else if (std::strcmp(type, "public.jpeg") == 0) { container = GUID_ContainerFormatJpeg; jpeg = true; }
    else if (std::strcmp(type, "public.tiff") == 0) container = GUID_ContainerFormatTiff;
    else
    {
        set_error(E_INVALIDARG, "wsu_image_encode: unsupported type \"%s\"", type);
        return E_INVALIDARG;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        ensure_com_for_any_thread();
        auto factory = wic_factory();
        com_ptr<IWICBitmap> bitmap;
        check_hresult(factory->CreateBitmapFromMemory(image->width, image->height, GUID_WICPixelFormat32bppPBGRA,
                                                      image->width * 4, static_cast<UINT>(image->pixels.size()),
                                                      image->pixels.data(), bitmap.put()));
        com_ptr<IStream> stream;
        check_hresult(CreateStreamOnHGlobal(nullptr, TRUE, stream.put()));
        com_ptr<IWICBitmapEncoder> encoder;
        check_hresult(factory->CreateEncoder(container, nullptr, encoder.put()));
        check_hresult(encoder->Initialize(stream.get(), WICBitmapEncoderNoCache));
        com_ptr<IWICBitmapFrameEncode> frame;
        com_ptr<IPropertyBag2> options;
        check_hresult(encoder->CreateNewFrame(frame.put(), options.put()));
        if (jpeg && options)
        {
            PROPBAG2 option{};
            option.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
            VARIANT value;
            VariantInit(&value);
            value.vt = VT_R4;
            value.fltVal = static_cast<float>(std::clamp(quality, 0.0, 1.0));
            check_hresult(options->Write(1, &option, &value));
        }
        check_hresult(frame->Initialize(options.get()));
        check_hresult(frame->SetSize(image->width, image->height));
        const double dpi = 96.0 * image->scale;
        frame->SetResolution(dpi, dpi);
        WICPixelFormatGUID target = jpeg ? GUID_WICPixelFormat24bppBGR : GUID_WICPixelFormat32bppBGRA;
        check_hresult(frame->SetPixelFormat(&target));
        com_ptr<IWICFormatConverter> converter;
        check_hresult(factory->CreateFormatConverter(converter.put()));
        check_hresult(converter->Initialize(bitmap.get(), target, WICBitmapDitherTypeNone, nullptr, 0,
                                            WICBitmapPaletteTypeMedianCut));
        check_hresult(frame->WriteSource(converter.get(), nullptr));
        check_hresult(frame->Commit());
        check_hresult(encoder->Commit());
        HGLOBAL memory = nullptr;
        check_hresult(GetHGlobalFromStream(stream.get(), &memory));
        STATSTG stat{};
        check_hresult(stream->Stat(&stat, STATFLAG_NONAME));
        auto data = static_cast<const uint8_t *>(GlobalLock(memory));
        receive(context, data, static_cast<size_t>(stat.cbSize.QuadPart));
        GlobalUnlock(memory);
        return 0;
    });
}

extern "C" WSU_API void wsu_image_set(WSUElement handle, WSUImage image_handle, WSUImageInterpolation interpolation,
                                      WSUColor tint)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    if (element->kind != WSUElementImage)
    {
        set_error(E_INVALIDARG, "wsu_image_set: the element is not an image element");
        return;
    }
    Image *image = nullptr;
    if (image_handle)
    {
        image = from_handle<Image>(image_handle, __func__);
        if (!image) return;
    }
    guarded_void(__func__, [&] {
        element->image = Ref<Image>(image);
        element->interpolation = interpolation;
        element->tint = tint;
        image_element_update(element);
        if (element->has_shadow) element_update_shadow(element);
    });
}
