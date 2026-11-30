// WSUBridge.h: the interface between the Swift shim modules and the native
// Windows bridge (a C++/WinRT DLL hosting WinUI 3 and Direct3D 11).
//
// Status: version 0, written from the findings of spike 3.1
// (Docs/winui-bridge-spike.md). Not yet implemented. Revise it freely until
// the first implementation lands; after that, change it deliberately.
//
// Shape of the interface
// ----------------------
// * Flat C. Opaque handles, plain structs, enums and callbacks. Swift imports
//   it directly; no generated projections are involved.
// * The shim owns layout. The bridge never arranges children: every element
//   sits where `wsu_element_set_frame` puts it, in its parent's coordinates.
//   WinUI is used for what it draws and for the controls it provides, not for
//   its layout system. The one service layout needs from the bridge is
//   measurement of text and of stock controls.
// * One thread. Every function must be called on the UI thread unless its
//   comment says "any thread". Swift's main actor is the UI thread, because
//   the bridge drains Swift's main dispatch queue from WinUI's loop.
//   Callbacks arrive on the UI thread.
// * Coordinates are device-independent points with the origin at the top
//   left, y growing downward. AppKit's bottom-left convention is the AppKit
//   shim's business, not the bridge's.
// * Strings are UTF-8 and NUL-terminated. A string passed in is copied before
//   the call returns. A string passed to a callback is valid only during it.
// * A handle is a counted reference. The creating call returns one reference;
//   `wsu_release` gives it up. A parent keeps its children alive, so the shim
//   may release an element's handle and leave the element in the tree.
// * Colours are straight (not premultiplied) sRGB with alpha, components 0-1.
// * Failure. A function that can fail returns `WSUStatus`. Zero is success;
//   anything else is an HRESULT, and `wsu_last_error_message` describes it.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef WSU_BRIDGE_BUILD
#define WSU_API __declspec(dllexport)
#else
#define WSU_API __declspec(dllimport)
#endif

#ifdef __cplusplus
extern "C" {
#endif

// MARK: Basic types

typedef int32_t WSUStatus;

typedef struct WSUWindowRef *WSUWindow;
typedef struct WSUElementRef *WSUElement;
typedef struct WSUMenuRef *WSUMenu;
typedef struct WSUImageRef *WSUImage;
typedef struct WSUPathRef *WSUPath;
typedef struct WSUFontRef *WSUFont;

typedef struct WSUPoint { double x, y; } WSUPoint;
typedef struct WSUSize { double width, height; } WSUSize;
typedef struct WSURect { double x, y, width, height; } WSURect;
typedef struct WSUColor { float red, green, blue, alpha; } WSUColor;
typedef struct WSUInsets { double top, leading, bottom, trailing; } WSUInsets;
/// A 2D affine transform: x' = a*x + c*y + tx, y' = b*x + d*y + ty.
typedef struct WSUTransform { double a, b, c, d, tx, ty; } WSUTransform;

/// Gives up one reference to any handle type. NULL is ignored.
WSU_API void wsu_release(void *handle);
/// Takes one more reference to any handle type.
WSU_API void wsu_retain(void *handle);
/// A description of the most recent failure on this thread. Valid until the
/// next bridge call on the thread.
WSU_API const char *wsu_last_error_message(void);

// MARK: Application and run loop

typedef enum WSUTheme {
    WSUThemeSystem = 0,
    WSUThemeLight = 1,
    WSUThemeDark = 2,
} WSUTheme;

typedef struct WSUApplicationCallbacks {
    void *context;
    /// WinUI is up; windows may be created from here on.
    void (*launched)(void *context);
    /// The user or the system asked the app to quit. Return false to refuse.
    bool (*should_terminate)(void *context);
    /// Last call before the process exits. The loop does not return to its caller.
    void (*will_terminate)(void *context);
    /// The app was asked to open files or URLs, at launch or later.
    void (*open_urls)(void *context, const char *const *urls, int32_t count);
    /// The system theme, accent colour or high-contrast setting changed.
    void (*appearance_changed)(void *context);
} WSUApplicationCallbacks;

typedef struct WSUApplicationOptions {
    WSUTheme theme;
    /// Shown by the system where an app name is needed.
    const char *display_name;
    /// When true the app keeps running with no windows open, as macOS apps do.
    bool keeps_running_without_windows;
} WSUApplicationOptions;

/// Starts WinUI and runs the UI loop on the calling thread. Does not return:
/// the process exits when the app terminates. Call exactly once.
WSU_API WSUStatus wsu_application_run(const WSUApplicationOptions *options,
                                      const WSUApplicationCallbacks *callbacks);
/// Asks the app to quit, consulting `should_terminate` unless `force`.
WSU_API void wsu_application_terminate(bool force);
WSU_API void wsu_application_set_theme(WSUTheme theme);

/// Runs `function(context)` on the UI thread soon. Any thread.
WSU_API void wsu_post(void (*function)(void *context), void *context);
/// Runs `drain(context)` on the UI thread whenever the Win32 event `event`
/// is signalled. The shim passes its main dispatch queue's wake-up event, so
/// that `DispatchQueue.main` and the main actor run under WinUI's loop.
WSU_API void wsu_watch_event(void *event, void (*drain)(void *context), void *context);

// MARK: System services

typedef struct WSUSystemAppearance {
    bool is_dark;
    bool is_high_contrast;
    bool reduces_motion;
    WSUColor accent;
} WSUSystemAppearance;

WSU_API void wsu_system_appearance(WSUSystemAppearance *out);

typedef struct WSUScreenInfo {
    /// In points, in the virtual desktop's coordinate space.
    WSURect frame;
    /// `frame` minus the taskbar and docked bars.
    WSURect work_area;
    /// Pixels per point.
    double scale;
    bool is_primary;
} WSUScreenInfo;

WSU_API int32_t wsu_screen_count(void);
WSU_API WSUStatus wsu_screen_info(int32_t index, WSUScreenInfo *out);

typedef enum WSUCursor {
    WSUCursorArrow = 0,
    WSUCursorIBeam,
    WSUCursorPointingHand,
    WSUCursorOpenHand,
    WSUCursorClosedHand,
    WSUCursorCrosshair,
    WSUCursorResizeLeftRight,
    WSUCursorResizeUpDown,
    WSUCursorNotAllowed,
} WSUCursor;

/// The modifier keys and mouse buttons held right now.
WSU_API uint32_t wsu_current_modifiers(void);
WSU_API uint32_t wsu_current_pointer_buttons(void);
/// The pointer's position in screen coordinates, in points.
WSU_API WSUPoint wsu_pointer_location(void);
WSU_API void wsu_beep(void);
/// Opens a URL or a file with its default application.
WSU_API WSUStatus wsu_open_url(const char *url);
/// Shows a file or folder selected in File Explorer.
WSU_API WSUStatus wsu_reveal_in_file_manager(const char *path);

// MARK: Clipboard

/// One representation of a clipboard or drag item. `type` is a uniform type
/// identifier such as "public.utf8-plain-text", "public.file-url" or "public.png".
typedef struct WSUDataItem {
    const char *type;
    const uint8_t *bytes;
    size_t length;
} WSUDataItem;

/// Replaces the clipboard's contents with the given representations.
WSU_API WSUStatus wsu_clipboard_set(const WSUDataItem *items, int32_t count);
/// Incremented whenever the clipboard's contents change.
WSU_API uint64_t wsu_clipboard_change_count(void);
/// Whether the clipboard offers the type.
WSU_API bool wsu_clipboard_has_type(const char *type);
/// Calls `receive` with the bytes for `type`, or with NULL and 0 when absent.
/// File lists arrive as "public.file-url" with newline-separated URLs.
WSU_API WSUStatus wsu_clipboard_read(const char *type,
                                     void (*receive)(void *context, const uint8_t *bytes, size_t length),
                                     void *context);

// MARK: Windows

typedef enum WSUWindowStyle {
    WSUWindowStyleTitled = 1 << 0,
    WSUWindowStyleClosable = 1 << 1,
    WSUWindowStyleMinimizable = 1 << 2,
    WSUWindowStyleResizable = 1 << 3,
    /// Content extends under the title bar; the app draws its own header.
    WSUWindowStyleFullSizeContent = 1 << 4,
    /// A floating tool window: no taskbar entry, stays above its owner.
    WSUWindowStyleUtility = 1 << 5,
    /// No frame at all.
    WSUWindowStyleBorderless = 1 << 6,
} WSUWindowStyle;

typedef struct WSUWindowCallbacks {
    void *context;
    /// The user asked to close the window. Return false to keep it open.
    bool (*should_close)(void *context);
    void (*closed)(void *context);
    void (*activation_changed)(void *context, bool is_active);
    /// The content area's size changed. In points.
    void (*resized)(void *context, WSUSize content_size);
    void (*moved)(void *context, WSUPoint origin);
    void (*scale_changed)(void *context, double scale);
    void (*minimized_changed)(void *context, bool is_minimized);
    /// The window became fully hidden behind others, or visible again.
    void (*occlusion_changed)(void *context, bool is_visible);
} WSUWindowCallbacks;

/// Creates a hidden window. Its content is a root element created with it.
WSU_API WSUWindow wsu_window_create(uint32_t style, const WSUWindowCallbacks *callbacks);
/// The element that fills the window's content area. Borrowed; do not release.
WSU_API WSUElement wsu_window_root(WSUWindow window);
WSU_API void wsu_window_set_title(WSUWindow window, const char *title);
WSU_API void wsu_window_set_style(WSUWindow window, uint32_t style);
/// The window's outer frame in screen coordinates, in points.
WSU_API WSURect wsu_window_frame(WSUWindow window);
WSU_API void wsu_window_set_frame(WSUWindow window, WSURect frame);
WSU_API WSUSize wsu_window_content_size(WSUWindow window);
WSU_API void wsu_window_set_content_size(WSUWindow window, WSUSize size);
WSU_API void wsu_window_set_min_content_size(WSUWindow window, WSUSize size);
WSU_API double wsu_window_scale(WSUWindow window);
WSU_API void wsu_window_show(WSUWindow window, bool activate);
WSU_API void wsu_window_hide(WSUWindow window);
/// Closes without consulting `should_close`.
WSU_API void wsu_window_close(WSUWindow window);
WSU_API void wsu_window_minimize(WSUWindow window);
WSU_API void wsu_window_restore(WSUWindow window);
WSU_API void wsu_window_toggle_maximize(WSUWindow window);
WSU_API bool wsu_window_is_visible(WSUWindow window);
WSU_API bool wsu_window_is_active(WSUWindow window);
WSU_API bool wsu_window_is_minimized(WSUWindow window);
/// Makes `window` float above `owner` and close with it. NULL clears.
WSU_API void wsu_window_set_owner(WSUWindow window, WSUWindow owner);
WSU_API void wsu_window_set_always_on_top(WSUWindow window, bool on_top);
WSU_API void wsu_window_set_opacity(WSUWindow window, double opacity);
/// The menu bar shown at the top of the window. NULL removes it.
WSU_API void wsu_window_set_menu_bar(WSUWindow window, WSUMenu menu);
/// With full-size content: the region that drags the window, in content
/// coordinates. Everything else in the title area stays interactive.
WSU_API void wsu_window_set_drag_region(WSUWindow window, const WSURect *rects, int32_t count);
/// Marks the window's document as having unsaved changes.
WSU_API void wsu_window_set_document_edited(WSUWindow window, bool edited);
/// Starts moving the window with the pointer, for a custom header's drag.
WSU_API void wsu_window_begin_drag(WSUWindow window);

// MARK: Elements

typedef enum WSUElementKind {
    /// An empty container. Children are positioned by frame.
    WSUElementContainer = 0,
    /// Text drawn in place: no interaction beyond optional selection.
    WSUElementText,
    /// A filled and/or stroked path.
    WSUElementShape,
    WSUElementImage,
    /// A surface the shim draws into with a display list (`wsu_canvas_*`).
    WSUElementCanvas,
    /// A Direct3D swap chain, for the Metal shim.
    WSUElementSwapChain,
    /// A viewport onto a larger child, with scroll bars.
    WSUElementScroll,

    // Stock controls, drawn and operated by WinUI.
    WSUElementButton = 100,
    WSUElementToggle,       // a switch
    WSUElementCheckBox,
    WSUElementSlider,
    WSUElementTextField,    // one line
    WSUElementTextEditor,   // many lines
    WSUElementSecureField,
    WSUElementPicker,       // a drop-down list
    WSUElementSegmented,
    WSUElementProgress,
    WSUElementColorWell,
    WSUElementStepper,
} WSUElementKind;

WSU_API WSUElement wsu_element_create(WSUElementKind kind);
WSU_API WSUElementKind wsu_element_kind(WSUElement element);

/// Inserts `child` at `index` among `parent`'s children, removing it from any
/// previous parent. Later children draw above earlier ones. -1 appends.
WSU_API void wsu_element_insert_child(WSUElement parent, WSUElement child, int32_t index);
WSU_API void wsu_element_remove_from_parent(WSUElement element);
/// The element's frame in its parent's coordinates.
WSU_API void wsu_element_set_frame(WSUElement element, WSURect frame);
/// Applied about the frame's top-left corner, after positioning.
WSU_API void wsu_element_set_transform(WSUElement element, WSUTransform transform);
WSU_API void wsu_element_set_opacity(WSUElement element, double opacity);
WSU_API void wsu_element_set_hidden(WSUElement element, bool hidden);
/// Clips the element and its children to a path in its own coordinates.
/// NULL removes the clip.
WSU_API void wsu_element_set_clip(WSUElement element, WSUPath path);
/// Whether the element takes pointer input. When false, input passes to
/// whatever is behind it.
WSU_API void wsu_element_set_hit_testable(WSUElement element, bool hit_testable);
/// Disabled controls are dimmed and take no input.
WSU_API void wsu_element_set_enabled(WSUElement element, bool enabled);
WSU_API void wsu_element_set_cursor(WSUElement element, WSUCursor cursor);
/// Hover text. NULL removes it.
WSU_API void wsu_element_set_tooltip(WSUElement element, const char *text);
/// A background fill for a container. Alpha 0 removes it.
WSU_API void wsu_element_set_background(WSUElement element, WSUColor color);
/// Converts a point in the element's coordinates to its window's content coordinates.
WSU_API WSUPoint wsu_element_convert_to_window(WSUElement element, WSUPoint point);
/// The window showing the element, or NULL. Borrowed.
WSU_API WSUWindow wsu_element_window(WSUElement element);

// MARK: Accessibility

typedef enum WSUAccessibilityRole {
    WSUAccessibilityRoleNone = 0,
    WSUAccessibilityRoleButton,
    WSUAccessibilityRoleText,
    WSUAccessibilityRoleImage,
    WSUAccessibilityRoleGroup,
    WSUAccessibilityRoleList,
    WSUAccessibilityRoleListItem,
    WSUAccessibilityRoleHeader,
    WSUAccessibilityRoleToggle,
    WSUAccessibilityRoleSlider,
    WSUAccessibilityRoleLink,
} WSUAccessibilityRole;

typedef struct WSUAccessibility {
    WSUAccessibilityRole role;
    const char *label;
    const char *value;
    const char *hint;
    /// A stable identifier for UI tests.
    const char *identifier;
    /// Hidden from assistive technology, with all its children.
    bool hidden;
    /// The default action is available (`accessibility_activated` fires).
    bool has_action;
} WSUAccessibility;

WSU_API void wsu_element_set_accessibility(WSUElement element, const WSUAccessibility *info);

// MARK: Input events

enum {
    WSUModifierShift = 1 << 0,
    WSUModifierControl = 1 << 1,
    /// Alt on Windows; Option in macOS terms.
    WSUModifierAlt = 1 << 2,
    /// The Windows key; not delivered to apps in most combinations.
    WSUModifierWindows = 1 << 3,
    WSUModifierCapsLock = 1 << 4,
};

enum {
    WSUPointerButtonPrimary = 1 << 0,
    WSUPointerButtonSecondary = 1 << 1,
    WSUPointerButtonMiddle = 1 << 2,
};

typedef enum WSUPointerDevice {
    WSUPointerDeviceMouse = 0,
    WSUPointerDeviceTouchpad,
    WSUPointerDeviceTouch,
    WSUPointerDevicePen,
} WSUPointerDevice;

typedef struct WSUPointerEvent {
    /// In the receiving element's coordinates.
    WSUPoint location;
    /// In the window's content coordinates.
    WSUPoint window_location;
    /// The button that went down or up; 0 for moves.
    uint32_t button;
    /// Every button held.
    uint32_t buttons;
    uint32_t modifiers;
    /// 1 for a single press, 2 for a double press, and so on.
    int32_t click_count;
    WSUPointerDevice device;
    /// Seconds on a monotonic clock.
    double timestamp;
} WSUPointerEvent;

typedef struct WSUScrollEvent {
    WSUPoint location;
    WSUPoint window_location;
    /// In points. Positive y scrolls content down (towards its start).
    double delta_x, delta_y;
    /// True for a touchpad's fine-grained deltas, false for wheel notches.
    bool is_precise;
    uint32_t modifiers;
    double timestamp;
} WSUScrollEvent;

typedef struct WSUMagnifyEvent {
    WSUPoint location;
    /// The change in scale since the last event; 0.05 means 5% larger.
    double magnification;
    double timestamp;
} WSUMagnifyEvent;

typedef struct WSUKeyEvent {
    /// A Windows virtual-key code.
    uint32_t virtual_key;
    /// The hardware scan code, which identifies a physical key.
    uint32_t scan_code;
    /// The text the key produces with the current modifiers, or "".
    const char *characters;
    /// The text it produces with no modifiers but Shift.
    const char *characters_ignoring_modifiers;
    uint32_t modifiers;
    bool is_repeat;
    double timestamp;
} WSUKeyEvent;

/// A callback returning bool reports whether it handled the event. Unhandled
/// pointer and key events continue to the parent element.
typedef struct WSUInputCallbacks {
    void *context;
    bool (*pointer_down)(void *context, const WSUPointerEvent *event);
    bool (*pointer_up)(void *context, const WSUPointerEvent *event);
    /// Moves with no button held arrive only while tracking is on.
    bool (*pointer_moved)(void *context, const WSUPointerEvent *event);
    void (*pointer_entered)(void *context, const WSUPointerEvent *event);
    void (*pointer_exited)(void *context, const WSUPointerEvent *event);
    bool (*scrolled)(void *context, const WSUScrollEvent *event);
    bool (*magnified)(void *context, const WSUMagnifyEvent *event);
    bool (*key_down)(void *context, const WSUKeyEvent *event);
    bool (*key_up)(void *context, const WSUKeyEvent *event);
    void (*modifiers_changed)(void *context, uint32_t modifiers);
    void (*focus_changed)(void *context, bool has_focus);
    /// Assistive technology invoked the element's default action.
    void (*accessibility_activated)(void *context);
} WSUInputCallbacks;

/// Replaces the element's input callbacks. NULL removes them.
WSU_API void wsu_element_set_input_callbacks(WSUElement element, const WSUInputCallbacks *callbacks);
/// Delivers pointer moves, enters and exits even when no button is held.
WSU_API void wsu_element_set_tracks_pointer(WSUElement element, bool tracks);
/// Routes all pointer events to the element until the button comes up.
WSU_API void wsu_element_capture_pointer(WSUElement element);
WSU_API void wsu_element_release_pointer(WSUElement element);
/// Whether the element can take keyboard focus.
WSU_API void wsu_element_set_focusable(WSUElement element, bool focusable);
/// Returns false when the element could not take focus.
WSU_API bool wsu_element_focus(WSUElement element);
/// The focused element in the window, or NULL. Borrowed.
WSU_API WSUElement wsu_window_focused_element(WSUWindow window);

/// A window-level hook that sees key presses before any element. Return true
/// to consume the event. Used for menu shortcuts and event monitors.
WSU_API void wsu_window_set_key_preview(WSUWindow window,
                                        bool (*preview)(void *context, const WSUKeyEvent *event, bool is_down),
                                        void *context);

// MARK: Fonts and text

typedef enum WSUFontDesign {
    WSUFontDesignDefault = 0,
    WSUFontDesignMonospaced,
    WSUFontDesignRounded,
    WSUFontDesignSerif,
} WSUFontDesign;

typedef struct WSUFontDescription {
    /// A family name, or NULL for the system UI font.
    const char *family;
    /// In points.
    double size;
    /// 100 to 900; 400 is regular, 600 semibold, 700 bold.
    int32_t weight;
    bool italic;
    WSUFontDesign design;
    /// Digits of equal width.
    bool monospaced_digits;
} WSUFontDescription;

typedef struct WSUFontMetrics {
    double ascent, descent, leading, cap_height, x_height, line_height;
} WSUFontMetrics;

WSU_API WSUFont wsu_font_create(const WSUFontDescription *description);
WSU_API void wsu_font_metrics(WSUFont font, WSUFontMetrics *out);

typedef enum WSUTextAlignment {
    WSUTextAlignmentLeading = 0,
    WSUTextAlignmentCenter,
    WSUTextAlignmentTrailing,
} WSUTextAlignment;

typedef enum WSUTruncation {
    WSUTruncationTail = 0,
    WSUTruncationHead,
    WSUTruncationMiddle,
} WSUTruncation;

/// A run of text with one set of attributes. `length` is in UTF-8 bytes of
/// the layout's string, and runs follow one another without gaps.
typedef struct WSUTextRun {
    size_t length;
    WSUFont font;
    WSUColor color;
    bool underline;
    bool strikethrough;
    /// Extra space between characters, in points.
    double tracking;
} WSUTextRun;

typedef struct WSUTextLayoutOptions {
    WSUTextAlignment alignment;
    /// 0 means no limit.
    int32_t line_limit;
    WSUTruncation truncation;
    /// Extra space between lines, in points.
    double line_spacing;
    /// The smallest factor the text may be shrunk by to fit; 1 means never.
    double minimum_scale_factor;
} WSUTextLayoutOptions;

/// The size of the text when laid out in the given width. A width or height
/// of infinity means unconstrained. This is the measurement the shim's layout
/// uses for `Text`; it must agree exactly with how a text element draws.
WSU_API WSUSize wsu_text_measure(const char *text, const WSUTextRun *runs, int32_t run_count,
                                 const WSUTextLayoutOptions *options, WSUSize proposed);

/// Sets a text element's content.
WSU_API void wsu_text_set(WSUElement element, const char *text, const WSUTextRun *runs, int32_t run_count,
                          const WSUTextLayoutOptions *options);
WSU_API void wsu_text_set_selectable(WSUElement element, bool selectable);

// MARK: Paths and shapes

WSU_API WSUPath wsu_path_create(void);
WSU_API void wsu_path_move_to(WSUPath path, WSUPoint point);
WSU_API void wsu_path_line_to(WSUPath path, WSUPoint point);
WSU_API void wsu_path_quad_to(WSUPath path, WSUPoint control, WSUPoint end);
WSU_API void wsu_path_cubic_to(WSUPath path, WSUPoint control1, WSUPoint control2, WSUPoint end);
WSU_API void wsu_path_close(WSUPath path);
WSU_API void wsu_path_add_rect(WSUPath path, WSURect rect);
/// `continuous` asks for the smooth corner shape Apple's rounded rectangles use.
WSU_API void wsu_path_add_rounded_rect(WSUPath path, WSURect rect, WSUSize corner_radii, bool continuous);
WSU_API void wsu_path_add_ellipse(WSUPath path, WSURect bounds);
WSU_API void wsu_path_add_arc(WSUPath path, WSUPoint center, double radius,
                              double start_radians, double end_radians, bool clockwise);

typedef enum WSULineCap { WSULineCapButt = 0, WSULineCapRound, WSULineCapSquare } WSULineCap;
typedef enum WSULineJoin { WSULineJoinMiter = 0, WSULineJoinRound, WSULineJoinBevel } WSULineJoin;

typedef struct WSUStrokeStyle {
    double line_width;
    WSULineCap cap;
    WSULineJoin join;
    double miter_limit;
    /// Alternating dash and gap lengths; NULL for a solid line.
    const double *dashes;
    int32_t dash_count;
    double dash_phase;
} WSUStrokeStyle;

typedef enum WSUPaintKind {
    WSUPaintNone = 0,
    WSUPaintColor,
    WSUPaintLinearGradient,
    WSUPaintRadialGradient,
    WSUPaintAngularGradient,
    /// A translucent system material that shows what is behind the window.
    WSUPaintMaterial,
} WSUPaintKind;

typedef struct WSUGradientStop { WSUColor color; double location; } WSUGradientStop;

typedef struct WSUPaint {
    WSUPaintKind kind;
    WSUColor color;
    const WSUGradientStop *stops;
    int32_t stop_count;
    /// In unit coordinates of the shape's bounds, 0-1.
    WSUPoint start, end;
    /// For radial gradients, in points.
    double start_radius, end_radius;
    /// For materials: 0 thinnest to 4 thickest.
    int32_t material_thickness;
} WSUPaint;

/// Sets a shape element's geometry and how it is painted. Either paint may be
/// `WSUPaintNone`. `even_odd` selects the fill rule.
WSU_API void wsu_shape_set(WSUElement element, WSUPath path, const WSUPaint *fill, bool even_odd,
                           const WSUPaint *stroke, const WSUStrokeStyle *stroke_style);

typedef struct WSUShadow {
    WSUColor color;
    double radius;
    WSUPoint offset;
} WSUShadow;

/// A drop shadow behind an element. NULL removes it.
WSU_API void wsu_element_set_shadow(WSUElement element, const WSUShadow *shadow);

// MARK: Images

typedef enum WSUPixelFormat {
    /// 8 bits per channel, premultiplied alpha, sRGB.
    WSUPixelFormatBGRA8Premultiplied = 0,
    WSUPixelFormatRGBA8Premultiplied,
} WSUPixelFormat;

/// Copies the pixels. `scale` is pixels per point.
WSU_API WSUImage wsu_image_create_pixels(const uint8_t *pixels, int32_t width, int32_t height,
                                         int32_t bytes_per_row, WSUPixelFormat format, double scale);
/// Decodes PNG, JPEG, GIF, TIFF, BMP, ICO or HEIF data. NULL when it cannot be decoded.
WSU_API WSUImage wsu_image_create_encoded(const uint8_t *bytes, size_t length);
/// A glyph from the system icon font, tinted where it is shown. `name` is a
/// Segoe Fluent Icons glyph name or a "U+E8A5" code point.
WSU_API WSUImage wsu_image_create_symbol(const char *name, double point_size, int32_t weight);
/// The icon the system shows for a file or folder.
WSU_API WSUImage wsu_image_create_file_icon(const char *path, double point_size);
/// In points.
WSU_API WSUSize wsu_image_size(WSUImage image);
/// Calls `receive` with the image's pixels as BGRA8 premultiplied.
WSU_API WSUStatus wsu_image_read_pixels(WSUImage image,
                                        void (*receive)(void *context, const uint8_t *pixels, int32_t width,
                                                        int32_t height, int32_t bytes_per_row),
                                        void *context);
/// Encodes as "public.png", "public.jpeg" or "public.tiff". `quality` is 0-1 for lossy types.
WSU_API WSUStatus wsu_image_encode(WSUImage image, const char *type, double quality,
                                   void (*receive)(void *context, const uint8_t *bytes, size_t length),
                                   void *context);

typedef enum WSUImageInterpolation {
    WSUImageInterpolationDefault = 0,
    WSUImageInterpolationNone,
    WSUImageInterpolationHigh,
} WSUImageInterpolation;

/// Sets an image element's content. The image is stretched to the element's
/// frame; aspect handling is the shim's job. A tint with alpha above 0
/// recolours template images and symbols.
WSU_API void wsu_image_set(WSUElement element, WSUImage image, WSUImageInterpolation interpolation, WSUColor tint);

// MARK: Canvas: drawing the shim performs itself

// A canvas element shows the result of a list of drawing commands. The shim
// issues the commands between begin and end whenever its content changes;
// the bridge replays them when the element needs repainting. This backs
// SwiftUI's `Canvas`, `NSView.draw(_:)` and `NSBezierPath`.

/// Starts a new command list for the element, discarding the old one.
/// `size` is the canvas size in points.
WSU_API void wsu_canvas_begin(WSUElement element, WSUSize size);
WSU_API void wsu_canvas_end(WSUElement element);
WSU_API void wsu_canvas_save(WSUElement element);
WSU_API void wsu_canvas_restore(WSUElement element);
WSU_API void wsu_canvas_concat_transform(WSUElement element, WSUTransform transform);
WSU_API void wsu_canvas_clip(WSUElement element, WSUPath path, bool even_odd);
WSU_API void wsu_canvas_set_opacity(WSUElement element, double opacity);
WSU_API void wsu_canvas_fill(WSUElement element, WSUPath path, const WSUPaint *paint, bool even_odd);
WSU_API void wsu_canvas_stroke(WSUElement element, WSUPath path, const WSUPaint *paint, const WSUStrokeStyle *style);
WSU_API void wsu_canvas_draw_image(WSUElement element, WSUImage image, WSURect destination,
                                   WSUImageInterpolation interpolation, WSUColor tint);
WSU_API void wsu_canvas_draw_text(WSUElement element, const char *text, const WSUTextRun *runs, int32_t run_count,
                                  const WSUTextLayoutOptions *options, WSURect bounds);

/// Renders a command list into pixels without showing it, for
/// `NSImage(size:flipped:drawingHandler:)` and bitmap contexts. The canvas
/// element need not be in a window. `scale` is pixels per point.
WSU_API WSUImage wsu_canvas_snapshot(WSUElement element, double scale);

// MARK: Swap chain: the surface the Metal shim renders into

/// The Direct3D 11 device the bridge created, as an `ID3D11Device *` with a
/// reference added for the caller. The Metal shim builds on this device.
WSU_API void *wsu_graphics_device(void);
/// Sets the size of the swap chain's buffers in pixels and its format
/// (a `DXGI_FORMAT`). Any thread; serialised against presentation.
WSU_API WSUStatus wsu_swap_chain_configure(WSUElement element, int32_t pixel_width, int32_t pixel_height,
                                           uint32_t dxgi_format);
/// The swap chain as an `IDXGISwapChain1 *` with a reference added, or NULL
/// before it is configured. Any thread. The Metal shim acquires back buffers
/// and presents on its own render thread.
WSU_API void *wsu_swap_chain_native(WSUElement element);

// MARK: Scrolling

typedef struct WSUScrollCallbacks {
    void *context;
    /// The visible origin moved, by the user or by a call.
    void (*offset_changed)(void *context, WSUPoint offset);
    /// A user-driven scroll began or ended.
    void (*interaction_changed)(void *context, bool is_scrolling);
} WSUScrollCallbacks;

/// The scroll element's single child is its content; the shim sets the
/// content's frame, and its size is the scrollable extent.
WSU_API void wsu_scroll_set_callbacks(WSUElement element, const WSUScrollCallbacks *callbacks);
WSU_API void wsu_scroll_set_axes(WSUElement element, bool horizontal, bool vertical);
WSU_API void wsu_scroll_set_indicators_visible(WSUElement element, bool visible);
WSU_API WSUPoint wsu_scroll_offset(WSUElement element);
WSU_API void wsu_scroll_set_offset(WSUElement element, WSUPoint offset, bool animated);

// MARK: Stock controls

typedef struct WSUControlCallbacks {
    void *context;
    /// A button was pressed, or a field's text was committed with Enter.
    void (*activated)(void *context);
    /// A toggle, check box, slider, stepper, picker, segmented control or
    /// colour well changed. `value` is 0 or 1, the slider or stepper value,
    /// or the selected index.
    void (*value_changed)(void *context, double value);
    /// A text field's or editor's text changed.
    void (*text_changed)(void *context, const char *text);
    /// A slider drag or a field edit began or ended.
    void (*editing_changed)(void *context, bool is_editing);
    /// A colour well's colour changed.
    void (*color_changed)(void *context, WSUColor color);
    /// A field received a key the shim may want first (Enter, Escape, Tab,
    /// arrows). Return true to consume it.
    bool (*command)(void *context, const WSUKeyEvent *event);
    /// A field's selection moved. Offsets are in UTF-16 units, as AppKit counts.
    void (*selection_changed)(void *context, int32_t location, int32_t length);
} WSUControlCallbacks;

WSU_API void wsu_control_set_callbacks(WSUElement element, const WSUControlCallbacks *callbacks);

typedef enum WSUControlSize {
    WSUControlSizeRegular = 0,
    WSUControlSizeSmall,
    WSUControlSizeMini,
    WSUControlSizeLarge,
} WSUControlSize;

typedef enum WSUControlProminence {
    WSUControlProminenceStandard = 0,
    /// The accent-coloured default button.
    WSUControlProminenceProminent,
    /// No background until hovered.
    WSUControlProminenceBorderless,
    WSUControlProminenceDestructive,
} WSUControlProminence;

WSU_API void wsu_control_set_title(WSUElement element, const char *title);
/// An image shown with or instead of the title.
WSU_API void wsu_control_set_image(WSUElement element, WSUImage image);
WSU_API void wsu_control_set_size(WSUElement element, WSUControlSize size);
WSU_API void wsu_control_set_prominence(WSUElement element, WSUControlProminence prominence);
/// 0 or 1 for toggles and check boxes; the value for sliders, steppers and
/// determinate progress; the selected index for pickers and segmented controls.
WSU_API void wsu_control_set_value(WSUElement element, double value);
WSU_API double wsu_control_value(WSUElement element);
WSU_API void wsu_control_set_range(WSUElement element, double minimum, double maximum, double step);
/// Replaces a picker's or segmented control's items.
WSU_API void wsu_control_set_items(WSUElement element, const char *const *titles, int32_t count);
/// For progress: indeterminate, and a spinner instead of a bar.
WSU_API void wsu_progress_set_style(WSUElement element, bool indeterminate, bool circular);
WSU_API void wsu_color_well_set(WSUElement element, WSUColor color, bool supports_alpha);

/// The size the control wants for the given proposal, as its WinUI template
/// measures. A width or height of infinity means unconstrained.
WSU_API WSUSize wsu_control_measure(WSUElement element, WSUSize proposed);

// Text fields and editors.
WSU_API void wsu_field_set_text(WSUElement element, const char *text);
/// Calls `receive` with the field's current text.
WSU_API void wsu_field_read_text(WSUElement element, void (*receive)(void *context, const char *text), void *context);
WSU_API void wsu_field_set_placeholder(WSUElement element, const char *text);
WSU_API void wsu_field_set_font(WSUElement element, WSUFont font, WSUColor color);
WSU_API void wsu_field_set_editable(WSUElement element, bool editable);
/// Draws no border or background, for fields the app styles itself.
WSU_API void wsu_field_set_plain(WSUElement element, bool plain);
WSU_API void wsu_field_set_alignment(WSUElement element, WSUTextAlignment alignment);
/// In UTF-16 units.
WSU_API void wsu_field_set_selection(WSUElement element, int32_t location, int32_t length);
WSU_API void wsu_field_selection(WSUElement element, int32_t *location, int32_t *length);
/// Replaces the selected text, as typing would, so that undo records it.
WSU_API void wsu_field_insert(WSUElement element, const char *text);
/// For editors: the height the text needs at the given width.
WSU_API double wsu_field_content_height(WSUElement element, double width);
WSU_API void wsu_field_scroll_selection_to_visible(WSUElement element);

// MARK: Menus

typedef enum WSUMenuItemState {
    WSUMenuItemStateOff = 0,
    WSUMenuItemStateOn,
    WSUMenuItemStateMixed,
} WSUMenuItemState;

typedef struct WSUMenuItem {
    /// NULL or "" with `is_separator` false is an error.
    const char *title;
    bool is_separator;
    bool enabled;
    WSUMenuItemState state;
    /// Shows the state as a check mark that the user can toggle.
    bool is_toggle;
    /// A virtual-key code, or 0 for no shortcut.
    uint32_t shortcut_key;
    uint32_t shortcut_modifiers;
    WSUImage image;
    /// A nested menu, or NULL.
    WSUMenu submenu;
    /// Passed back to `WSUMenuCallbacks.chosen`.
    uint64_t tag;
    const char *tooltip;
} WSUMenuItem;

typedef struct WSUMenuCallbacks {
    void *context;
    void (*chosen)(void *context, uint64_t tag);
    /// The menu is about to open: the moment to refresh enabled and checked
    /// states with `wsu_menu_update_item`.
    void (*will_open)(void *context);
    void (*closed)(void *context);
} WSUMenuCallbacks;

/// A menu: the items of a menu bar, of one of its menus, or of a context menu.
WSU_API WSUMenu wsu_menu_create(const char *title, const WSUMenuCallbacks *callbacks);
/// Replaces every item. Submenus are retained.
WSU_API void wsu_menu_set_items(WSUMenu menu, const WSUMenuItem *items, int32_t count);
/// Changes one item in place, found by tag.
WSU_API void wsu_menu_update_item(WSUMenu menu, uint64_t tag, const WSUMenuItem *item);
/// Shows the menu as a context menu at a point in the element's coordinates.
WSU_API void wsu_menu_popup(WSUMenu menu, WSUElement anchor, WSUPoint location);
/// The context menu shown when the user right-clicks the element. NULL removes it.
WSU_API void wsu_element_set_context_menu(WSUElement element, WSUMenu menu);
/// A menu that drops down from a button element when it is pressed.
WSU_API void wsu_button_set_menu(WSUElement element, WSUMenu menu);

// MARK: Popovers, sheets and alerts

typedef enum WSUEdge { WSUEdgeTop = 0, WSUEdgeLeading, WSUEdgeBottom, WSUEdgeTrailing } WSUEdge;

/// Shows `content` in a light-dismiss popup pointing at `anchor_rect` in
/// `anchor`'s coordinates. `dismissed` is called however it closes.
WSU_API WSUStatus wsu_popover_show(WSUElement content, WSUSize content_size, WSUElement anchor,
                                   WSURect anchor_rect, WSUEdge preferred_edge,
                                   void (*dismissed)(void *context), void *context);
WSU_API void wsu_popover_dismiss(WSUElement content);
WSU_API void wsu_popover_set_content_size(WSUElement content, WSUSize content_size);

/// Shows `content` as a modal sheet over the window. Input to the rest of the
/// window is blocked until `wsu_sheet_dismiss`.
WSU_API WSUStatus wsu_sheet_show(WSUWindow window, WSUElement content, WSUSize content_size);
WSU_API void wsu_sheet_dismiss(WSUElement content);

typedef enum WSUAlertStyle {
    WSUAlertStyleInformational = 0,
    WSUAlertStyleWarning,
    WSUAlertStyleCritical,
} WSUAlertStyle;

typedef enum WSUAlertButtonRole {
    WSUAlertButtonDefault = 0,
    WSUAlertButtonCancel,
    WSUAlertButtonDestructive,
} WSUAlertButtonRole;

typedef struct WSUAlertButton {
    const char *title;
    WSUAlertButtonRole role;
} WSUAlertButton;

typedef struct WSUAlert {
    WSUAlertStyle style;
    const char *title;
    const char *message;
    const WSUAlertButton *buttons;
    int32_t button_count;
    /// A check box under the message, such as "Don't ask again". NULL for none.
    const char *suppression_title;
    /// Extra content between the message and the buttons, or NULL.
    WSUElement accessory;
    WSUSize accessory_size;
} WSUAlert;

/// Shows an alert over `window`, or app-wide when `window` is NULL. Returns
/// at once; `completed` is called with the index of the chosen button.
WSU_API WSUStatus wsu_alert_show(WSUWindow window, const WSUAlert *alert,
                                 void (*completed)(void *context, int32_t button_index, bool suppressed),
                                 void *context);
/// As `wsu_alert_show`, but does not return until a button is chosen, while
/// still running the UI loop. For `NSAlert.runModal()`. Returns the index.
WSU_API int32_t wsu_alert_run_modal(WSUWindow window, const WSUAlert *alert, bool *suppressed);

// MARK: File dialogs

typedef struct WSUFileType {
    /// Shown in the type list, such as "LAD designs".
    const char *name;
    /// Extensions without dots; NULL-terminated by `extension_count`.
    const char *const *extensions;
    int32_t extension_count;
} WSUFileType;

typedef struct WSUFileDialog {
    bool is_save;
    const char *title;
    /// The confirm button's text, or NULL for the default.
    const char *prompt;
    const char *message;
    const char *directory;
    /// For save: the suggested name.
    const char *file_name;
    const WSUFileType *types;
    int32_t type_count;
    bool allows_other_types;
    bool can_choose_files;
    bool can_choose_directories;
    bool allows_multiple;
    bool can_create_directories;
    /// Extra check boxes added to the dialog. Windows file dialogs accept only
    /// simple added controls, so an AppKit accessory view is reduced to these.
    const char *const *option_titles;
    bool *option_values;
    int32_t option_count;
} WSUFileDialog;

/// Shows the dialog and waits for it, running the UI loop meanwhile. Calls
/// `receive` once per chosen path; returns true when the user confirmed.
/// `option_values` is updated with the check boxes' final states.
WSU_API bool wsu_file_dialog_run(WSUWindow parent, WSUFileDialog *dialog,
                                 void (*receive)(void *context, const char *path), void *context);

/// The system colour picker, shared by the app like macOS's colour panel.
WSU_API void wsu_color_panel_show(WSUColor initial, bool supports_alpha,
                                  void (*changed)(void *context, WSUColor color), void *context);
WSU_API void wsu_color_panel_hide(void);

// MARK: Drag and drop

enum {
    WSUDragOperationNone = 0,
    WSUDragOperationCopy = 1 << 0,
    WSUDragOperationLink = 1 << 1,
    WSUDragOperationMove = 1 << 2,
};

typedef struct WSUDragSessionRef *WSUDragSession;

/// The types the drag offers.
WSU_API int32_t wsu_drag_type_count(WSUDragSession session);
WSU_API const char *wsu_drag_type(WSUDragSession session, int32_t index);
/// As `wsu_clipboard_read`, for the dragged data. Valid during `dropped` only
/// for some sources, so read there.
WSU_API WSUStatus wsu_drag_read(WSUDragSession session, const char *type,
                                void (*receive)(void *context, const uint8_t *bytes, size_t length),
                                void *context);

typedef struct WSUDropCallbacks {
    void *context;
    /// Each returns the operation the element would perform, shown to the
    /// user as the cursor badge. `location` is in the element's coordinates.
    uint32_t (*entered)(void *context, WSUDragSession session, WSUPoint location, uint32_t allowed);
    uint32_t (*updated)(void *context, WSUDragSession session, WSUPoint location, uint32_t allowed);
    void (*exited)(void *context, WSUDragSession session);
    /// Returns whether the drop was accepted.
    bool (*dropped)(void *context, WSUDragSession session, WSUPoint location, uint32_t operation);
    /// The drag ended, whether or not it was dropped here.
    void (*ended)(void *context);
} WSUDropCallbacks;

/// Makes the element a drop target. NULL stops it being one.
WSU_API void wsu_element_set_drop_callbacks(WSUElement element, const WSUDropCallbacks *callbacks);

/// Starts dragging data out of the element, from within a pointer-down or
/// pointer-move callback. `preview` is shown under the pointer. `completed`
/// reports the operation the target performed.
WSU_API WSUStatus wsu_drag_begin(WSUElement source, const WSUDataItem *items, int32_t count, WSUImage preview,
                                 uint32_t allowed, void (*completed)(void *context, uint32_t operation),
                                 void *context);

// MARK: Verification

/// Renders the element and its children as WinUI would show them, and calls
/// `receive` with BGRA8 premultiplied pixels, or with NULL on failure. This is
/// the supported way to check UI output: screen capture cannot see WinUI
/// content (see Docs/winui-bridge-spike.md). Swap-chain content is not
/// included; read that back through Direct3D.
WSU_API void wsu_element_render(WSUElement element,
                                void (*receive)(void *context, const uint8_t *pixels, int32_t width,
                                                int32_t height, int32_t bytes_per_row),
                                void *context);

#ifdef __cplusplus
}
#endif
