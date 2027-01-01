// Internal.h: declarations shared by the bridge's source files.
//
// Layout of the sources (build.ps1 compiles every .cpp in this folder):
//   Core.cpp           handles, errors, threads, application, run loop, system services
//   Window.cpp         windows
//   Element.cpp        elements, accessibility, cursors, verification
//   Input.cpp          pointer, key and focus dispatch, the same rules as the headless platform
//   Text.cpp           fonts and text
//   Graphics.cpp       paths, paints, shapes, shadows, images
//   Canvas.cpp         canvas elements: command lists drawn with Direct2D
//   SwapChain.cpp      swap-chain elements
//   Clipboard.cpp      the clipboard
//   WebView.cpp        web views, on WebView2, each on a thread of its own
//   Unimplemented.cpp  the rest of the interface, failing cleanly
#pragma once

#define WSU_BRIDGE_BUILD
#include "../include/WSUBridge.h"

namespace wsu {

namespace wf = winrt::Windows::Foundation;
namespace mux = winrt::Microsoft::UI::Xaml;
namespace muxc = winrt::Microsoft::UI::Xaml::Controls;
namespace muxm = winrt::Microsoft::UI::Xaml::Media;
namespace muxs = winrt::Microsoft::UI::Xaml::Shapes;
namespace muxd = winrt::Microsoft::UI::Xaml::Documents;
namespace muxi = winrt::Microsoft::UI::Xaml::Input;
namespace muxa = winrt::Microsoft::UI::Xaml::Automation;
namespace muxap = winrt::Microsoft::UI::Xaml::Automation::Peers;
namespace muxapr = winrt::Microsoft::UI::Xaml::Automation::Provider;
namespace mud = winrt::Microsoft::UI::Dispatching;
namespace muc = winrt::Microsoft::UI::Composition;
namespace mui = winrt::Microsoft::UI::Input;
namespace muw = winrt::Microsoft::UI::Windowing;

// MARK: Errors

/// Records the failure that `wsu_last_error_message` reports on this thread.
void set_error(HRESULT code, const char *format, ...);
/// Call inside a catch block: records the exception being handled.
void report_exception(const char *function) noexcept;
/// Records that `function` is not implemented yet.
void set_not_implemented(const char *function);

/// Runs `body`, turning any exception into a recorded error and `failure`.
template <typename R, typename F> R guarded(const char *function, R failure, F &&body) noexcept
{
    try { return body(); }
    catch (...) { report_exception(function); return failure; }
}
template <typename F> void guarded_void(const char *function, F &&body) noexcept
{
    try { body(); }
    catch (...) { report_exception(function); }
}

// MARK: Threads

/// The thread that called `wsu_application_run`; 0 before that.
extern DWORD g_ui_thread;
[[noreturn]] void ui_thread_violation(const char *function);
#ifdef WSU_DEBUG
#define WSU_UI_THREAD() do { if (::wsu::g_ui_thread && GetCurrentThreadId() != ::wsu::g_ui_thread) ::wsu::ui_thread_violation(__func__); } while (0)
#else
#define WSU_UI_THREAD() ((void)0)
#endif

// MARK: Strings

std::wstring widen(const char *utf8);
std::wstring widen(const char *utf8, size_t length);
std::string narrow(std::wstring_view text);

// MARK: Clipboard formats (Clipboard.cpp)

/// HTML as Windows' "HTML Format" (CF_HTML): a header of UTF-8 byte offsets
/// to the document and to the fragment marked in its body.
std::string cf_html_from_html(std::string_view html);
/// The HTML document an "HTML Format" holds: from StartHTML to EndHTML, or
/// the fragment when there is no document.
std::string html_from_cf_html(std::string_view cf_html);

// MARK: File promises (FilePromises.cpp)

/// A drag's file promises (WSUFilePromises) and the folder of the drag's own
/// they are written in, shared with the writes in flight.
struct FilePromises;
/// Makes the drag's folder in the user's temporary folder, and a folder for
/// each promise in it. Throws when it cannot.
std::shared_ptr<FilePromises> promises_make(WSUFilePromises const &promises);
/// Where each promise is to be written, in order.
std::vector<std::wstring> const &promises_paths(FilePromises const &promises);
enum class PromisesState { Waiting, Written, NothingWritten };
/// The drag was released over another app's target. The first call asks
/// for every promise to be written; until each is done the answer is
/// Waiting, then the paths written are put in `written`.
PromisesState promises_release(std::shared_ptr<FilePromises> const &promises, std::vector<std::wstring> &written);
bool promises_started(FilePromises const &promises);
/// Runs `function` on the UI thread once every promise asked for is done.
void promises_on_written(FilePromises &promises, std::function<void()> function);
/// The drag is over. Its folder is removed once every promise asked for is
/// done and the linger (a minute) has passed; at once when none was asked for.
void promises_drag_ended(std::shared_ptr<FilePromises> const &promises);
void promises_set_linger(FilePromises &promises, DWORD milliseconds);
/// Removes what is left of every drag's folder. As the application ends.
void promise_folders_remove_all() noexcept;
/// `name` as Windows allows a file's name.
std::wstring safe_file_name(std::wstring name);

// MARK: Web views (WebView.cpp)

/// Ends every web view's processes and removes their data. As the
/// application ends.
void web_views_end_all() noexcept;

// MARK: Handles

enum class ObjectType : uint32_t { Window = 1, Element, Path, Font, Image, Menu, DragSession, AlertSession, WebView };

/// The base of every handle: a counted reference with a type tag.
struct Object
{
    static constexpr uint32_t live_magic = 0x42555357; // "WSUB"
    explicit Object(ObjectType type) noexcept : type(type) {}
    Object(Object const &) = delete;
    Object &operator=(Object const &) = delete;
    virtual ~Object() { magic = 0xDEADDEAD; }

    void retain() noexcept { refs.fetch_add(1, std::memory_order_relaxed); }
    void release() noexcept
    {
        if (refs.fetch_sub(1, std::memory_order_acq_rel) == 1) delete this;
    }

    uint32_t magic = live_magic;
    ObjectType type;
    std::atomic<int32_t> refs{1};
};

const char *object_type_name(ObjectType type) noexcept;

/// Checks a handle and casts it, recording an error when it is not a live
/// object of type T.
template <typename T> T *from_handle(const void *handle, const char *function) noexcept
{
    auto object = static_cast<Object *>(const_cast<void *>(handle));
    if (!object)
    {
        set_error(E_INVALIDARG, "%s: the %s handle is NULL", function, object_type_name(T::object_type));
        return nullptr;
    }
    if (object->magic != Object::live_magic || object->type != T::object_type)
    {
        set_error(E_INVALIDARG, "%s: the handle is not a live %s", function, object_type_name(T::object_type));
        return nullptr;
    }
    return static_cast<T *>(object);
}

template <typename H, typename T> H to_handle(T *object) noexcept
{
    return reinterpret_cast<H>(static_cast<Object *>(object));
}

/// A counted reference held inside the bridge.
template <typename T> struct Ref
{
    T *p = nullptr;
    Ref() = default;
    explicit Ref(T *object) : p(object) { if (p) p->retain(); }
    Ref(Ref const &other) : p(other.p) { if (p) p->retain(); }
    Ref(Ref &&other) noexcept : p(other.p) { other.p = nullptr; }
    Ref &operator=(Ref other) noexcept { std::swap(p, other.p); return *this; }
    ~Ref() { if (p) p->release(); }
    T *operator->() const { return p; }
    T *get() const { return p; }
    explicit operator bool() const { return p != nullptr; }
};

// MARK: Application

struct Window;
struct Element;

struct App
{
    WSUApplicationCallbacks callbacks{};
    WSUTheme theme = WSUThemeSystem;
    std::wstring display_name;
    bool keeps_running_without_windows = false;
    mud::DispatcherQueue queue{nullptr};
    bool launched = false;
    bool terminating = false;
    /// Open windows, in creation order. Each holds a reference.
    std::vector<Window *> windows;
    /// One of the app's windows is the active window (`active_changed`).
    bool active = false;
    /// The icon set with `wsu_application_set_icon` (an Image), and the badge.
    Ref<Object> icon;
    std::wstring badge;
};
App &app();

/// Runs `function` on the UI thread soon. Any thread.
void post_to_ui(std::function<void()> function);
/// Something reached the shim's world: will_wait is due once the loop is idle.
void loop_activity();
/// Seconds on a monotonic clock.
double monotonic_seconds() noexcept;
uint32_t modifiers_now() noexcept;
/// GetKeyboardState, with the modifier keys `modifiers_now` reports: the
/// state a key's characters are worked out with.
void keyboard_state_now(BYTE state[256]) noexcept;
mux::ElementTheme element_theme(WSUTheme theme) noexcept;
/// The background Windows 11 gives a title bar of the theme, which the menu
/// bar under it shares so that the two read as one strip of chrome.
winrt::Windows::UI::Color chrome_background_color(WSUTheme theme) noexcept;
/// Called by a window once it has closed.
void application_window_closed(Window *window);
void application_terminate(bool force);
/// Whether the system is in dark mode right now.
bool system_is_dark();
/// The app became active or stopped being active: calls `active_changed`
/// when that changes anything. (Core.cpp)
void application_set_active(bool active);
/// Shows the application's icon and badge on a window, new or whose taskbar
/// button was just made. (Core.cpp)
void application_icon_apply(Window *window);
void application_badge_apply(Window *window);

// MARK: Windows

struct Window : Object
{
    static constexpr ObjectType object_type = ObjectType::Window;
    Window() : Object(ObjectType::Window) {}
    ~Window() override;

    mux::Window xaml{nullptr};
    muw::AppWindow app_window{nullptr};
    HWND hwnd = nullptr;
    /// The content element; the window holds a reference.
    Element *root = nullptr;
    WSUWindowCallbacks callbacks{};
    uint32_t style = 0;
    std::wstring title;
    bool document_edited = false;
    /// Closing by the bridge's own request, which skips `should_close`.
    bool closing = false;
    bool closed = false;
    bool active = false;
    /// The background mode reports the window active without Windows having
    /// activated it (`wsu_window_show(window, true)`, note 160).
    bool activation_pretended = false;
    bool minimized = false;
    /// Shown and not minimized, as `occlusion_changed` last reported it
    /// (Window.cpp, update_occlusion). A new window is hidden.
    bool visible = false;
    /// A call is showing, hiding, minimizing or restoring the window: it
    /// reports `occlusion_changed` when it is done.
    int occlusion_deferred = 0;
    WSUSize min_content{};
    /// Infinity on an axis is no limit.
    WSUSize max_content{INFINITY, INFINITY};
    /// The content size `resized` last reported (or the first one).
    WSUSize reported_size{};
    Window *owner = nullptr;
    std::vector<Window *> owned;
    bool (*key_preview)(void *, const WSUKeyEvent *, bool) = nullptr;
    void *key_preview_context = nullptr;
    /// The theme the window shows: its own, or the application's when its
    /// own (`own_theme`, from `wsu_window_set_theme`) is System.
    WSUTheme theme = WSUThemeSystem;
    WSUTheme own_theme = WSUThemeSystem;
    /// Whether the title bar has colours of the bridge's through
    /// AppWindowTitleBar, which only a window whose content runs under the
    /// title bar is given (apply_chrome_theme).
    bool title_bar_coloured = false;
    double last_scale = 0;
    /// The bridge's own resizes are under way: the user's limits do not apply.
    int sizing_by_call = 0;
    /// Between WM_ENTERSIZEMOVE and WM_EXITSIZEMOVE; `live_resizing` once
    /// the loop sized the window (WM_SIZING), so that a move is no resize.
    bool in_size_move = false;
    bool live_resizing = false;
    /// The last WM_ACTIVATE: whether it was a click's, and for a
    /// deactivation the window being activated.
    bool activation_by_click = false;
    HWND activation_other = nullptr;
    /// The window was deactivated towards a dialog the bridge shows for it,
    /// keeping its popovers, which close when activation goes anywhere else
    /// but back to the window (V8).
    bool popovers_kept_for_dialog = false;
    /// As `wsu_window_set_always_on_top` set it, for a presenter made later.
    bool always_on_top = false;

    // Transparency (Transparency.cpp, version 5).
    /// As `wsu_window_set_opaque` set it. A window that is not opaque has a
    /// transparent system backdrop, and DWM composes its redirection surface,
    /// painted transparent black, with its alpha.
    bool opaque = true;
    /// As `wsu_window_set_opacity` set it, 0 to 1.
    double opacity = 1;
    WSUPointerPassThrough pass_through = WSUPointerPassThroughNone;
    /// With Transparent: the pointer was last found over a part of the
    /// window that draws nothing, so the window lets it through now.
    bool passing_pointer = false;
    /// As `wsu_window_set_activates_on_click` set it: false keeps the window
    /// WS_EX_NOACTIVATE.
    bool activates_on_click = true;

    /// What the bridge does to the window now does not activate it
    /// (ActivationRefusal, Window.cpp): its activation is refused, its
    /// position changes take no activation, and a presenter's change of its
    /// extended style gains WS_EX_NOACTIVATE.
    int refusing_activation = 0;

    // Full screen (`wsu_window_set_full_screen`, Window.cpp).
    /// WinUI's full-screen presenter is the window's: it covers its monitor.
    bool full_screen = false;
    /// The window is entering or leaving full screen (Window.cpp,
    /// FullScreenChanging): the presenter's change does not activate it
    /// unless it is active already, nor show it if hidden.
    bool full_screen_changing = false;
    bool full_screen_changing_hidden = false;
    /// The system minimized the window in full screen, and it leaves so: it
    /// stays minimized (V4).
    bool full_screen_changing_iconic = false;
    /// While in full screen: the overlapped presenter the window had, set
    /// back when it leaves, with the style it had then, whether it was
    /// maximized, and its frame (the visible one, in points).
    muw::OverlappedPresenter kept_presenter{nullptr};
    uint32_t kept_style = 0;
    bool kept_maximized = false;
    WSURect kept_frame{};

    // Input state, kept by Input.cpp. Each element here holds a reference.
    /// The element with keyboard focus, as the interface sees it; WinUI's
    /// own focus follows it whenever the window can take focus.
    Element *focused = nullptr;
    /// XAML's focus was moved while the window was not active: it is moved
    /// again once the window is (Input.cpp, sync_xaml_focus).
    bool focus_sync_pending = false;
    /// Elements under the pointer that track it, innermost first.
    std::vector<Element *> hovered;
    WSUPoint pointer{};
    bool has_pointer = false;
    /// A click activated the window at this time, and no press has taken
    /// it yet (`WSUPointerEvent.activated_window`); negative for none.
    double click_activation_time = -1;
    /// A touch pinch has reported its beginning.
    bool pinching = false;

    // Menus, popovers and sheets (Menus.cpp, Presentations.cpp).
    /// The menu bar's menu; a Menu.
    Ref<Object> menu_bar;
    std::shared_ptr<struct WindowMenuBar> menu_bar_view;
    std::shared_ptr<struct WindowLayers> layers;
    /// The cursor and the tooltip the hover path shows (Input.cpp, V5).
    std::shared_ptr<struct PointerShows> shows;
};

/// Window scale in pixels per point, from its monitor's DPI.
double window_scale(Window const *window) noexcept;
/// The window's visible frame in points, without the invisible resize border.
WSURect window_visible_frame(Window const *window);
/// Closes without consulting `should_close`.
void window_close(Window *window);
/// Applies the app theme to every open window, but to those with a theme
/// of their own.
void windows_apply_theme(WSUTheme theme);
/// The app's activation changed (WM_ACTIVATEAPP): a window still active is
/// deactivated first, then the app's change is reported. (Window.cpp)
void application_activation(bool active);

/// Gives the window's Win32 and DWM state what its transparency, pass-through
/// and activation settings ask for: the backdrop, DWM's alpha, the layered,
/// transparent and no-activate extended styles, and a borderless window's
/// square corners. Called when a setting changes and after a presenter is
/// set, which may reset them. (Transparency.cpp)
void window_apply_transparency(Window *window);
/// The window's redirection surface is to be painted transparent black on
/// WM_ERASEBKGND: it is not opaque. (Transparency.cpp)
bool window_paints_clear(Window const *window) noexcept;
/// Whether the window draws something at `point`, in content coordinates, by
/// the rules at `wsu_window_takes_pointer_at`. (Transparency.cpp)
bool window_draws_at(Window *window, WSUPoint point);
/// Where `wsu_testing_pointer_over` put the pointer, in screen pixels, while
/// it has: what the bridge's looks at the pointer take instead of the real
/// pointer's. (Transparency.cpp)
std::optional<POINT> testing_pointer_position() noexcept;

/// The bridge handled a pointer move in the window to `point`, in content
/// coordinates: a pointer hidden until it moves shows again if it is
/// somewhere other than where it was hidden. (PointerVisibility.cpp)
void pointer_visibility_moved(Window const *window, WSUPoint point) noexcept;

/// Only `wsu_window_show(window, true)` and the user activate a window: the
/// bridge never takes activation, or the foreground, by anything else it
/// does. Two guards keep it so (Window.cpp):
///
/// * Focus. Setting Win32 focus in a window that is not active activates it,
///   and WinUI sets focus whenever XAML's focus moves (the bridge's own
///   focus sync, a dialog or menu opening, content replaced). A hook on the
///   UI thread refuses focus in a WinUI window that is not the active window,
///   and in a WinUI pop-up whose owner is not; XAML keeps its own focus,
///   which the window gets when it is activated. Installed at launch.
/// * Calls. While an ActivationRefusal lives, what the bridge does to a
///   window that is not active (showing it, restoring, maximizing, a
///   presenter's change, moving and sizing) cannot activate it.
void windows_guard_activation();

/// See `windows_guard_activation`. Does nothing for a window that is active
/// already, or inside another refusal for it. `foreground` also makes a
/// shown window WS_EX_NOACTIVATE meanwhile, for the calls (maximizing,
/// restoring) whose ShowWindow asks Windows for the foreground before it
/// asks the thread for activation.
struct ActivationRefusal
{
    explicit ActivationRefusal(Window *window, bool foreground = false);
    ~ActivationRefusal();
    ActivationRefusal(ActivationRefusal const &) = delete;
    ActivationRefusal &operator=(ActivationRefusal const &) = delete;
    Window *window;
    HWND hwnd = nullptr;
    bool engaged = false;
};
/// While this lives, a dialog box (class #32770) the UI thread makes cannot
/// be activated: it is WS_EX_NOACTIVATE and its activation is refused, until
/// this ends. For a dialog box of the bridge's own shown while the app is not
/// in front, or in the background mode (Window.cpp).
struct DialogActivationRefusal
{
    DialogActivationRefusal();
    ~DialogActivationRefusal();
    DialogActivationRefusal(DialogActivationRefusal const &) = delete;
    DialogActivationRefusal &operator=(DialogActivationRefusal const &) = delete;
    size_t first;
};
/// Whether `hwnd` is the active window of the UI thread, or the foreground
/// window: what the bridge does to it then takes nothing from anyone.
bool window_is_active_now(HWND hwnd) noexcept;

/// The background mode: the environment variable WSU_BACKGROUND is "1" when
/// the app starts (for tools that run an app on the user's desktop). The
/// bridge then never activates a window at the system's level, whatever is
/// asked, and shows windows without activating them; to the shim it reports
/// what an app in front would see: the window asked to activate is active,
/// and the app with it (Window.cpp, note 160). Read once. (Core.cpp)
bool background_mode() noexcept;

// MARK: Menus, popovers, sheets, dialogs, drag and drop
// (Menus.cpp, Presentations.cpp, Dialogs.cpp, DragDrop.cpp, FileIcons.cpp)

/// A nested run of the UI loop, for the modal calls. Posted functions,
/// watched events, input and other windows keep working inside it.
struct ModalLoop
{
    bool done = false;
};
void modal_loop_run(ModalLoop &loop);
void modal_loop_end(ModalLoop &loop);

/// The height of the window's menu bar above its root element; 0 without one.
double window_menu_bar_height(Window const *window) noexcept;
/// The menu bar's shortcuts, after the key preview and before the focused
/// control. True when an item was chosen.
bool menu_bar_perform_shortcut(Window *window, WSUKeyEvent const *event);
bool window_has_menu_shortcuts(Window const *window) noexcept;
/// A secondary release at `point` (content coordinates) that no callback
/// handled, whose press none handled either: shows the nearest context menu
/// at or above `target`.
void context_menu_after_release(Window *window, Element *target, WSUPoint point);
/// The window's theme changed: menus and presentations follow.
void menus_theme_changed(Window *window);
/// A button was pressed: true when it has a menu, which drops down instead
/// of the button activating.
bool button_menu_pressed(Element *button);

/// When a sheet or popover covers `point` (content coordinates), the layer
/// that decides what is hit there: `layer` is its content (NULL when a sheet
/// blocks the point), with the layer's origin in the window and its size.
bool layer_at(Window *window, WSUPoint point, Element **layer, WSUPoint *origin, WSUSize *size);
/// A press outside every shown popover dismisses them; true when it did,
/// and the press is then consumed.
bool popovers_dismiss_for_press(Window *window, WSUPoint point);
/// An unhandled Escape: dismisses the front popover; true when there was one.
bool popover_dismiss_front(Window *window);
/// While a sheet is shown, keys go to it unless focus is in it or in a
/// popover: the sheet's content, or NULL when nothing overrides `focused`.
Element *layer_key_target(Window *window, Element *focused);
/// The window was hidden, minimized or closed: its popovers are dismissed,
/// and when it closed its sheet too.
void layers_window_lost(Window *window, bool closed);
/// The window was deactivated: its popovers are dismissed, during the event
/// (note 124).
void layers_window_deactivated(Window *window);
/// Whether an alert is shown over the window now, taking every press in it
/// (V6). (Dialogs.cpp)
bool alert_shown_over(Window const *window);
/// Whether `hwnd` is a dialog the bridge shows for the window: the colour
/// panel, or a file dialog the window owns while it is shown. Activation
/// moving to one keeps the window's popovers (V8). (Dialogs.cpp)
bool dialog_shown_for(Window const *window, HWND hwnd);
/// The window's theme changed: its popover and sheet layers follow.
void layers_theme_changed(Window *window);
/// The window's content size changed: sheets and popovers keep their place.
void layers_window_resized(Window *window);
/// Makes the window's root take drops for the elements with drop callbacks.
void drop_install(Window *window);

// MARK: Paths

struct PathCommand
{
    enum Op : uint8_t { Move, Line, Quad, Cubic, Close } op;
    WSUPoint p[3];
};

struct Path : Object
{
    static constexpr ObjectType object_type = ObjectType::Path;
    Path() : Object(ObjectType::Path) {}

    std::vector<PathCommand> commands;
    WSUPoint current{};
    WSUPoint figure_start{};
    bool has_current = false;
    /// What the whole path is, when it is a single simple primitive. Lets a
    /// clip use the cheapest exact geometry.
    enum class Simple : uint8_t { Empty, Rect, RoundedRect, Other } simple = Simple::Empty;
    WSURect simple_rect{};
    WSUSize simple_radii{};
};

muxm::Geometry make_xaml_geometry(Path const &path, bool even_odd);
winrt::com_ptr<ID2D1Geometry> make_d2d_geometry(Path const &path, bool even_odd);
WSURect path_bounds(Path const &path);
ID2D1Factory1 *d2d_factory();
IDWriteFactory *dwrite_factory();
IWICImagingFactory *wic_factory();

// MARK: Fonts and text

struct Font : Object
{
    static constexpr ObjectType object_type = ObjectType::Font;
    Font() : Object(ObjectType::Font) {}

    WSUFontDescription description{};
    /// The family actually used, after resolving NULL and designs.
    std::wstring family;
    std::wstring requested_family;
    muxm::FontFamily xaml_family{nullptr};
};

struct TextRunSpec
{
    std::wstring text;
    Ref<Font> font;
    WSUColor color{};
    bool underline = false;
    bool strikethrough = false;
    double tracking = 0;
    /// Behind the run; an alpha of 0 for none.
    WSUColor background{};
};

struct TextSpec
{
    std::vector<TextRunSpec> runs;
    WSUTextLayoutOptions options{};
    bool empty() const { return runs.empty(); }
};

/// Builds a text spec from the interface's arguments, validating runs.
TextSpec make_text_spec(const char *text, const WSUTextRun *runs, int32_t run_count,
                        const WSUTextLayoutOptions *options);
/// A fresh text block with the bridge's fixed text settings.
muxc::TextBlock make_text_block();
/// Configures `block` to show `spec` laid out for `available`, applying
/// truncation and shrinking exactly as measurement does. Returns the size the
/// text occupies.
WSUSize layout_text_block(muxc::TextBlock const &block, TextSpec const &spec, WSUSize available);

// MARK: Images

struct Image : Object
{
    static constexpr ObjectType object_type = ObjectType::Image;
    Image() : Object(ObjectType::Image) {}

    int32_t width = 0, height = 0;
    double scale = 1;
    /// BGRA8, premultiplied, rows packed. Never changed after creation, so
    /// any thread may read it.
    std::vector<uint8_t> pixels;
    /// A template is shown as its coverage filled with the tint. Symbols are
    /// templates from the start. Set from any thread.
    std::atomic<bool> is_template{false};
    /// UI thread only.
    muxm::Imaging::WriteableBitmap bitmap{nullptr};
};

muxm::ImageSource image_source(Image &image, WSUColor tint, bool nearest, int32_t target_width,
                               int32_t target_height);
/// Makes sure COM can be used on a thread that is not the UI thread, for the
/// "any thread" functions that use WIC.
void ensure_com_for_any_thread();
/// Pixels of an image drawn at another size, BGRA8 premultiplied.
std::vector<uint8_t> image_pixels_at(Image &image, int32_t width, int32_t height);

// MARK: Elements

struct PaintSpec
{
    WSUPaintKind kind = WSUPaintNone;
    WSUColor color{};
    std::vector<WSUGradientStop> stops;
    WSUPoint start{}, end{};
    double start_radius = 0, end_radius = 0;
    double start_angle = 0, end_angle = 0;
    int32_t material_thickness = 0;
};
PaintSpec make_paint_spec(const WSUPaint *paint);

// MARK: Drawing surfaces (Canvas.cpp, SwapChain.cpp)

/// How a text element shows a text in a frame of `frame`'s size, for drawing
/// the same text another way: a canvas draws it with DirectWrite. (Text.cpp)
struct TextPlan
{
    /// The runs shown: the text, or its head- or middle-truncated form.
    TextSpec shown;
    /// The factor every font size is shrunk by.
    double scale = 1;
    /// 0 for no limit.
    int32_t max_lines = 0;
    bool single_line = false;
    /// The last line shown ends in an ellipsis where the text is cut.
    bool trim = true;
    /// A line's natural height, the tallest of the text's fonts; lines are
    /// this plus the line spacing apart.
    double line_height = 0;
    /// From the frame's top to the first line's baseline, as drawn.
    double first_baseline = 0;
    /// The width lines wrap and align in: the frame's, with the text
    /// element's slack.
    double width = 0;
};
TextPlan plan_text(TextSpec const &spec, WSUSize frame);
/// What a text element gives a line of one font at `size` points (its size
/// times any shrinking): the line's height and the part of it above the
/// baseline, as XAML lays out a line of that font alone. Without line
/// spacing a text element makes each line as high as its own fonts need:
/// the tallest part above the baseline and the tallest below, of the fonts
/// on it. Cached; UI thread.
struct LineBox
{
    double ascent = 0, height = 0;
};
LineBox text_line_box(Font &font, double size);
/// An angular gradient over `bounds`, drawn at `scale` pixels per point as
/// BGRA8 premultiplied; shape elements stretch it over their frame. (Graphics.cpp)
constexpr double angular_gradient_scale = 2;
std::vector<uint8_t> angular_gradient_pixels(PaintSpec const &paint, WSUSize bounds, double scale, int32_t &width,
                                             int32_t &height);
/// The solid a material paint falls back to, in the current theme.
WSUColor material_color(int32_t thickness);
/// A material paint follows the theme of the window its element is in (V10,
/// note 149). A shape or canvas element that shows one is noted here
/// (Graphics.cpp), with the theme its materials were resolved in.
void element_note_material(Element *element, bool shows, bool dark);
/// Resolves again the materials of every noted element whose theme is not
/// the one they were resolved in: after a window's or the application's
/// theme changed, or elements moved between windows. (Graphics.cpp)
void materials_follow_themes();
/// A canvas resolves its recorded materials again in the theme the element
/// shows now, and paints again. (Canvas.cpp)
void canvas_materials_changed(Element *element);
struct CanvasState;
struct SwapChainState;
/// Gives a new canvas or swap-chain element its content and state.
void canvas_element_create(Element *element);
void swap_chain_element_create(Element *element);
/// Fits the shown swap chain to the element's frame.
void swap_chain_element_update(Element *element);
/// Draws a canvas's list into a render target with its current transform,
/// for the coverage its shadow is made from.
void canvas_draw_coverage(Element *element, ID2D1RenderTarget *target);

/// A COM interface the bridge's own XAML objects answer, so that an event's
/// source can be traced back to its element.
struct __declspec(uuid("8f2d6b1e-4c3a-4f57-9a1e-2b7c5d9e0f31")) IElementHost : ::IUnknown
{
    virtual Element *__stdcall bridge_element() noexcept = 0;
};

/// The XAML object behind every element: a canvas, so that children sit
/// exactly where their frames put them, with its own automation peer.
struct HostPanel : muxc::CanvasT<HostPanel, IElementHost>
{
    HostPanel() = default;
    Element *element = nullptr;
    Element *__stdcall bridge_element() noexcept override { return element; }
    muxap::AutomationPeer OnCreateAutomationPeer();
    void set_cursor(WSUCursor cursor);
    void set_cursor(HCURSOR cursor);
    /// No cursor of its own: XAML's default, or a stock control's own.
    void clear_cursor() { ProtectedCursor(nullptr); }
};

struct ControlState;

struct Element : Object
{
    static constexpr ObjectType object_type = ObjectType::Element;
    explicit Element(WSUElementKind kind);
    ~Element() override;

    WSUElementKind kind;
    winrt::com_ptr<HostPanel> impl;
    muxc::Canvas host{nullptr};
    /// The drawing object of a text, shape or image element; the host's
    /// first child, after the background layer.
    mux::FrameworkElement content{nullptr};
    /// Draws a background colour. A separate object, not the host's own
    /// background, so that a colour does not make the element take pointer
    /// input (the host's background is what XAML hit-tests).
    muxc::Canvas background_layer{nullptr};
    /// A text element's runs' backgrounds: rectangles just below the
    /// content. Null while no run has one.
    muxc::Canvas text_backgrounds{nullptr};
    /// A drop shadow: a sibling just below the host in the parent's
    /// children, following the element's frame, transform, opacity and
    /// visibility.
    muxc::Canvas shadow_layer{nullptr};

    Element *parent = nullptr;
    /// Children, each holding a reference.
    std::vector<Element *> children;
    /// Set for a window's root element.
    Window *window = nullptr;
    /// Renders in progress that put this detached element in the hidden
    /// render window.
    int32_t render_hosted = 0;
    bool has_focus = false;

    // Menus, popovers, sheets and drag and drop.
    /// A Menu, shown for a secondary click.
    Ref<Object> context_menu;
    /// A button's Menu, which drops down when it is pressed.
    Ref<Object> button_menu;
    /// Set on the content of a shown popover or sheet: the window it is in,
    /// and where its origin is in that window's content coordinates.
    Window *layer_window = nullptr;
    WSUPoint layer_origin{};
    bool has_drop = false;
    WSUDropCallbacks drop{};

    WSURect frame{};
    WSUTransform transform{1, 0, 0, 1, 0, 0};
    bool has_transform = false;
    double opacity = 1;
    bool hidden = false;
    WSUColor background{};
    bool hit_testable = true;
    bool enabled = true;
    bool focusable = false;
    bool tracks_pointer = false;
    /// The cursor and tooltip shown over the element's frame. XAML does not
    /// show them: the hover path does, on the window's root (Input.cpp, V5),
    /// so that an element with only these stays transparent to presses.
    WSUCursor cursor = WSUCursorArrow;
    /// A cursor made from an image; owned by the element.
    HCURSOR cursor_image = nullptr;
    bool has_tooltip = false;
    std::wstring tooltip;
    Ref<Path> clip;
    /// The clip as Direct2D geometry, made when hit testing first needs it.
    winrt::com_ptr<ID2D1Geometry> clip_geometry;

    // Input.
    bool has_input = false;
    WSUInputCallbacks input{};

    // Accessibility.
    struct Accessibility
    {
        bool set = false;
        WSUAccessibilityRole role = WSUAccessibilityRoleNone;
        std::wstring label, value, hint, identifier;
        bool hidden = false;
        bool has_action = false;
        WSUAccessibilityToggleState toggle_state = WSUAccessibilityToggleNone;
        bool has_range = false;
        double range_value = 0, range_minimum = 0, range_maximum = 0;
        // Version 2: the selected state, custom actions (copied: the names
        // are valid only during the call) and child-combining.
        bool is_selected = false;
        std::vector<std::wstring> actions;
        bool stands_for_children = false;
    } accessibility;

    // Text.
    TextSpec text;
    bool selectable = false;

    // Shape.
    Ref<Path> shape_path;
    PaintSpec fill, stroke;
    bool even_odd = false;
    WSUStrokeStyle stroke_style{};
    std::vector<double> dashes;

    // Image.
    Ref<Image> image;
    WSUImageInterpolation interpolation = WSUImageInterpolationDefault;
    WSUColor tint{};

    // Canvas and swap chain.
    std::shared_ptr<CanvasState> canvas;
    std::shared_ptr<SwapChainState> swap_chain;

    // Shadow.
    bool has_shadow = false;
    WSUShadow shadow{};

    // Controls, fields and scroll elements (Controls.h).
    std::shared_ptr<ControlState> control;

};

/// Puts the shadow layer into the parent, just below the element.
void shadow_layer_attach(Element *element);
void shadow_layer_detach(Element *element);
/// Copies the element's frame origin, transform, opacity and visibility.
void shadow_layer_sync(Element *element);

/// The element an XAML object belongs to, walking up the visual tree.
Element *element_for_xaml(mux::DependencyObject object) noexcept;
/// The window showing the element, or nullptr.
Window *element_window(Element const *element) noexcept;
/// Makes a root element for a window.
Element *make_root_element();
/// Detaches every child and drops callbacks, for a closed window's tree.
void element_tear_down(Element *element);
/// Re-lays out kind-specific content after the frame changed.
void element_content_frame_changed(Element *element);
/// Ensures the host takes pointer input over its frame exactly when the
/// hit-testing rules say it should, and draws its background colour.
void element_update_hit_testing(Element *element);
void text_element_update(Element *element);
void shape_element_update(Element *element);
void image_element_update(Element *element);
void element_update_shadow(Element *element);
/// Whether the element and its ancestors are visible, and enabled.
bool element_effectively_visible(Element const *element) noexcept;
bool element_effectively_enabled(Element const *element) noexcept;
/// The point, given in its window's content coordinates, in the element's.
WSUPoint element_from_window(Element const *element, WSUPoint point) noexcept;
/// Every element of the kind that shows images, for refreshing after an
/// image becomes or stops being a template.
void image_elements_refresh(Image *image);

// MARK: Input (Input.cpp)

/// Registers the window's pointer, key and focus handling on its root.
void input_install(Window *window);
/// Restores the input invariants after the tree or an element's state
/// changed: a press whose element left its window or was hidden or disabled
/// is cancelled; a focused element that can no longer hold focus loses it;
/// hovered elements no longer in their window are forgotten.
void input_tree_changed();
/// A key going down in an editable field types or deletes in it: the elements'
/// `key_down` is not called for this event. (Input.cpp)
void input_key_is_fields(winrt::Microsoft::UI::Xaml::Input::KeyRoutedEventArgs const &args);
/// The time of a key event: when the route of the key WinUI is routing
/// began, so that one press is reported with one time; now for any other.
/// (Input.cpp)
double input_key_timestamp(uint32_t virtual_key, bool down);
/// The window was minimized, hidden or closed: its press is cancelled; when
/// it closed, its focus is dropped too.
void input_window_lost(Window *window, bool closed);
/// A drag started from `source` (for the drag-and-drop slice): the press is
/// cancelled, and the source hears `pointer_canceled` even if it neither
/// handled the press nor captured the pointer.
void input_drag_started(Element *source);
/// The window was shown: WinUI's focus catches up with the interface's.
void input_window_shown(Window *window);
/// Drops the window's references to elements.
void input_window_destroyed(Window *window);
/// The element's cursor or tooltip changed: the window it is in shows the
/// change at once if the pointer is over the element (V5).
void input_shows_changed(Element *element);
/// Whether the element counts for the press hit test (it takes presses: a
/// control, a context menu, or a press, release, cancel, scroll or pinch
/// callback, or a move callback while it does not track the pointer), so
/// that XAML hit-tests it too (A1, at `wsu_element_set_hit_testable`).
bool element_takes_pointer_input(Element const *element) noexcept;
/// The hit tests over a window's elements, with the same rules: where
/// presses go, where hover goes, which drop target is under a point, and
/// whose cursor and tooltip show there (an element that takes presses or has
/// a cursor or a tooltip; V5).
enum class HitTest { Press, Hover, Drop, Show };
/// The element `point` (content coordinates) reaches by that test, or NULL.
Element *window_hit_test(Window *window, WSUPoint point, HitTest kind);
/// Whether `element` could hold focus in its window now.
bool element_can_take_focus(Element const *element) noexcept;
/// Delivers a key event to a window's preview hook; true when consumed.
bool window_preview_key(Window *window, const WSUKeyEvent *event, bool is_down);
// MARK: Controls, fields and scroll elements (Controls.cpp, Fields.cpp, Scroll.cpp)

/// Makes the XAML control of a control, field or scroll element as its
/// content; false for other kinds.
bool control_create(Element *element);
void control_frame_changed(Element *element);
void control_enabled_changed(Element *element);
void control_focusable_changed(Element *element);
/// The panel an element's children's hosts go in: its host, or a scroll
/// element's document.
muxc::Panel element_children_panel(Element const *element) noexcept;
/// How far a scroll element's children are scrolled (its offset); zero for
/// other elements.
WSUPoint element_child_shift(Element const *element) noexcept;
/// Whether `point`, in the element's coordinates, is inside its clip (any
/// point is, without one). (Input.cpp)
bool clip_contains(Element *element, WSUPoint point);
/// Whether a canvas's drawing covers `point`, in the element's coordinates,
/// by the rules at `wsu_window_takes_pointer_at`. (Canvas.cpp)
bool canvas_draws_at(Element *element, WSUPoint point);
/// Whether an image's pixel under `point` of `frame` (which the image is
/// stretched over) has any alpha. (Transparency.cpp)
bool image_has_alpha_at(Image &image, WSURect frame, WSUPoint point) noexcept;
/// Whether a paint can draw anything: not none, and not entirely transparent.
/// (Transparency.cpp)
bool paint_can_draw(PaintSpec const &paint) noexcept;
/// Where WinUI's keyboard focus goes for the element: its control, or
/// nullptr for its host.
mux::Controls::Control control_focus_target(Element const *element) noexcept;
/// A press a control handled itself was cancelled.
void control_press_canceled(Element *element);
/// The interface's focus left the element: a field ends its edit, if it is
/// editing. (Fields.cpp)
void field_focus_left(Element *element);
/// A scroll element scrolls itself by a wheel or touchpad delta the
/// elements inside it left unhandled; true when it moved.
bool scroll_element_scroll_by(Element *element, WSUScrollEvent const &event);
/// The bridge's handling of a wheel event over `window` (Input.cpp), for
/// scroll elements to run before their viewer would scroll by itself.
bool input_wheel_event(Window *window, muxi::PointerRoutedEventArgs const &args);
/// Makes the tree controls are measured in (Measure.cpp) and calls `then`
/// on the UI thread once WinUI has made it live.
void control_measuring_host_prepare(std::function<void()> then);

/// A brush for `paint` over a frame of size `bounds`. XAML maps a shape's
/// absolute brush coordinates from its geometry's top-left corner, `origin`.
muxm::Brush make_brush(PaintSpec const &paint, WSUSize bounds, WSUPoint origin = {});
winrt::Windows::UI::Color to_color(WSUColor color) noexcept;

} // namespace wsu
