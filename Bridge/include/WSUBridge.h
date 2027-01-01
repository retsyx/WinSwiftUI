// WSUBridge.h: the interface between the Swift shim modules and the native
// Windows bridge (a C++/WinRT DLL hosting WinUI 3 and Direct3D 11).
//
// Status: version 15. Version 0 was written from the findings of spike 3.1
// (Docs/winui-bridge-spike.md) and implemented in part by work package 3.3.
// Version 1 rules on the questions that implementation raised
// (Bridge/INTERFACE-NOTES.md; the rulings are in Bridge/INTERFACE-RULINGS.md)
// and adds what the Swift face of the seam (Sources/WSUPlatform) had gained
// since. Change it deliberately, and the Swift face with it.
//
// Version 2 (work package 1.2R2) rules on notes 79 to 140 and adds what the
// AppKit and SwiftUI packages reported missing. What changed since 1:
// * Rules. What takes a press: hover, key, focus and accessibility
//   callbacks no longer make an element stop presses, and hover has a hit
//   test of its own (at `wsu_element_set_hit_testable`). A window's content
//   area sits inside its frame by insets that include the menu bar
//   (`wsu_window_content_insets`). A control's own handling of the primary
//   button comes before the element's pointer callbacks (note 79). Popovers
//   close when their window is deactivated (note 124). A field's line breaks
//   read back as "\n" (note 87), and a selection never splits a surrogate
//   pair (note 88). The context-menu key and Shift+F10 show a context menu
//   (note 120). A menu shortcut's item is checked for being enabled after
//   `will_open` (at `WSUInputCallbacks`). An app's own drag needs a held
//   button (note 133).
// * Additions. Gesture phases on scroll and magnify events; live resize and
//   a maximum content size; the press that activated its window;
//   `wsu_window_clear_focus`; radio buttons, toggle buttons, a check box's
//   mixed state, disabled picker items, a control's content insets; a
//   field's line wrapping, text insets, scroll bars, a range scrolled into
//   view and a line's rectangle, and the same rectangle for laid-out text;
//   clipping truncation; destructive menu items, section headers, menu
//   titles, `wsu_menu_dismiss`, and replaceable window and menu callbacks;
//   a window's own theme (`wsu_window_set_theme`);
//   alerts the app can dismiss, with disabled buttons, button shortcuts, a
//   starting suppression state and a window title; resizable sheets; the
//   selected state, custom actions and child-combining of accessibility;
//   the application's icon, badge and activation; a synchronous render of
//   an element to an image; and `wsu_bridge_version`.
//
// Version 3 takes in what was added to version 2 afterwards
// (`wsu_window_element_at`; full screen: `wsu_window_set_full_screen` and
// the window callback `full_screen_changed`), adds
// `wsu_window_is_full_screen`, and rules on what a review of version 2
// found (Bridge/INTERFACE-RULINGS.md, "Version 3"): the versioning rule
// below; a window's state during a full-screen change; that a cursor or a
// tooltip never stops a press; what `wsu_window_element_at` answers under an
// alert; popovers and the bridge's own dialogs.
//
// Version 4 adds file packages to file dialogs (`WSUFileType.is_package`,
// and the rules at `wsu_file_dialog_run`), and states two things the bridge
// was measured to do (Bridge/INTERFACE-RULINGS.md, "Version 4"): only
// `wsu_window_show` with `activate` and the user activate a window (at
// `wsu_window_show`), and when `occlusion_changed` is reported.
//
// Version 5 adds what AppKit's window transparency needs
// (Bridge/INTERFACE-RULINGS.md, "Version 5"): a window that is not opaque
// (`wsu_window_set_opaque`), the pointer passing through a window
// (`wsu_window_set_pointer_pass_through`, `wsu_window_takes_pointer_at`), and
// a window a click does not activate (`wsu_window_set_activates_on_click`). A
// borderless window has no rounded corners and no border line on Windows 11.
//
// Version 6 adds hiding the pointer (Bridge/INTERFACE-RULINGS.md, "Version
// 6"): `wsu_pointer_set_hidden`, `wsu_pointer_set_hidden_until_moved` and
// `wsu_pointer_is_hidden`.
//
// Version 7 changes what the clipboard's and drags' types are in Windows'
// formats (Bridge/INTERFACE-RULINGS.md, "Version 7"): "public.html" is
// "HTML Format" (CF_HTML) and reads back as the HTML document,
// "public.rtf" is "Rich Text Format", and any other type is the registered
// format of its own name holding the exact bytes, no longer
// "WSUBridge:<type>".
//
// Version 8 changes keys in fields (Bridge/INTERFACE-RULINGS.md, "Version
// 8"): every handler one key press reaches is given the same event, with
// the time its route began; Home, End, Page Up and Page Down go to a
// field's `command` first, as the arrows do; and Backspace in an editable
// field is the field's, as a key that types is, and reaches no `key_down`.
//
// Version 9 adds file promises to the drags the app starts
// (Bridge/INTERFACE-RULINGS.md, "Version 9"): `WSUFilePromises`, given to
// `wsu_drag_begin`, offers files that are written only when another app
// takes the drop.
//
// Version 10 changes drops (Bridge/INTERFACE-RULINGS.md, "Version 10"):
// another app's dragged data is read when the drag comes in, before any
// target hears `entered`, and can be read from then on.
//
// Version 11 adds web views (Bridge/INTERFACE-RULINGS.md, "Version 11"):
// pages shown off screen by Microsoft Edge WebView2, each on a thread of its
// own, which run without the application loop (`wsu_web_view_create` and
// the rest of "Web views").
//
// Version 12 changes how a web view stops a page's scripts
// (Bridge/INTERFACE-RULINGS.md, "Version 12"): by a content security policy
// on the documents of its own schemes, the only ones it then loads
// (`WSUWebViewOptions.page_scripts_enabled`, `WSUWebErrorScriptsNotStopped`).
//
// Version 13 adds a window's asking for the user's attention
// (Bridge/INTERFACE-RULINGS.md, "Version 13"): `WSUAttention` and
// `wsu_window_request_attention`, which flashes the window's taskbar button
// as `NSApp.requestUserAttention(_:)` bounces the Dock icon.
//
// Version 14 adds a text run's background (Bridge/INTERFACE-RULINGS.md,
// "Version 14"): `WSUTextRun.background`.
//
// Version 15 changes web views (Bridge/INTERFACE-RULINGS.md, "Version 15"):
// the shim is asked about a load of its own before the engine knows of it,
// so that the page can be asked meanwhile, and what asks the page fails where
// the view's thread has waited long for a decision; a load within the
// document shown is told of (`WSUWebNavigation.same_document`); and a view
// whose pages' scripts are off shows a blank page of its own for the one
// the engine starts with.
//
// Versions. The bridge is not a public interface: the DLL and the shim that
// loads it are built from this one header and shipped together. So there is
// no compatibility between versions, in either direction. Every change to
// what crosses the boundary (a function, a struct's fields, a callback, an
// enum's cases, what a value means) raises `WSU_BRIDGE_VERSION`, and the
// shim refuses a DLL whose `wsu_bridge_version` is not exactly the version
// it was built with. Neither side ever reads a struct as another version
// knew it.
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
// * Frames are applied exactly. The bridge does not round a frame to whole
//   pixels, so an edge at a fractional pixel draws blurred. Snapping is the
//   shim's decision, made with `wsu_window_scale`.
// * One thread. Every function must be called on the UI thread unless its
//   comment says "any thread". Swift's main actor is the UI thread, because
//   the bridge drains Swift's main dispatch queue from WinUI's loop.
//   Callbacks arrive on the UI thread. Paths, fonts and images touch no
//   WinUI object until they are shown, so making and reading them is "any
//   thread" where marked.
// * Coordinates are device-independent points with the origin at the top
//   left, y growing downward. AppKit's bottom-left convention is the AppKit
//   shim's business, not the bridge's.
// * Screen coordinates are in points too. Each monitor's rectangle, and a
//   position on it, is its pixel rectangle divided by that monitor's own
//   scale, so monitors with different scales do not tile exactly. A window's
//   frame is in the points of the monitor most of it is on.
// * Time. Every timestamp is in seconds on one monotonic clock.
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

/// The version of this header. See "Versions" above for when it changes.
#define WSU_BRIDGE_VERSION 15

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
/// next bridge call on the thread. Success does not clear it: it describes
/// the last failure however long ago, so check a call's result first.
WSU_API const char *wsu_last_error_message(void);
/// Any thread. The `WSU_BRIDGE_VERSION` of the header the DLL was built
/// from. A DLL that does not export this function implements version 1.
WSU_API int32_t wsu_bridge_version(void);

// MARK: Application and run loop

typedef enum WSUTheme {
    WSUThemeSystem = 0,
    WSUThemeLight = 1,
    WSUThemeDark = 2,
} WSUTheme;

typedef struct WSUApplicationCallbacks {
    void *context;
    /// WinUI is up; windows may be created, and text and controls measured,
    /// from here on. It comes once the bridge's measuring host is live (note
    /// 137), at most two seconds after the loop starts.
    void (*launched)(void *context);
    /// The user or the system asked the app to quit. Return false to refuse.
    bool (*should_terminate)(void *context);
    /// Last call before the process exits. The loop does not return to its caller.
    void (*will_terminate)(void *context);
    /// The app was asked to open files or URLs, at launch or later. At
    /// launch these are the command-line arguments that are existing files
    /// (given as `file:` URLs) or that contain "://". An argument that begins
    /// with a hyphen and the argument after it are not among them: they are
    /// a default and its value (`-key value`), as AppKit reads a command
    /// line, even when the value is a file's path. Later ones come from
    /// further launches of the app, when `single_instance_key` is set.
    void (*open_urls)(void *context, const char *const *urls, int32_t count);
    /// The system theme, accent colour, high-contrast or animation setting
    /// changed. Called once for a burst of changes.
    void (*appearance_changed)(void *context);
    /// The loop has run everything that was pending and is about to wait for
    /// the next event. The shim runs what AppKit runs before waiting: run-loop
    /// observers, and with them display and layout passes. It follows work
    /// that reached the app (input, window changes, posted functions, drained
    /// events), not what WinUI does by itself, and an idle loop does not call
    /// it. May be NULL.
    void (*will_wait)(void *context);
    /// With `single_instance_key`: the user started the app again with
    /// nothing to open. The shim does what a macOS app does when its Dock
    /// icon is clicked: brings a window forward, or opens one. May be NULL.
    void (*reopen)(void *context);
    /// Since version 2. The app became active or stopped being active. The
    /// app is active while one of its windows is the active window: it
    /// becomes active when one of them is activated while none was, and
    /// stops when activation leaves its windows (to another app's window, or
    /// to none). Moving activation between the app's own windows calls
    /// nothing. Becoming active is reported before the window's
    /// `activation_changed(true)`; stopping, after its
    /// `activation_changed(false)`. May be NULL.
    void (*active_changed)(void *context, bool is_active);
} WSUApplicationCallbacks;

typedef struct WSUApplicationOptions {
    WSUTheme theme;
    /// Shown by the system where an app name is needed.
    const char *display_name;
    /// When true the app keeps running with no windows open, as macOS apps do.
    /// When false, closing the last window asks `should_terminate`, and a
    /// refusal leaves the app running with no windows.
    bool keeps_running_without_windows;
    /// Names the app so that only one instance of it runs: a further launch
    /// passes its files and URLs to the first instance's `open_urls` and
    /// exits. NULL lets every launch be its own process.
    const char *single_instance_key;
} WSUApplicationOptions;

/// Starts WinUI and runs the UI loop on the calling thread. Does not return:
/// the process exits when the app terminates. Call exactly once.
/// Order at launch: `open_urls` if there is anything to open, then `launched`,
/// then functions posted with `wsu_post` before the loop started.
WSU_API WSUStatus wsu_application_run(const WSUApplicationOptions *options,
                                      const WSUApplicationCallbacks *callbacks);
/// Asks the app to quit, consulting `should_terminate` unless `force`.
WSU_API void wsu_application_terminate(bool force);
/// Changes the theme of every window's content and title bar, except those
/// of windows with a theme of their own (`wsu_window_set_theme`).
WSU_API void wsu_application_set_theme(WSUTheme theme);
/// The app's icon, as `NSApp.applicationIconImage` sets it: shown by the
/// taskbar for the app's windows, present and later, and in their title
/// bars. NULL goes back to the executable's own icon, which windows show
/// until an icon is set. The bridge takes a
/// reference to the image; it is scaled to each size the system asks for.
WSU_API void wsu_application_set_icon(WSUImage image);
/// A short label shown over the app's taskbar button, as
/// `NSDockTile.badgeLabel` shows one over its Dock icon: drawn by the bridge
/// as a small overlay icon (a filled circle holding the label) on each of the
/// app's taskbar buttons. NULL or "" removes it. A label too long for the
/// overlay is cut to fit.
WSU_API void wsu_application_set_badge(const char *label);

/// Runs `function(context)` on the UI thread soon. Any thread.
WSU_API void wsu_post(void (*function)(void *context), void *context);
/// Runs `drain(context)` on the UI thread whenever the Win32 event `event`
/// is signalled. The shim passes its main dispatch queue's wake-up event, so
/// that `DispatchQueue.main` and the main actor run under WinUI's loop. May
/// be called before `wsu_application_run`; the watch starts at launch.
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

/// Windows has no open or closed hand cursor; the bridge supplies its own
/// images for those two.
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
/// Since version 6. Hides the pointer over the application's windows while
/// `hidden` is true, title bars and stock controls included, and shows it
/// again when it is false, unless `wsu_pointer_set_hidden_until_moved`
/// still hides it. Over other applications' windows the pointer shows as
/// they show it. UI thread.
WSU_API void wsu_pointer_set_hidden(bool hidden);
/// Since version 6. Hides the pointer as `wsu_pointer_set_hidden` does
/// until it next moves, anywhere, or until this is called with false; either
/// shows it again unless `wsu_pointer_set_hidden` still hides it. A move is
/// a pointer move the bridge handles in one of the application's windows
/// (`wsu_testing_pointer` makes one) to a point on the screen other than
/// where the pointer was when it was hidden, or the pointer's being
/// somewhere else on the screen when the bridge looks, every 16 ms while
/// the pointer is hidden this way. UI thread.
WSU_API void wsu_pointer_set_hidden_until_moved(bool hidden);
/// Since version 6. Whether either call hides the pointer now. UI thread.
WSU_API bool wsu_pointer_is_hidden(void);
WSU_API void wsu_beep(void);
/// Opens a URL or a file with its default application.
WSU_API WSUStatus wsu_open_url(const char *url);
/// Shows a file or folder selected in File Explorer.
WSU_API WSUStatus wsu_reveal_in_file_manager(const char *path);

// MARK: Clipboard

/// One representation of a clipboard or drag item. `type` is a uniform type
/// identifier such as "public.utf8-plain-text", "public.file-url" or "public.png".
///
/// In Windows' clipboard and drags, text is CF_UNICODETEXT, file URLs a file
/// drop list, PNG the "PNG" format and a bitmap, "public.html" the "HTML
/// Format" (CF_HTML, its header's offsets in UTF-8 bytes, the body's contents
/// the fragment) and "public.rtf" the "Rich Text Format". Any other type is
/// the registered format of its own name, holding the exact bytes; another
/// app's registered format is the type of its name. Read back, "public.html"
/// is the HTML document the "HTML Format" holds, without its header.
typedef struct WSUDataItem {
    const char *type;
    const uint8_t *bytes;
    size_t length;
} WSUDataItem;

/// Replaces the clipboard's contents with the given representations. No
/// items empties it. An item of type "org.nspasteboard.TransientType" or
/// "org.nspasteboard.ConcealedType" (the convention password fields use)
/// carries no data of its own: it keeps the contents out of the clipboard
/// history and the cloud clipboard, and is not listed among the types.
WSU_API WSUStatus wsu_clipboard_set(const WSUDataItem *items, int32_t count);
/// Incremented whenever the clipboard's contents change.
WSU_API uint64_t wsu_clipboard_change_count(void);
/// The types the clipboard offers, in the order their owner gave them,
/// without repeats. `wsu_clipboard_type` returns NULL past the end; the string is valid until
/// the next bridge call on the thread.
WSU_API int32_t wsu_clipboard_type_count(void);
WSU_API const char *wsu_clipboard_type(int32_t index);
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
    /// A tool window: a small caption and no taskbar entry. It stays above
    /// another window only once `wsu_window_set_owner` gives it an owner.
    WSUWindowStyleUtility = 1 << 5,
    /// No frame at all: no title bar, no border, and (since version 5) no
    /// rounded corners and no border line, which Windows 11 otherwise gives
    /// it. Windows draws no shadow for it.
    WSUWindowStyleBorderless = 1 << 6,
} WSUWindowStyle;
// Without `Titled` the window has no title bar. Without `Closable` the close
// button is greyed out and Alt+F4 does nothing.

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
    /// The window stopped being visible, or became visible again. Reported
    /// for minimizing and hiding. Being covered by other windows is not
    /// detected.
    ///
    /// Stated in version 4. A window is visible while it is shown and not
    /// minimized; a new window is not visible. A call that shows, hides,
    /// minimizes or restores the window reports the change before it
    /// returns, and last: after the `activation_changed` it causes, after
    /// `minimized_changed`, and after the popovers it dismisses. A change
    /// the system makes (the user minimizing; an owned window hidden with
    /// its owner) is reported after `minimized_changed` too. Nothing is
    /// reported after `closed`.
    void (*occlusion_changed)(void *context, bool is_visible);
    /// Since version 2. The user started (true) or finished (false)
    /// resizing the window by its border, as AppKit's live resize: the
    /// `resized` calls of the drag come between the two. Moving the window,
    /// maximizing and restoring are not live resizes, nor is a size set by a
    /// call. May be NULL.
    void (*live_resize_changed)(void *context, bool is_resizing);
    /// The window entered (true) or left (false) full screen
    /// (`wsu_window_set_full_screen`), whatever made it. It is the last
    /// report of the change: the window is already in its new state
    /// (`wsu_window_is_full_screen`) when any `moved` or `resized` of the
    /// change is called, and has its new frame and insets when this is,
    /// which the shim reads again then (a frame that changed may or may not
    /// have been reported through `moved` and `resized`). When a call made
    /// the change, all of it comes before that call returns. Never called
    /// twice in a row with the same value. May be NULL.
    void (*full_screen_changed)(void *context, bool is_full_screen);
} WSUWindowCallbacks;

/// Creates a hidden window. Its content is a root element created with it.
/// An open window keeps itself alive until it closes, so releasing the
/// handle does not close it. After it closes, calls on the handle fail with
/// "the window is closed" until the handle is released; a closed window
/// cannot be shown again.
WSU_API WSUWindow wsu_window_create(uint32_t style, const WSUWindowCallbacks *callbacks);
/// Since version 2. Replaces the callbacks given to `wsu_window_create`.
/// NULL removes them: from the moment this returns, none of the old
/// callbacks is called again, including any the bridge had already queued,
/// so the shim may free their context. A closed window's callbacks can be
/// replaced or removed too.
WSU_API void wsu_window_set_callbacks(WSUWindow window, const WSUWindowCallbacks *callbacks);
/// The element that fills the window's content area. Borrowed; do not
/// release. It always fills the content area: `wsu_element_set_frame` on it
/// fails.
WSU_API WSUElement wsu_window_root(WSUWindow window);
WSU_API void wsu_window_set_title(WSUWindow window, const char *title);
WSU_API void wsu_window_set_style(WSUWindow window, uint32_t style);
/// Since version 2. The window's own theme, as `NSWindow.appearance` (and
/// SwiftUI's `preferredColorScheme` on a scene's window) gives one. It
/// applies to the window's chrome (its title bar with the caption buttons,
/// its frame's colour, and the menu bar in it) and is the default theme of
/// its content, as the root's requested theme. `WSUThemeSystem`, the
/// default, follows the application's theme (`wsu_application_set_theme`,
/// or the system's when that is System too); a window with a theme of its
/// own keeps it when the application's changes. Popovers and sheets in the
/// window take its theme; an alert shown over it does too.
WSU_API void wsu_window_set_theme(WSUWindow window, WSUTheme theme);
/// The frame of the window as the user sees it, in screen coordinates, in
/// points. The invisible border Windows adds around a window for resizing is
/// not part of it.
///
/// The content area sits inside the frame by `wsu_window_content_insets`:
/// the frame is the content size plus the insets, and the content area's
/// top-left on screen is the frame's origin plus (`leading`, `top`). Above
/// the content area are, from the top, the title bar (unless the style has
/// none, or extends the content under it) and the menu bar, when the window
/// has one; the borders are at the sides and the bottom.
WSU_API WSURect wsu_window_frame(WSUWindow window);
WSU_API void wsu_window_set_frame(WSUWindow window, WSURect frame);
WSU_API WSUSize wsu_window_content_size(WSUWindow window);
WSU_API void wsu_window_set_content_size(WSUWindow window, WSUSize size);
/// The smallest content size the user can resize the window to. Like the
/// maximum, it limits the user's resizing (by the border, and maximizing):
/// a size or frame set by a call is applied as given, and setting a limit
/// does not resize the window. Zero on an axis is no limit.
WSU_API void wsu_window_set_min_content_size(WSUWindow window, WSUSize size);
/// Since version 2. The largest content size the user can resize the window
/// to, as `NSWindow.contentMaxSize`; see the minimum. Infinity on an axis is
/// no limit, which is the default. A maximized window fills the work area
/// only as far as the maximum allows, from the work area's top-left.
WSU_API void wsu_window_set_max_content_size(WSUWindow window, WSUSize size);
/// The height of the title area above the content, in points: the title
/// bar, unless the style has none or is borderless or extends the content
/// under it, and the menu bar when the window has one. It is
/// `wsu_window_content_insets(window).top`.
WSU_API double wsu_window_title_bar_height(WSUWindow window);
/// Since version 2. The distances from the window's frame in to its content
/// area, in points (see `wsu_window_frame`): `top` is the title area, as
/// `wsu_window_title_bar_height`; `leading`, `trailing` and `bottom` are the
/// visible border at the sides and the bottom (zero for a borderless
/// window). Valid for a hidden window, whose border is inferred from its
/// style until a window of that style and scale has been shown (note 68).
WSU_API WSUInsets wsu_window_content_insets(WSUWindow window);
/// Since version 2. The insets a window of `style` would have on the primary
/// screen, with or without a menu bar, for the shim's arithmetic before it
/// has a window (`NSWindow.frameRect(forContentRect:styleMask:)`). Like
/// `wsu_text_measure`, it needs the application running: before `launched`
/// it fails (`wsu_last_error_message` says so) and returns zeros, which the
/// shim must not take for an answer.
WSU_API WSUInsets wsu_window_style_content_insets(uint32_t style, bool has_menu_bar);
WSU_API double wsu_window_scale(WSUWindow window);
/// Shows the window. With `activate` it is also restored if it is minimized
/// and becomes the active window, and the app the active app, if Windows
/// lets the app take the foreground.
///
/// Stated in version 4: only this call with `activate`, and the user,
/// activate a window. Nothing else the bridge does to a window that is not
/// active activates it or takes the foreground: showing it without
/// `activate`, `wsu_window_restore`, minimizing and maximizing, a new style,
/// moving and sizing, full screen, a menu bar, `wsu_element_focus` and
/// `wsu_window_clear_focus`, and a popover, sheet, menu or alert opening in
/// it (note 156). Focus set in a window that is not active is the
/// interface's at once (`focus_changed`, and keys sent to the window reach
/// the element); the keyboard's follows when the window is activated. Two
/// exceptions, both the system's: its file dialog activates itself, and an
/// app-wide alert shown with no window to sit over has a window of its own,
/// which is activated only if the app is active already.
///
/// With the environment variable `WSU_BACKGROUND` set to `1` when the app
/// starts, for tools that run an app on a desktop somebody is using, the
/// bridge activates nothing at the system's level at all, and reports the
/// window asked to activate as active, and the app with it (note 160).
WSU_API void wsu_window_show(WSUWindow window, bool activate);
WSU_API void wsu_window_hide(WSUWindow window);
/// Closes without consulting `should_close`. `closed` is still called.
WSU_API void wsu_window_close(WSUWindow window);
WSU_API void wsu_window_minimize(WSUWindow window);
/// Brings a minimized window back, or a maximized one to its earlier frame.
/// It does not activate the window (see `wsu_window_show`).
WSU_API void wsu_window_restore(WSUWindow window);
WSU_API void wsu_window_toggle_maximize(WSUWindow window);
WSU_API bool wsu_window_is_visible(WSUWindow window);
WSU_API bool wsu_window_is_active(WSUWindow window);
WSU_API bool wsu_window_is_minimized(WSUWindow window);
WSU_API bool wsu_window_is_maximized(WSUWindow window);
/// Since version 13. How a window asks for the attention of a user who
/// works in another program.
typedef enum WSUAttention {
    /// Nothing is asked: what was asked before is taken back.
    WSUAttentionNone = 0,
    /// The window's taskbar button and title bar flash a few times, and the
    /// button then stays lit.
    WSUAttentionInformational = 1,
    /// They flash until the window is the foreground window.
    WSUAttentionCritical = 2,
} WSUAttention;
/// Since version 13. Asks for the user's attention with a window, as
/// `NSApp.requestUserAttention(_:)` bounces the app's Dock icon: Windows
/// flashes the window's taskbar button and title bar (`FlashWindowEx`),
/// three times for `WSUAttentionInformational`, after which the button stays
/// lit, and until the window is the foreground window for
/// `WSUAttentionCritical`. `WSUAttentionNone` stops the flashing and puts the
/// button out. Windows ends either by itself when the window comes to the
/// foreground, and a window that is the foreground window shows nothing.
/// Asking again starts again. A minimized window's button flashes as a
/// visible one's does; a hidden window has none, and shows nothing.
///
/// It activates nothing and moves no focus, with `WSU_BACKGROUND` or
/// without.
WSU_API void wsu_window_request_attention(WSUWindow window, WSUAttention attention);
/// Puts the window in full screen (true) or takes
/// it out (false), as `NSWindow.toggleFullScreen(_:)` does: Windows has no
/// full-screen space, so a window in full screen covers the whole of the
/// monitor most of it is on, above the taskbar, with no title bar and no
/// border (WinUI's full-screen presenter). Its menu bar stays, at the top:
/// the frame is the monitor's rectangle, and the content insets are the menu
/// bar's height at the top and nothing else. Leaving full screen gives the
/// window back the style, frame and maximized state it had before.
///
/// `full_screen_changed` reports the change before this returns (see there
/// for the window's state during it); a call that asks for the state the
/// window is in does nothing. Entering on a hidden or minimized window fails
/// (E_NOT_VALID_STATE) and changes nothing; leaving always works.
/// While the window is in full screen it cannot be maximized, moved or
/// resized, by the user or by a call, nor minimized by a call
/// (`wsu_window_minimize`, `wsu_window_toggle_maximize`,
/// `wsu_window_set_frame` and `wsu_window_set_content_size` do nothing), and
/// `wsu_window_is_maximized` is false; a style set meanwhile
/// (`wsu_window_set_style`) is kept and takes effect when it leaves. The
/// system can still minimize it (the user showing the desktop, for one):
/// that is reported as for any window (`minimized_changed`,
/// `wsu_window_is_minimized`), `wsu_window_restore` brings it back, and it
/// is in full screen throughout. Hiding the window (`wsu_window_hide`) keeps
/// it in full screen, and showing it again shows it so. Closing it ends
/// full screen with it, without a callback.
WSU_API void wsu_window_set_full_screen(WSUWindow window, bool full_screen);
/// Since version 3. Whether the window is in full screen. True from the
/// start of entering, before any report of the change, and false from the
/// start of leaving.
WSU_API bool wsu_window_is_full_screen(WSUWindow window);
/// Makes `window` float above `owner` and close with it. NULL clears.
WSU_API void wsu_window_set_owner(WSUWindow window, WSUWindow owner);
WSU_API void wsu_window_set_always_on_top(WSUWindow window, bool on_top);
/// The opacity of the whole window. It does not appear in `wsu_element_render`.
/// It applies on top of a window that is not opaque, to everything in it.
WSU_API void wsu_window_set_opacity(WSUWindow window, double opacity);
/// Since version 5. Whether the window fills its content area with the
/// theme's window background behind its root (true, the default). A window
/// that is not opaque has nothing behind its root: the desktop composes it
/// with what is behind it, pixel by pixel, so where the root and the elements
/// in it draw nothing, what is behind the window shows, and what they draw
/// with alpha below 1 is translucent over it. The title bar, the menu bar and
/// the border, where the style has them, are drawn as ever; a borderless
/// window that is not opaque and draws nothing cannot be seen at all. The
/// pointer still reaches the whole window unless
/// `wsu_window_set_pointer_pass_through` says otherwise. Neither
/// `wsu_element_render` nor `wsu_element_render_image` shows what is behind
/// a window: they draw elements alone.
WSU_API void wsu_window_set_opaque(WSUWindow window, bool opaque);

/// Since version 5. Where the pointer goes over a window: to the window, or
/// through it to whatever is behind it on the desktop, another
/// application's window included.
typedef enum WSUPointerPassThrough {
    /// The window takes the pointer over its whole frame. The default.
    WSUPointerPassThroughNone = 0,
    /// The pointer passes through the whole window: it takes no press, move
    /// or wheel, and a click does not activate it.
    WSUPointerPassThroughAll = 1,
    /// The pointer passes through where the window draws nothing, as
    /// `wsu_window_takes_pointer_at` decides. An opaque window draws
    /// everywhere, so for it this is None.
    WSUPointerPassThroughTransparent = 2,
} WSUPointerPassThrough;
/// Since version 5. Sets where the pointer goes over the window. A press
/// that passed through reaches no callback of the window's; one the window
/// took keeps its target until the buttons are up, wherever the pointer
/// goes, as any press does. With Transparent, the bridge follows the
/// pointer while it is over the window and lets it through, or not, as it
/// moves; the decision lags a move by up to 16 ms (note 168).
WSU_API void wsu_window_set_pointer_pass_through(WSUWindow window, WSUPointerPassThrough mode);
/// Since version 5. Whether the window takes the pointer at `point`, in its
/// content coordinates (the title bar, the menu bar and the border lie
/// outside the content area, at negative coordinates or past its size): false
/// outside the window's frame and with All, true inside it with None. With
/// Transparent, true where the window draws something:
/// * everywhere in an opaque window, and on its title bar, menu bar and
///   border;
/// * over a popover or sheet, and anywhere while a sheet or an alert is shown
///   over the window;
/// * over an element that draws there, unless it or an ancestor is hidden or
///   has an opacity of 0, or the point is outside an ancestor's clip or a
///   scroll element's viewport: a container with a background, over its
///   frame; text, a swap chain, a stock control, over its frame; a shape,
///   where its fill or its stroke covers the point (a paint that is entirely
///   transparent covers nothing); an image, where its pixel there has
///   alpha; a canvas, where one of its drawings covers the point: a fill or
///   stroke as a shape's, an image where its pixel has alpha, text over its
///   bounds, within the canvas's size and its clips.
/// Whether the element takes input does not matter, nor does its colour's
/// alpha beyond 0, its shadow, or what the drawing's opacity is above 0.
/// The window's state (hidden, minimized) does not matter either.
WSU_API bool wsu_window_takes_pointer_at(WSUWindow window, WSUPoint point);
/// Since version 5. Whether the user's click activates the window (true,
/// the default). A window a click does not activate still takes the click:
/// it reaches the window's elements while the active window stays active,
/// as a click on an AppKit window that cannot become key leaves the key
/// window key. It is WS_EX_NOACTIVATE, which Windows also keeps off the
/// taskbar. Whether `wsu_window_show` with `activate` activates it is not
/// stated: the shim does not ask that of such a window.
WSU_API void wsu_window_set_activates_on_click(WSUWindow window, bool activates);
/// The menu bar shown in the window, between the title bar and the content
/// area. NULL removes it. Adding it grows the frame by its height and
/// removing it shrinks the frame, so that the content size stays and no
/// `resized` is called; a maximized window cannot grow, so its content
/// shrinks instead, and `resized` is called. Either way the new frame and
/// insets are in effect when the call returns: no callback reports a frame
/// that only grew, so a shim that keeps its own copy of the frame reads it
/// again then. The content size, the minimum and maximum content sizes, the
/// drag region and the root's render all leave the menu bar out; the content
/// insets' top includes it.
WSU_API void wsu_window_set_menu_bar(WSUWindow window, WSUMenu menu);
/// With full-size content: the region that drags the window, in content
/// coordinates. Everything else in the title area stays interactive.
WSU_API void wsu_window_set_drag_region(WSUWindow window, const WSURect *rects, int32_t count);
/// Marks the window's document as having unsaved changes: by Windows
/// convention, an asterisk before the title.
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
    /// Since version 2. A radio button: on (1) or off (0). The user's click
    /// or Space turns it on, never off. It is not grouped: turning one on
    /// turns no other off, which is the shim's job (WinUI's RadioButton gets
    /// a group of its own).
    WSUElementRadioButton,
    /// Since version 2. A button that stays pressed while on (1), for a
    /// toggle shown as a button (WinUI's ToggleButton). A click, Space or
    /// Enter flips it and calls `value_changed`, not `activated`. Title,
    /// image, size and prominence apply as to a button.
    WSUElementToggleButton,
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
///
/// Hit testing, here and in the headless platform alike. There are two hit
/// tests over the same tree; each finds the deepest element under the
/// pointer that counts for it, topmost child first, and skips a hidden,
/// disabled or non-hit-testable element with everything inside it, and an
/// element whose clip the point is outside, with everything inside it.
/// Children outside their parent's frame are still hit, except inside a
/// scroll element. A shape is hit over its whole frame, not only over its
/// path.
///
/// * The press hit test finds where presses, releases, moves with a button
///   held, scrolls and pinches go (unless an element captures the pointer).
///   An element counts when it takes presses: it is a control or a scroll
///   element, has a context menu, or has a `pointer_down`, `pointer_up`,
///   `pointer_canceled`, `scrolled` or `magnified` callback, or a
///   `pointer_moved` callback while it does not track the pointer. Every
///   other element is transparent to presses, whatever other callbacks it
///   has: hover (`pointer_entered`, `pointer_exited`, and `pointer_moved`
///   on an element that tracks the pointer), keys, modifiers, focus and
///   accessibility do not make an element take presses. So a view that only
///   tracks hover does not block clicks on what is behind it.
/// * The hover hit test finds where enters, exits and moves with no button
///   held go. An element counts when it takes presses, or tracks hover: it
///   tracks the pointer (`wsu_element_set_tracks_pointer`) and has a
///   `pointer_entered`, `pointer_exited` or `pointer_moved` callback. The
///   hovered elements are the target of the hover hit test and those of its
///   ancestors that track the pointer; enters and exits follow that path by
///   the order stated at `WSUInputCallbacks`.
///
/// An event goes to the target, then up its ancestors until one handles it,
/// whether or not they count for the hit test.
///
/// A cursor and a tooltip do not depend on input callbacks: an element that
/// has either shows it over its frame, and stays transparent to presses and
/// to the routing of events unless it counts for a hit test by the rules
/// above. A press over an element that has only a cursor or a tooltip
/// reaches what is behind it, a stock control included.
WSU_API void wsu_element_set_hit_testable(WSUElement element, bool hit_testable);
/// A disabled element takes no input, and neither does anything inside it;
/// it leaves the tab order. A disabled control is dimmed. Dimming anything
/// else is the shim's job.
WSU_API void wsu_element_set_enabled(WSUElement element, bool enabled);
WSU_API void wsu_element_set_cursor(WSUElement element, WSUCursor cursor);
/// A cursor drawn from an image, with `hot_spot` in the image's points
/// from its top left. NULL goes back to the cursor set with
/// `wsu_element_set_cursor`.
WSU_API void wsu_element_set_cursor_image(WSUElement element, WSUImage image, WSUPoint hot_spot);
/// Hover text. NULL removes it.
WSU_API void wsu_element_set_tooltip(WSUElement element, const char *text);
/// A background fill for a container. Alpha 0 removes it.
WSU_API void wsu_element_set_background(WSUElement element, WSUColor color);
/// Converts a point in the element's coordinates to its window's content
/// coordinates. Computed from the frames and transforms the shim set, so it
/// is right immediately after a change, before WinUI has laid anything out.
WSU_API WSUPoint wsu_element_convert_to_window(WSUElement element, WSUPoint point);
/// The window showing the element, or NULL. Borrowed.
WSU_API WSUWindow wsu_element_window(WSUElement element);
/// Since version 2. Draws the element and its children into a new image
/// before returning, for a drag's preview, which must exist inside the
/// pointer callback that starts the drag (`wsu_element_render` answers on a
/// later frame). The image is the element's frame in its own coordinates,
/// without its own transform, at `scale` pixels per point; an element in no
/// window can be drawn. NULL with a message on failure.
///
/// The bridge draws it from its own record of the elements, as it draws a
/// canvas (Direct2D on its own device), without running the UI loop, so no
/// callback runs meanwhile. Cost: proportional to what is drawn, on the UI
/// thread; for a list row of text and an image, around a millisecond. It
/// cannot capture swap-chain content (left transparent), and draws a stock
/// control in a simplified form (its frame, title, image and value in the
/// theme's colours), since WinUI draws its controls only on a later frame.
/// Window opacity is not applied.
WSU_API WSUImage wsu_element_render_image(WSUElement element, double scale);

// MARK: Accessibility

typedef enum WSUAccessibilityRole {
    WSUAccessibilityRoleNone = 0,
    WSUAccessibilityRoleButton,
    WSUAccessibilityRoleText,
    WSUAccessibilityRoleImage,
    WSUAccessibilityRoleGroup,
    WSUAccessibilityRoleList,
    WSUAccessibilityRoleListItem,
    /// Reported as text with heading level 1.
    WSUAccessibilityRoleHeader,
    WSUAccessibilityRoleToggle,
    WSUAccessibilityRoleSlider,
    WSUAccessibilityRoleLink,
} WSUAccessibilityRole;

typedef enum WSUAccessibilityToggleState {
    /// Not something that is on or off.
    WSUAccessibilityToggleNone = 0,
    WSUAccessibilityToggleOff,
    WSUAccessibilityToggleOn,
    WSUAccessibilityToggleMixed,
} WSUAccessibilityToggleState;

typedef struct WSUAccessibility {
    WSUAccessibilityRole role;
    const char *label;
    /// Read-only to assistive technology.
    const char *value;
    const char *hint;
    /// A stable identifier for UI tests.
    const char *identifier;
    /// Hidden from assistive technology, with all its children.
    bool hidden;
    /// The default action is available (`accessibility_activated` fires).
    bool has_action;
    /// For role Toggle: its state, exposed through the Toggle pattern.
    WSUAccessibilityToggleState toggle_state;
    /// For role Slider: when `has_range`, the number and its limits,
    /// exposed read-only through the RangeValue pattern.
    bool has_range;
    double range_value, range_minimum, range_maximum;
    /// Since version 2. Selected, as a list row, a tab or a segment is:
    /// exposed through the SelectionItem pattern.
    bool is_selected;
    /// Since version 2. Named actions beyond the default one, in order, as
    /// `accessibilityCustomActions` lists them; assistive technology invokes
    /// one by its index (`accessibility_action`). NULL with a count of 0
    /// for none.
    const char *const *action_names;
    int32_t action_count;
    /// Since version 2. The element stands for everything inside it:
    /// assistive technology sees it as one element, with its own label and
    /// value, and does not see the elements inside it (SwiftUI's
    /// `accessibilityElement(children: .ignore)` and `.combine`, whose
    /// combined label is the shim's to make).
    bool stands_for_children;
} WSUAccessibility;
// An element with role None and no label stays out of the control view; its
// children are presented as its parent's.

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
    /// 1 for a single press, 2 for a double press, and so on. A press counts
    /// on from the last when it is the same button in the same window,
    /// within the system's double-click time and distance. A release carries
    /// its press's count; a move carries 0.
    int32_t click_count;
    WSUPointerDevice device;
    /// Seconds on a monotonic clock.
    double timestamp;
    /// Since version 2. On a press: true when the press activated its window
    /// (the window was not active when the button went down), for AppKit's
    /// `acceptsFirstMouse`. The window's `activation_changed(true)` comes
    /// before the press, which is delivered like any other. False on every
    /// other event.
    bool activated_window;
} WSUPointerEvent;

/// Since version 2. Where an event stands in a gesture, as AppKit's
/// `NSEvent.Phase` says it.
typedef enum WSUGesturePhase {
    /// Not part of a gesture: a mouse wheel's notch, for one.
    WSUGesturePhaseNone = 0,
    WSUGesturePhaseBegan,
    WSUGesturePhaseChanged,
    WSUGesturePhaseEnded,
    /// The system took the gesture over, or it was interrupted.
    WSUGesturePhaseCancelled,
} WSUGesturePhase;

typedef struct WSUScrollEvent {
    WSUPoint location;
    WSUPoint window_location;
    /// In points. Positive y scrolls content down (towards its start), and
    /// positive x scrolls it right (towards its start). A wheel notch is the
    /// system's lines-per-notch setting times 16 points.
    double delta_x, delta_y;
    /// True for a touchpad's fine-grained deltas, false for wheel notches.
    bool is_precise;
    uint32_t modifiers;
    double timestamp;
    /// Since version 2. A mouse wheel's notches have no phase: both phases
    /// are None. Scrolling with fingers on a touchpad or a touch screen is a
    /// gesture: `phase` is Began with its first event, Changed while the
    /// fingers move, and Ended when they lift (Cancelled if the system takes
    /// it over); scrolling that goes on by inertia after they lift follows
    /// with `phase` None and `momentum_phase` Began, Changed and Ended.
    ///
    /// A platform reports phases only where it can tell a gesture from a
    /// wheel, and code above the seam must work without them. The bridge
    /// cannot: WinUI hands it every scroll outside its own scroll elements
    /// as wheel messages, a precision touchpad's included, so it reports
    /// None for all of them, and a pan on a touch screen arrives as pointer
    /// events (note 141).
    WSUGesturePhase phase;
    WSUGesturePhase momentum_phase;
} WSUScrollEvent;

/// A pinch. Reported for touch. A pinch on a precision touchpad reaches the
/// app as a wheel turn with Control held, and arrives as `scrolled` with
/// `WSUModifierControl`; reporting it here instead is future work.
typedef struct WSUMagnifyEvent {
    WSUPoint location;
    WSUPoint window_location;
    /// The change in scale since the last event; 0.05 means 5% larger.
    double magnification;
    uint32_t modifiers;
    double timestamp;
    /// Since version 2. Began with the pinch's first event, Changed while it
    /// goes on, Ended when the fingers lift, Cancelled if the system takes
    /// it over.
    WSUGesturePhase phase;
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
///
/// Order of a pointer move: exits, innermost first; then enters, outermost
/// first; then the move. Enters and exits go only to elements that track the
/// pointer, along the path the hover hit test finds (see
/// `wsu_element_set_hit_testable`), and stop while the pointer is captured.
/// A move with no button held goes to the hover hit test's target and up
/// its ancestors, to those that track the pointer; a move with a button
/// held goes where a press would.
///
/// A control's own handling comes first (note 79): the presses that operate
/// it (the primary button's, on any control but a progress indicator), the
/// moves while it is so pressed, and the release that ends the press are
/// the control's, and the element's `pointer_down`, `pointer_moved` and
/// `pointer_up` do not hear them. Such a press makes the control the
/// press's handler and capturer, keeps hover frozen while it lasts, and is
/// cancelled like any other. Other buttons' presses, moves with no button
/// held, and every event on a progress indicator reach the callbacks.
///
/// Order of a key press: the window's key preview; then the menu bar's
/// shortcuts; then the focused control's own handling; then `key_down` on
/// the focused element and up its ancestors. With nothing focused, a key
/// goes to the window's root element. A key a field types or deletes with (a
/// printable character, or Backspace, in an editable field) is the field's
/// and reaches no `key_down`. Every stage is given the same event, with the
/// time the press's route began: the shim knows a press it has had already.
/// What nothing handles then: a Tab moves focus to another focusable
/// element (the order is the platform's); the context-menu key, or Shift+F10,
/// shows the context menu of the focused element or of its nearest ancestor
/// that has one (with nothing focused, of the root), at that element's
/// top-left corner, as `wsu_menu_popup` does; an Escape dismisses the front
/// popover.
///
/// A menu bar's shortcut: the first item, depth first, whose shortcut
/// matches the key, whether or not it is enabled when the key arrives. The
/// menus on the way to it hear `will_open`, so that they can bring their
/// items up to date; then the item is chosen if it is enabled, and the menus
/// hear `closed`. An item disabled after `will_open` is not chosen, and the
/// key goes on as if no shortcut matched. Separators and section headers
/// have no shortcuts.
typedef struct WSUInputCallbacks {
    void *context;
    bool (*pointer_down)(void *context, const WSUPointerEvent *event);
    bool (*pointer_up)(void *context, const WSUPointerEvent *event);
    /// Moves with no button held arrive only while tracking is on.
    bool (*pointer_moved)(void *context, const WSUPointerEvent *event);
    void (*pointer_entered)(void *context, const WSUPointerEvent *event);
    void (*pointer_exited)(void *context, const WSUPointerEvent *event);
    /// A press the element handled, or a capture it holds, ended without a
    /// release reaching it: a drag started from the element, the element
    /// left its window or was hidden or disabled, or its window was
    /// minimized, hidden or closed. The element that handled the press
    /// hears this once; so does the capturing element, if it is a different
    /// one; and so does the source of a drag, even if it did neither. The
    /// release of a cancelled press reaches no element. When a pointer
    /// callback causes the cancel, it is delivered after that callback returns.
    void (*pointer_canceled)(void *context);
    bool (*scrolled)(void *context, const WSUScrollEvent *event);
    bool (*magnified)(void *context, const WSUMagnifyEvent *event);
    /// A modifier key alone is not a key press: Shift, Control, Alt, the
    /// Windows keys and Caps Lock are reported through `modifiers_changed`
    /// only, as AppKit reports them through `flagsChanged`.
    bool (*key_down)(void *context, const WSUKeyEvent *event);
    bool (*key_up)(void *context, const WSUKeyEvent *event);
    void (*modifiers_changed)(void *context, uint32_t modifiers);
    /// May arrive before `wsu_element_focus` returns or on a later turn of
    /// the loop; the shim must not depend on which.
    void (*focus_changed)(void *context, bool has_focus);
    /// Assistive technology invoked the element's default action.
    void (*accessibility_activated)(void *context);
    /// Since version 2. Assistive technology invoked the custom action at
    /// `index` in `WSUAccessibility.action_names`.
    void (*accessibility_action)(void *context, int32_t index);
} WSUInputCallbacks;

/// Replaces the element's input callbacks. NULL removes them.
WSU_API void wsu_element_set_input_callbacks(WSUElement element, const WSUInputCallbacks *callbacks);
/// Delivers pointer moves, enters and exits even when no button is held.
WSU_API void wsu_element_set_tracks_pointer(WSUElement element, bool tracks);
/// Routes all pointer events to the element until the button comes up. Call
/// it from `pointer_down` or while a button is held; it fails otherwise.
/// Nothing is captured implicitly, except that a control captures its own
/// presses.
WSU_API void wsu_element_capture_pointer(WSUElement element);
WSU_API void wsu_element_release_pointer(WSUElement element);
/// Whether the element can take keyboard focus. Every control but a
/// progress indicator is focusable from its creation; other kinds are not.
WSU_API void wsu_element_set_focusable(WSUElement element, bool focusable);
/// Returns false when the element could not take focus: it must be
/// focusable, enabled, visible and in a window. The window need not be shown
/// or active: the element takes focus at once and keeps it when the window
/// is shown. An element that stops being able to hold focus loses it, and
/// nothing else is focused in its place.
WSU_API bool wsu_element_focus(WSUElement element);
/// The focused element in the window, or NULL. Borrowed. Reflects a
/// successful `wsu_element_focus` at once, whenever `focus_changed` arrives.
WSU_API WSUElement wsu_window_focused_element(WSUWindow window);
/// Since version 2. Focuses no element, as `NSWindow.makeFirstResponder(nil)`
/// does: the focused element hears `focus_changed(false)` (a field's edit
/// ends), `wsu_window_focused_element` is NULL at once, and keys go to the
/// root as with nothing focused. Does nothing when nothing is focused.
WSU_API void wsu_window_clear_focus(WSUWindow window);
/// The element a press at `point`, in the window's
/// content coordinates, would reach under the press rule (A1): the target of
/// the press hit test stated at `wsu_element_set_hit_testable`, found through
/// the window's layers as a press is (the popovers, the latest first, then
/// the sheet, then the root; while a sheet is shown, a point outside it and
/// outside every popover reaches nothing). NULL when nothing there takes
/// presses, when the window is closed, and while an alert is shown over the
/// window (`wsu_alert_show`, `wsu_alert_present`), which takes every press
/// itself. Borrowed; do not release.
///
/// It is the hit test alone, and changes nothing: no callback is called, and
/// hover, focus, capture and popovers stay as they are. A real press there
/// would go to the element that holds the pointer captured, if one does, and
/// a press outside every shown popover would dismiss them and reach nothing;
/// neither is considered here. The shim asks it about input that did not
/// come from the platform (a mouse event an app sends through AppKit), so
/// that one rule, the platform's, decides where real and synthetic presses go.
WSU_API WSUElement wsu_window_element_at(WSUWindow window, WSUPoint point);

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

/// Any thread. The system font is Segoe UI Variable; monospaced is Cascadia
/// Mono, then Consolas; serif is Cambria. Windows has no rounded system face,
/// so the rounded design gives the system font. An unknown `family` returns
/// NULL with a message, as `NSFont(name:size:)` does; a caller that wants a
/// fallback asks again with a NULL family.
WSU_API WSUFont wsu_font_create(const WSUFontDescription *description);
/// Any thread.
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
    /// Since version 2. Text that does not fit is cut off at the frame's
    /// edge, with no ellipsis, as `NSLineBreakMode.byClipping` and SwiftUI's
    /// `truncationMode` of a clipped label do. It measures as tail
    /// truncation does.
    WSUTruncationClip,
} WSUTruncation;

/// A run of text with one set of attributes. `length` is in UTF-8 bytes of
/// the layout's string, and runs follow one another without gaps. If the
/// lengths do not add up to the string's, the last run covers the rest and
/// an error message is set.
typedef struct WSUTextRun {
    size_t length;
    /// NULL for the system font at 13 points.
    WSUFont font;
    WSUColor color;
    bool underline;
    bool strikethrough;
    /// Extra space between characters, in points.
    double tracking;
    /// Since version 14. A colour behind the run, for the attributed
    /// strings' `backgroundColor`; an alpha of 0 for none. It fills the run's
    /// width on each line the run is on, as high as the line without the
    /// line spacing, under the text of every run, and changes no measurement.
    WSUColor background;
} WSUTextRun;
// Text given no runs at all is drawn in the system font at 13 points, in the
// theme's text colour: black, or white in the dark theme.

typedef struct WSUTextLayoutOptions {
    WSUTextAlignment alignment;
    /// 0 means no limit.
    int32_t line_limit;
    /// Head and middle truncation apply to a single line (a line limit of 1,
    /// or a height that fits one line). Several lines are truncated at the tail.
    WSUTruncation truncation;
    /// Extra space between lines, in points. None is added after the last
    /// line, so a single line is no taller for it.
    double line_spacing;
    /// The smallest factor the text may be shrunk by to fit; 1 means never.
    double minimum_scale_factor;
} WSUTextLayoutOptions;

/// The size of the text when laid out in the given width. A width or height
/// of infinity means unconstrained. A finite height that fits fewer lines
/// than the text needs truncates it to the lines that fit. This is the
/// measurement the shim's layout uses for `Text`; it must agree exactly with
/// how a text element draws. The result is rounded up to 1/256 point: give a
/// text element the returned size unchanged as its frame, and it shows
/// exactly what was measured. Needs WinUI running, so it fails before
/// `launched`.
WSU_API WSUSize wsu_text_measure(const char *text, const WSUTextRun *runs, int32_t run_count,
                                 const WSUTextLayoutOptions *options, WSUSize proposed);
/// The distances from the top of the text, laid out as `wsu_text_measure`
/// lays it out, down to the baselines of its first and last lines.
WSU_API WSUStatus wsu_text_baselines(const char *text, const WSUTextRun *runs, int32_t run_count,
                                     const WSUTextLayoutOptions *options, WSUSize proposed,
                                     double *first_baseline, double *last_baseline);
/// Since version 2. The rectangle of the line that holds the character at
/// `index`, counted in UTF-16 units as AppKit counts, in the text laid out as
/// `wsu_text_measure` lays it out, for `NSLayoutManager.lineFragmentUsedRect`.
/// (0, 0) is the top-left of the laid-out text, which is as wide as the
/// proposed width when that is finite and as the widest line otherwise. `y`
/// and `height` are the line's top and height (without the line spacing
/// after it); `x` and `width` those of the line's text, which alignment
/// moves. An index at the end of the text is on the last line, which is
/// empty after a final line break; an index in a line the line limit or the
/// height cut off is on the last line kept.
WSU_API WSUStatus wsu_text_line_rect(const char *text, const WSUTextRun *runs, int32_t run_count,
                                     const WSUTextLayoutOptions *options, WSUSize proposed, int32_t index,
                                     WSURect *out);

/// Sets a text element's content.
WSU_API void wsu_text_set(WSUElement element, const char *text, const WSUTextRun *runs, int32_t run_count,
                          const WSUTextLayoutOptions *options);
WSU_API void wsu_text_set_selectable(WSUElement element, bool selectable);

// MARK: Paths and shapes

// Building a path is "any thread".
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
/// Angles are measured from the positive x axis towards the positive y axis.
/// `clockwise` means what it means to SwiftUI's `Path.addArc`, whose y axis
/// also points down: true draws in the direction of decreasing angle, which
/// on screen runs counter-clockwise.
WSU_API void wsu_path_add_arc(WSUPath path, WSUPoint center, double radius,
                              double start_radians, double end_radians, bool clockwise);

typedef enum WSULineCap { WSULineCapButt = 0, WSULineCapRound, WSULineCapSquare } WSULineCap;
typedef enum WSULineJoin { WSULineJoinMiter = 0, WSULineJoinRound, WSULineJoinBevel } WSULineJoin;

typedef struct WSUStrokeStyle {
    double line_width;
    WSULineCap cap;
    WSULineJoin join;
    /// As Core Graphics means it: the longest miter, as a multiple of the
    /// line width. (Direct2D and XAML take the same number: measured in
    /// note 155, which corrects ruling 109.) Past it, a join is cut off, as
    /// XAML cuts it.
    double miter_limit;
    /// Alternating dash and gap lengths in points; NULL for a solid line.
    /// Ignored when the line width is zero.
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
    /// A translucent system material. Until the bridge draws real materials
    /// it is a translucent solid, more opaque the thicker the material, in
    /// the background colour of the theme of the window the element is in
    /// (`wsu_window_set_theme`), following that theme when it changes.
    WSUPaintMaterial,
} WSUPaintKind;

typedef struct WSUGradientStop { WSUColor color; double location; } WSUGradientStop;

typedef struct WSUPaint {
    WSUPaintKind kind;
    WSUColor color;
    const WSUGradientStop *stops;
    int32_t stop_count;
    /// In unit coordinates, 0-1, of the element's frame (not of the path's
    /// bounding box); in a canvas, of the canvas size given to
    /// `wsu_canvas_begin`, in the coordinates current when the fill or
    /// stroke is issued, so that a transform moves a gradient with the path
    /// it paints (note 101). For a linear gradient, its two ends. For a radial
    /// gradient, the centres of its start and end circles, as Core Graphics
    /// draws one; SwiftUI's single centre is `start == end`. For an angular
    /// gradient, `start` is the centre and `end` is unused.
    WSUPoint start, end;
    /// For radial gradients, in points.
    double start_radius, end_radius;
    /// For angular gradients, in radians, measured as arcs are: the stops
    /// are spread from `start_angle` to `end_angle`. Both zero means one
    /// full turn from the positive x axis. Outside the two angles the end
    /// colours hold, meeting halfway round the rest of the turn.
    double start_angle, end_angle;
    // Every gradient interpolates its stops with straight alpha, as Core
    // Graphics does: a transparent stop still tints its neighbours (note 108).
    /// For materials: 0 thinnest to 4 thickest.
    int32_t material_thickness;
} WSUPaint;

/// Sets a shape element's geometry and how it is painted. Either paint may be
/// `WSUPaintNone`. `even_odd` selects the fill rule.
WSU_API void wsu_shape_set(WSUElement element, WSUPath path, const WSUPaint *fill, bool even_odd,
                           const WSUPaint *stroke, const WSUStrokeStyle *stroke_style);

typedef struct WSUShadow {
    WSUColor color;
    /// The blur radius, as SwiftUI's `shadow(radius:)` means it: a Gaussian
    /// blur whose standard deviation is half the radius.
    double radius;
    WSUPoint offset;
} WSUShadow;

/// A drop shadow behind an element, drawn in its parent's coordinates and
/// outside the element's own clip. NULL removes it. The shadow is of the
/// element's own coverage: a shape's path, an image's or a text's pixels, a
/// canvas's drawing (following each new list), and for a container its
/// clip, or its frame when it has none. A
/// container's shadow does not follow what its children draw, so the shim
/// puts a shadow on the element whose outline it wants. A text's shadow does
/// not appear in `wsu_element_render`.
WSU_API void wsu_element_set_shadow(WSUElement element, const WSUShadow *shadow);

// MARK: Images

typedef enum WSUPixelFormat {
    /// 8 bits per channel, premultiplied alpha, sRGB.
    WSUPixelFormatBGRA8Premultiplied = 0,
    WSUPixelFormatRGBA8Premultiplied,
} WSUPixelFormat;

// Making an image, and reading its size, pixels or encoded form, is "any
// thread", so the shim can decode off the main actor.

/// Copies the pixels. `scale` is pixels per point.
WSU_API WSUImage wsu_image_create_pixels(const uint8_t *pixels, int32_t width, int32_t height,
                                         int32_t bytes_per_row, WSUPixelFormat format, double scale);
/// Decodes PNG, JPEG, GIF, TIFF, BMP, ICO or HEIF data. NULL when it cannot
/// be decoded. `scale` is pixels per point; the resolution recorded in the
/// file is ignored.
WSU_API WSUImage wsu_image_create_encoded(const uint8_t *bytes, size_t length, double scale);
/// A glyph from the system icon font, a template image tinted where it is
/// shown. `name` is one of the Segoe Fluent Icons names in the bridge's
/// table, or any glyph as a "U+E8A5" code point; mapping other symbol names
/// to glyphs is the shim's job. The icon font has one weight, so `weight` is
/// ignored.
WSU_API WSUImage wsu_image_create_symbol(const char *name, double point_size, int32_t weight);
/// The icon the system shows for a file or folder: the shell's icon, never
/// a thumbnail of the content, at the point size times the system's scale.
/// A `file:` URL is taken as well as a path (note 135).
WSU_API WSUImage wsu_image_create_file_icon(const char *path, double point_size);
/// Marks an image as a template: only its coverage matters, and where it is
/// shown it is filled with the tint. Symbols are templates from the start.
WSU_API void wsu_image_set_template(WSUImage image, bool is_template);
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

/// `None` resamples with nearest neighbour. `Default` and `High` both use
/// WinUI's own filtering.
typedef enum WSUImageInterpolation {
    WSUImageInterpolationDefault = 0,
    WSUImageInterpolationNone,
    WSUImageInterpolationHigh,
} WSUImageInterpolation;

/// Sets an image element's content. The image is stretched to the element's
/// frame; aspect handling is the shim's job. A tint with alpha above 0 fills
/// the coverage of a template image; an image that is not a template is
/// drawn as it is, whatever the tint.
WSU_API void wsu_image_set(WSUElement element, WSUImage image, WSUImageInterpolation interpolation, WSUColor tint);

// MARK: Canvas: drawing the shim performs itself

// A canvas element shows the result of a list of drawing commands. The shim
// issues the commands between begin and end whenever its content changes;
// the bridge replays them when the element needs repainting. This backs
// SwiftUI's `Canvas`, `NSView.draw(_:)` and `NSBezierPath`.
//
// The list is drawn from the element's top-left corner at the canvas size,
// neither stretched to the frame nor cut at it; nothing outside the canvas
// size is drawn (note 102). Until a new list ends, the element shows,
// renders and snapshots the previous one. Drawing outside begin and end
// fails with a message, as does a restore with nothing saved; saves left
// open at the end are closed (note 103).

/// Starts a new command list for the element, discarding the old one.
/// `size` is the canvas size in points.
WSU_API void wsu_canvas_begin(WSUElement element, WSUSize size);
WSU_API void wsu_canvas_end(WSUElement element);
WSU_API void wsu_canvas_save(WSUElement element);
WSU_API void wsu_canvas_restore(WSUElement element);
WSU_API void wsu_canvas_concat_transform(WSUElement element, WSUTransform transform);
WSU_API void wsu_canvas_clip(WSUElement element, WSUPath path, bool even_odd);
/// Sets the alpha of later drawing, as `CGContextSetAlpha` does; saved and
/// restored with the state. It is not a transparency layer: two
/// half-transparent fills are darker where they overlap (note 100).
WSU_API void wsu_canvas_set_opacity(WSUElement element, double opacity);
WSU_API void wsu_canvas_fill(WSUElement element, WSUPath path, const WSUPaint *paint, bool even_odd);
WSU_API void wsu_canvas_stroke(WSUElement element, WSUPath path, const WSUPaint *paint, const WSUStrokeStyle *style);
WSU_API void wsu_canvas_draw_image(WSUElement element, WSUImage image, WSURect destination,
                                   WSUImageInterpolation interpolation, WSUColor tint);
WSU_API void wsu_canvas_draw_text(WSUElement element, const char *text, const WSUTextRun *runs, int32_t run_count,
                                  const WSUTextLayoutOptions *options, WSURect bounds);

/// Renders a command list into pixels without showing it, for
/// `NSImage(size:flipped:drawingHandler:)` and bitmap contexts. The canvas
/// element need not be in a window. `scale` is pixels per point; the image
/// is the canvas size times the scale, rounded up to whole pixels. A canvas
/// never drawn, or drawn with no area, has no image: NULL with a message.
/// A tint, and whether an image is a template, are read when the image is
/// recorded (note 105).
WSU_API WSUImage wsu_canvas_snapshot(WSUElement element, double scale);

// MARK: Swap chain: the surface the Metal shim renders into

// The Metal shim owns the Direct3D device and makes the swap chain itself,
// so that it works in a process with no window (Docs/renderer-architecture.md).
// The bridge only shows a swap chain it is given.

/// Shows a swap chain in a swap-chain element, stretched to the element's
/// frame. `swap_chain` is an `IDXGISwapChain1 *` made for composition; the
/// element takes a reference of its own. NULL shows nothing and releases the
/// last one. The owner renders and presents from any thread it likes.
WSU_API WSUStatus wsu_swap_chain_set(WSUElement element, void *swap_chain);

// Superseded by `wsu_swap_chain_set` and to be removed: they belong to an
// earlier design in which the bridge made the device and the swap chain.
// They stay "not implemented".
WSU_API void *wsu_graphics_device(void);
WSU_API WSUStatus wsu_swap_chain_configure(WSUElement element, int32_t pixel_width, int32_t pixel_height,
                                           uint32_t dxgi_format);
WSU_API void *wsu_swap_chain_native(WSUElement element);

// MARK: Scrolling

typedef struct WSUScrollCallbacks {
    void *context;
    /// The visible origin moved, by the user or by a call. It carries the
    /// offset as it is when the callback runs. When a call moved it
    /// (`wsu_scroll_set_offset`, `wsu_scroll_set_axes`), the report may come
    /// before the call returns or on a later turn of the loop, and the shim
    /// must not depend on which (note 96): several such calls in a row may be
    /// reported once, where they ended, and a report of the offset the shim
    /// last set may be left out. The shim therefore treats a report equal to
    /// the offset it set as its own.
    void (*offset_changed)(void *context, WSUPoint offset);
    /// A user-driven scroll began or ended. A wheel notch is one scroll; a
    /// touch or touchpad pan, or a drag of a scroll bar, is one scroll from
    /// start to end (note 98).
    void (*interaction_changed)(void *context, bool is_scrolling);
} WSUScrollCallbacks;

/// The scroll element's single child is its content; the shim sets the
/// content's frame. The child's frame size is the scrollable extent, and the
/// child sits at its frame's origin inside it. With no child there is
/// nothing to scroll (note 99).
WSU_API void wsu_scroll_set_callbacks(WSUElement element, const WSUScrollCallbacks *callbacks);
/// Limits the offset to the axes at once.
WSU_API void wsu_scroll_set_axes(WSUElement element, bool horizontal, bool vertical);
/// Both indicators at once: `wsu_scroll_set_indicators(element, visible, visible)`.
WSU_API void wsu_scroll_set_indicators_visible(WSUElement element, bool visible);
/// Since version 2. Whether each axis shows its scroll indicator (a scroll
/// bar shown while the content overflows on that axis), as
/// `NSScrollView.hasHorizontalScroller` and `hasVerticalScroller` choose. A
/// hidden indicator does not stop scrolling. Both are shown by default.
WSU_API void wsu_scroll_set_indicators(WSUElement element, bool horizontal, bool vertical);
/// The offset as the bridge has it, at once: an offset set without
/// animation is returned as soon as the call returns, and hit testing and
/// `wsu_element_convert_to_window` use it before WinUI lays anything out.
/// While an animated change runs, it is where the animation is (note 97).
WSU_API WSUPoint wsu_scroll_offset(WSUElement element);
/// Scrolls to an offset, limited to what the content allows. Calls
/// `offset_changed` when the offset moves (see there for when), but not
/// `interaction_changed`. An animated change is reported step by step as it
/// moves; a scroll element not in a shown window jumps.
WSU_API void wsu_scroll_set_offset(WSUElement element, WSUPoint offset, bool animated);

// MARK: Stock controls

/// Only the user's actions call these. A change the shim makes through the
/// functions below calls none of them. Only the primary button operates a
/// control. A click moves focus to a field, and not to a button, as on macOS.
typedef struct WSUControlCallbacks {
    void *context;
    /// A button was pressed, or a field's text was committed with Enter.
    void (*activated)(void *context);
    /// A toggle, check box, radio button, toggle button, slider, stepper,
    /// picker, segmented control or colour well changed. `value` is 0 or 1,
    /// the slider or stepper value, or the selected index.
    void (*value_changed)(void *context, double value);
    /// A text field's or editor's text changed.
    void (*text_changed)(void *context, const char *text);
    /// A slider drag or a field edit began or ended. A field's edit begins
    /// at the user's first change to its text, before `text_changed`. It
    /// ends when the field loses focus, or on Enter in a single-line field,
    /// where the end comes before `activated`.
    void (*editing_changed)(void *context, bool is_editing);
    /// A colour well's colour changed.
    void (*color_changed)(void *context, WSUColor color);
    /// A field received a key the shim may want first (Enter, Escape, Tab,
    /// the arrows, Home, End, Page Up, Page Down). Return true to consume it. Those keys go to `command`, then
    /// to the field's own editing, and only then to the element's `key_down`
    /// and its ancestors'. Other keys skip `command`.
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
/// Only buttons and toggle buttons show it; other controls keep it.
WSU_API void wsu_control_set_prominence(WSUElement element, WSUControlProminence prominence);
/// 0 or 1 for toggles, check boxes, radio buttons and toggle buttons; the
/// value for sliders, steppers and determinate progress; the selected index
/// for pickers and segmented controls. A check box also shows a mixed state,
/// -1, as AppKit numbers `NSControl.StateValue.mixed`; only a call sets it,
/// and the user's click on a mixed check box turns it on. A value set here
/// is kept as given: `wsu_control_value` returns it even when it is outside
/// the range or off the step, though the control shows the nearest value it
/// can. A value the user sets is limited to both.
WSU_API void wsu_control_set_value(WSUElement element, double value);
WSU_API double wsu_control_value(WSUElement element);
WSU_API void wsu_control_set_range(WSUElement element, double minimum, double maximum, double step);
/// Replaces a picker's or segmented control's items, all enabled.
WSU_API void wsu_control_set_items(WSUElement element, const char *const *titles, int32_t count);
/// Since version 2. Which of a picker's or segmented control's items the
/// user can choose: one flag per item, in order. NULL, or fewer flags than
/// items, leaves the rest enabled. A disabled item is shown dimmed; the
/// user's clicks and arrow keys pass it by. A call may still select it.
WSU_API void wsu_control_set_items_enabled(WSUElement element, const bool *enabled, int32_t count);
/// For progress: indeterminate, and a spinner instead of a bar.
WSU_API void wsu_progress_set_style(WSUElement element, bool indeterminate, bool circular);
WSU_API void wsu_color_well_set(WSUElement element, WSUColor color, bool supports_alpha);

/// The size the control wants for the given proposal, as its WinUI template
/// measures. A width or height of infinity means unconstrained. A slider, a
/// field, a secure field and a progress bar take a finite proposed width,
/// and an editor a finite proposed height too, as their templates stretch to
/// fill them; every other control is measured at its own size whatever it is
/// offered (3.14D). A picker is as wide as its widest item needs (note 140).
/// The size is the control's own, the same whether or not it is, or has
/// been, in a window (note 136), at the primary screen's scale.
WSU_API WSUSize wsu_control_measure(WSUElement element, WSUSize proposed);
/// Since version 2. The space between the control's edge and its content as
/// its template lays it out at its current frame and look: around a
/// button's label, after a check box's or radio button's box, around a
/// field's text (its text insets, when they are set). Zero for a control
/// with no label or text of its own (slider, stepper, progress, colour
/// well). Like measurement, independent of where the control is.
WSU_API WSUInsets wsu_control_content_insets(WSUElement element);

// Text fields and editors.
//
// A line break is one UTF-16 unit, "\n", both ways: text set with "\r\n" or
// "\r" reads back with "\n" (note 87). A secure field is a PasswordBox: it
// keeps the selection the shim sets (reported back clamped), and takes the
// insertion point after an edit to be the end of what changed; when not
// editable it undoes a change at once; it has no undo; it never copies its
// text (note 91).

WSU_API void wsu_field_set_text(WSUElement element, const char *text);
/// Calls `receive` with the field's current text.
WSU_API void wsu_field_read_text(WSUElement element, void (*receive)(void *context, const char *text), void *context);
WSU_API void wsu_field_set_placeholder(WSUElement element, const char *text);
WSU_API void wsu_field_set_font(WSUElement element, WSUFont font, WSUColor color);
WSU_API void wsu_field_set_editable(WSUElement element, bool editable);
/// Draws no border or background, for fields the app styles itself.
WSU_API void wsu_field_set_plain(WSUElement element, bool plain);
WSU_API void wsu_field_set_alignment(WSUElement element, WSUTextAlignment alignment);
/// In UTF-16 units. A boundary inside a surrogate pair moves to the pair's
/// start, since a character is never split (note 88).
WSU_API void wsu_field_set_selection(WSUElement element, int32_t location, int32_t length);
WSU_API void wsu_field_selection(WSUElement element, int32_t *location, int32_t *length);
/// Replaces the selected text, as typing would, so that the field's own undo
/// history records it (a secure field has none, and replaces the selection
/// it keeps). The interface itself has no undo.
WSU_API void wsu_field_insert(WSUElement element, const char *text);
/// For editors: the height the text needs at the given width, measured in
/// the field's font as a text element measures it, wrapped at the width
/// unless wrapping is off: one line for empty text, and one more after a
/// final line break. The text insets, padding and border are not included
/// (note 93).
WSU_API double wsu_field_content_height(WSUElement element, double width);
/// Scrolls an editor's own scroller to the end of the selection; a field and
/// a secure field keep their insertion point in view themselves (note 95).
WSU_API void wsu_field_scroll_selection_to_visible(WSUElement element);
/// Since version 2. For editors: whether lines wrap at the editor's width
/// (the default) or run on, scrolling sideways, as an `NSTextView` whose
/// container does not track its width. A single-line field ignores it.
WSU_API void wsu_field_set_wraps(WSUElement element, bool wraps);
/// Since version 2. The space between the field's edge and its text, as
/// `NSTextView.textContainerInset` sets it on each side, replacing the
/// template's padding. NULL goes back to the template's.
WSU_API void wsu_field_set_text_insets(WSUElement element, const WSUInsets *insets);
/// Since version 2. For editors: whether each axis shows the editor's own
/// scroll bar while its text overflows, as `NSScrollView.hasHorizontalScroller`
/// and `hasVerticalScroller` around a text view choose. A hidden scroll bar
/// does not stop scrolling. By default the vertical one is shown and the
/// horizontal one is not.
WSU_API void wsu_field_set_scrollers(WSUElement element, bool horizontal, bool vertical);
/// Since version 2. Scrolls an editor's own scroller the least that shows the
/// range (in UTF-16 units), as `NSTextView.scrollRangeToVisible`; a range
/// taller or wider than the editor shows its start. A field and a secure
/// field do nothing.
WSU_API void wsu_field_scroll_range_to_visible(WSUElement element, int32_t location, int32_t length);
/// Since version 2. The rectangle of the line that holds the character at
/// `index` (UTF-16 units), as the field lays its text out now, in the text's
/// own coordinates: (0, 0) is the top-left of its first line, before the
/// text insets and the field's own scrolling. As `wsu_text_line_rect`
/// otherwise; a field's single line is at (0, 0).
WSU_API WSURect wsu_field_line_rect(WSUElement element, int32_t index);

// MARK: Menus

typedef enum WSUMenuItemState {
    WSUMenuItemStateOff = 0,
    WSUMenuItemStateOn,
    WSUMenuItemStateMixed,
} WSUMenuItemState;

typedef struct WSUMenuItem {
    /// NULL or "" with `is_separator` false is an error.
    const char *title;
    /// A separator with a title is a section header (since version 2): the
    /// title shown as a heading over the items that follow, as
    /// `NSMenuItem.sectionHeader(title:)` and a SwiftUI menu's `Section`
    /// show one. It cannot be chosen; its other fields are ignored. A DLL of
    /// version 1 shows it as a plain separator.
    bool is_separator;
    bool enabled;
    /// Where the platform has no mixed mark (WinUI's menus), a mixed item
    /// shows as off (note 117).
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
/// Since version 2. Replaces the callbacks given to `wsu_menu_create`. NULL
/// removes them: from the moment this returns, none of the old callbacks is
/// called again, including any the bridge had already queued.
WSU_API void wsu_menu_set_callbacks(WSUMenu menu, const WSUMenuCallbacks *callbacks);
/// Since version 2. Changes the title given to `wsu_menu_create`, as
/// `NSMenu.title` can change. A menu bar's menus and submenus are shown by
/// the titles of the items that hold them, so this changes nothing the user
/// sees unless the bridge shows the menu's own title somewhere; it never
/// fails on a live menu, open or not.
WSU_API void wsu_menu_set_title(WSUMenu menu, const char *title);
/// Replaces every item. Submenus are retained. A menu open now stays open,
/// and each item it shows can still be chosen. A submenu open in an item
/// that the new items take away or replace closes, and hears `closed` on a
/// later turn.
WSU_API void wsu_menu_set_items(WSUMenu menu, const WSUMenuItem *items, int32_t count);
/// Changes one item in place, found by tag.
WSU_API void wsu_menu_update_item(WSUMenu menu, uint64_t tag, const WSUMenuItem *item);
/// Since version 2. Marks the item with the tag as destructive, or not: its
/// title is drawn in the system's critical colour, as a SwiftUI `Button` of
/// the destructive role is in a menu. The mark is the item's until
/// `wsu_menu_set_items` or `wsu_menu_update_item` replaces the item, which
/// clears it. (A flag in `WSUMenuItem` would change its size, which an array
/// of them may not; see the opening comment.)
WSU_API void wsu_menu_set_item_destructive(WSUMenu menu, uint64_t tag, bool destructive);
/// Shows the menu as a context menu at a point in the element's coordinates.
/// Returns at once. `will_open` is called first; `chosen`, if the user
/// chooses, and then `closed`, come later.
WSU_API void wsu_menu_popup(WSUMenu menu, WSUElement anchor, WSUPoint location);
/// As `wsu_menu_popup`, but does not return until the menu has closed, while
/// still running the UI loop. Returns whether an item was chosen. For
/// `NSMenu.popUp(positioning:at:in:)`, which waits.
WSU_API bool wsu_menu_popup_modal(WSUMenu menu, WSUElement anchor, WSUPoint location);
/// Since version 2. Closes the menu if it is open, with its open submenus,
/// as `NSMenu.cancelTracking()` does: a pop-up, context or button menu, or a
/// menu of a menu bar the user opened. Nothing is chosen; `closed` is called
/// for each menu that closes, innermost first, before this returns or on a
/// later turn (the shim must not depend on which). A `wsu_menu_popup_modal`
/// showing the menu returns false. Does nothing when the menu is not open.
WSU_API void wsu_menu_dismiss(WSUMenu menu);
/// The context menu of the element. It is shown when the user releases the
/// secondary button over the element or anything inside it that has no
/// context menu of its own, provided no callback handled the press or the
/// release. NULL removes it.
WSU_API void wsu_element_set_context_menu(WSUElement element, WSUMenu menu);
/// A menu that drops down from a button element when it is pressed (a
/// click, Space, or Invoke from assistive technology), from the button's
/// bottom-left corner, as `wsu_menu_popup` shows it; the button's
/// `activated` is not called then (note 121). Other kinds refuse a menu.
WSU_API void wsu_button_set_menu(WSUElement element, WSUMenu menu);

// MARK: Popovers, sheets and alerts

typedef enum WSUEdge { WSUEdgeTop = 0, WSUEdgeLeading, WSUEdgeBottom, WSUEdgeTrailing } WSUEdge;

// Popovers and sheets are layers of their window, drawn inside it above the
// root: a sheet above the root, popovers above both, the latest on top (note
// 122). Their content's elements belong to the window: hit testing, keys,
// focus and coordinates treat each layer as the root is treated, at once.
// A layer is placed and sized by its presentation: the content element's
// own frame origin is ignored while it is shown, and its size is the
// content size given.

/// Shows `content` in a light-dismiss popup pointing at `anchor_rect` in
/// `anchor`'s coordinates: against the preferred edge of the rectangle,
/// centred along it, then moved inside the window's content area if it
/// would leave it. It does not flip to another edge (note 123).
/// `dismissed` is called once, however it closes: a press outside every
/// popover, an Escape nothing handles, `wsu_popover_dismiss`, or its window
/// being deactivated, hidden, minimized or closed (note 124). Activation
/// that moves to a dialog the bridge itself shows for that window (a file
/// dialog, the colour panel) does not count as deactivating it: a popover
/// whose button opens a file dialog is still there when the dialog closes.
/// When the user
/// closes it, `dismissed` comes during that event; when a call closes it, it
/// may come before the call returns or on a later turn, and the shim must
/// not depend on which.
WSU_API WSUStatus wsu_popover_show(WSUElement content, WSUSize content_size, WSUElement anchor,
                                   WSURect anchor_rect, WSUEdge preferred_edge,
                                   void (*dismissed)(void *context), void *context);
WSU_API void wsu_popover_dismiss(WSUElement content);
WSU_API void wsu_popover_set_content_size(WSUElement content, WSUSize content_size);

/// Shows `content` as a modal sheet over the window, at the top of the
/// content area and centred across it. Every press elsewhere in the window
/// is taken and goes nowhere. Keys go to the sheet unless focus is in it or
/// in a popover; showing it does not move focus into it, and once focus is
/// in it, Tab stays in it (note 125). Until `wsu_sheet_dismiss`.
WSU_API WSUStatus wsu_sheet_show(WSUWindow window, WSUElement content, WSUSize content_size);
WSU_API void wsu_sheet_dismiss(WSUElement content);
/// Since version 2. Resizes a shown sheet, which stays at the top of the
/// content area, centred across it, as a sheet's window resizes in AppKit.
/// Fails when the content is not shown as a sheet.
WSU_API void wsu_sheet_set_content_size(WSUElement content, WSUSize content_size);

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

/// Since version 2. A key with modifiers, as a menu item's shortcut is given.
typedef struct WSUKeyShortcut {
    /// A virtual-key code, or 0 for none.
    uint32_t key;
    uint32_t modifiers;
} WSUKeyShortcut;

/// Buttons follow Windows' order (note 126): the first two buttons without
/// the cancel role are the dialog's primary and secondary buttons, the first
/// with the cancel role is its close button, and any more go in a row under
/// the message. The first button with the default role is drawn as the
/// default (accent-coloured) button, and Enter chooses it; Escape chooses
/// the first cancel button, and does nothing without one. The destructive
/// role is not drawn differently. Warnings and critical alerts carry the
/// system's caution and error glyphs.
typedef struct WSUAlert {
    WSUAlertStyle style;
    const char *title;
    const char *message;
    const WSUAlertButton *buttons;
    int32_t button_count;
    /// A check box under the message, such as "Don't ask again". NULL for none.
    const char *suppression_title;
    /// Extra content between the message and the buttons, or NULL. It is for
    /// stock controls: they work, but the input callbacks of the elements in
    /// it are not called, and it takes no drops (note 127). It belongs to
    /// the alert's window while shown, and its elements can take focus.
    WSUElement accessory;
    WSUSize accessory_size;
    /// Since version 2. One flag per button, or NULL for all enabled: a
    /// disabled button is dimmed and cannot be chosen, by a click or a key.
    const bool *button_enabled;
    /// Since version 2. One shortcut per button, or NULL for none: while the
    /// alert is up, the key with exactly those modifiers chooses the button
    /// if it is enabled, as `NSButton.keyEquivalent` does in an `NSAlert`. A
    /// key of 0 is no shortcut. Enter and Escape keep their meaning above
    /// unless a shortcut takes them.
    const WSUKeyShortcut *button_shortcuts;
    /// Since version 2. Whether the suppression check box starts checked.
    bool suppression_checked;
    /// Since version 2. The title of the alert's own window, where there is
    /// one (an app-wide alert with no window to show over, note 128), and
    /// the name assistive technology reads for the dialog. NULL for the
    /// app's display name.
    const char *window_title;
} WSUAlert;

typedef struct WSUAlertSessionRef *WSUAlertSession;

/// Shows an alert over `window`, or app-wide when `window` is NULL: over the
/// active window, or the first visible one, and in a window of its own when
/// none is visible, which closes when the alert does (note 128). Alerts are
/// shown one at a time: one shown while another is up waits its turn.
/// Returns at once; `completed` is called with the index of the chosen
/// button, and whether the suppression check box was checked.
WSU_API WSUStatus wsu_alert_show(WSUWindow window, const WSUAlert *alert,
                                 void (*completed)(void *context, int32_t button_index, bool suppressed),
                                 void *context);
/// Since version 2. As `wsu_alert_show`, and returns the alert, through
/// which the app can close it (`wsu_alert_dismiss`), or NULL on failure.
/// The handle is a counted reference; it stays valid after the alert has
/// closed, until it is released. `wsu_alert_show` is this with the handle
/// released at once.
WSU_API WSUAlertSession wsu_alert_present(WSUWindow window, const WSUAlert *alert,
                                          void (*completed)(void *context, int32_t button_index, bool suppressed),
                                          void *context);
/// Since version 2. Closes an alert shown with `wsu_alert_present` from code,
/// as `NSWindow.endSheet(_:returnCode:)` on an alert's window does:
/// `completed` is called with `button_index` (which may be -1, for no
/// button) and the suppression check box's state as it is, before this
/// returns or on a later turn. An alert still waiting its turn is taken out
/// of the queue and reports the same. Does nothing when it has already
/// closed.
WSU_API void wsu_alert_dismiss(WSUAlertSession alert, int32_t button_index);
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
    /// Since version 4. Items of the type are file packages: folders the
    /// user is shown, and chooses, as one file each, as a Mac's document
    /// packages are (a `.lad` design). See `wsu_file_dialog_run`.
    bool is_package;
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
///
/// The dialog is the system's (note 129), and reports file system paths. It
/// chooses files or folders, not both: with both allowed it chooses files.
/// `can_create_directories` cannot be turned off. `message` is a line of
/// text in the dialog's area for added controls. `file_name` is used by
/// open dialogs too. Allowing other types adds "All files (*.*)". Saving a
/// name typed without an extension adds the first type's first extension.
///
/// File packages, since version 4. A folder is a package when its name ends
/// in a dot and an extension of one of the dialog's types that has
/// `is_package`, whichever type is selected, compared without regard to
/// case. Windows lists folders whatever the types, so packages are listed
/// among them, and look like the folders they are. In a dialog that chooses
/// files or saves (one that chooses folders treats a package as any folder):
/// * A package is chosen, never entered. When the user opens one (a double
///   click, the confirm button with it selected, its name or path typed and
///   confirmed) an open dialog ends, confirmed, and reports the package's
///   path, without a trailing separator, as its one path, whatever else was
///   selected with it and whether or not `allows_multiple`. Going from
///   outside a package to anything in it (a path typed) chooses the package
///   too.
/// * A save dialog does the same once the user agrees to replace the
///   package: it asks, in a message box with the words the system uses for
///   a file that exists, and stays open on a no. So does a name the user
///   confirms that, with its extension added, is that of a package that
///   exists. The package itself is not touched; replacing it is the
///   caller's to do.
/// * The folder the dialog starts in is shown as a folder even when it is a
///   package or inside one, and so is a package the user reaches by going up
///   from inside it: only going into a package from outside chooses it. The
///   navigation pane's tree may still list a package's folders.
WSU_API bool wsu_file_dialog_run(WSUWindow parent, WSUFileDialog *dialog,
                                 void (*receive)(void *context, const char *path), void *context);

/// The system colour picker, shared by the app like macOS's colour panel: a
/// tool window of its own, shown without taking activation. Closing it
/// hides it (note 130).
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
/// As `wsu_clipboard_read`, for the dragged data, in the clipboard's types.
/// Another app's data is read in full when its drag comes in, before any
/// target hears `entered`, so it can be read in every callback, as the app's
/// own drags can (version 10, which revises note 132).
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
    /// Returns whether the drop was accepted. Before it, the target hears
    /// `updated` at the drop's position.
    bool (*dropped)(void *context, WSUDragSession session, WSUPoint location, uint32_t operation);
    /// The drag ended, whether or not it was dropped here. Another app's
    /// drag that leaves the app's windows without a drop is over as far as
    /// the app knows: its targets hear this then.
    void (*ended)(void *context);
} WSUDropCallbacks;

/// Makes the element a drop target. NULL stops it being one. The target
/// under the pointer is found by the press hit test's rules, among elements
/// with drop callbacks (note 131).
WSU_API void wsu_element_set_drop_callbacks(WSUElement element, const WSUDropCallbacks *callbacks);

/// Since version 9. Files or folders a drag offers other apps that are
/// written only when one of them takes the drop: AppKit's file promises.
///
/// When the pointer's button is released over another app's drop target
/// that takes the drag, `write` is called on the UI thread, once for each
/// promise, with `path`: where nothing is yet, named `names[index]`, in a
/// folder of the promise's own inside a folder of the drag's own in the
/// user's temporary folder. The app writes the file or folder there, on any
/// thread, and calls `done(done_context, written)` exactly once, from any
/// thread. Meanwhile the drag goes on, and the app's loop runs; Escape
/// cancels it. Once every promise is done the drop is made where the
/// pointer then is, and the target is given the files written, after the
/// items' file URLs, as a file drop list (CF_HDROP); when nothing was
/// written, the drag is cancelled. During the drag the list already names
/// the promised paths, since Windows' targets read it before the drop. A
/// drop on the app's own windows writes nothing. The drag prefers a copy
/// (CFSTR_PREFERREDDROPEFFECT), so that File Explorer copies the files
/// unless the user asks for a move.
///
/// The bridge removes the drag's folder a minute after the drag has ended
/// and every `done` has been called, so that a target that reads the files
/// after the drop (a window that takes WM_DROPFILES) finds them, and what is
/// left when the application terminates. `context` must stay valid until
/// the drag's `completed`; `write` is not called after it.
typedef struct WSUFilePromises {
    /// Each promise's file or folder name, without a folder. Characters
    /// Windows does not allow in a name become "_", and a name Windows
    /// reserves (such as "NUL") gains a leading "_".
    const char *const *names;
    int32_t count;
    void *context;
    void (*write)(void *context, int32_t index, const char *path, void (*done)(void *done_context, bool written),
                  void *done_context);
} WSUFilePromises;

/// Starts dragging data out of the element, from within a pointer-down or
/// pointer-move callback, while a pointer button is held: without one it
/// fails (note 133). The drag starts once that callback has returned.
/// `items` and `promises` (NULL for none; see `WSUFilePromises`) are what
/// is dragged; there must be one of either. `preview` is shown under the
/// pointer (`wsu_element_render_image` makes one there and then).
/// `completed` reports the operation the target performed. Once the drag
/// has started it owns the pointer: the element gets `pointer_canceled` and
/// no `pointer_up`.
WSU_API WSUStatus wsu_drag_begin(WSUElement source, const WSUDataItem *items, int32_t count,
                                 const WSUFilePromises *promises, WSUImage preview, uint32_t allowed,
                                 void (*completed)(void *context, uint32_t operation), void *context);

// MARK: Web views
//
// A web page shown by Microsoft Edge WebView2, off screen: it is in no
// window, shows nothing on the desktop and never takes the focus, and what
// it draws is read with `wsu_web_view_capture`. Its browser is a set of
// processes of its own, with its data in a folder of its own in the
// process's temporary folder, in Edge's InPrivate mode: nothing is written to
// the user's profile, and the folder is removed when the view is released.
//
// * Any thread, with or without the application loop: no function here needs
//   `wsu_application_run`, WinUI or the Windows App Runtime. Each view has a
//   thread of its own. Every function returns at once and takes effect on
//   that thread, in the order of the calls; calls made before the engine has
//   started wait for it.
// * Callbacks arrive on the view's own thread, never inside a call, but for
//   one case: once that thread has waited a quarter of a second for the
//   decision on a navigation (see `navigation_starting`),
//   `wsu_web_view_call_devtools` and `wsu_web_view_capture` fail at once,
//   inside the call, until the answer. The shim takes callbacks to wherever
//   it works.
// * Releasing the last reference ends the view: its processes are ended at
//   once, whatever they are doing, then `closed` is called and nothing
//   after it. The processes end with the program in any case.
// * Where the WebView2 Runtime is not installed (it is part of Windows 11,
//   and of Windows 10 with Edge), `ready` reports it and nothing else comes.
// * What would put a window on the desktop is refused: new windows, script
//   dialogs, downloads, permission requests, sign-in and certificate
//   prompts, printing, and other programs a link would start.
// * The browser makes no request of its own account: none for its
//   configuration or its parts, none to a reputation service, and no
//   connection ahead of a request (Edge's network prediction is off).

typedef struct WSUWebViewRef *WSUWebView;

typedef struct WSUWebViewOptions {
    /// The view's size in pixels, and how many of them make one of the
    /// page's CSS pixels.
    int32_t width, height;
    double scale;
    /// URL schemes of the app's own, such as "app" for "app://host/path":
    /// every request for one is given to `resource_requested`. A scheme's
    /// URLs have a host, and its pages are secure contexts.
    const char *const *schemes;
    int32_t scheme_count;
    /// False stops the scripts a page brings: script elements, event handler
    /// attributes and javascript: URLs. Functions called through the DevTools
    /// protocol run all the same. The view stops them with a content
    /// security policy on the documents of its own schemes, so only those
    /// load then, and what they make themselves (about:blank; in a frame
    /// data: and blob: too): a navigation to any other document ends with
    /// `WSUWebErrorScriptsNotStopped`, and a frame's is not started. A blank
    /// page that nobody made has no policy, so the view starts with one of
    /// its own that has, and shows that for an about: address it is given.
    bool page_scripts_enabled;
} WSUWebViewOptions;

/// A navigation that is about to start.
typedef struct WSUWebNavigation {
    /// The engine's number for the navigation: the same when it is asked
    /// about again for a redirect, and in `navigation_finished`. 0 for a
    /// load the shim began, which the engine does not know of yet.
    uint64_t id;
    /// The token of the `wsu_web_view_navigate` that began it; 0 for one the
    /// page began.
    uint64_t token;
    const char *url;
    /// Of the page itself; false for a frame in it.
    bool main_frame;
    /// A server redirected an earlier request of this navigation here.
    bool redirected;
    /// Since version 15. A load that stays in the document shown, at
    /// another of its parts: `id` is 0, nothing is requested, and no
    /// `navigation_finished` follows.
    bool same_document;
} WSUWebNavigation;

typedef enum WSUWebError {
    WSUWebErrorNone = 0,
    WSUWebErrorUnknown = 1,
    WSUWebErrorCertificate = 2,
    WSUWebErrorUnreachable = 3,
    WSUWebErrorTimeout = 4,
    WSUWebErrorInvalidResponse = 5,
    WSUWebErrorConnectionLost = 6,
    WSUWebErrorCannotConnect = 7,
    WSUWebErrorHostNotFound = 8,
    WSUWebErrorCanceled = 9,
    WSUWebErrorRedirectFailed = 10,
    WSUWebErrorAuthenticationRequired = 11,
    /// Page scripts are off, and the document is none the view can stop
    /// the scripts of.
    WSUWebErrorScriptsNotStopped = 12,
} WSUWebError;

/// How a navigation of the page itself ended.
typedef struct WSUWebNavigationEnd {
    uint64_t id;
    uint64_t token;
    /// The page was loaded. A page that came with an error status (404) is
    /// a page: it succeeded.
    bool succeeded;
    /// The new page had replaced the old one when it failed.
    bool committed;
    /// Why it failed. Canceled: `wsu_web_view_stop` stopped it, or a newer
    /// navigation took its place.
    WSUWebError error;
    /// The response's HTTP status; 0 without one, as for the view's own schemes.
    int32_t http_status;
} WSUWebNavigationEnd;

/// A request for a URL of one of the view's schemes.
typedef struct WSUWebRequest {
    const char *url;
    const char *method;
    const char *const *header_names;
    const char *const *header_values;
    int32_t header_count;
    const uint8_t *body;
    size_t body_length;
} WSUWebRequest;

typedef enum WSUWebProcess {
    /// The process that draws the page and runs its scripts ended: it
    /// crashed, ran out of memory or was ended.
    WSUWebProcessContent = 0,
    /// The browser itself ended; the view can do nothing more.
    WSUWebProcessBrowser = 1,
} WSUWebProcess;

typedef struct WSUWebViewCallbacks {
    void *context;
    /// Once, first: the engine has started (`status` 0), or it could not,
    /// and `message` says why. After a failure only `closed` comes.
    void (*ready)(void *context, WSUStatus status, const char *message);
    /// A navigation of the page or of a frame is about to load `url`; a
    /// redirect asks again. Nothing is requested, and no connection made,
    /// until `wsu_web_view_decide` answers for `decision`, from any thread,
    /// now or later. A load that `wsu_web_view_navigate` began is asked about
    /// before the engine knows of it, and the page shown can be asked
    /// meanwhile. Any other navigation (the page's own, a frame's, a
    /// redirect) is held by the view's thread, which waits, and the engine
    /// answers nothing about the page then: what asks the page waits for the
    /// answer too, and fails once a quarter of a second has passed.
    void (*navigation_starting)(void *context, uint64_t decision, const WSUWebNavigation *navigation);
    /// A navigation of the page itself ended. One that `wsu_web_view_decide`
    /// refused is not reported.
    void (*navigation_finished)(void *context, const WSUWebNavigationEnd *end);
    /// The page asks for a URL of one of the view's schemes. It waits until
    /// `wsu_web_view_respond` answers for `request`, from any thread, now or
    /// later.
    void (*resource_requested)(void *context, uint64_t request, const WSUWebRequest *details);
    /// The answer to `wsu_web_view_call_devtools`: the method's result as
    /// JSON when `status` is 0, else the engine's description of the error.
    void (*devtools_finished)(void *context, uint64_t call, WSUStatus status, const char *json);
    /// The answer to `wsu_web_view_capture`: a PNG file's bytes, or NULL
    /// when the view could not be read.
    void (*captured)(void *context, uint64_t capture, const uint8_t *png, size_t length);
    void (*process_ended)(void *context, WSUWebProcess process);
    /// Last: the view was released, its processes have ended and its data
    /// is removed. `context` is not used again.
    void (*closed)(void *context);
} WSUWebViewCallbacks;

/// Makes a web view and starts its engine. `ready` reports how that went.
/// Fails only for options that make no sense.
WSU_API WSUWebView wsu_web_view_create(const WSUWebViewOptions *options, const WSUWebViewCallbacks *callbacks);
/// The view's size in pixels and its scale, as in `WSUWebViewOptions`.
WSU_API void wsu_web_view_set_size(WSUWebView view, int32_t width, int32_t height, double scale);
/// Loads `url` in the page. The navigation it begins carries `token`. A
/// `url` that names another part of the document shown begins none:
/// `navigation_starting` asks with `same_document`, and the page moves there.
WSU_API void wsu_web_view_navigate(WSUWebView view, const char *url, uint64_t token);
/// Stops loading: navigations under way end as cancelled, and so do those
/// `wsu_web_view_navigate` began that the engine has not started yet.
WSU_API void wsu_web_view_stop(WSUWebView view);
/// Answers `navigation_starting`: false cancels the navigation before
/// anything is requested.
WSU_API void wsu_web_view_decide(WSUWebView view, uint64_t decision, bool allow);
/// Answers `resource_requested` with a response: `headers` are lines of
/// "Name: value" separated by "\n", `body` its `length` bytes. A `status`
/// of 0 fails the request instead, as a network error would.
WSU_API void wsu_web_view_respond(WSUWebView view, uint64_t request, int32_t status, const char *reason,
                                  const char *headers, const uint8_t *body, size_t length);
/// Calls a method of the Chrome DevTools protocol with its parameters as
/// JSON; `devtools_finished` gets the result for `call`.
WSU_API void wsu_web_view_call_devtools(WSUWebView view, uint64_t call, const char *method, const char *parameters);
/// Reads what the view shows now, changes made by calls before this one
/// included: `captured` gets a PNG of the view's size in pixels for
/// `capture`, a pixel more on a side whose size is no whole number of the
/// page's CSS pixels.
WSU_API void wsu_web_view_capture(WSUWebView view, uint64_t capture);
/// The identifier of the view's browser process; 0 until the engine has
/// started and after it has ended.
WSU_API uint32_t wsu_web_view_browser_process(WSUWebView view);

// MARK: Verification

/// Renders the element and its children as WinUI would show them, and calls
/// `receive` with BGRA8 premultiplied pixels, or with NULL on failure. This is
/// the supported way to check UI output: screen capture cannot see WinUI
/// content (see Docs/winui-bridge-spike.md).
///
/// `receive` is called once, on the UI thread, usually after this function
/// has returned, because WinUI renders on a later frame; `context` must stay
/// valid until then. Only an argument error calls it at once.
///
/// The result is exactly the element's frame, in its own coordinates and
/// without its own transform, at `scale` pixels per point: the scale of the
/// element's window, or the system's for an element in no window. Content
/// outside the frame is cut off. An element in no window is rendered too,
/// which makes this usable for off-screen snapshots.
///
/// Not included: swap-chain content (read that back through Direct3D), the
/// window's opacity, and the shadows of text.
WSU_API void wsu_element_render(WSUElement element,
                                void (*receive)(void *context, const uint8_t *pixels, int32_t width,
                                                int32_t height, int32_t bytes_per_row, double scale),
                                void *context);

#ifdef __cplusplus
}
#endif
