// RenderImage.cpp: wsu_element_render_image, an element and its children
// drawn into an image before the call returns (work package 3.16B).
//
// WinUI draws its tree only on a later frame, and RenderTargetBitmap answers
// asynchronously (wsu_element_render), so a drag's preview, which must exist
// inside the pointer callback that starts the drag, is drawn here from the
// bridge's own record of the elements, with Direct2D on the bridge's own
// device (Drawing.h), without running the UI loop:
//   * frames, transforms, opacity, clips, background colours and shadows as
//     the elements' hosts show them;
//   * text laid out as a text element lays it out and drawn with DirectWrite,
//     shapes, images and canvases as a canvas draws them, so that they agree
//     with the screen as canvases and elements agree (3.14C);
//   * scroll elements' content at their offset, cut at the viewport;
//   * stock controls in a simplified form: their frame, title, image and
//     value, in the theme's colours, not WinUI's templates;
//   * nothing for swap-chain content, which is the Metal shim's, and no
//     window opacity, popovers or sheets.
#include "pch.h"
#include "Controls.h"
#include "Drawing.h"

using namespace winrt;

namespace wsu {

namespace {

using M = D2D1::Matrix3x2F;

M to_matrix(D2D1_MATRIX_3X2_F const &m)
{
    return M(m._11, m._12, m._21, m._22, m._31, m._32);
}

/// The colours a control is drawn in: the theme's.
struct Palette
{
    WSUColor fill, fill_strong, border, text, secondary, accent, on_accent, critical;
};

Palette palette(bool dark)
{
    WSUSystemAppearance appearance{};
    wsu_system_appearance(&appearance);
    const WSUColor accent = appearance.accent.alpha > 0 ? appearance.accent : WSUColor{0, 0.37f, 0.72f, 1};
    if (dark)
        return {{1, 1, 1, 0.06f}, {1, 1, 1, 0.1f}, {1, 1, 1, 0.16f}, {1, 1, 1, 1}, {1, 1, 1, 0.6f}, accent, {0, 0, 0, 1},
                {1, 0.6f, 0.64f, 1}};
    return {{1, 1, 1, 0.7f}, {0, 0, 0, 0.06f}, {0, 0, 0, 0.16f}, {0, 0, 0, 0.9f}, {0, 0, 0, 0.6f}, accent, {1, 1, 1, 1},
            {0.77f, 0.17f, 0.11f, 1}};
}

bool is_dark(Element const *element)
{
    WSUTheme theme = WSUThemeSystem;
    if (Window *window = element_window(element)) theme = window->theme;
    if (theme == WSUThemeSystem) theme = app().theme;
    if (theme == WSUThemeDark) return true;
    if (theme == WSUThemeLight) return false;
    return system_is_dark();
}

/// The system font at a size, kept for the life of the process.
Font *system_font(double size, int32_t weight = 400)
{
    static std::map<std::pair<double, int32_t>, Font *> fonts;
    auto key = std::make_pair(size, weight);
    if (auto found = fonts.find(key); found != fonts.end()) return found->second;
    WSUFontDescription description{};
    description.size = size;
    description.weight = weight;
    auto font = from_handle<Font>(wsu_font_create(&description), "wsu_element_render_image");
    if (!font) throw hresult_error(E_FAIL, L"the system font could not be made");
    fonts[key] = font;
    return font;
}

struct Painter
{
    ID2D1DeviceContext *dc;
    double scale;
    Palette colors;
    bool dark;

    com_ptr<ID2D1SolidColorBrush> brush(WSUColor color)
    {
        com_ptr<ID2D1SolidColorBrush> result;
        check_hresult(dc->CreateSolidColorBrush(d2d_color(color), result.put()));
        return result;
    }

    void fill(D2D1_RECT_F const &rect, WSUColor color, float radius = 0)
    {
        if (color.alpha <= 0) return;
        auto b = brush(color);
        if (radius > 0) dc->FillRoundedRectangle(D2D1::RoundedRect(rect, radius, radius), b.get());
        else dc->FillRectangle(rect, b.get());
    }

    void frame(D2D1_RECT_F const &rect, WSUColor color, float radius = 0, float width = 1)
    {
        if (color.alpha <= 0) return;
        auto b = brush(color);
        const float half = width / 2;
        const auto inner = D2D1::RectF(rect.left + half, rect.top + half, rect.right - half, rect.bottom - half);
        if (radius > 0) dc->DrawRoundedRectangle(D2D1::RoundedRect(inner, radius, radius), b.get(), width);
        else dc->DrawRectangle(inner, b.get(), width);
    }

    /// One line of text in `rect`, in the font and colour given, aligned.
    void text(std::wstring const &text, D2D1_RECT_F const &rect, Font *font, WSUColor color,
              WSUTextAlignment alignment = WSUTextAlignmentLeading, bool wraps = false, bool centred_vertically = true)
    {
        if (text.empty() || rect.right <= rect.left || rect.bottom <= rect.top) return;
        TextSpec spec;
        TextRunSpec run;
        run.text = text;
        run.font = Ref<Font>(font);
        run.color = color;
        spec.runs.push_back(std::move(run));
        spec.options.alignment = alignment;
        spec.options.line_limit = wraps ? 0 : 1;
        spec.options.minimum_scale_factor = 1;
        const WSURect bounds{rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top};
        auto drawing = text_layout(spec, bounds);
        if (!drawing) return;
        if (centred_vertically)
        {
            // The line's box in the middle of the rectangle.
            DWRITE_TEXT_METRICS metrics{};
            drawing->layout->GetMetrics(&metrics);
            drawing->origin.y = static_cast<float>(rect.top + (bounds.height - metrics.height) / 2);
        }
        drawing->clip = true;
        drawing->clip_rect = rect;
        text_draw(dc, *drawing, 1, false);
    }

    void bitmap(Image &image, D2D1_RECT_F const &rect, WSUColor tint, D2D1_INTERPOLATION_MODE mode, float opacity = 1)
    {
        if (image.width <= 0 || image.height <= 0) return;
        std::vector<uint8_t> tinted;
        const uint8_t *pixels = image.pixels.data();
        if (tint.alpha > 0 && image.is_template)
        {
            // A template image is its coverage filled with the tint.
            const auto t = to_color(tint);
            tinted.resize(image.pixels.size());
            for (size_t i = 0; i + 3 < image.pixels.size(); i += 4)
            {
                const unsigned a = image.pixels[i + 3] * t.A / 255;
                tinted[i + 0] = static_cast<uint8_t>(t.B * a / 255);
                tinted[i + 1] = static_cast<uint8_t>(t.G * a / 255);
                tinted[i + 2] = static_cast<uint8_t>(t.R * a / 255);
                tinted[i + 3] = static_cast<uint8_t>(a);
            }
            pixels = tinted.data();
        }
        com_ptr<ID2D1Bitmap1> made;
        if (FAILED(dc->CreateBitmap(D2D1::SizeU(image.width, image.height), pixels, image.width * 4,
                                    D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE,
                                                            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                                                                              D2D1_ALPHA_MODE_PREMULTIPLIED)),
                                    made.put())))
            return; // larger than the device takes: not drawn
        dc->DrawBitmap(made.get(), rect, opacity, mode, nullptr, nullptr);
    }
};

// MARK: Stock controls, simplified

/// A control as a simplified drawing: its frame, title, image and value, in
/// the theme's colours (header: "a stock control in a simplified form").
void draw_control(Painter &p, Element *element, double w, double h)
{
    ControlState &s = *element->control;
    auto const &c = p.colors;
    const float fw = static_cast<float>(w), fh = static_cast<float>(h);
    const auto whole = D2D1::RectF(0, 0, fw, fh);
    Font *font = system_font(control_font_size(s.size));
    const bool enabled = element_effectively_enabled(element);
    const WSUColor text_color = enabled ? c.text : c.secondary;
    const double on = s.value;
    // An indicator's side, from the headless platform's table.
    const float indicator = s.size == WSUControlSizeSmall ? 16.f : s.size == WSUControlSizeMini ? 12.f
                                                         : s.size == WSUControlSizeLarge ? 24.f : 20.f;
    auto chevron = [&](float cx, float cy, float size, bool up) {
        com_ptr<ID2D1PathGeometry> path;
        check_hresult(d2d_factory()->CreatePathGeometry(path.put()));
        com_ptr<ID2D1GeometrySink> sink;
        check_hresult(path->Open(sink.put()));
        const float dy = up ? -size / 4 : size / 4;
        sink->BeginFigure(D2D1::Point2F(cx - size / 2, cy - dy), D2D1_FIGURE_BEGIN_HOLLOW);
        sink->AddLine(D2D1::Point2F(cx, cy + dy));
        sink->AddLine(D2D1::Point2F(cx + size / 2, cy - dy));
        sink->EndFigure(D2D1_FIGURE_END_OPEN);
        check_hresult(sink->Close());
        p.dc->DrawGeometry(path.get(), p.brush(text_color).get(), 1.2f);
    };
    auto title_after = [&](float x) {
        p.text(s.title, D2D1::RectF(x, 0, fw, fh), font, text_color);
    };
    switch (s.kind)
    {
    case WSUElementButton:
    case WSUElementToggleButton: {
        const bool accent = s.prominence == WSUControlProminenceProminent || (s.kind == WSUElementToggleButton && on >= 0.5);
        if (s.prominence != WSUControlProminenceBorderless || accent)
        {
            p.fill(whole, accent ? c.accent : c.fill, 4);
            if (!accent) p.frame(whole, c.border, 4);
        }
        WSUColor label = accent ? c.on_accent : s.prominence == WSUControlProminenceDestructive ? c.critical : text_color;
        float x = 0;
        if (s.image)
        {
            Image &image = *s.image.get();
            const float iw = static_cast<float>(image.width / image.scale), ih = static_cast<float>(image.height / image.scale);
            // Alone, centred; with a title, at the start, the title after it.
            x = s.title.empty() ? (fw - iw) / 2 : 8;
            p.bitmap(image, D2D1::RectF(x, (fh - ih) / 2, x + iw, (fh + ih) / 2), label, D2D1_INTERPOLATION_MODE_LINEAR);
            x += iw + 4;
        }
        if (s.image) p.text(s.title, D2D1::RectF(x, 0, fw, fh), font, label);
        else p.text(s.title, whole, font, label, WSUTextAlignmentCenter);
        break;
    }
    case WSUElementCheckBox: {
        const float side = std::min(indicator, fh);
        const auto box = D2D1::RectF(0, (fh - side) / 2, side, (fh + side) / 2);
        if (on >= 0.5 || on <= -0.5)
        {
            p.fill(box, c.accent, 3);
            auto mark = p.brush(c.on_accent);
            if (on <= -0.5)
                p.dc->DrawLine(D2D1::Point2F(box.left + side * 0.25f, (box.top + box.bottom) / 2),
                               D2D1::Point2F(box.right - side * 0.25f, (box.top + box.bottom) / 2), mark.get(), 1.5f);
            else
            {
                p.dc->DrawLine(D2D1::Point2F(box.left + side * 0.22f, box.top + side * 0.52f),
                               D2D1::Point2F(box.left + side * 0.42f, box.top + side * 0.72f), mark.get(), 1.5f);
                p.dc->DrawLine(D2D1::Point2F(box.left + side * 0.42f, box.top + side * 0.72f),
                               D2D1::Point2F(box.left + side * 0.78f, box.top + side * 0.3f), mark.get(), 1.5f);
            }
        }
        else
        {
            p.fill(box, c.fill, 3);
            p.frame(box, c.secondary, 3);
        }
        title_after(side + 8);
        break;
    }
    case WSUElementRadioButton: {
        const float side = std::min(indicator, fh);
        const auto centre = D2D1::Point2F(side / 2, fh / 2);
        if (on >= 0.5)
        {
            p.dc->FillEllipse(D2D1::Ellipse(centre, side / 2, side / 2), p.brush(c.accent).get());
            p.dc->FillEllipse(D2D1::Ellipse(centre, side / 5, side / 5), p.brush(c.on_accent).get());
        }
        else
        {
            p.dc->FillEllipse(D2D1::Ellipse(centre, side / 2, side / 2), p.brush(c.fill).get());
            p.dc->DrawEllipse(D2D1::Ellipse(centre, side / 2 - 0.5f, side / 2 - 0.5f), p.brush(c.secondary).get(), 1);
        }
        title_after(side + 8);
        break;
    }
    case WSUElementToggle: {
        const float track_h = std::min(indicator, fh), track_w = 2 * track_h;
        const auto track = D2D1::RectF(0, (fh - track_h) / 2, track_w, (fh + track_h) / 2);
        const bool is_on = on >= 0.5;
        if (is_on) p.fill(track, c.accent, track_h / 2);
        else p.frame(track, c.secondary, track_h / 2);
        const float knob = track_h * 0.3f;
        const float kx = is_on ? track.right - track_h / 2 : track.left + track_h / 2;
        p.dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(kx, fh / 2), knob, knob), p.brush(is_on ? c.on_accent : c.secondary).get());
        title_after(track_w + 8);
        break;
    }
    case WSUElementSlider: {
        const double span = s.maximum - s.minimum;
        const double fraction = span > 0 ? std::clamp((on - s.minimum) / span, 0.0, 1.0) : 0;
        const float thumb = 9, y = fh / 2;
        const float left = thumb, right = std::max(left, fw - thumb);
        const float x = left + static_cast<float>(fraction) * (right - left);
        p.fill(D2D1::RectF(left, y - 2, right, y + 2), c.secondary, 2);
        p.fill(D2D1::RectF(left, y - 2, x, y + 2), c.accent, 2);
        p.dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(x, y), thumb, thumb), p.brush(p.dark ? WSUColor{0.27f, 0.27f, 0.27f, 1} : WSUColor{1, 1, 1, 1}).get());
        p.dc->FillEllipse(D2D1::Ellipse(D2D1::Point2F(x, y), thumb * 0.55f, thumb * 0.55f), p.brush(c.accent).get());
        break;
    }
    case WSUElementProgress: {
        const double span = s.maximum - s.minimum;
        const double fraction = s.indeterminate ? 0.3 : span > 0 ? std::clamp((on - s.minimum) / span, 0.0, 1.0) : 0;
        if (s.circular)
        {
            const float radius = std::max(0.f, std::min(fw, fh) / 2 - 2);
            const auto centre = D2D1::Point2F(fw / 2, fh / 2);
            p.dc->DrawEllipse(D2D1::Ellipse(centre, radius, radius), p.brush(c.fill_strong).get(), 3);
            // The part done, from the top, clockwise on screen.
            com_ptr<ID2D1PathGeometry> arc;
            check_hresult(d2d_factory()->CreatePathGeometry(arc.put()));
            com_ptr<ID2D1GeometrySink> sink;
            check_hresult(arc->Open(sink.put()));
            const double angle = fraction * 2 * 3.14159265358979323846;
            sink->BeginFigure(D2D1::Point2F(centre.x, centre.y - radius), D2D1_FIGURE_BEGIN_HOLLOW);
            sink->AddArc(D2D1::ArcSegment(D2D1::Point2F(centre.x + radius * static_cast<float>(std::sin(angle)),
                                                        centre.y - radius * static_cast<float>(std::cos(angle))),
                                          D2D1::SizeF(radius, radius), 0, D2D1_SWEEP_DIRECTION_CLOCKWISE,
                                          angle > 3.14159265358979323846 ? D2D1_ARC_SIZE_LARGE : D2D1_ARC_SIZE_SMALL));
            sink->EndFigure(D2D1_FIGURE_END_OPEN);
            check_hresult(sink->Close());
            p.dc->DrawGeometry(arc.get(), p.brush(c.accent).get(), 3);
        }
        else
        {
            const float y = fh / 2;
            p.fill(D2D1::RectF(0, y - 2, fw, y + 2), c.fill_strong, 2);
            p.fill(D2D1::RectF(0, y - 2, fw * static_cast<float>(fraction), y + 2), c.accent, 2);
        }
        break;
    }
    case WSUElementPicker: {
        p.fill(whole, c.fill, 4);
        p.frame(whole, c.border, 4);
        const int32_t index = std::isfinite(on) ? static_cast<int32_t>(std::lround(on)) : -1;
        if (index >= 0 && index < static_cast<int32_t>(s.items.size()))
            p.text(s.items[static_cast<size_t>(index)], D2D1::RectF(12, 0, std::max(12.f, fw - 32), fh), font, text_color);
        chevron(fw - 16, fh / 2, 8, false);
        break;
    }
    case WSUElementSegmented: {
        const size_t count = s.items.size();
        if (count == 0) break;
        const float part = fw / static_cast<float>(count);
        const int32_t index = std::isfinite(on) ? static_cast<int32_t>(std::lround(on)) : -1;
        for (size_t i = 0; i < count; ++i)
        {
            const auto rect = D2D1::RectF(part * static_cast<float>(i), 0, part * static_cast<float>(i + 1), fh);
            const bool selected = static_cast<int32_t>(i) == index;
            if (selected) p.fill(D2D1::RectF(rect.left + part * 0.3f, fh - 3, rect.right - part * 0.3f, fh), c.accent, 1.5f);
            p.text(s.items[i], rect, font, control_item_enabled(s, static_cast<int32_t>(i)) ? text_color : c.secondary,
                   WSUTextAlignmentCenter);
        }
        break;
    }
    case WSUElementColorWell: {
        p.fill(whole, c.fill, 4);
        p.frame(whole, c.border, 4);
        const auto swatch = D2D1::RectF(8, std::max(0.f, fh / 2 - 7), std::max(8.f, fw - 24), std::min(fh, fh / 2 + 7));
        p.fill(swatch, s.color, 2);
        p.frame(swatch, c.border, 2);
        chevron(fw - 12, fh / 2, 8, false);
        break;
    }
    case WSUElementStepper: {
        p.fill(whole, c.fill, 4);
        p.frame(whole, c.border, 4);
        auto line = p.brush(c.border);
        p.dc->DrawLine(D2D1::Point2F(2, fh / 2), D2D1::Point2F(fw - 2, fh / 2), line.get(), 1);
        chevron(fw / 2, fh / 4, std::min(8.f, fw - 4), true);
        chevron(fw / 2, fh * 3 / 4, std::min(8.f, fw - 4), false);
        break;
    }
    case WSUElementTextField:
    case WSUElementTextEditor:
    case WSUElementSecureField: {
        if (!s.plain)
        {
            p.fill(whole, c.fill, 4);
            p.frame(whole, c.border, 4);
        }
        WSUInsets insets{6, 11, 6, 11};
        if (s.has_text_insets) insets = s.text_insets;
        const auto area = D2D1::RectF(static_cast<float>(insets.leading), static_cast<float>(insets.top),
                                      std::max(static_cast<float>(insets.leading), fw - static_cast<float>(insets.trailing)),
                                      std::max(static_cast<float>(insets.top), fh - static_cast<float>(insets.bottom)));
        std::wstring shown = field_text(s);
        Font *field_font = s.font ? s.font.get() : font;
        WSUColor color = s.has_text_color ? s.text_color : text_color;
        if (s.kind == WSUElementSecureField) shown = std::wstring(shown.size(), L'\x25CF');
        if (shown.empty())
        {
            shown = s.placeholder;
            color = c.secondary;
        }
        const bool editor = s.kind == WSUElementTextEditor;
        p.text(shown, area, field_font, color, s.alignment, editor && s.wraps, !editor);
        break;
    }
    default:
        break;
    }
}

// MARK: Elements

WSUSize element_size(Element *element)
{
    if (Window *window = element->window)
    {
        // A window's root fills the content area, under any menu bar.
        if (window->app_window)
        {
            const double scale = window_scale(window);
            auto client = window->app_window.ClientSize();
            return {client.Width / scale, std::max(0.0, client.Height / scale - window_menu_bar_height(window))};
        }
    }
    return {std::max(0.0, element->frame.width), std::max(0.0, element->frame.height)};
}

void draw_element(Painter &p, Element *element, M const &to_target);

/// A child's shadow, in its parent's coordinates, behind it.
void draw_shadow(Painter &p, Element *child, M const &child_to_target)
{
    if (!child->has_shadow || child->kind == WSUElementText) return; // a text's shadow is XAML's (note 34)
    WSUPoint origin{};
    int32_t width = 0, height = 0;
    auto pixels = element_shadow_pixels(child, p.scale, origin, width, height);
    if (width <= 0 || height <= 0) return;
    com_ptr<ID2D1Bitmap1> bitmap;
    if (FAILED(p.dc->CreateBitmap(D2D1::SizeU(width, height), pixels.data(), width * 4,
                                  D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_NONE,
                                                          D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM,
                                                                            D2D1_ALPHA_MODE_PREMULTIPLIED)),
                                  bitmap.put())))
        return;
    p.dc->SetTransform(child_to_target);
    const auto rect = D2D1::RectF(static_cast<float>(origin.x), static_cast<float>(origin.y),
                                  static_cast<float>(origin.x + width / p.scale), static_cast<float>(origin.y + height / p.scale));
    p.dc->DrawBitmap(bitmap.get(), rect, static_cast<float>(std::clamp(child->opacity, 0.0, 1.0)),
                     D2D1_INTERPOLATION_MODE_LINEAR, nullptr, nullptr);
}

void draw_element(Painter &p, Element *element, M const &to_target)
{
    if (element->hidden) return;
    if (element->clip && element->clip->simple == Path::Simple::Empty) return;
    const WSUSize size = element_size(element);
    const float w = static_cast<float>(size.width), h = static_cast<float>(size.height);
    p.dc->SetTransform(to_target);
    // The element's opacity and clip apply to it and everything inside it.
    int layers = 0;
    const double opacity = std::clamp(element->opacity, 0.0, 1.0);
    com_ptr<ID2D1Geometry> clip = element->clip ? make_d2d_geometry(*element->clip.get(), false) : nullptr;
    if (opacity < 1 || clip)
    {
        p.dc->PushLayer(D2D1::LayerParameters1(D2D1::InfiniteRect(), clip.get(), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
                                               D2D1::IdentityMatrix(), static_cast<float>(opacity)),
                        nullptr);
        ++layers;
    }
    if (element->background.alpha > 0) p.fill(D2D1::RectF(0, 0, w, h), element->background);

    switch (element->kind)
    {
    case WSUElementText:
        if (!element->text.empty())
            if (auto drawing = text_layout(element->text, {0, 0, size.width, size.height})) text_draw(p.dc, *drawing, 1, false);
        break;
    case WSUElementShape:
        if (element->shape_path)
        {
            auto geometry = make_d2d_geometry(*element->shape_path.get(), element->even_odd);
            if (element->fill.kind != WSUPaintNone)
                if (auto brush = make_d2d_brush(p.dc, element->fill, size)) p.dc->FillGeometry(geometry.get(), brush.get());
            if (element->stroke.kind != WSUPaintNone)
            {
                auto style = make_d2d_stroke_style(element->stroke_style, element->dashes);
                auto outline = make_d2d_geometry(*element->shape_path.get(), false);
                if (style)
                    if (auto brush = make_d2d_brush(p.dc, element->stroke, size))
                        p.dc->DrawGeometry(outline.get(), brush.get(), static_cast<float>(element->stroke_style.line_width),
                                           style.get());
            }
        }
        break;
    case WSUElementImage:
        if (element->image)
            p.bitmap(*element->image.get(), D2D1::RectF(0, 0, w, h), element->tint,
                     element->interpolation == WSUImageInterpolationNone ? D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR
                     : element->interpolation == WSUImageInterpolationHigh ? D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC
                                                                           : D2D1_INTERPOLATION_MODE_LINEAR);
        break;
    case WSUElementCanvas:
        canvas_replay_into(p.dc, element);
        break;
    case WSUElementSwapChain:
        // The Metal shim's content: left transparent.
        break;
    default:
        if (element->control && element->kind != WSUElementScroll) draw_control(p, element, size.width, size.height);
        break;
    }

    // Children, at their frames, over the element; a scroll element's at its
    // offset, cut at its viewport.
    const WSUPoint shift = element_child_shift(element);
    if (element->kind == WSUElementScroll)
    {
        p.dc->SetTransform(to_target);
        p.dc->PushAxisAlignedClip(D2D1::RectF(0, 0, w, h), D2D1_ANTIALIAS_MODE_ALIASED);
    }
    for (Element *child : std::vector<Element *>(element->children))
    {
        if (child->hidden) continue;
        M child_to_target = M::Translation(static_cast<float>(child->frame.x - shift.x), static_cast<float>(child->frame.y - shift.y)) *
                            to_target;
        if (child->has_transform) child_to_target = to_matrix(d2d_matrix(child->transform)) * child_to_target;
        draw_shadow(p, child, child_to_target);
        draw_element(p, child, child_to_target);
    }
    if (element->kind == WSUElementScroll)
    {
        p.dc->SetTransform(to_target);
        p.dc->PopAxisAlignedClip();
    }
    p.dc->SetTransform(to_target);
    for (; layers > 0; --layers) p.dc->PopLayer();
}

int32_t pixels_for(double points, double scale)
{
    return std::max(0, static_cast<int32_t>(std::ceil(points * scale - 1e-6)));
}

} // namespace

} // namespace wsu

using namespace wsu;

extern "C" WSU_API WSUImage wsu_element_render_image(WSUElement handle, double scale)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return nullptr;
    if (!(scale > 0) || !std::isfinite(scale))
    {
        set_error(E_INVALIDARG, "wsu_element_render_image: the scale must be positive");
        return nullptr;
    }
    return guarded(__func__, WSUImage(nullptr), [&]() -> WSUImage {
        const WSUSize size = element_size(element);
        const int32_t width = pixels_for(size.width, scale), height = pixels_for(size.height, scale);
        if (width <= 0 || height <= 0)
        {
            set_error(E_INVALIDARG, "wsu_element_render_image: the element has no area to draw");
            return nullptr;
        }
        Ref<Element> keep(element);
        const bool dark = is_dark(element);
        Image *image = draw_image(width, height, scale, [&](ID2D1DeviceContext *dc) {
            dc->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            dc->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            Painter painter{dc, scale, palette(dark), dark};
            // The element in its own coordinates, without its own transform.
            draw_element(painter, element, M::Scale(static_cast<float>(scale), static_cast<float>(scale)));
        });
        return to_handle<WSUImage>(image);
    });
}
