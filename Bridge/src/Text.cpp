// Text.cpp: fonts, text measurement and text elements.
//
// Measurement and drawing share one code path. `decide_layout` chooses how
// the text is shown for an available size (shrink factor, line limit,
// truncation), measuring with a detached TextBlock; `apply_layout` puts that
// decision on a TextBlock. `wsu_text_measure` applies it to the measuring
// block and reads its desired size; a text element applies the same decision,
// for its frame, to the TextBlock it shows. Both blocks have the same fixed
// settings (`make_text_block`), so a text element given the measured size
// shows exactly what was measured.
#include "pch.h"
#include "Drawing.h"

using namespace winrt;

namespace wsu {

namespace {

/// A drawing block gets this much more room than its frame, so that float
/// rounding inside WinUI never wraps or trims text that was measured to fit.
constexpr double slack = 1.0 / 64.0;
constexpr double infinity = std::numeric_limits<double>::infinity();

com_ptr<IDWriteFontCollection> system_fonts()
{
    com_ptr<IDWriteFontCollection> collection;
    check_hresult(dwrite_factory()->GetSystemFontCollection(collection.put()));
    return collection;
}

bool family_installed(std::wstring const &name)
{
    UINT32 index = 0;
    BOOL exists = FALSE;
    return SUCCEEDED(system_fonts()->FindFamilyName(name.c_str(), &index, &exists)) && exists;
}

std::wstring first_installed(std::initializer_list<const wchar_t *> names)
{
    for (auto name : names)
        if (family_installed(name)) return name;
    return L"Segoe UI";
}

std::wstring resolve_family(WSUFontDesign design, double size)
{
    switch (design)
    {
    case WSUFontDesignMonospaced: return first_installed({L"Cascadia Mono", L"Consolas", L"Courier New"});
    case WSUFontDesignSerif: return first_installed({L"Cambria", L"Georgia", L"Times New Roman"});
    case WSUFontDesignRounded: // Windows has no rounded system face.
    case WSUFontDesignDefault:
    default:
        // Windows 11's UI face, in its optical size for the point size.
        return size >= 20 ? first_installed({L"Segoe UI Variable Display", L"Segoe UI"})
                          : first_installed({L"Segoe UI Variable Text", L"Segoe UI"});
    }
}

com_ptr<IDWriteFont> dwrite_font(Font const &font)
{
    auto collection = system_fonts();
    UINT32 index = 0;
    BOOL exists = FALSE;
    check_hresult(collection->FindFamilyName(font.family.c_str(), &index, &exists));
    if (!exists) throw hresult_error(E_INVALIDARG, L"the font family is not installed");
    com_ptr<IDWriteFontFamily> family;
    check_hresult(collection->GetFontFamily(index, family.put()));
    com_ptr<IDWriteFont> result;
    check_hresult(family->GetFirstMatchingFont(static_cast<DWRITE_FONT_WEIGHT>(font.description.weight),
                                               DWRITE_FONT_STRETCH_NORMAL,
                                               font.description.italic ? DWRITE_FONT_STYLE_ITALIC : DWRITE_FONT_STYLE_NORMAL,
                                               result.put()));
    return result;
}

Font *make_font(WSUFontDescription const &description)
{
    auto font = new Font();
    font->description = description;
    font->description.family = nullptr;
    font->requested_family = widen(description.family);
    font->family = font->requested_family.empty() ? resolve_family(description.design, description.size)
                                                  : font->requested_family;
    return font;
}

Font *default_font()
{
    static Font *font = [] {
        WSUFontDescription description{};
        description.size = 13; // AppKit's system font size
        description.weight = 400;
        return make_font(description);
    }();
    return font;
}

muxm::FontFamily xaml_family(Font &font)
{
    if (!font.xaml_family) font.xaml_family = muxm::FontFamily(font.family);
    return font.xaml_family;
}

// MARK: Layout decisions

struct TextLayout
{
    double scale = 1;
    int32_t max_lines = 0;
    bool single_line = false;
    bool trim = true;
    /// Clipping truncation: decided as tail truncation, then drawn with no
    /// ellipsis, cut off at the frame.
    bool clip = false;
    /// Set when head or middle truncation replaced the text.
    std::optional<TextSpec> truncated;
    /// With line spacing: the text's natural line height (each line's box is
    /// this plus the spacing) and how far the extra space puts the first
    /// line's glyphs below the top. See `settle_spacing`.
    double line_height = 0;
    double shift = 0;
};

void apply_layout(muxc::TextBlock const &block, TextSpec const &original, TextLayout const &layout)
{
    TextSpec const &spec = layout.truncated ? *layout.truncated : original;
    auto inlines = block.Inlines();
    inlines.Clear();
    bool first = true;
    for (auto const &run : spec.runs)
    {
        Font &font = *run.font.get();
        const double size = font.description.size * layout.scale;
        const winrt::Windows::UI::Text::FontWeight weight{static_cast<uint16_t>(std::clamp(font.description.weight, 1, 999))};
        const auto style = font.description.italic ? winrt::Windows::UI::Text::FontStyle::Italic
                                                   : winrt::Windows::UI::Text::FontStyle::Normal;
        if (first)
        {
            // The block's own font sets the height of empty lines.
            block.FontFamily(xaml_family(font));
            block.FontSize(size);
            block.FontWeight(weight);
            block.FontStyle(style);
            first = false;
        }
        muxd::Run element;
        element.Text(run.text);
        element.FontFamily(xaml_family(font));
        element.FontSize(size);
        element.FontWeight(weight);
        element.FontStyle(style);
        element.Foreground(muxm::SolidColorBrush(to_color(run.color)));
        auto decorations = winrt::Windows::UI::Text::TextDecorations::None;
        if (run.underline) decorations |= winrt::Windows::UI::Text::TextDecorations::Underline;
        if (run.strikethrough) decorations |= winrt::Windows::UI::Text::TextDecorations::Strikethrough;
        element.TextDecorations(decorations);
        // XAML spaces characters in thousandths of an em.
        element.CharacterSpacing(static_cast<int32_t>(std::lround(run.tracking / size * 1000.0)));
        if (font.description.monospaced_digits)
            muxd::Typography::SetNumeralAlignment(element, mux::FontNumeralAlignment::Tabular);
        inlines.Append(element);
    }
    switch (spec.options.alignment)
    {
    case WSUTextAlignmentCenter: block.TextAlignment(mux::TextAlignment::Center); break;
    case WSUTextAlignmentTrailing: block.TextAlignment(mux::TextAlignment::End); break;
    default: block.TextAlignment(mux::TextAlignment::Start); break;
    }
    block.TextWrapping(layout.single_line ? mux::TextWrapping::NoWrap : mux::TextWrapping::Wrap);
    block.MaxLines(layout.max_lines);
    block.TextTrimming(layout.trim && !layout.clip ? mux::TextTrimming::CharacterEllipsis : mux::TextTrimming::None);
    if (layout.line_height > 0)
    {
        block.LineStackingStrategy(mux::LineStackingStrategy::BlockLineHeight);
        block.LineHeight(layout.line_height + spec.options.line_spacing);
    }
    else
    {
        block.LineStackingStrategy(mux::LineStackingStrategy::MaxHeight);
        block.LineHeight(0);
    }
}

muxc::TextBlock &measurer()
{
    // Never destroyed: XAML may be gone by the time statics are.
    struct Holder { muxc::TextBlock block; };
    static auto holder = new Holder{make_text_block()};
    return holder->block;
}

/// Line spacing goes between lines only. XAML adds a line's spacing to
/// every line (each line box is the natural height plus the spacing) and
/// puts part of the extra above the glyphs. So the bridge measures the
/// natural line height, takes the spacing off the total once, and moves the
/// drawn text up by the part above the first line's glyphs.
void settle_spacing(TextSpec const &spec, TextLayout &layout)
{
    layout.line_height = 0;
    layout.shift = 0;
    if (!(spec.options.line_spacing > 0) || spec.empty()) return;
    auto &block = measurer();
    TextLayout natural = layout;
    natural.single_line = true;
    natural.max_lines = 1;
    natural.trim = false;
    apply_layout(block, spec, natural);
    block.Measure({std::numeric_limits<float>::infinity(), std::numeric_limits<float>::infinity()});
    const double height = block.DesiredSize().Height;
    const double baseline = block.BaselineOffset();
    natural.line_height = height;
    apply_layout(block, spec, natural);
    block.Measure({std::numeric_limits<float>::infinity(), std::numeric_limits<float>::infinity()});
    layout.line_height = height;
    layout.shift = std::max(0.0, block.BaselineOffset() - baseline);
}

/// The height XAML gives, less the spacing after the last line.
double spaced_height(TextSpec const &spec, TextLayout const &layout, double height)
{
    return layout.line_height > 0 && height > 0 ? std::max(0.0, height - spec.options.line_spacing) : height;
}

WSUSize measure(TextSpec const &spec, TextLayout const &original, double width)
{
    TextLayout layout = original;
    settle_spacing(spec, layout);
    auto &block = measurer();
    apply_layout(block, spec, layout);
    block.Measure({static_cast<float>(width), std::numeric_limits<float>::infinity()});
    auto size = block.DesiredSize();
    return {size.Width, spaced_height(spec, layout, size.Height)};
}

/// The text's height with every line shown, and with the line limit applied.
bool fits(TextSpec const &spec, TextLayout layout, WSUSize available)
{
    if (layout.single_line)
    {
        layout.trim = false;
        return measure(spec, layout, infinity).width <= available.width + 1e-6;
    }
    layout.trim = false;
    const int32_t limit = layout.max_lines;
    layout.max_lines = 0;
    const WSUSize all = measure(spec, layout, available.width);
    double allowed = available.height;
    if (limit > 0)
    {
        layout.max_lines = limit;
        allowed = std::min(allowed, measure(spec, layout, available.width).height);
    }
    return all.height <= allowed + 1e-6;
}

/// Head or middle truncation of a single line: the longest version of the
/// text with an ellipsis in place of what does not fit.
TextSpec truncate_text(TextSpec const &spec, TextLayout layout, double width, WSUTruncation mode)
{
    struct Piece { std::wstring text; size_t run; };
    std::vector<Piece> pieces;
    for (size_t r = 0; r < spec.runs.size(); ++r)
    {
        auto const &text = spec.runs[r].text;
        for (size_t i = 0; i < text.size(); ++i)
        {
            size_t length = (IS_HIGH_SURROGATE(text[i]) && i + 1 < text.size()) ? 2 : 1;
            pieces.push_back({text.substr(i, length), r});
            i += length - 1;
        }
    }
    const size_t total = pieces.size();
    auto build = [&](size_t keep) {
        TextSpec result;
        result.options = spec.options;
        size_t last_run = SIZE_MAX;
        auto add = [&](std::wstring const &text, size_t run) {
            if (run == last_run)
            {
                result.runs.back().text += text;
                return;
            }
            TextRunSpec piece = spec.runs[run];
            piece.text = text;
            result.runs.push_back(std::move(piece));
            last_run = run;
        };
        size_t head = 0, tail = 0;
        if (mode == WSUTruncationHead) tail = keep;
        else { head = (keep + 1) / 2; tail = keep / 2; }
        for (size_t i = 0; i < head; ++i) add(pieces[i].text, pieces[i].run);
        // The ellipsis takes the attributes of the text beside it, but the background of the text it stands for
        // (ruling T3): the character cut that was next to the text before it, or to the text after it at the head.
        const size_t ellipsis_run = head > 0 ? pieces[head - 1].run : (tail > 0 ? pieces[total - tail].run : pieces[0].run);
        const WSUColor behind = spec.runs[pieces[mode == WSUTruncationHead ? total - tail - 1 : head].run].background;
        if (std::memcmp(&behind, &spec.runs[ellipsis_run].background, sizeof behind) != 0)
        {
            last_run = SIZE_MAX;
            add(L"\x2026", ellipsis_run);
            result.runs.back().background = behind;
            last_run = SIZE_MAX;
        }
        else add(L"\x2026", ellipsis_run);
        for (size_t i = total - tail; i < total; ++i) add(pieces[i].text, pieces[i].run);
        return result;
    };
    if (total == 0) return spec;
    layout.trim = false;
    layout.truncated.reset();
    size_t low = 0, high = total - 1;
    while (low < high)
    {
        const size_t middle = (low + high + 1) / 2;
        if (measure(build(middle), layout, infinity).width <= width + 1e-6) low = middle;
        else high = middle - 1;
    }
    return build(low);
}

TextLayout decide_layout(TextSpec const &spec, WSUSize available)
{
    TextLayout layout;
    const int32_t limit = std::max(0, spec.options.line_limit);
    layout.single_line = limit == 1;
    layout.max_lines = limit;
    if (spec.empty()) return layout;

    // Shrink, in steps of 1%, to the largest scale that fits.
    const double minimum = spec.options.minimum_scale_factor;
    if (minimum > 0 && minimum < 1 && !fits(spec, layout, available))
    {
        const int low_step = static_cast<int>(std::ceil(minimum * 100.0));
        int low = low_step, high = 99;
        int best = low_step;
        while (low <= high)
        {
            const int middle = (low + high) / 2;
            TextLayout trial = layout;
            trial.scale = middle / 100.0;
            if (fits(spec, trial, available)) { best = middle; low = middle + 1; }
            else high = middle - 1;
        }
        layout.scale = best / 100.0;
    }

    // A finite height limits the lines shown, as AppKit truncates text that
    // does not fit its frame.
    if (!layout.single_line && std::isfinite(available.height))
    {
        TextLayout all = layout;
        all.trim = false;
        all.max_lines = 0;
        const double full = measure(spec, all, available.width).height;
        if (full > available.height + 1e-6)
        {
            TextLayout one = all;
            one.max_lines = 1;
            const double single = std::max(1.0, measure(spec, one, available.width).height);
            int32_t low = 1, high = std::max<int32_t>(1, static_cast<int32_t>(std::ceil(full / single)));
            if (limit > 0) high = std::min(high, limit);
            while (low < high)
            {
                const int32_t middle = (low + high + 1) / 2;
                TextLayout trial = all;
                trial.max_lines = middle;
                if (measure(spec, trial, available.width).height <= available.height + 1e-6) low = middle;
                else high = middle - 1;
            }
            layout.max_lines = low;
            if (low == 1) layout.single_line = true;
        }
    }

    const auto mode = spec.options.truncation;
    layout.clip = mode == WSUTruncationClip;
    if (layout.single_line && (mode == WSUTruncationHead || mode == WSUTruncationMiddle) && std::isfinite(available.width))
    {
        TextLayout natural = layout;
        natural.trim = false;
        if (measure(spec, natural, infinity).width > available.width + 1e-6)
            layout.truncated = truncate_text(spec, layout, available.width, mode);
    }
    settle_spacing(spec, layout);
    return layout;
}

double round_up(double value)
{
    // To 1/256 point, which floats hold exactly, so the size survives the
    // trip through the shim and back.
    return std::ceil(value * 256.0 - 1e-9) / 256.0;
}

} // namespace

IDWriteFactory *dwrite_factory()
{
    static com_ptr<IDWriteFactory> factory = [] {
        com_ptr<IDWriteFactory> result;
        check_hresult(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                                          reinterpret_cast<::IUnknown **>(result.put())));
        return result;
    }();
    return factory.get();
}

muxc::TextBlock make_text_block()
{
    muxc::TextBlock block;
    // Sizes are exact and do not follow the system text-size setting, so
    // that measurement and drawing agree; the shim scales fonts itself.
    block.UseLayoutRounding(false);
    block.IsTextScaleFactorEnabled(false);
    block.OpticalMarginAlignment(mux::OpticalMarginAlignment::None);
    block.TextLineBounds(mux::TextLineBounds::Full);
    block.IsHitTestVisible(false);
    block.TextWrapping(mux::TextWrapping::Wrap);
    return block;
}

TextSpec make_text_spec(const char *text, const WSUTextRun *runs, int32_t run_count,
                        const WSUTextLayoutOptions *options)
{
    TextSpec spec;
    if (options) spec.options = *options;
    else spec.options.minimum_scale_factor = 1;
    if (!(spec.options.minimum_scale_factor > 0) || spec.options.minimum_scale_factor > 1)
        spec.options.minimum_scale_factor = 1;
    if (!(spec.options.line_spacing >= 0)) spec.options.line_spacing = 0;

    const size_t length = text ? std::strlen(text) : 0;
    if (length == 0) return spec;
    if (!runs || run_count <= 0)
    {
        TextRunSpec run;
        run.text = widen(text, length);
        run.font = Ref<Font>(default_font());
        // Text with no runs takes the theme's text colour.
        const bool dark = app().theme == WSUThemeDark || (app().theme == WSUThemeSystem && system_is_dark());
        run.color = dark ? WSUColor{1, 1, 1, 1} : WSUColor{0, 0, 0, 1};
        spec.runs.push_back(std::move(run));
        return spec;
    }
    size_t offset = 0;
    size_t total = 0;
    for (int32_t i = 0; i < run_count; ++i) total += runs[i].length;
    for (int32_t i = 0; i < run_count && offset < length; ++i)
    {
        size_t count = std::min(runs[i].length, length - offset);
        // The last run covers whatever the lengths left out.
        if (i == run_count - 1) count = length - offset;
        if (count == 0) continue;
        TextRunSpec run;
        run.text = widen(text + offset, count);
        Font *font = runs[i].font ? from_handle<Font>(runs[i].font, "text run") : nullptr;
        run.font = Ref<Font>(font ? font : default_font());
        run.color = runs[i].color;
        run.underline = runs[i].underline;
        run.strikethrough = runs[i].strikethrough;
        run.tracking = std::isfinite(runs[i].tracking) ? runs[i].tracking : 0;
        run.background = runs[i].background;
        spec.runs.push_back(std::move(run));
        offset += count;
    }
    if (total != length)
        set_error(E_INVALIDARG, "text runs cover %zu bytes but the text has %zu; the last run was stretched to fit",
                  total, length);
    return spec;
}

WSUSize layout_text_block(muxc::TextBlock const &block, TextSpec const &spec, WSUSize available)
{
    auto layout = decide_layout(spec, available);
    // Clipped text measures as tail truncation does.
    layout.clip = false;
    apply_layout(block, spec, layout);
    block.Measure({static_cast<float>(available.width), std::numeric_limits<float>::infinity()});
    auto size = block.DesiredSize();
    return {size.Width, spaced_height(spec, layout, size.Height)};
}

TextPlan plan_text(TextSpec const &spec, WSUSize frame)
{
    // The decision text_element_update applies for a frame of this size.
    const WSUSize available{std::max(0.0, frame.width) + slack, std::max(0.0, frame.height) + slack};
    TextPlan plan;
    plan.width = available.width;
    if (spec.empty()) return plan;
    auto layout = decide_layout(spec, available);
    plan.shown = layout.truncated ? *layout.truncated : spec;
    plan.scale = layout.scale;
    plan.max_lines = layout.max_lines;
    plan.single_line = layout.single_line;
    plan.trim = layout.trim && !layout.clip;
    plan.line_height = layout.line_height;
    if (!(plan.line_height > 0))
    {
        // A line's natural height, as wsu_text_baselines measures it.
        TextLayout one = layout;
        one.single_line = true;
        one.max_lines = 1;
        one.trim = false;
        plan.line_height = measure(spec, one, infinity).height;
    }
    // Where the drawn text's first baseline is, as wsu_text_baselines finds it.
    auto &block = measurer();
    apply_layout(block, spec, layout);
    block.Measure({static_cast<float>(available.width), std::numeric_limits<float>::infinity()});
    plan.first_baseline = block.BaselineOffset() - layout.shift;
    return plan;
}

LineBox text_line_box(Font &font, double size)
{
    static std::map<std::tuple<std::wstring, int32_t, bool, double>, LineBox> known;
    const auto key = std::make_tuple(font.family, font.description.weight, font.description.italic, size);
    if (auto found = known.find(key); found != known.end()) return found->second;
    TextSpec one;
    TextRunSpec run;
    run.text = L"x";
    run.font = Ref<Font>(&font);
    run.color = {0, 0, 0, 1};
    one.runs.push_back(std::move(run));
    TextLayout layout;
    layout.single_line = true;
    layout.max_lines = 1;
    layout.trim = false;
    layout.scale = font.description.size > 0 ? size / font.description.size : 1;
    auto &block = measurer();
    apply_layout(block, one, layout);
    block.Measure({std::numeric_limits<float>::infinity(), std::numeric_limits<float>::infinity()});
    const LineBox box{block.BaselineOffset(), block.DesiredSize().Height};
    known.emplace(key, box);
    return box;
}

/// A text element's runs' backgrounds: rectangles under its text block,
/// where a canvas draws them for the same text in the same frame
/// (place_backgrounds). A highlighter of the text block would follow the
/// block's own lines, but it fills the line spacing too, and the room above
/// the first line that the spacing adds, and the white space a line ends in
/// beyond the text's width (note 179).
static void text_backgrounds_update(Element *element)
{
    auto const &runs = element->text.runs;
    std::shared_ptr<TextDrawing> drawing;
    if (std::any_of(runs.begin(), runs.end(), [](TextRunSpec const &run) { return run.background.alpha > 0; }))
        drawing = text_layout(element->text, {0, 0, std::max(0.0, element->frame.width), std::max(0.0, element->frame.height)});
    auto children = element->host.Children();
    if (!drawing || drawing->backgrounds.empty())
    {
        uint32_t index = 0;
        if (element->text_backgrounds && children.IndexOf(element->text_backgrounds, index)) children.RemoveAt(index);
        element->text_backgrounds = nullptr;
        return;
    }
    if (!element->text_backgrounds)
    {
        muxc::Canvas layer;
        layer.IsHitTestVisible(false);
        layer.UseLayoutRounding(false);
        uint32_t index = 0;
        if (!children.IndexOf(element->content, index)) index = 0;
        children.InsertAt(index, layer);
        element->text_backgrounds = layer;
    }
    auto rectangles = element->text_backgrounds.Children();
    rectangles.Clear();
    for (auto const &background : drawing->backgrounds)
    {
        muxs::Rectangle rectangle;
        rectangle.IsHitTestVisible(false);
        rectangle.UseLayoutRounding(false);
        rectangle.Width(background.rect.right - background.rect.left);
        rectangle.Height(background.rect.bottom - background.rect.top);
        rectangle.Fill(muxm::SolidColorBrush(to_color(background.color)));
        muxc::Canvas::SetLeft(rectangle, background.rect.left);
        muxc::Canvas::SetTop(rectangle, background.rect.top);
        rectangles.Append(rectangle);
    }
    // Clipped text is cut off at the frame's edge, and so is what is behind it.
    if (drawing->clip)
    {
        muxm::RectangleGeometry frame;
        frame.Rect({0, 0, static_cast<float>(std::max(0.0, element->frame.width)),
                    static_cast<float>(std::max(0.0, element->frame.height))});
        element->text_backgrounds.Clip(frame);
    }
    else
    {
        element->text_backgrounds.Clip(nullptr);
    }
}

void text_element_update(Element *element)
{
    auto block = element->content.as<muxc::TextBlock>();
    const WSUSize available{std::max(0.0, element->frame.width) + slack, std::max(0.0, element->frame.height) + slack};
    block.Width(available.width);
    text_backgrounds_update(element);
    if (element->text.empty())
    {
        block.Inlines().Clear();
        block.Clip(nullptr);
        return;
    }
    auto layout = decide_layout(element->text, available);
    apply_layout(block, element->text, layout);
    // With line spacing, the first line's glyphs start at the frame's top.
    muxc::Canvas::SetTop(block, -layout.shift);
    // Clipped text is cut off at the frame's edge, with no ellipsis.
    if (layout.clip)
    {
        muxm::RectangleGeometry frame;
        frame.Rect({0, static_cast<float>(layout.shift), static_cast<float>(std::max(0.0, element->frame.width)),
                    static_cast<float>(std::max(0.0, element->frame.height))});
        block.Clip(frame);
    }
    else
    {
        block.Clip(nullptr);
    }
}

} // namespace wsu

using namespace wsu;

// MARK: Fonts

extern "C" WSU_API WSUFont wsu_font_create(const WSUFontDescription *description)
{
    if (!description)
    {
        set_error(E_INVALIDARG, "wsu_font_create: the description is NULL");
        return nullptr;
    }
    if (!(description->size > 0) || !std::isfinite(description->size))
    {
        set_error(E_INVALIDARG, "wsu_font_create: the size must be positive");
        return nullptr;
    }
    return guarded(__func__, WSUFont(nullptr), [&]() -> WSUFont {
        WSUFontDescription normalized = *description;
        normalized.weight = std::clamp(normalized.weight == 0 ? 400 : normalized.weight, 1, 999);
        std::unique_ptr<Font> font(make_font(normalized));
        if (!font->requested_family.empty() && !family_installed(font->requested_family))
        {
            set_error(E_INVALIDARG, "wsu_font_create: the font family \"%s\" is not installed", description->family);
            return nullptr;
        }
        return to_handle<WSUFont>(font.release());
    });
}

extern "C" WSU_API void wsu_font_metrics(WSUFont handle, WSUFontMetrics *out)
{
    if (!out)
    {
        set_error(E_INVALIDARG, "wsu_font_metrics: out is NULL");
        return;
    }
    *out = {};
    auto font = from_handle<Font>(handle, __func__);
    if (!font) return;
    guarded_void(__func__, [&] {
        DWRITE_FONT_METRICS metrics{};
        dwrite_font(*font)->GetMetrics(&metrics);
        const double scale = font->description.size / metrics.designUnitsPerEm;
        out->ascent = metrics.ascent * scale;
        out->descent = metrics.descent * scale;
        out->leading = metrics.lineGap * scale;
        out->cap_height = metrics.capHeight * scale;
        out->x_height = metrics.xHeight * scale;
        out->line_height = (metrics.ascent + metrics.descent + metrics.lineGap) * scale;
    });
}

// MARK: Text

extern "C" WSU_API WSUSize wsu_text_measure(const char *text, const WSUTextRun *runs, int32_t run_count,
                                            const WSUTextLayoutOptions *options, WSUSize proposed)
{
    WSU_UI_THREAD();
    if (!app().launched)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_text_measure: WinUI is not running yet");
        return {};
    }
    return guarded(__func__, WSUSize{}, [&]() -> WSUSize {
        auto spec = make_text_spec(text, runs, run_count, options);
        if (spec.empty()) return {0, 0};
        WSUSize available{std::isnan(proposed.width) ? infinity : std::max(0.0, proposed.width),
                          std::isnan(proposed.height) ? infinity : std::max(0.0, proposed.height)};
        auto size = layout_text_block(measurer(), spec, available);
        return {round_up(size.width), round_up(size.height)};
    });
}

extern "C" WSU_API WSUStatus wsu_text_baselines(const char *text, const WSUTextRun *runs, int32_t run_count,
                                                const WSUTextLayoutOptions *options, WSUSize proposed,
                                                double *first_baseline, double *last_baseline)
{
    WSU_UI_THREAD();
    if (!first_baseline || !last_baseline)
    {
        set_error(E_INVALIDARG, "wsu_text_baselines: the outputs must not be NULL");
        return E_INVALIDARG;
    }
    *first_baseline = *last_baseline = 0;
    if (!app().launched)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_text_baselines: WinUI is not running yet");
        return E_ILLEGAL_METHOD_CALL;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto spec = make_text_spec(text, runs, run_count, options);
        if (spec.empty()) return 0;
        const WSUSize available{std::isnan(proposed.width) ? infinity : std::max(0.0, proposed.width),
                                std::isnan(proposed.height) ? infinity : std::max(0.0, proposed.height)};
        // Laid out exactly as wsu_text_measure lays it out.
        auto layout = decide_layout(spec, available);
        auto &block = measurer();
        apply_layout(block, spec, layout);
        block.Measure({static_cast<float>(available.width), std::numeric_limits<float>::infinity()});
        const double total = spaced_height(spec, layout, block.DesiredSize().Height);
        const double first = block.BaselineOffset() - layout.shift;
        // Lines stack at the text's line height (plus the spacing between
        // them), so the last baseline is the first moved down by everything
        // below the first line.
        TextLayout one_line = layout;
        one_line.single_line = true;
        one_line.max_lines = 1;
        one_line.trim = false;
        const double line = measure(spec, one_line, infinity).height;
        const double last = first + std::max(0.0, total - line);        *first_baseline = first;
        *last_baseline = last;
        return 0;
    });
}

extern "C" WSU_API void wsu_text_set(WSUElement handle, const char *text, const WSUTextRun *runs, int32_t run_count,
                                     const WSUTextLayoutOptions *options)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    if (element->kind != WSUElementText)
    {
        set_error(E_INVALIDARG, "wsu_text_set: the element is not a text element");
        return;
    }
    guarded_void(__func__, [&] {
        element->text = make_text_spec(text, runs, run_count, options);
        // Text with no runs is in its window's text colour, or the
        // application's for an element in no window yet (note 149).
        if ((!runs || run_count <= 0) && element->text.runs.size() == 1)
            element->text.runs[0].color = element_is_dark(element) ? WSUColor{1, 1, 1, 1} : WSUColor{0, 0, 0, 1};
        text_element_update(element);
    });
}

extern "C" WSU_API void wsu_text_set_selectable(WSUElement handle, bool selectable)
{
    WSU_UI_THREAD();
    auto element = from_handle<Element>(handle, __func__);
    if (!element) return;
    if (element->kind != WSUElementText)
    {
        set_error(E_INVALIDARG, "wsu_text_set_selectable: the element is not a text element");
        return;
    }
    guarded_void(__func__, [&] {
        element->selectable = selectable;
        auto block = element->content.as<muxc::TextBlock>();
        block.IsTextSelectionEnabled(selectable);
        block.IsHitTestVisible(selectable);
    });
}

extern "C" WSU_API WSUStatus wsu_text_line_rect(const char *text, const WSUTextRun *runs, int32_t run_count,
                                                const WSUTextLayoutOptions *options, WSUSize proposed, int32_t index,
                                                WSURect *out)
{
    WSU_UI_THREAD();
    if (!out)
    {
        set_error(E_INVALIDARG, "wsu_text_line_rect: out is NULL");
        return E_INVALIDARG;
    }
    *out = {};
    if (!app().launched)
    {
        set_error(E_ILLEGAL_METHOD_CALL, "wsu_text_line_rect: WinUI is not running yet");
        return E_ILLEGAL_METHOD_CALL;
    }
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto spec = make_text_spec(text, runs, run_count, options);
        if (spec.empty()) return 0;
        const bool finite_width = std::isfinite(proposed.width);
        const double width = finite_width ? std::max(0.0, proposed.width) : infinity;
        const double height = std::isfinite(proposed.height) ? std::max(0.0, proposed.height) : infinity;
        // Laid out as a text element of that size lays it out, with
        // DirectWrite (as a canvas draws it), its lines at the start: where
        // the alignment puts each line is worked out below from its width.
        TextSpec leading = spec;
        leading.options.alignment = WSUTextAlignmentLeading;
        // A frame wide enough for any line stands for an unlimited width.
        const double frame_width = finite_width ? width : 1.0e6;
        auto drawing = text_layout(leading, {0, 0, frame_width, std::isfinite(height) ? height : 1.0e6});
        if (!drawing) return 0;
        auto &layout = drawing->layout;
        UINT32 count = 0;
        layout->GetLineMetrics(nullptr, 0, &count);
        std::vector<DWRITE_LINE_METRICS> lines(count);
        if (count) check_hresult(layout->GetLineMetrics(lines.data(), count, &count));
        if (lines.empty()) return 0;
        // The lines kept: those the line limit, or the height, leaves.
        size_t kept = lines.size();
        if (drawing->plan.max_lines > 0) kept = std::min(kept, static_cast<size_t>(drawing->plan.max_lines));
        // Each line's text: its characters without trailing white space and
        // its break, as alignment places it.
        struct Line
        {
            UINT32 start, length;
            double top, height, text_width;
        };
        std::vector<Line> placed;
        const double spacing = drawing->plan.shown.options.line_spacing;
        UINT32 position = 0;
        double top = 0;
        for (size_t i = 0; i < kept; ++i)
        {
            auto const &metrics = lines[i];
            const UINT32 visible = metrics.length - std::min(metrics.length, metrics.trailingWhitespaceLength);
            double text_width = 0;
            if (visible > 0)
            {
                UINT32 hits = 0;
                layout->HitTestTextRange(position, visible, 0, 0, nullptr, 0, &hits);
                std::vector<DWRITE_HIT_TEST_METRICS> ranges(hits);
                if (hits) check_hresult(layout->HitTestTextRange(position, visible, 0, 0, ranges.data(), hits, &hits));
                double left = INFINITY, right = -INFINITY;
                for (auto const &r : ranges)
                {
                    left = std::min(left, static_cast<double>(r.left));
                    right = std::max(right, static_cast<double>(r.left + r.width));
                }
                if (right > left) text_width = right - left;
            }
            // A line's height without the spacing after it; lines of
            // different heights where the text element puts them.
            double line_top = top, line_height = std::max(0.0, metrics.height - (spacing > 0 ? spacing : 0));
            if (i < drawing->lines.size())
            {
                line_top = drawing->lines[i].top;
                line_height = drawing->lines[i].height;
            }
            placed.push_back({position, metrics.length, line_top, line_height, text_width});
            position += metrics.length;
            top += metrics.height;
        }
        // The text is as wide as a finite proposal, or else its widest line.
        double container = width;
        if (!finite_width)
        {
            container = 0;
            for (auto const &line : placed) container = std::max(container, line.text_width);
        }
        // The line holding the character: a line break is on the line it
        // ends; the end of the text is on the last line; a character in a
        // line cut off is on the last line kept. Head or middle truncation
        // shows one line, which holds everything.
        size_t which = placed.size() - 1;
        const bool truncated = drawing->plan.shown.runs.size() != spec.runs.size() ||
                               [&] {
                                   for (size_t i = 0; i < spec.runs.size(); ++i)
                                       if (spec.runs[i].text != drawing->plan.shown.runs[i].text) return true;
                                   return false;
                               }();
        if (!truncated && index >= 0)
        {
            for (size_t i = 0; i < placed.size(); ++i)
            {
                if (static_cast<UINT32>(index) < placed[i].start + placed[i].length)
                {
                    which = i;
                    break;
                }
            }
        }
        Line line = placed[which];
        // A final line break leaves an empty last line, which DirectWrite
        // may not report: the end of the text is on it.
        std::wstring all;
        for (auto const &run : spec.runs) all += run.text;
        if (!truncated && index >= static_cast<int32_t>(all.size()) && !all.empty() && all.back() == L'\n' &&
            placed.size() == lines.size() && line.start + line.length >= all.size() && line.length > 0 &&
            (drawing->plan.max_lines <= 0 || placed.size() < static_cast<size_t>(drawing->plan.max_lines)))
        {
            line = {static_cast<UINT32>(all.size()), 0, line.top + line.height + (spacing > 0 ? spacing : 0), line.height, 0};
        }
        double x = 0;
        switch (spec.options.alignment)
        {
        case WSUTextAlignmentCenter: x = (container - line.text_width) / 2; break;
        case WSUTextAlignmentTrailing: x = container - line.text_width; break;
        default: break;
        }
        *out = {x, line.top, line.text_width, line.height};
        return 0;
    });
}
