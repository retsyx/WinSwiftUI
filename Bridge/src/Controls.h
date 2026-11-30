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
    /// The XAML control, the element's content.
    mux::FrameworkElement view{nullptr};
    WSUControlCallbacks callbacks{};
    /// Greater than zero while the interface changes the control.
    int programmatic = 0;

    // Common to the controls.
    std::wstring title;
    Ref<Image> image;
    WSUControlSize size = WSUControlSizeRegular;
    WSUControlProminence prominence = WSUControlProminenceStandard;
    /// As set by the interface, unclamped; or as the user last set it.
    double value = 0;
    double minimum = 0, maximum = 1, step = 0;
    std::vector<std::wstring> items;
    bool indeterminate = false, circular = false;
    WSUColor color{0, 0, 0, 1};
    bool supports_alpha = false;
    /// A slider drag in progress (between `editing_changed(true)` and false).
    bool dragging = false;
    // The parts of composite controls.
    std::vector<muxc::Primitives::ToggleButton> segments;
    muxc::ColorPicker picker{nullptr};
    mux::FrameworkElement swatch{nullptr};

    // Fields.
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
    WSUTextAlignment alignment = WSUTextAlignmentLeading;

    // Scroll elements.
    muxc::ScrollViewer viewer{nullptr};
    /// The viewer's content: the scroll element's children go here.
    muxc::Canvas document{nullptr};
    WSUScrollCallbacks scroll_callbacks{};
    bool scrolls_horizontally = false, scrolls_vertically = true;
    bool indicators_visible = true;
    WSUPoint offset{};
    /// A user's scroll is in progress (`interaction_changed(true)` sent).
    bool user_scrolling = false;
    /// Offsets the interface asked for and WinUI has not finished reaching.
    int programmatic_scrolls = 0;
};

/// Marks changes made through the interface, whose XAML events are not the user's.
struct Programmatic
{
    ControlState &state;
    explicit Programmatic(ControlState &s) : state(s) { ++state.programmatic; }
    ~Programmatic() { --state.programmatic; }
};

/// The element's control state, or nullptr with an error recorded when the
/// element is not one of `kinds`.
ControlState *control_of(WSUElement handle, const char *function, std::initializer_list<WSUElementKind> kinds);
bool is_field_kind(WSUElementKind kind) noexcept;

/// The element a control's XAML object belongs to, if it is still alive.
inline Element *element_of_host(HostPanel *host) noexcept
{
    return host ? host->element : nullptr;
}

// Fields.cpp
mux::FrameworkElement field_create(Element *element, ControlState &state);
void field_apply_font(ControlState &state);

// Scroll.cpp
mux::FrameworkElement scroll_create(Element *element, ControlState &state);
void scroll_frame_changed(Element *element);

} // namespace wsu
