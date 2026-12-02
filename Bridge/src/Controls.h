// Controls.h: what the stock controls, fields and scroll elements share
// (Controls.cpp, Fields.cpp, Scroll.cpp; work package 3.14A).
//
// Each such element keeps its state in an Element::control. The XAML control
// is the element's content, the first child of its host, sized to its frame.
//
// Only the user's actions call callbacks. XAML raises its change events for
// changes the bridge makes too, so every change made through the interface
// runs inside a `Programmatic` scope, and the handlers ignore what happens in
// one. Changes XAML reports later (a text box's TextChanged) are recognised
// instead by comparing with what the interface last set or reported.
#pragma once

#include "Internal.h"

namespace wsu {

struct ControlState
{
    WSUElementKind kind = WSUElementButton;
    /// The element this belongs to. The state lives exactly as long as it.
    /// Null for a twin (below).
    Element *element = nullptr;
    /// The XAML control, the element's content.
    mux::FrameworkElement view{nullptr};
    WSUControlCallbacks callbacks{};
    /// Greater than zero while the interface changes the control.
    int programmatic = 0;

    // Measuring (Measure.cpp). A control is measured through its twin: a
    // second XAML control of the same kind and look, kept in the measuring
    // host, a live tree that is never shown, so that WinUI's style and
    // template apply whether or not the control is in a window.
    /// Bumped by every change that can change the control's size.
    uint64_t look = 1;
    std::shared_ptr<ControlState> twin;
    /// The look the twin was last brought up to.
    uint64_t twin_look = 0;
    /// The last measurement, valid while `look` is `measured_look`.
    uint64_t measured_look = 0;
    WSUSize measured_proposal{}, measured_size{};
    ~ControlState();

    // Common to the controls.
    std::wstring title;
    Ref<Image> image;
    WSUControlSize size = WSUControlSizeRegular;
    WSUControlProminence prominence = WSUControlProminenceStandard;
    /// As set by the interface, unclamped; or as the user last set it.
    double value = 0;
    double minimum = 0, maximum = 1, step = 0;
    std::vector<std::wstring> items;
    /// One flag per item a user can choose; missing flags are enabled.
    std::vector<bool> items_enabled;
    bool indeterminate = false, circular = false;
    WSUColor color{0, 0, 0, 1};
    bool supports_alpha = false;
    /// A slider drag in progress (between `editing_changed(true)` and false).
    bool dragging = false;
    // The parts of composite controls.
    muxc::Primitives::RepeatButton up{nullptr}, down{nullptr};
    muxc::ColorPicker picker{nullptr};
    muxc::Border swatch{nullptr};

    // Fields.
    muxc::TextBox text_box{nullptr};
    muxc::PasswordBox password_box{nullptr};
    bool editing = false;
    /// The text and selection the shim last knows of, in UTF-16 units: set by
    /// the interface or reported to the shim.
    std::wstring known_text;
    int32_t known_location = 0, known_length = 0;
    Ref<Font> font;
    WSUColor text_color{0, 0, 0, 1};
    bool has_text_color = false;
    bool editable = true;
    bool plain = false;
    std::wstring placeholder;
    WSUTextAlignment alignment = WSUTextAlignmentLeading;
    /// An editor's lines wrap at its width.
    bool wraps = true;
    /// The space from the field's edge to its text, replacing the template's
    /// padding, when set.
    bool has_text_insets = false;
    WSUInsets text_insets{};
    /// An editor's own scroll bars.
    bool shows_horizontal_scroller = false, shows_vertical_scroller = true;

    // Scroll elements.
    muxc::ScrollViewer viewer{nullptr};
    /// The viewer's content: the scroll element's children go here.
    muxc::Canvas document{nullptr};
    WSUScrollCallbacks scroll_callbacks{};
    bool scrolls_horizontally = false, scrolls_vertically = true;
    bool horizontal_indicator = true, vertical_indicator = true;
    /// The offset as the bridge knows it, and as last reported.
    WSUPoint offset{}, reported{};
    /// A user's scroll is in progress (`interaction_changed(true)` sent).
    bool user_scrolling = false;
    /// An offset the interface asked for is being reached.
    bool programmatic_scroll = false;
};

/// Marks changes made through the interface, whose XAML events are not the user's.
struct Programmatic
{
    ControlState &state;
    explicit Programmatic(ControlState &s) : state(s) { ++state.programmatic; }
    ~Programmatic() { --state.programmatic; }
};

/// An event handler that runs `body(state, args...)` only while the element
/// is alive and the event is the user's.
template <typename F> auto user_handler(std::shared_ptr<ControlState> const &state, F body)
{
    return [weak = std::weak_ptr<ControlState>(state), body](auto &&...args) {
        auto s = weak.lock();
        if (!s || !s->element || s->programmatic > 0) return;
        Ref<Element> keep(s->element);
        body(*s, args...);
    };
}

/// The element's control state, or nullptr with an error recorded when the
/// element is not one of `kinds`.
ControlState *control_of(WSUElement handle, const char *function, std::initializer_list<WSUElementKind> kinds);
bool is_field_kind(WSUElementKind kind) noexcept;
/// Whether a user can choose the picker's or segmented control's item.
bool control_item_enabled(ControlState const &state, int32_t index) noexcept;
/// The first descendant of `root` in the visual tree with the name.
mux::DependencyObject find_named_descendant(mux::DependencyObject const &root, std::wstring_view name);
/// The size metrics of the headless platform's table, used for fonts.
double control_font_size(WSUControlSize size) noexcept;
/// Applies the font of the control size to a control, and a button's
/// padding or a slider's height.
void control_apply_size(ControlState &state);

/// A slider of a control size, in points: its height, and the box of its
/// thumb (WinUI's template draws the thumb's disc 2 points beyond the box on
/// every side) and of the dot inside it. Regular and large are WinUI's own.
struct SliderMetrics
{
    double height, thumb, inner;
};
SliderMetrics slider_metrics(WSUControlSize size) noexcept;
/// Gives the control its name to assistive technology: its element's
/// accessibility label, or else its title.
void control_apply_accessible_name(ControlState &state);
/// Makes a control look its theme resources up again, its own resources
/// first: WinUI's lightweight styling, applied after the control loaded.
void reread_theme_resources(muxc::Control const &control);

/// Makes the XAML control for the state's kind, its events wired to the state.
mux::FrameworkElement control_make_view(std::shared_ptr<ControlState> const &state);
/// Brings a twin's look up to its control's: what Controls.cpp shows.
void control_sync_twin(ControlState &twin, ControlState const &state);

// Measure.cpp
/// The panel twins live in: in a window that is never shown.
muxc::Panel control_measuring_host();
/// The control's twin, in the measuring host, brought up to the control's look.
ControlState &control_twin(ControlState &state);
/// Takes the twin's control out of the measuring host.
void control_twin_discard(ControlState &twin) noexcept;

// Fields.cpp
mux::FrameworkElement field_create(std::shared_ptr<ControlState> const &state);
/// The field part of `control_sync_twin`.
void field_sync_twin(ControlState &twin, ControlState const &state);
/// The text the field shows, as the shim sees it.
std::wstring field_text(ControlState const &state);
/// The field's text insets when set; the template's otherwise, which the
/// caller works out from the laid-out template.
bool field_text_insets(ControlState const &state, WSUInsets &insets) noexcept;

// Scroll.cpp
mux::FrameworkElement scroll_create(Element *element, std::shared_ptr<ControlState> const &state);
void scroll_frame_changed(Element *element);

} // namespace wsu
