// Fields.cpp: text fields, secure fields and editors (work package 3.14A).
//
// A text field and an editor are WinUI TextBoxes (an editor accepts returns
// and wraps); a secure field is a PasswordBox. Offsets are UTF-16 units, as
// TextBox counts them. A TextBox keeps line breaks as "\r"; the shim sees
// "\n", one unit either way, so offsets agree.
//
// User edits are reported in the header's order: `editing_changed(true)`
// when no edit is open, `text_changed`, `selection_changed`. TextBox raises
// SelectionChanged, TextChanging and TextChanged in an order of its own, so
// every one of them compares the box with what the shim last knows and
// reports the difference in that order.
#include "pch.h"
#include "Controls.h"

using namespace winrt;

namespace wsu {

namespace {

using VK = winrt::Windows::System::VirtualKey;

/// "\r\n" becomes "\n", as a TextBox would make it one break.
std::wstring normalized(const char *utf8)
{
    std::wstring text = utf8 ? widen(utf8) : std::wstring();
    std::wstring result;
    result.reserve(text.size());
    for (size_t i = 0; i < text.size(); ++i)
    {
        if (text[i] == L'\r' && i + 1 < text.size() && text[i + 1] == L'\n') continue;
        result.push_back(text[i]);
    }
    return result;
}

std::wstring current_text(ControlState const &s)
{
    if (s.password_box) return std::wstring(s.password_box.Password());
    std::wstring text(s.text_box.Text());
    std::replace(text.begin(), text.end(), L'\r', L'\n');
    return text;
}

void current_selection(ControlState const &s, int32_t &location, int32_t &length)
{
    if (s.text_box)
    {
        location = s.text_box.SelectionStart();
        length = s.text_box.SelectionLength();
        return;
    }
    // A PasswordBox does not tell: the shim's last selection, kept in the text.
    const auto count = static_cast<int32_t>(current_text(s).size());
    location = std::clamp(s.known_location, 0, count);
    length = std::clamp(s.known_length, 0, count - location);
}

/// Reports what the user changed since the shim last knew, in the header's order.
void report_user_changes(ControlState &s)
{
    std::wstring text = current_text(s);
    if (text != s.known_text)
    {
        if (!s.editable && s.password_box)
        {
            // A PasswordBox cannot be read-only: a change is undone instead.
            Programmatic scope(s);
            s.password_box.Password(s.known_text);
            return;
        }
        if (s.password_box)
        {
            // A PasswordBox does not tell where its insertion point is. An
            // edit replaces one span, and leaves the insertion point after
            // what replaced it: where the old and new text agree again.
            std::wstring const &old = s.known_text;
            size_t prefix = 0, suffix = 0;
            const size_t shorter = std::min(old.size(), text.size());
            while (prefix < shorter && old[prefix] == text[prefix]) ++prefix;
            while (suffix < shorter - prefix && old[old.size() - 1 - suffix] == text[text.size() - 1 - suffix]) ++suffix;
            s.known_location = static_cast<int32_t>(text.size() - suffix);
            s.known_length = 0;
        }
        if (!s.editing)
        {
            s.editing = true;
            if (s.callbacks.editing_changed) s.callbacks.editing_changed(s.callbacks.context, true);
        }
        s.known_text = text;
        s.look++;
        if (s.callbacks.text_changed) s.callbacks.text_changed(s.callbacks.context, narrow(text).c_str());
        if (s.password_box && s.callbacks.selection_changed)
            s.callbacks.selection_changed(s.callbacks.context, s.known_location, s.known_length);
        if (s.password_box) return;
    }
    if (!s.text_box || !s.element) return;
    int32_t location = 0, length = 0;
    current_selection(s, location, length);
    if (location == s.known_location && length == s.known_length) return;
    s.known_location = location;
    s.known_length = length;
    if (s.callbacks.selection_changed) s.callbacks.selection_changed(s.callbacks.context, location, length);
}

void end_editing(ControlState &s)
{
    if (!s.editing) return;
    s.editing = false;
    if (s.callbacks.editing_changed) s.callbacks.editing_changed(s.callbacks.context, false);
}

bool is_command_key(VK key)
{
    switch (key)
    {
    case VK::Enter:
    case VK::Escape:
    case VK::Tab:
    case VK::Left:
    case VK::Up:
    case VK::Right:
    case VK::Down:
    case VK::Home:
    case VK::End:
    case VK::PageUp:
    case VK::PageDown: return true;
    default: return false;
    }
}

/// The key event a key routed to the field makes, as Input.cpp makes them.
void fill_key_event(WSUKeyEvent &event, muxi::KeyRoutedEventArgs const &args, std::string &characters,
                    std::string &unmodified)
{
    const auto key = static_cast<uint32_t>(args.Key());
    const auto status = args.KeyStatus();
    event.virtual_key = key;
    event.scan_code = status.ScanCode;
    event.modifiers = modifiers_now();
    event.is_repeat = status.WasKeyDown;
    event.timestamp = input_key_timestamp(key, true);
    BYTE state[256] = {};
    keyboard_state_now(state);
    HKL layout = GetKeyboardLayout(0);
    wchar_t buffer[8] = {};
    int count = ToUnicodeEx(key, status.ScanCode, state, buffer, 8, 4, layout);
    characters = count > 0 ? narrow(std::wstring_view(buffer, static_cast<size_t>(count))) : std::string();
    BYTE shift_only[256] = {};
    shift_only[VK_SHIFT] = state[VK_SHIFT];
    shift_only[VK_LSHIFT] = state[VK_LSHIFT];
    shift_only[VK_RSHIFT] = state[VK_RSHIFT];
    count = ToUnicodeEx(key, status.ScanCode, shift_only, buffer, 8, 4, layout);
    unmodified = count > 0 ? narrow(std::wstring_view(buffer, static_cast<size_t>(count))) : std::string();
    event.characters = characters.c_str();
    event.characters_ignoring_modifiers = unmodified.c_str();
}

/// Lightweight styling (resources the template reads) for plain fields and
/// the text colour; the template is applied again to read them.
void apply_resources(ControlState &s)
{
    auto control = s.view.as<muxc::Control>();
    auto resources = control.Resources();
    resources.Clear();
    auto put = [&](const wchar_t *key, wf::IInspectable const &value) { resources.Insert(box_value(key), value); };
    if (s.plain)
    {
        const muxm::SolidColorBrush clear(winrt::Windows::UI::Color{0, 0, 0, 0});
        for (auto key : {L"TextControlBackground", L"TextControlBackgroundPointerOver", L"TextControlBackgroundFocused",
                         L"TextControlBackgroundDisabled", L"TextControlBorderBrush", L"TextControlBorderBrushPointerOver",
                         L"TextControlBorderBrushFocused", L"TextControlBorderBrushDisabled"})
            put(key, clear);
        // The style's own setters were read before: these replace them.
        control.BorderThickness({0, 0, 0, 0});
        control.Background(clear);
        control.BorderBrush(clear);
    }
    else
    {
        control.ClearValue(muxc::Control::BorderThicknessProperty());
        control.ClearValue(muxc::Control::BackgroundProperty());
        control.ClearValue(muxc::Control::BorderBrushProperty());
    }
    if (s.has_text_color)
    {
        const muxm::SolidColorBrush brush(to_color(s.text_color));
        for (auto key : {L"TextControlForeground", L"TextControlForegroundPointerOver", L"TextControlForegroundFocused"})
            put(key, brush);
        control.Foreground(brush);
    }
    else
    {
        control.ClearValue(muxc::Control::ForegroundProperty());
    }
    reread_theme_resources(control);
}

/// The text insets the shim set, as padding inside the field's border, so
/// that the text is exactly that far from the field's edge; or the
/// template's own padding.
void apply_padding(ControlState &s)
{
    auto control = s.view.as<muxc::Control>();
    if (!s.has_text_insets)
    {
        control.ClearValue(muxc::Control::PaddingProperty());
        return;
    }
    const auto border = control.BorderThickness();
    auto less = [](double inset, double edge) { return std::max(0.0, inset - edge); };
    control.Padding({less(s.text_insets.leading, border.Left), less(s.text_insets.top, border.Top),
                     less(s.text_insets.trailing, border.Right), less(s.text_insets.bottom, border.Bottom)});
}

/// An editor's wrapping and scroll bars.
void apply_wrapping(ControlState &s)
{
    if (!s.text_box || s.kind != WSUElementTextEditor) return;
    using SBV = muxc::ScrollBarVisibility;
    s.text_box.TextWrapping(s.wraps ? mux::TextWrapping::Wrap : mux::TextWrapping::NoWrap);
    // A hidden scroll bar does not stop scrolling. Wrapped lines never run
    // past the width, so the horizontal one shows only without wrapping.
    if (s.wraps)
    {
        s.text_box.ClearValue(muxc::ScrollViewer::HorizontalScrollModeProperty());
        muxc::ScrollViewer::SetHorizontalScrollBarVisibility(s.text_box, SBV::Hidden);
    }
    else
    {
        muxc::ScrollViewer::SetHorizontalScrollMode(s.text_box, muxc::ScrollMode::Enabled);
        muxc::ScrollViewer::SetHorizontalScrollBarVisibility(s.text_box, s.shows_horizontal_scroller ? SBV::Auto : SBV::Hidden);
    }
    muxc::ScrollViewer::SetVerticalScrollBarVisibility(s.text_box, s.shows_vertical_scroller ? SBV::Auto : SBV::Hidden);
}

void apply_font(ControlState &s)
{
    auto control = s.view.as<muxc::Control>();
    if (Font *font = s.font.get())
    {
        if (font->xaml_family) control.FontFamily(font->xaml_family);
        else control.ClearValue(muxc::Control::FontFamilyProperty());
        control.FontSize(font->description.size);
        control.FontWeight(winrt::Windows::UI::Text::FontWeight{
            static_cast<uint16_t>(std::clamp(font->description.weight, 100, 900))});
        control.FontStyle(font->description.italic ? winrt::Windows::UI::Text::FontStyle::Italic
                                                   : winrt::Windows::UI::Text::FontStyle::Normal);
    }
    else
    {
        control.ClearValue(muxc::Control::FontFamilyProperty());
        control.ClearValue(muxc::Control::FontWeightProperty());
        control.ClearValue(muxc::Control::FontStyleProperty());
        control_apply_size(s);
    }
}

/// The selection, clamped to the text, shown and known.
void select(ControlState &s, int32_t location, int32_t length)
{
    const std::wstring text = current_text(s);
    const auto count = static_cast<int32_t>(text.size());
    location = std::clamp(location, 0, count);
    length = std::clamp(length, 0, count - location);
    if (s.password_box)
    {
        // A boundary inside a surrogate pair moves to the pair's start, as a
        // TextBox moves it (note 88).
        auto inside = [&](int32_t at) {
            return at > 0 && at < count && IS_LOW_SURROGATE(text[static_cast<size_t>(at)]) &&
                   IS_HIGH_SURROGATE(text[static_cast<size_t>(at) - 1]);
        };
        int32_t end = location + length;
        if (inside(location)) --location;
        if (inside(end)) --end;
        length = std::max(0, end - location);
    }
    s.known_location = location;
    s.known_length = length;
    if (s.text_box) s.text_box.Select(location, length);
}

mux::DependencyObject find_named(mux::DependencyObject const &root, std::wstring_view name)
{
    const int32_t count = muxm::VisualTreeHelper::GetChildrenCount(root);
    for (int32_t i = 0; i < count; ++i)
    {
        auto child = muxm::VisualTreeHelper::GetChild(root, i);
        if (auto element = child.try_as<mux::FrameworkElement>(); element && element.Name() == name) return child;
        if (auto found = find_named(child, name)) return found;
    }
    return nullptr;
}

void show_placeholder(ControlState &s)
{
    if (s.password_box) s.password_box.PlaceholderText(s.placeholder);
    else s.text_box.PlaceholderText(s.placeholder);
}

/// The same font, though perhaps another handle: the shim makes fonts anew.
bool same_font(Font const *a, Font const *b)
{
    if (a == b) return true;
    if (!a || !b) return false;
    auto const &x = a->description, &y = b->description;
    return a->requested_family == b->requested_family && x.size == y.size && x.weight == y.weight &&
           x.italic == y.italic && x.design == y.design && x.monospaced_digits == y.monospaced_digits;
}

ControlState *field_of(WSUElement handle, const char *function)
{
    return control_of(handle, function, {WSUElementTextField, WSUElementTextEditor, WSUElementSecureField});
}

template <typename Box> void wire_common(Box const &box, std::shared_ptr<ControlState> const &state)
{
    box.LostFocus(user_handler(state, [](ControlState &s, auto &&...) { end_editing(s); }));
    // The context-menu key, Shift+F10 and a right-click make a text box open
    // its own menu, which would close the shim's at once (note 152): where
    // the field or an ancestor has a context menu of the shim's, that one is
    // the menu.
    box.ContextRequested([weak = std::weak_ptr<ControlState>(state)](auto &&, muxi::ContextRequestedEventArgs const &args) {
        auto s = weak.lock();
        if (!s || !s->element) return;
        for (Element *e = s->element; e; e = e->parent)
        {
            if (e->context_menu)
            {
                args.Handled(true);
                return;
            }
        }
    });
    // The keys the shim may want first, before the field's own editing.
    box.PreviewKeyDown(user_handler(state, [](ControlState &s, auto &&, muxi::KeyRoutedEventArgs const &args) {
        if (!is_command_key(args.Key()) || !s.callbacks.command) return;
        WSUKeyEvent event{};
        std::string characters, unmodified;
        fill_key_event(event, args, characters, unmodified);
        if (s.callbacks.command(s.callbacks.context, &event)) args.Handled(true);
    }));
    box.KeyDown(user_handler(state, [](ControlState &s, auto &&, muxi::KeyRoutedEventArgs const &args) {
        const auto key = args.Key();
        if (key == VK::Enter && s.kind != WSUElementTextEditor)
        {
            // Enter commits a single-line field: the edit ends, then `activated`.
            report_user_changes(s);
            end_editing(s);
            if (s.callbacks.activated) s.callbacks.activated(s.callbacks.context);
            args.Handled(true);
            return;
        }
        // A key that types into an editable field is the field's, not the
        // element's `key_down`, and so is Backspace, which deletes in it.
        // WinUI's text box leaves Backspace unhandled (measured; Delete it
        // marks handled), and an element that heard it deleted again: AppKit's
        // text view, by `deleteBackward:`, so Backspace went back two.
        const uint32_t modifiers = modifiers_now();
        const bool shortcut = (modifiers & (WSUModifierControl | WSUModifierAlt | WSUModifierWindows)) != 0 &&
                              (modifiers & (WSUModifierControl | WSUModifierAlt)) != (WSUModifierControl | WSUModifierAlt);
        if (!s.editable || shortcut || key == VK::Escape || key == VK::Tab) return;
        WSUKeyEvent event{};
        std::string characters, unmodified;
        fill_key_event(event, args, characters, unmodified);
        bool printable = !characters.empty();
        for (unsigned char c : characters)
            if (c < 0x20 || c == 0x7F) printable = false;
        // Not by marking the key handled: for the keys of `[`, `\` and `]`
        // (VK_OEM_4 to VK_OEM_6) WinUI's text box then drops the character
        // that follows, and nothing is typed (measured; the other keys'
        // characters come through either way).
        if (printable || key == VK::Back) input_key_is_fields(args);
    }));
}

} // namespace

std::wstring field_text(ControlState const &state)
{
    return current_text(state);
}

bool field_text_insets(ControlState const &state, WSUInsets &insets) noexcept
{
    if (!state.has_text_insets) return false;
    insets = state.text_insets;
    return true;
}

void field_focus_left(Element *element)
{
    // The edit ends when the field loses focus: the interface's, whether or
    // not WinUI's could follow and raise LostFocus (it cannot in a window
    // that is not active, note 156). After LostFocus, nothing is left to end.
    if (!element || !element->control || !is_field_kind(element->kind)) return;
    Ref<Element> keep(element);
    end_editing(*element->control);
}

namespace {

/// The size of one line of `text` in the field's font, as a text block
/// measures it. The font is the twin's, whose style applies in any case.
WSUSize measure_line(ControlState &s, std::wstring const &text)
{
    auto block = make_text_block();
    auto control = control_twin(s).view.as<muxc::Control>();
    block.FontFamily(control.FontFamily());
    block.FontSize(control.FontSize());
    block.FontWeight(control.FontWeight());
    block.FontStyle(control.FontStyle());
    block.TextWrapping(mux::TextWrapping::NoWrap);
    // An empty line is as tall as a line of text.
    block.Text(text.empty() ? std::wstring(L"\x200B") : text);
    block.Measure({INFINITY, INFINITY});
    return {text.empty() ? 0.0 : block.DesiredSize().Width, block.DesiredSize().Height};
}

/// The rectangle of the line holding the character at `index`, as the text
/// box lays its text out now: in the coordinates of its text, from its
/// first line's top-left. The text box gives rectangles of characters; a
/// line is the run of characters around `index` whose rectangles share its
/// top.
WSURect text_box_line_rect(ControlState &s, int32_t index)
{
    auto box = s.text_box;
    const std::wstring text = current_text(s);
    const int32_t count = static_cast<int32_t>(text.size());
    if (count == 0)
    {
        const WSUSize line = measure_line(s, {});
        return {0, 0, 0, line.height};
    }
    index = std::clamp(index, 0, count);
    auto rect = [&](int32_t i, bool trailing) { return box.GetRectFromCharacterIndex(i, trailing); };
    const auto first = rect(0, false);
    // The rectangles are in the text's own coordinates: x from the left of
    // the text area, y from the first line's top. Their tops are whole
    // pixels and their heights more than a line's, so a line's height is
    // the font's line height, as a text block measures it.
    const double top0 = first.Y;
    const double left0 = 0;
    const double line_height = measure_line(s, L"x").height;
    if (index == count)
    {
        // The end of the text: on the last line, which is empty after a final
        // line break.
        const auto last = rect(count - 1, true);
        if (text.back() == L'\n')
        {
            double x = 0;
            if (s.alignment != WSUTextAlignmentLeading)
            {
                // An empty line sits where the alignment puts nothing.
                auto viewer = find_named(box, L"ContentElement").try_as<muxc::ScrollViewer>();
                const double width = viewer ? viewer.ViewportWidth() : 0;
                x = s.alignment == WSUTextAlignmentCenter ? width / 2 : width;
            }
            return {x, last.Y - top0 + line_height, 0, line_height};
        }
        index = count - 1;
    }
    const auto at = rect(index, false);
    // The line's characters: back to the line's start, on to its end (a
    // line break ends its line and is not part of its text).
    int32_t start = index;
    while (start > 0 && text[static_cast<size_t>(start) - 1] != L'\n' && rect(start - 1, false).Y == at.Y) --start;
    int32_t end = index;
    while (end < count && text[static_cast<size_t>(end)] != L'\n' && rect(end, false).Y == at.Y) ++end;
    if (end == start)
    {
        // An empty line: only its break.
        return {at.X - left0, at.Y - top0, 0, line_height};
    }
    const auto from = rect(start, false), to = rect(end - 1, true);
    const double x0 = std::min(from.X, to.X), x1 = std::max(from.X, to.X);
    return {x0 - left0, at.Y - top0, x1 - x0, line_height};
}

} // namespace

void field_sync_twin(ControlState &t, ControlState const &s)
{
    const bool same_color = t.text_color.red == s.text_color.red && t.text_color.green == s.text_color.green &&
                            t.text_color.blue == s.text_color.blue && t.text_color.alpha == s.text_color.alpha;
    auto same_insets = [](WSUInsets const &a, WSUInsets const &b) {
        return a.top == b.top && a.leading == b.leading && a.bottom == b.bottom && a.trailing == b.trailing;
    };
    const bool insets_changed =
        t.has_text_insets != s.has_text_insets || (s.has_text_insets && !same_insets(t.text_insets, s.text_insets));
    if (!same_font(t.font.get(), s.font.get()) || t.has_text_color != s.has_text_color || !same_color || t.plain != s.plain)
    {
        t.font = s.font;
        t.has_text_color = s.has_text_color;
        t.text_color = s.text_color;
        t.plain = s.plain;
        apply_font(t);
        apply_resources(t);
        apply_padding(t);
    }
    if (insets_changed)
    {
        t.has_text_insets = s.has_text_insets;
        t.text_insets = s.text_insets;
        apply_padding(t);
    }
    if (t.wraps != s.wraps || t.shows_horizontal_scroller != s.shows_horizontal_scroller ||
        t.shows_vertical_scroller != s.shows_vertical_scroller)
    {
        t.wraps = s.wraps;
        t.shows_horizontal_scroller = s.shows_horizontal_scroller;
        t.shows_vertical_scroller = s.shows_vertical_scroller;
        apply_wrapping(t);
    }
    if (t.placeholder != s.placeholder)
    {
        t.placeholder = s.placeholder;
        show_placeholder(t);
    }
    const std::wstring text = current_text(s);
    if (text != t.known_text)
    {
        t.known_text = text;
        if (t.password_box) t.password_box.Password(text);
        else t.text_box.Text(text);
    }
}

mux::FrameworkElement field_create(std::shared_ptr<ControlState> const &state)
{
    auto &s = *state;
    if (s.kind == WSUElementSecureField)
    {
        muxc::PasswordBox box;
        s.password_box = box;
        auto changed = user_handler(state, [](ControlState &s, auto &&...) { report_user_changes(s); });
        box.PasswordChanged(changed);
        wire_common(box, state);
        return box;
    }
    muxc::TextBox box;
    s.text_box = box;
    // Neither checks spelling nor suggests text, as AppKit's do not unless
    // an app asks (note 165).
    box.IsSpellCheckEnabled(false);
    box.IsTextPredictionEnabled(false);
    if (s.kind == WSUElementTextEditor)
    {
        box.AcceptsReturn(true);
        apply_wrapping(s);
    }
    auto changed = user_handler(state, [](ControlState &s, auto &&...) { report_user_changes(s); });
    box.TextChanging(changed);
    box.TextChanged(changed);
    box.SelectionChanged(changed);
    wire_common(box, state);
    return box;
}

} // namespace wsu

using namespace wsu;

extern "C" WSU_API void wsu_field_set_text(WSUElement handle, const char *text)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        Programmatic scope(*s);
        s->known_text = normalized(text);
        s->look++;
        if (s->password_box) s->password_box.Password(s->known_text);
        else s->text_box.Text(s->known_text);
        // As in the headless platform, the selection is kept, clamped to the text.
        select(*s, s->known_location, s->known_length);
    });
}

extern "C" WSU_API void wsu_field_read_text(WSUElement handle, void (*receive)(void *context, const char *text),
                                            void *context)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    if (!receive)
    {
        set_error(E_INVALIDARG, "wsu_field_read_text: receive is NULL");
        return;
    }
    std::string text;
    if (!guarded(__func__, false, [&] {
            text = narrow(current_text(*s));
            return true;
        }))
        return;
    receive(context, text.c_str());
}

extern "C" WSU_API void wsu_field_set_placeholder(WSUElement handle, const char *text)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        s->placeholder = text ? widen(text) : std::wstring();
        s->look++;
        show_placeholder(*s);
    });
}

extern "C" WSU_API void wsu_field_set_font(WSUElement handle, WSUFont font, WSUColor color)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    Font *value = nullptr;
    if (font && !(value = from_handle<Font>(font, __func__))) return;
    guarded_void(__func__, [&] {
        s->font = Ref<Font>(value);
        s->text_color = color;
        s->has_text_color = true;
        s->look++;
        apply_font(*s);
        apply_resources(*s);
        apply_padding(*s);
    });
}

extern "C" WSU_API void wsu_field_set_editable(WSUElement handle, bool editable)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        s->editable = editable;
        if (s->text_box) s->text_box.IsReadOnly(!editable);
    });
}

extern "C" WSU_API void wsu_field_set_plain(WSUElement handle, bool plain)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        s->plain = plain;
        s->look++;
        apply_resources(*s);
        apply_padding(*s);
    });
}

extern "C" WSU_API void wsu_field_set_alignment(WSUElement handle, WSUTextAlignment alignment)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    if (alignment < WSUTextAlignmentLeading || alignment > WSUTextAlignmentTrailing)
    {
        set_error(E_INVALIDARG, "wsu_field_set_alignment: unknown alignment %d", static_cast<int>(alignment));
        return;
    }
    guarded_void(__func__, [&] {
        s->alignment = alignment;
        const auto value = alignment == WSUTextAlignmentCenter     ? mux::TextAlignment::Center
                           : alignment == WSUTextAlignmentTrailing ? mux::TextAlignment::Right
                                                                   : mux::TextAlignment::Left;
        if (s->text_box) s->text_box.TextAlignment(value);
        // A PasswordBox has no alignment of its own; its text host does.
        else if (auto host = find_named(s->password_box, L"ContentElement").try_as<mux::FrameworkElement>())
            host.HorizontalAlignment(alignment == WSUTextAlignmentCenter     ? mux::HorizontalAlignment::Center
                                     : alignment == WSUTextAlignmentTrailing ? mux::HorizontalAlignment::Right
                                                                             : mux::HorizontalAlignment::Stretch);
    });
}

extern "C" WSU_API void wsu_field_set_selection(WSUElement handle, int32_t location, int32_t length)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        Programmatic scope(*s);
        select(*s, location, length);
    });
}

extern "C" WSU_API void wsu_field_selection(WSUElement handle, int32_t *location, int32_t *length)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    int32_t l = 0, n = 0;
    if (s)
        guarded_void(__func__, [&] { current_selection(*s, l, n); });
    if (location) *location = l;
    if (length) *length = n;
}

extern "C" WSU_API void wsu_field_insert(WSUElement handle, const char *text)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        Programmatic scope(*s);
        const std::wstring inserted = normalized(text);
        int32_t location = 0, length = 0;
        current_selection(*s, location, length);
        if (s->text_box)
        {
            // Replacing the selected text is an edit the TextBox's undo records.
            s->text_box.SelectedText(inserted);
        }
        else
        {
            std::wstring password = current_text(*s);
            password.replace(static_cast<size_t>(location), static_cast<size_t>(length), inserted);
            s->password_box.Password(password);
        }
        s->known_text = current_text(*s);
        s->look++;
        select(*s, location + static_cast<int32_t>(inserted.size()), 0);
    });
}

extern "C" WSU_API double wsu_field_content_height(WSUElement handle, double width)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return 0;
    return guarded(__func__, 0.0, [&]() -> double {
        // The text in the field's font, wrapped at `width`; one line when empty.
        // The font is read from the twin, whose style applies in any case
        // (a field never in a window has WinUI's defaults, not its style's).
        auto block = make_text_block();
        auto control = control_twin(*s).view.as<muxc::Control>();
        block.FontFamily(control.FontFamily());
        block.FontSize(control.FontSize());
        block.FontWeight(control.FontWeight());
        block.FontStyle(control.FontStyle());
        // Wrapped at the width, unless an editor's wrapping is off.
        block.TextWrapping(s->kind == WSUElementTextEditor && !s->wraps ? mux::TextWrapping::NoWrap
                                                                         : mux::TextWrapping::Wrap);
        std::wstring text = current_text(*s);
        if (text.empty() || text.back() == L'\n') text.push_back(L'​');
        block.Text(text);
        block.Measure({std::isfinite(width) ? static_cast<float>(std::max(0.0, width)) : INFINITY, INFINITY});
        return block.DesiredSize().Height;
    });
}

extern "C" WSU_API void wsu_field_scroll_selection_to_visible(WSUElement handle)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        // A PasswordBox keeps its one line's insertion point in view itself.
        if (!s->text_box) return;
        auto viewer = find_named(s->text_box, L"ContentElement").try_as<muxc::ScrollViewer>();
        if (!viewer) return;
        const int32_t end = s->text_box.SelectionStart() + s->text_box.SelectionLength();
        const int32_t count = static_cast<int32_t>(s->text_box.Text().size());
        if (count == 0) return;
        const auto rect = s->text_box.GetRectFromCharacterIndex(std::min(end, count - 1), end >= count);
        double x = viewer.HorizontalOffset(), y = viewer.VerticalOffset();
        if (rect.Y < y) y = rect.Y;
        else if (rect.Y + rect.Height > y + viewer.ViewportHeight()) y = rect.Y + rect.Height - viewer.ViewportHeight();
        if (rect.X < x) x = rect.X;
        else if (rect.X + 1 > x + viewer.ViewportWidth()) x = rect.X + 1 - viewer.ViewportWidth();
        viewer.ChangeView(wf::IReference<double>(x), wf::IReference<double>(y), nullptr, true);
    });
}

extern "C" WSU_API void wsu_field_set_wraps(WSUElement handle, bool wraps)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        // A single-line field ignores it.
        if (s->kind != WSUElementTextEditor || s->wraps == wraps) return;
        s->wraps = wraps;
        s->look++;
        apply_wrapping(*s);
    });
}

extern "C" WSU_API void wsu_field_set_text_insets(WSUElement handle, const WSUInsets *insets)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    if (insets && (!(insets->top >= 0) || !(insets->leading >= 0) || !(insets->bottom >= 0) || !(insets->trailing >= 0) ||
                   !std::isfinite(insets->top + insets->leading + insets->bottom + insets->trailing)))
    {
        set_error(E_INVALIDARG, "wsu_field_set_text_insets: the insets must be finite and not negative");
        return;
    }
    guarded_void(__func__, [&] {
        s->has_text_insets = insets != nullptr;
        s->text_insets = insets ? *insets : WSUInsets{};
        s->look++;
        apply_padding(*s);
    });
}

extern "C" WSU_API void wsu_field_set_scrollers(WSUElement handle, bool horizontal, bool vertical)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        s->shows_horizontal_scroller = horizontal;
        s->shows_vertical_scroller = vertical;
        apply_wrapping(*s);
    });
}

extern "C" WSU_API void wsu_field_scroll_range_to_visible(WSUElement handle, int32_t location, int32_t length)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return;
    guarded_void(__func__, [&] {
        // A field and a secure field keep their insertion point in view themselves.
        if (s->kind != WSUElementTextEditor || !s->text_box) return;
        auto viewer = find_named(s->text_box, L"ContentElement").try_as<muxc::ScrollViewer>();
        if (!viewer) return;
        const int32_t count = static_cast<int32_t>(s->text_box.Text().size());
        if (count == 0) return;
        const int32_t start = std::clamp(location, 0, count);
        const int32_t end = std::clamp(start + std::max(0, length), start, count);
        // The range's first character, and the trailing edge of its last.
        const auto first = s->text_box.GetRectFromCharacterIndex(std::min(start, count - 1), start >= count);
        const auto last = end > start ? s->text_box.GetRectFromCharacterIndex(end - 1, true) : first;
        const double top = std::min(first.Y, last.Y), bottom = std::max(first.Y + first.Height, last.Y + last.Height);
        const double left = std::min(first.X, last.X), right = std::max(first.X, last.X) + 1;
        // The least scrolling that shows the range; a range larger than the
        // editor shows its start.
        auto least = [](double offset, double low, double high, double viewport, double start_edge) {
            if (high - low > viewport) return start_edge;
            if (low < offset) return low;
            if (high > offset + viewport) return high - viewport;
            return offset;
        };
        const double y = least(viewer.VerticalOffset(), top, bottom, viewer.ViewportHeight(), first.Y);
        const double x = least(viewer.HorizontalOffset(), left, right, viewer.ViewportWidth(), first.X);
        viewer.ChangeView(wf::IReference<double>(std::max(0.0, x)), wf::IReference<double>(std::max(0.0, y)), nullptr, true);
    });
}

extern "C" WSU_API WSURect wsu_field_line_rect(WSUElement handle, int32_t index)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s) return {};
    return guarded(__func__, WSURect{}, [&]() -> WSURect {
        if (s->text_box) return text_box_line_rect(*s, index);
        // A secure field's one line, as it shows it: a bullet per character.
        const std::wstring text = current_text(*s);
        const WSUSize line = measure_line(*s, std::wstring(text.size(), L'\x25CF'));
        return {0, 0, line.width, line.height};
    });
}

/// Not part of the interface. How far an editor's own scroller is scrolled,
/// for the tests: `wsu_field_scroll_range_to_visible` moves it.
extern "C" __declspec(dllexport) WSUStatus wsu_testing_field_offset(WSUElement handle, WSUPoint *offset)
{
    WSU_UI_THREAD();
    auto s = field_of(handle, __func__);
    if (!s || !offset) return E_INVALIDARG;
    return guarded(__func__, WSUStatus(E_FAIL), [&]() -> WSUStatus {
        auto viewer = s->text_box ? find_named(s->text_box, L"ContentElement").try_as<muxc::ScrollViewer>() : nullptr;
        if (!viewer)
        {
            set_error(E_NOT_VALID_STATE, "wsu_testing_field_offset: the field has no scroller of its own");
            return E_NOT_VALID_STATE;
        }
        *offset = {viewer.HorizontalOffset(), viewer.VerticalOffset()};
        return 0;
    });
}
