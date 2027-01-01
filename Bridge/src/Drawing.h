// Drawing.h: the Direct2D and DirectWrite drawing that canvases (Canvas.cpp),
// the synchronous render of an element (RenderImage.cpp) and the line
// rectangles of laid-out text (Text.cpp) share. Everything here draws on the
// bridge's own Direct3D device, the one canvases use.
#pragma once

#include "Internal.h"

namespace wsu {

/// A colour as Direct2D takes it, quantised to 8 bits as XAML's colours are,
/// so that the same colour draws the same.
D2D1_COLOR_F d2d_color(WSUColor color);
/// The interface's transform as Direct2D's (row vectors).
D2D1_MATRIX_3X2_F d2d_matrix(WSUTransform const &t);

/// Text laid out with DirectWrite exactly as a text element with a frame of
/// `bounds`' size shows it (plan_text), its top-left corner at the bounds'.
struct TextDrawing
{
    winrt::com_ptr<IDWriteTextLayout> layout;
    /// Where the layout's top-left corner goes.
    D2D1_POINT_2F origin{};
    struct Span
    {
        DWRITE_TEXT_RANGE range;
        WSUColor color;
    };
    std::vector<Span> spans;
    uint64_t generation = 0;
    std::vector<winrt::com_ptr<ID2D1SolidColorBrush>> brushes;
    /// Clipping truncation: nothing is drawn outside `clip_rect`.
    bool clip = false;
    D2D1_RECT_F clip_rect{};
    /// What plan_text decided, for the line queries.
    TextPlan plan;
    /// Lines of different heights. DirectWrite stacks a layout's lines at
    /// one pitch, where a text element without line spacing makes each line
    /// as high as its own fonts need (text_line_box). Then the layout's
    /// lines are `pitch` apart, their baselines `baseline` below each band's
    /// top, far enough apart that no line's ink reaches a neighbour's band,
    /// and each line is drawn from its band to where the text element puts
    /// it: `lines`, from the text's top. Empty when the layout's own lines
    /// are where the text element's are.
    struct Line
    {
        double top, baseline, height;
    };
    std::vector<Line> lines;
    double pitch = 0, baseline = 0;
    /// The runs' backgrounds, measured from `corner`, the text's top-left:
    /// each as wide as its run is on one line and as high as that line
    /// where the text element puts it, without the line spacing. They are
    /// under all of the text. The ellipsis of a line that is cut has the
    /// background of the text it stands for.
    struct Background
    {
        D2D1_RECT_F rect;
        WSUColor color;
    };
    std::vector<Background> backgrounds;
    std::vector<winrt::com_ptr<ID2D1SolidColorBrush>> background_brushes;
    D2D1_POINT_2F corner{};
};
/// NULL for text with nothing to show.
std::shared_ptr<TextDrawing> text_layout(TextSpec const &spec, WSURect bounds);
/// Draws the text at the context's current transform. `cache` keeps the
/// brushes on the drawing for the bridge's own device.
void text_draw(ID2D1DeviceContext *context, TextDrawing &text, float opacity, bool cache);

/// A brush for `paint` over a frame or canvas of `bounds`: make_brush's
/// rules in Direct2D.
winrt::com_ptr<ID2D1Brush> make_d2d_brush(ID2D1DeviceContext *context, PaintSpec const &paint, WSUSize bounds);
/// A stroke style as shapes and canvases take it: dashes in multiples of the
/// line width, the miter limit as Core Graphics means it (passed to Direct2D
/// doubled, note 109). Null when nothing is stroked.
winrt::com_ptr<ID2D1StrokeStyle1> make_d2d_stroke_style(WSUStrokeStyle const &style, std::vector<double> const &dashes);

/// Replays a canvas element's shown list at the context's current
/// transform, with resources made for this replay only.
void canvas_replay_into(ID2D1DeviceContext *context, Element *element);

/// Draws into a new image of `width` by `height` pixels at `scale` pixels
/// per point on the bridge's own device, before returning. `draw` gets the
/// context, cleared, with an identity transform.
Image *draw_image(int32_t width, int32_t height, double scale, std::function<void(ID2D1DeviceContext *)> const &draw);

/// Whether the element is shown dark: its window's theme, or the
/// application's for an element in no window (note 149). (Graphics.cpp)
bool element_is_dark(Element const *element);
/// The solid a material paint falls back to, in the element's theme.
WSUColor material_color_for(int32_t thickness, Element const *element);
/// A material paint as that solid, for the element; any other paint as it is.
PaintSpec paint_for(PaintSpec const &paint, Element const *element);

/// What a shape, image, container or canvas element covers, blurred and
/// tinted as its drop shadow, at `scale`: BGRA8 premultiplied pixels whose
/// top-left corner is `origin` in the element's coordinates (Graphics.cpp).
std::vector<uint8_t> element_shadow_pixels(Element *element, double scale, WSUPoint &origin, int32_t &width,
                                           int32_t &height);

} // namespace wsu
