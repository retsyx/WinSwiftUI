# WSUBridge.h: rulings on the notes from the first implementation

`INTERFACE-NOTES.md` lists 55 places where version 0 of the header was wrong, unclear or insufficient. This file says what was decided for each, by number. Version 1 of the header carries the decisions; where the two disagree, the header is right.

"Stated" means the bridge's behaviour was accepted and the header now says so. "Changed" means the header changed and the bridge must follow.

## Verification

| Note | Ruling |
| --- | --- |
| 1 | Stated: `receive` is called later, on the UI thread. |
| 2 | Changed: `receive` takes a `scale` argument. The extent (exactly the element's frame) is stated. |
| 3 | Stated: an element in no window is rendered. |
| 4 | Stated: window opacity and text shadows do not appear. |

## Elements

| Note | Ruling |
| --- | --- |
| 5 | Stated: the root element's frame cannot be set. |
| 6 | Stated: disabling applies to the subtree's input; dimming anything but a control is the shim's job. |
| 7 | Changed twice. The bridge supplies its own open-hand and closed-hand cursor images, since apps use those two (LAD does). `wsu_element_set_cursor_image` is new, for cursors an app makes from an image. |
| 8 | Stated as a guarantee. |
| 9 | Stated in the header's opening comment. |

## Accessibility

| Note | Ruling |
| --- | --- |
| 10 | Changed: `WSUAccessibility` gains `toggle_state`, and `has_range` with `range_value`, `range_minimum` and `range_maximum`. |
| 11 | Stated: the value is read-only. Setting it from assistive technology waits for a need. |
| 12 | Stated. |

## Input events

| Note | Ruling |
| --- | --- |
| 13 | Stated. |
| 14 | Changed: `focus_changed` may arrive before or after `wsu_element_focus` returns, and callers must not depend on which; but `wsu_window_focused_element` must reflect a successful focus at once. The headless platform calls the handler before returning. |
| 15 | Stated, with the rule the headless platform uses. |
| 16 | Stated: a notch is the system's lines-per-notch setting times 16 points. |
| 17 | Stated as a known gap: a touchpad pinch arrives as a scroll with Control. Turning it into `magnified` needs DirectManipulation and is future work. `WSUMagnifyEvent` gains `window_location` and `modifiers`. |
| 18 | Stated. |
| 19 | Stated in the opening comment. |

Also new here: `pointer_canceled` in `WSUInputCallbacks`, and the order of pointer and key delivery, both taken from the headless platform's implementation.

## Fonts and text

| Note | Ruling |
| --- | --- |
| 20 | Stated. |
| 21 | Stated. |
| 22 | Stated. |
| 23 | Changed: `line_spacing` is space between lines only, as on macOS. The bridge must not add it after the last line, in measurement or in drawing. |
| 24 | Accepted; not stated, since callers cannot observe the step. |
| 25 | Stated. |
| 26 | Stated. |
| 27 | Stated. |

Also new here: `wsu_text_baselines`, which SwiftUI's first-baseline and last-baseline alignment needs.

## Paths and shapes

| Note | Ruling |
| --- | --- |
| 28 | Stated: SwiftUI's convention. |
| 29 | Stated: unit coordinates are of the element's frame. |
| 30 | Changed in meaning: a radial gradient is Core Graphics's two circles, `start` with `start_radius` and `end` with `end_radius`. The bridge's reading (`end` the centre, `start` the focal point) is right when the start radius is zero, and close otherwise; exact two-circle gradients can wait until something draws one. |
| 31 | Changed: `WSUPaint` gains `start_angle` and `end_angle`. `start` is the centre; `end` is unused for angular gradients. |
| 32 | Stated. |
| 33 | Stated. |
| 34 | Stated: `radius` is SwiftUI's blur radius, with a standard deviation of half of it. A container's shadow follows its clip or frame and not its children; the shim chooses the element to shadow. |

## Images

| Note | Ruling |
| --- | --- |
| 35 | Changed: `wsu_image_set_template` is new. A tint applies to template images only; the bridge must stop tinting images that are not templates. |
| 36 | Changed: `wsu_image_create_encoded` takes a `scale`. |
| 37 | Stated. Mapping other symbol names to glyphs is the shim's job. |
| 38 | Stated. |
| 39 | Changed: paths, fonts and images are marked "any thread", and the bridge's thread check must allow it. |

## Windows

| Note | Ruling |
| --- | --- |
| 40 | Changed: a window's frame is its visible bounds. The invisible resize border is not part of it, in either direction. |
| 41 | Stated in the opening comment: each monitor's rectangle divided by its own scale. |
| 42 | Stated. |
| 43 | Stated. |
| 44 | Stated. |
| 45 | Stated. |
| 46 | Stated. |
| 47 | Stated. |
| 48 | Stands until the menus slice. |

Also new here: `wsu_window_title_bar_height` and `wsu_window_is_maximized`.

## Application and run loop

| Note | Ruling |
| --- | --- |
| 49 | Changed: `WSUApplicationOptions` gains `single_instance_key`. |
| 50 | Stated. |
| 51 | Stated. |
| 52 | Stated. |

Also new here: the `will_wait` callback, called each time the loop has nothing left to run and is about to wait.

## Basic types

| Note | Ruling |
| --- | --- |
| 53 | Stated. |
| 54 | The header's wording stands. |
| 55 | Stated. |

## Additions outside the notes

- Clipboard: `wsu_clipboard_type_count` and `wsu_clipboard_type`.
- Menus: `wsu_menu_popup_modal`, for `NSMenu.popUp(positioning:at:in:)`, which waits. The rule for when a context menu shows is stated.
- Hit testing: the rules are stated once, at `wsu_element_set_hit_testable`, and are the headless platform's.
- Controls: only the user's actions call the callbacks; a programmatic value is kept as given.

## Notes from version 1 (56 to 78)

| Note | Ruling |
| --- | --- |
| 56 | Accepted: hit testing over the bridge's own model, with the headless platform's algorithm. |
| 57 | Stated: a point outside an element's clip misses it and its subtree. |
| 58 | Stated: cursors and tooltips do not depend on input callbacks. |
| 59 | Accepted: test-only exports named `wsu_testing_*` are allowed and are not in the header. The export check counts the header's functions only. They must do nothing a real user's input could not. |
| 60 | Stands until the drag-and-drop slice. |
| 61 | Accepted. |
| 62 | Stated: an unhandled Tab moves focus, in the platform's order. |
| 63, 64 | For the controls and menus slices to follow. |
| 65 | Accepted. |
| 66 | Stated. |
| 67 | Changed: `WSUApplicationCallbacks` gains `reopen`. |
| 68 | Accepted. |
| 69, 70 | Accepted as known limits of text measured through XAML: an approximate last baseline when the last line is in a smaller font, and equal line heights under line spacing. To revisit if an app shows them. |
| 71 | Stated. |
| 72 to 74 | Accepted. |
| 75 | Accepted. The type mapping is the bridge's; the Swift platform over the bridge documents it for the AppKit pasteboard. |
| 76, 77 | Stated. |
| 78 | Accepted. |

Also since version 1: the Metal shim owns the Direct3D device and makes the swap chain (Docs/renderer-architecture.md). `wsu_swap_chain_set` shows a swap chain the bridge is given; `wsu_graphics_device`, `wsu_swap_chain_configure` and `wsu_swap_chain_native` are superseded and stay unimplemented until they are removed.

## Tests the rulings ask for

- Keys posted as window messages are an acceptable automated test of the key path.
- Pointer input still needs either a person with `ManualInput.exe` or injected input. Injecting real input moves the user's pointer, so it must stay out of the default test run.

# Version 2: rulings on notes 79 to 140, and what else changed

Work package 1.2R2 made version 2 of the header from the notes of 3.14A to 3.14D and from what the AppKit and SwiftUI packages reported missing. The same words apply: "Stated" means the bridge's behaviour was accepted and the header now says so; "Changed" means the header changed and the bridge must follow; "Headless moves" means the headless platform changed to match the seam's behaviour. Where a note and the header disagree, the header is right.

## Rules that changed

- **What takes a press (A1).** An element takes presses when it is a control or a scroll element, has a context menu, or has a press, release, cancel, scroll or pinch handler, or a move handler while it does not track the pointer. Hover handlers (enter, exit, and move on an element that tracks the pointer), key, modifier, focus and accessibility handlers do not make an element take presses. Hover has a hit test of its own, in which elements that take presses or track hover (track the pointer and have an enter, exit or move handler) count; the hovered elements are its target and those of its ancestors that track the pointer, entered and exited in the order already stated. A move with no button held goes along the hover path; with a button held, where a press goes. Both hit tests are stated at `wsu_element_set_hit_testable`. *Why a move handler counts only without tracking:* `pointer_moved` serves both moves while pressed and hover moves, and an element that tracks the pointer has asked for the second; a view that follows hover continuously (`onContinuousHover`, a tracking area's `mouseMoved`) must not block clicks either. *Bridge:* its hit test (note 56) takes the two predicates, and the hover path (enter, exit, move with no button) uses the hover one.
- **A window's content inside its frame (A2, note 118).** `wsu_window_content_insets` gives the insets from the frame in to the content area: the top holds the title bar, the menu bar and any border above them; the sides and bottom the border. They hold for a hidden window. `wsu_window_title_bar_height` is the insets' top, menu bar included, whatever the style (so a full-size-content window with a menu bar reports the bar's height: a change for the bridge, which reports zero there). `wsu_window_style_content_insets(style, has_menu_bar)` gives the same for a style without a window, on the primary screen; it gives every side, not only the title bar's height, because `NSWindow.frameRect(forContentRect:styleMask:)` needs the borders too (3.8). Setting a menu bar grows the frame and keeps the content size, or, maximized, keeps the frame and shrinks the content, as the bridge does; either way the new frame and insets hold when the call returns, and a frame that only grew is reported by no callback, so the shim reads it again. This is what LAD's first run on WinUI showed: its window's `NSHostingView` laid out 970 points tall over a content area of 930, the 40 points being the menu bar, because AppKit converts between frame and content with a title-bar height it measured on a probe window with no menu bar (`NSWindow._chromeHeight` in `Sources/AppKit/NSWindow.swift`) and did not learn of the growth. AppKit must take the content area from the insets (with `has_menu_bar` for a window that shows the main menu) and read the frame again after `_installMainMenu`. *Headless moves:* its frame is the content plus the insets; it gained `menuBarHeight` and `windowBorderWidth` settings, both 0 by default so that every existing frame stays.
- **Minimum and maximum content sizes limit the user only.** A border drag and maximizing are kept within them; a size or frame set by a call is applied as given, and setting a limit resizes nothing. *Bridge:* its `WM_GETMINMAXINFO` must not limit its own `MoveAndResize` and `ResizeClient` calls (a flag set around them will do), and `wsu_window_set_min_content_size` must stop growing the window. AppKit clamps where Apple says `setContentSize` is clamped.
- **Compatibility.** Withdrawn in version 3 (V1 below): the rule here let an older DLL read a newer caller's structs, but nothing protected a newer DLL from an older caller, and nothing enforced either. It is why a section header is a titled separator, `wsu_menu_set_item_destructive` is a function, and the alert buttons' attributes are arrays in `WSUAlert`; those shapes stay.

## Controls and input (3.14A)

| Note | Ruling |
| --- | --- |
| 79 | Changed, headless moves: a control's own handling of the primary button comes first, as WinUI's controls take those presses before anything bubbles. The element's `pointer_down`, `pointer_moved` and `pointer_up` hear only other buttons, moves with no button held, and every event on a progress indicator. Stated in `WSUInputCallbacks`. The bridge cannot do otherwise without reimplementing WinUI's controls, and nothing above the seam puts pointer handlers on a control's own element. |
| 80 | Accepted. New kinds: a radio button is WinUI's RadioButton with a group of its own (the shim groups); a toggle button is WinUI's ToggleButton. |
| 81 | Stated: a click focuses only a field; every control but a progress indicator is focusable from its creation. |
| 82 | Accepted. |
| 83 | Stated: only buttons (and toggle buttons) show prominence. |
| 84 | Stated, with 3.14D's change: a slider, field, secure field and progress bar take a finite proposed width, an editor both dimensions; every other control is measured at its own size whatever it is offered. |
| 85 | Accepted. |
| 86 | Accepted, under ruling 59. |

## Fields (3.14A)

| Note | Ruling |
| --- | --- |
| 87 | Stated, headless moves: a line break is a line feed both ways; a carriage return and line feed, or a carriage return alone, set in any field reads back as a line feed. |
| 88 | Stated, headless moves: a selection boundary inside a surrogate pair moves to the pair's start. |
| 89 | Accepted: the order is the header's. |
| 90 | Stated: a key a field types reaches no `key_down`. |
| 91 | Stated as the secure field's limits, with one change for the bridge: `wsu_field_insert` into a secure field replaces the selection the bridge keeps, as in every field, instead of the whole text. Only the undo history is missing. |
| 92 | Accepted. |
| 93 | Stated, and extended: with wrapping off, the height is of the unwrapped lines; the text insets are not included. |
| 94 | Accepted. |
| 95 | Stated. |

## Scroll elements (3.14A)

| Note | Ruling |
| --- | --- |
| 96 | Stated, permissively, as ruling 14 did for focus: `offset_changed` caused by a call may come before the call returns or on a later turn, and the shim must not depend on which; it carries the offset as it is then; consecutive calls may be reported once, and a report of the offset the shim last set may be left out. Both platforms are right under it; the headless platform reports inside the call. The callers in SwiftUI (`Sources/SwiftUI/Runtime/ScrollNodes.swift`) and AppKit (`Sources/AppKit/Controls/ScrollElements.swift`) already treat a report equal to what they set as their own, which is what the rule asks of them. Making the headless platform defer would test the late case, at the cost of every scroll test turning the loop; it is left for a need. |
| 97 | Stated: the offset is the bridge's at once; while an animation runs, it is where the animation is. |
| 98 | Stated: a wheel notch is one interaction; a pan or a scroll-bar drag is one from start to end. |
| 99 | Stated. |

## Canvas and shapes (3.14C)

| Note | Ruling |
| --- | --- |
| 100 | Stated at `wsu_canvas_set_opacity`. |
| 101 | Stated at `WSUPaint`. |
| 102 | Stated in the canvas section. |
| 103 | Stated; headless moves: a canvas never drawn, or drawn with no area, has no snapshot (nil). |
| 104 | Accepted, with the same known limit as note 70. |
| 105 | Stated. |
| 106 | Changed: a canvas's shadow is the coverage of its drawing. |
| 107 | Accepted. |
| 108 | Changed for the bridge: every gradient interpolates with straight alpha, as Core Graphics does; `angular_gradient_pixels` must stop premultiplying. |
| 109 | Changed: `miter_limit` is Core Graphics's (a multiple of the line width). **Corrected by note 155:** measured on a join whose Core Graphics ratio is 4, Direct2D and XAML take the same number, so the bridge passes the limit unchanged (the documented "half the thickness" did not hold; doubled, every join drew whole). Cutting a miter off where Core Graphics bevels it is accepted as a known difference, since shapes and canvases must agree and XAML's shapes cannot bevel. |
| 110 to 113 | Accepted. |
| 114 | Accepted: the bridge's own device draws canvases, and `wsu_element_render_image` too. |

## Menus (3.14B)

| Note | Ruling |
| --- | --- |
| 115 | Accepted. |
| 116 | Accepted, with a change in matching shortcuts for both platforms: the first item whose shortcut matches, enabled or not, is the one; its menus hear `will_open`, and it is chosen only if it is enabled afterwards, as AppKit validates items before matching a key equivalent. Headless moves: it matched only items enabled while their menus were closed (3.13B item 10, 3.11B). |
| 117 | Stated: a mixed item shows as off where the platform has no mixed mark. |
| 118 | See A2 above. |
| 119 | Accepted. |
| 120 | Changed for both: an unhandled context-menu key or Shift+F10 shows the context menu of the key's target (the focused element, or with nothing focused the front layer's top) or of its nearest ancestor that has one, at that element's top-left. |
| 121 | Stated. |

## Popovers and sheets (3.14B)

| Note | Ruling |
| --- | --- |
| 122 | Stated: popovers and sheets are layers of their window. |
| 123 | Stated, headless moves twice: a layer's content element's own frame origin is ignored while shown (the headless platform added it); and a popover is moved inside the window's content area when it would leave it (the headless platform let it leave). |
| 124 | Changed for both. `dismissed` caused by a call may come before the call returns or later (the shim must not depend on which); caused by the user, during the event. A popover closes when its window is deactivated, as a macOS transient popover and a WinUI flyout do: the bridge must add it, and the headless platform moves. |
| 125 | Stated. |

## Alerts (3.14B)

| Note | Ruling |
| --- | --- |
| 126 | Stated at `WSUAlert`; alerts are shown one at a time. |
| 127 | Stated: an accessory is for stock controls; its elements' input callbacks are not called. (AppKit's custom views in a sheet, 3.13B item 8, are another matter and not a limit of the seam: a sheet is a layer, and AppKit can install its input handlers on the sheet's content element as it does on a window's root.) |
| 128 | Stated. |

## File dialogs, colour panel, drag and drop, file icons (3.14B)

| Note | Ruling |
| --- | --- |
| 129 | Stated. |
| 130 | Stated. |
| 131 | Stated. |
| 132 | Stated at `wsu_drag_read`. |
| 133 | Stated; headless moves: `beginDrag` fails when no pointer button is held. The drag starts once the callback that asked for it returns. |
| 134 | Accepted. |
| 135 | Stated. |

## Measurement (3.14D)

| Note | Ruling |
| --- | --- |
| 136 | Stated: a control's measured size is its own, independent of where it is, at the primary screen's scale. |
| 137 | Stated at `launched`. |
| 138 | Accepted. |
| 139 | Accepted as a known limit; fields are measured with a finite width in practice. |
| 140 | Stated. |

## Also settled

- The clipboard's marker types (`org.nspasteboard.TransientType` and `ConcealedType`) are not listed among the types, as the header says; 3.15 found both platforms listing them. Headless moves: it keeps them in its `items` and leaves them out of `types`, `hasType` and the data. The bridge must leave them out too.
- `wsu_menu_set_title`, `wsu_window_set_callbacks` and `wsu_menu_set_callbacks` (3.15): the Swift face already had a settable title and replaceable handlers; the header now has them.

## Additions

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| B3 gesture phases | `WSUGesturePhase`; `WSUScrollEvent.phase`, `.momentum_phase`; `WSUMagnifyEvent.phase` | `GesturePhase`; `ScrollEvent.phase`, `.momentumPhase`; `MagnifyEvent.phase` | A wheel notch has none; finger scrolling is began, changed, ended (or cancelled), then momentum began, changed, ended; a pinch is began, changed, ended. |
| B4 live resize, maximum | `WSUWindowCallbacks.live_resize_changed`; `wsu_window_set_max_content_size` | `PlatformWindowDelegate.window(_:didChangeLiveResize:)`; `PlatformWindow.maximumContentSize` | A border drag is one live resize; the limits bind the user only. |
| B5 activating press | `WSUPointerEvent.activated_window` | `PointerEvent.activatedWindow` | True on the press that activated its window; the activation is reported first. |
| B6 clear focus | `wsu_window_clear_focus` | `PlatformWindow.clearFocus()` | Focus on no element; keys go to the root. |
| B7 controls | `WSUElementRadioButton`, `WSUElementToggleButton`; value -1 for mixed; `wsu_control_set_items_enabled`; `wsu_control_content_insets`; `wsu_scroll_set_indicators` | `ControlKind.radioButton`, `.toggleButton`; `PlatformControl.disabledItems`, `.contentInsets`; `PlatformScrollElement.showsHorizontalIndicator`, `.showsVerticalIndicator` | A radio button only turns on and groups nothing; a toggle button flips; mixed is set by calls only, and a click turns it on; disabled items cannot be chosen by the user; content insets are read, as measurement is. |
| B8 fields | `wsu_field_set_wraps`, `wsu_field_set_text_insets`, `wsu_field_set_scrollers`, `wsu_field_scroll_range_to_visible`, `wsu_field_line_rect`; `wsu_text_line_rect` | `PlatformField.wrapsLines`, `.textInsets`, `.showsHorizontalScroller`, `.showsVerticalScroller`, `scrollRangeToVisible(_:)`, `lineRect(containing:)`; `PlatformServices.textLineRect` | Line rectangles are in the text's own coordinates. `wsu_text_line_rect` is this package's own addition: LAD's `ConversationSearch` asks a standalone `NSLayoutManager` for a line's rectangle, which AppKit approximates today by measuring prefixes. |
| B9 clipping | `WSUTruncationClip` | `TextTruncation.clip` | Cut at the edge with no ellipsis; measures as tail. |
| B10 menus | a separator with a title; `wsu_menu_set_item_destructive`; `wsu_menu_set_title`; `wsu_menu_dismiss`; `wsu_menu_set_callbacks`, `wsu_window_set_callbacks` | `MenuItem.sectionHeader(_:)`, `.isSectionHeader`, `.isDestructive`; `PlatformMenu.dismiss()` | A section header cannot be chosen; a destructive mark lasts until the item is replaced; cleared callbacks are never called again. |
| B11 alerts, sheets | `wsu_alert_present`, `wsu_alert_dismiss`, `WSUAlertSession`; `WSUAlert.button_enabled`, `.button_shortcuts`, `.suppression_checked`, `.window_title`; `WSUKeyShortcut`; `wsu_sheet_set_content_size` | `PlatformServices.presentAlert`, `PlatformAlertSession.dismiss(button:)`; `PlatformAlert.Button.isEnabled`, `.shortcut`; `PlatformAlert.isSuppressionChecked`, `.windowTitle`; `PlatformWindow.setSheetSize(_:for:)` | The app can close an alert with any index, or -1; a disabled button cannot be chosen; a button's shortcut chooses it. |
| B12 accessibility | `WSUAccessibility.is_selected`, `.action_names`, `.action_count`, `.stands_for_children`; `WSUInputCallbacks.accessibility_action` | `PlatformAccessibility.isSelected`, `.customActions`, `.standsForChildren`; `InputHandlers.accessibilityAction` | Custom actions are invoked by index. |
| B13 application | `wsu_application_set_icon`, `wsu_application_set_badge`; `WSUApplicationCallbacks.active_changed` | `PlatformServices.applicationIcon`, `.badgeLabel`; `PlatformApplicationDelegate.applicationDidChangeActive(_:)` | The app is active while one of its windows is; becoming active comes before the window's activation, stopping after its deactivation. |
| B14 synchronous render | `wsu_element_render_image` | `PlatformElement.renderImage(scale:)` | Drawn before returning, from the bridge's own record, running no callback; no swap-chain content; stock controls simplified. |
| B15 a window's theme | `wsu_window_set_theme` | `PlatformWindow.theme` | It applies to the window's chrome (title bar, caption buttons, frame colour, menu bar) and is the default theme of its content, popovers, sheets and the alerts over it; `system` follows the application's theme, and a window with a theme of its own keeps it when the application's changes. A function, not a style bit or a creation option, since `NSWindow.appearance` and SwiftUI's `preferredColorScheme` change it at any time. |

## Amendment to version 2: what a press at a point would reach (3.18C)

The design for SwiftUI content seen from AppKit (`Docs/design/swiftui-seen-from-appkit.md`) needs a mouse event an app sends through AppKit (`NSApp.sendEvent`, `NSWindow.sendEvent`) to reach SwiftUI content in an `NSHostingView` as a real click would. Its proposal re-implemented the seam's hit-testing rules in Swift, over SwiftUI's nodes (its risk 3); the lead's ruling (its section 9) asks the platform instead.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| C1 the element at a point | `wsu_window_element_at(window, point)` | `PlatformWindow.element(at:)` | The target of the press hit test (A1) at a point in the window's content coordinates, through the window's layers as a press goes, or NULL. Borrowed. It calls nothing and changes nothing: capture and the dismissal of popovers by a press outside them are not considered. |

- **One rule for real and synthetic presses.** The hit test is the one stated at `wsu_element_set_hit_testable`, so a press sent through AppKit lands where a real one would: there is no second implementation of the rules to drift from WinUI's. *Headless:* its own press hit test (`HeadlessWindow.hitTest`). *Bridge:* `window_hit_test(…, HitTest::Press)`, the hit test its pointer handling uses, over its own model.
- **Borrowed.** The element belongs to the window's tree, which keeps it alive; the Swift platform over the bridge maps the handle to the element's Swift object, making one that takes its own reference for an element it has not seen (`BridgeElement.object(for:)`).

## Second amendment to version 2: full screen (3.19)

Revision 2 left full screen out (below). LAD reaches `NSWindow.toggleFullScreen(_:)` (`WorkspaceHeaderTests`), which trapped, and the lead's ruling for work package 3.19 is to add it as an amendment to version 2, as `wsu_window_element_at` was.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| C2 full screen | `wsu_window_set_full_screen(window, bool)`; `WSUWindowCallbacks.full_screen_changed(context, is_full_screen)`, at the end of the struct | `PlatformWindow.isFullScreen { get }`, `setFullScreen(_:)`; `PlatformWindowDelegate.window(_:didChangeFullScreen:)`, with an empty default | In full screen the window covers its monitor with no title bar or border, its menu bar kept at the top (the insets are the bar's height above and nothing else); leaving gives back the style, frame and maximized state it had. The callback comes once the new frame and insets hold, before a call that caused it returns. Meanwhile the window cannot be minimized, maximized, restored, moved or resized, by the user or by calls; a style set meanwhile waits until it leaves. A hidden or minimized window cannot enter. |

- **The bridge** implements it with `AppWindow`'s full-screen presenter (`AppWindowPresenterKind::FullScreen`), keeping the window's overlapped presenter to set back when it leaves. *Headless:* the window takes the frame of the screen most of it is on, with the insets of its menu bar alone, and reports the move and resize before `didChangeFullScreen`.
- **What AppKit makes of it.** `toggleFullScreen(_:)` announces "will enter" or "will exit", asks the platform, and announces "did" when the platform reports the change; `styleMask` holds `.fullScreen` from the platform's report until the platform reports leaving. `collectionBehavior`'s full-screen flags decide whether a window may enter.

# Version 3: what a review of version 2 found

Version 2 and the two amendments above were reviewed after they were built. Version 3 is the header with the amendments taken in and these rulings. "Bridge" and "Headless" say what each must change.

| Item | Ruling |
| --- | --- |
| V1 versions | The DLL and the shim are built from one header and shipped together; there is no compatibility between versions in either direction. Every change to what crosses the boundary raises `WSU_BRIDGE_VERSION`, and the shim refuses a DLL whose version is not exactly its own, naming both. Version 2's compatibility rule covered only an older DLL under a newer caller, and nothing enforced it: a version 1 shim on a version 2 DLL passed shorter structs that the DLL read at its own size, and the amendments made "version 2" three different layouts. *Shim:* `BridgeLibrary` requires equality; the reads of an event struct "as version 1 knew it" go. *Scripts:* `build-app.ps1` and `build-lad.ps1` build the bridge before they copy it (the build is incremental), so a stale DLL is not what an app is given. |
| V2 full screen, the state during the change | The window is in its new state before any report of the change, and `full_screen_changed` is the last report. `wsu_window_is_full_screen` (new) answers it. *Bridge:* set the state before switching presenter. *Swift:* `isFullScreen` reads the function. *Headless:* already so. |
| V3 full screen, minimized by the system | A call cannot minimize a window in full screen, but the system can (the user showing the desktop); that is reported as for any window, and `wsu_window_restore` brings it back, still in full screen. *Bridge:* stop hiding the minimized state while in full screen. *Headless:* a driver for it. |
| V4 full screen, a hidden or minimized window | Only entering fails; leaving always works. The header said both. |
| V5 a cursor or a tooltip never stops a press | The rule at `wsu_element_set_hit_testable` stands and is now stated for stock controls: a press over an element that has only a cursor or a tooltip reaches what is behind it. *Bridge:* such an element's XAML host was hit-testable, so a real click on a button under it never reached the button, while the bridge's test input, which picks its target by the bridge's own model, did. Cursor and tooltip are shown from the bridge's own hover path instead, and `wsu_testing_pointer` picks a stock control as real input does (by XAML's hit test), so that the tests see what a user gets. |
| V6 `wsu_window_element_at` under an alert | NULL: an alert over the window takes every press. *Both.* |
| V7 `wsu_window_style_content_insets` before `launched` | Fails, as text measurement does; the shim's wrapper traps rather than use zeros. |
| V8 popovers and the bridge's own dialogs | Activation moving to a file dialog or the colour panel the bridge shows for a window does not dismiss that window's popovers. *Bridge.* |
| V9 scroll phases | Optional by platform, and the bridge reports none (note 141); stated in the header. |
| V10 material and theme | A material paint follows the theme of the window its element is in, changes included (note 149). *Bridge:* resolve it again when the theme changes. |
| V11 setting a control's items | Re-enables them all, also when the items are the same. *Shim:* `BridgeControl` skipped the call for equal items. |

Also corrected in the header: the content insets' top includes the menu bar (one sentence said it did not).

# Version 4: file packages; activation and occlusion stated

| Item | Ruling |
| --- | --- |
| W1 file packages | A Mac's document package is a folder that is shown and chosen as one file (a `.lad` design). Windows' file dialog knows no such thing: it enters a folder. A dialog type may now be a package type (`WSUFileType.is_package`), and the dialog chooses a package where it would have entered it; a save dialog asks before it lets one be replaced. The rules are at `wsu_file_dialog_run`. What is in a package cannot be reached through the dialog, as on a Mac. The dialog draws a package as a folder: giving it a file's look is the shell's doing, per folder or per registered type, and is not attempted. *Bridge:* the dialog's own events (`IFileDialogEvents::OnFolderChanging`) refuse going into a package from outside it and end the dialog with its path. *Headless:* carries `isPackage`; a queued response is returned as before. |
| W2 which types are packages | The app's `Info.plist` says (`UTExportedTypeDeclarations` and `UTImportedTypeDeclarations`, `UTTypeConformsTo` reaching `com.apple.package`), as on a Mac. Windows Foundation takes an `Info.plist` lying beside the program for the main bundle's, and still finds the bundle's resources where it did (measured). *Build and packaging:* the app's own `Info.plist`, unedited, is put beside the program. *AppKit:* a panel's type is a package type when it conforms to `UTType.package`, or when the type declared for its filename extension among packages does (`UTType(filenameExtension:conformingTo: .package)`), and `treatsFilePackagesAsDirectories` is false. The second half is what LAD needs: `UTType(filenameExtension: "lad")` is documented to give a type conforming to `.data`, so it is a dynamic type and not the declared package; a Mac's panel still takes a `.lad` folder for a package, because the system knows the folder's own type. An open panel gives its types as one entry, or as two when some are packages and some are not. |
| W3 activation | Note 156, stated at `wsu_window_show`: only it, with `activate`, and the user activate a window. Restoring does not. *Headless:* `restore()` no longer activates. *AppKit:* where a Mac makes a window key by something else (`deminiaturize(_:)`), AppKit asks for it. |
| W4 occlusion | Note 157, stated at `occlusion_changed`: what visible means, and that a call reports it last. *Headless:* the same order. |
| W5 the background mode | Note 160, stated at `wsu_window_show`. It is an environment variable read at start, not a call: tools set it, an app cannot. |

# Version 5: windows that are not opaque

AppKit's window transparency, which LAD's region screenshot needs (a borderless child window over the document window, clear, taking the mouse everywhere, never key), and which Apple's `isOpaque`, `backgroundColor`, `alphaValue`, `ignoresMouseEvents` and `canBecomeKey` give any window. What WinUI was measured to need is in notes 166 to 169.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| X1 not opaque | `wsu_window_set_opaque` | `PlatformWindow.isOpaque` | Nothing behind the root: the desktop composes the window with what is behind it, pixel by pixel; title bar, menu bar and border stay. `wsu_window_set_opacity` applies on top. |
| X2 pass-through | `WSUPointerPassThrough`, `wsu_window_set_pointer_pass_through` | `PointerPassThrough`, `PlatformWindow.pointerPassThrough` | None (the default), All, or Transparent: through where the window draws nothing; for an opaque window, None. A press the window took stays the window's. |
| X3 where a window draws | `wsu_window_takes_pointer_at` | `PlatformWindow.takesPointer(at:)` | The rules are stated at the function, and the headless platform keeps the same ones over its elements (HeadlessTransparency.swift): elements and their coverage, not the desktop's pixels. |
| X4 a click that does not activate | `wsu_window_set_activates_on_click` | `PlatformWindow.activatesOnClick` | The click still reaches the window; the active window stays active. |

- **AppKit.** `isOpaque` and `alphaValue` are the platform window's. `ignoresMouseEvents` has three states, as the Mac's window server has them: never set, a window that is not opaque lets the mouse through where it draws nothing (Transparent; the getter still says false); set false, it takes it everywhere (None); set true, nowhere (All). `backgroundColor` is the frame view's drawing as before: in a window that is not opaque a colour with alpha below 1 is translucent over the desktop, and a clear one draws nothing, so the mouse passes there unless told otherwise. `activatesOnClick` is `canBecomeKey`, read when the window is shown and when its style changes, so that a click on a window that cannot become key (a borderless one, by default) leaves the key window key. `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)` passes over a window where it lets the mouse through.
- **X5 borderless.** A borderless window has square corners and no border line (`WSUWindowStyleBorderless`), opaque or not: Windows 11 gave it both, which a clear window shows as a frame and a Mac's borderless window does not have.
- **X6 shadows.** Not in the seam. Windows draws a titled window's shadow whatever the app asks, and none for a borderless window; a Mac's borderless window has one by default, following its content's alpha, which the bridge would have to draw itself. AppKit keeps `hasShadow` and shows it by nothing; a borderless window with `hasShadow` false, as LAD's overlay is, looks as on a Mac.
- **Not done.** A Mac orders a child window in when it is added to a window on screen (`addChildWindow(_:ordered:)`), which LAD's overlay relies on to appear; the shim's does not, and it is not part of this revision.

# Version 6: hiding the pointer

AppKit's `NSCursor.hide()`, `unhide()` and `setHiddenUntilMouseMoves(_:)`, which LAD calls when Escape ends a grab in its viewport. What Windows was measured to do is in note 170.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| P1 hidden | `wsu_pointer_set_hidden` | `setPointerHidden(_:)` | Hidden over the app's windows, title bars and controls included, until set false; over other applications' windows the pointer shows as they show it. |
| P2 hidden until it moves | `wsu_pointer_set_hidden_until_moved` | `setPointerHiddenUntilMoved(_:)` | Hidden as P1 until the pointer moves, anywhere, or until set false. A move to where the pointer was hidden, which Windows reports when a window changes under a pointer that stays, is no move. |
| P3 | `wsu_pointer_is_hidden` | `isPointerHidden` | Either hides it. |

- **AppKit.** `hide()` is counted, as on a Mac: the pointer shows again when `unhide()` has balanced every call, and an `unhide()` with nothing to balance changes nothing. Neither touches P2, and a pointer hidden by `hide()` stays hidden through a move. A Mac hides the pointer everywhere while the app is active; Windows keeps the hiding to the app's windows, and the headless platform keeps the two flags, a change of its pointer's position ending P2.

# Version 7: rich text and named types on the clipboard

LAD copies an agent's reply as plain text, markdown (`net.daringfireball.markdown`), RTF and HTML; other Windows programs read rich text only from their own formats. No function changes; what three kinds of type are in Windows' clipboard and drags does (note 75, note 132).

| Type | Windows format | Rule in brief |
| --- | --- | --- |
| C1 `public.html` | "HTML Format" (CF_HTML) | Written as Version 0.9 with StartHTML, EndHTML, StartFragment and EndFragment as ten-digit UTF-8 byte offsets from the start of the data; the fragment is the body's contents, marked with `<!--StartFragment-->` and `<!--EndFragment-->`, and HTML without a body is wrapped in one. Read back (another app's too, and a drag's), the type is the HTML from StartHTML to EndHTML, or the fragment when StartHTML is absent, without the header. |
| C2 `public.rtf` | "Rich Text Format" | The RTF, ended by a NUL. |
| C3 any other type | the registered format of its own name | The exact bytes; no bytes are one NUL, which reads as none, since the clipboard holds no empty block. Was "WSUBridge:<type>" with the length first, which no other program reads; a type on a Mac's pasteboard is there under its own name for every app, and Windows' registered formats are its names. The transient and concealed markers are formats of their names too, and still not types. |

# Version 8: keys in fields

LAD's request field went back two characters on Backspace, and the app quit on Home, Page Up, Page Down, Up or Down where the editor had nothing to do with the key. No function changes; what a key press reaches does.

| Item | Rule in brief |
| --- | --- |
| K1 one press, one event | Every handler one key press reaches (the window's key preview, a field's `command`, `key_down` up the elements) is given the same event, with the time the press's route began at the root's preview, which every key in the window passes first. Each handler used to stamp its own time, so the shim never knew a press it had had: AppKit delivered again a command key a field offered, handed back and then left unhandled, and its text view, outside the editor's key press, halted. *Headless:* already so. |
| K2 command keys | Home, End, Page Up and Page Down go to a field's `command` first, as Enter, Escape, Tab and the arrows do. AppKit's bindings for them are its text view's commands, which hand the key back to the editor. *Headless:* the same keys. |
| K3 Backspace | In an editable field Backspace is the field's and reaches no `key_down`, as a key that types is. WinUI's text box leaves it unhandled, and AppKit's text view deleted a second character. *Headless:* already so. |

# Version 9: file promises in drags

AppKit's `NSFilePromiseProvider`, which LAD's library drags out: a file the source writes only when the destination asks for it. Windows has no promises; its targets take dropped files as a list of paths (CF_HDROP), read before the drop to choose an operation and again at the drop. What was measured is note 171.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| F1 promises | `WSUFilePromises`, given to `wsu_drag_begin` | `FilePromise`; `PlatformElement.beginDrag(items:promises:preview:allowed:completion:)` | Written only when the drag is released over another app's target that takes it: each once, asked on the UI thread, at a path in a folder of its own inside a folder of the drag's own in the user's temporary folder; the app says when each is done, from any thread. The drag goes on until all are (Escape cancels), then drops with the files written; nothing written cancels it. A drop in the app writes nothing: its targets read the items. A drag needs items or promises. |
| F2 the list | | | The file drop list names the promised paths from the start, after the items' file URLs, before they exist. The drag prefers a copy (CFSTR_PREFERREDDROPEFFECT), so File Explorer copies unless the user asks for a move. Names are made valid for Windows. |
| F3 the folder | | | Removed a minute after the drag ends and every promise is done, since a target may read the files after the drop (a window that takes WM_DROPFILES reads them from a posted message), and whatever is left when the application terminates. |

- **The drag waits, not the drop.** After the release the bridge's drop source answers QueryContinueDrag with S_OK until the writes are done, and the system's drag loop goes on running the app's messages, so a writer on the main queue (AppKit's default) runs. Waiting inside QueryContinueDrag, or in the data object's GetData at the drop, would block the UI thread that writer needs. The pointer may move meanwhile; the drop is made where it then is.
- **Another app's target.** At the release, the target's last feedback took the drag (GiveFeedback's effect is not none) and the window under the pointer is not one of the process's.
- **AppKit.** An `NSFilePromiseProvider` among a drag's writers is one promise, named by its delegate as the drag begins (`filePromiseProvider(_:fileNameForType:)`) and written by `filePromiseProvider(_:writePromiseTo:completionHandler:)` on `operationQueue(for:)`'s queue, the main queue by default. On the pasteboard the provider writes the promised file's type (`com.apple.pasteboard.promised-file-content-type`) beside its subclass's types, which a destination in the app reads. `NSFilePromiseReceiver` is declared and traps: other programs' files that are not on disk come as CFSTR_FILEDESCRIPTOR and CFSTR_FILECONTENTS, which the bridge does not read.
- **Headless.** `HeadlessDragSession.dropOutside(into:operation:)` writes the promises in a folder of the drag's own, then copies (or moves) what was written into the folder given, removes its own and ends the drag, on a later turn.
- **Tests.** `wsu_testing_drop_outside` (ruling 59) releases a drag of `wsu_testing_drag`'s over a target the test gives, or over the shell's own drop target of a folder, with the data object a real drag gives the system. The system's drag loop over a real File Explorer window follows the real pointer and is left to a person (`ManualInput.exe`).

# Version 10: drops

LAD refused files dragged from File Explorer onto its request field. Its destinations decide by the dragged file URLs while the drag hovers, as AppKit lets them, and the bridge gave another app's data only at the drop; Windows drops nothing on a target that refused. No function changes; what `wsu_drag_read` returns does.

| Item | Rule in brief |
| --- | --- |
| D1 read when it comes in | Another app's data is read in full when its drag comes into a window, under a deferral of WinUI's drag event, and only then does a target hear `entered`; `wsu_drag_read` returns it in every callback after, as it does the app's own drags. Revises note 132. *Headless:* already so. |
| D2 testing drops | `wsu_testing_drag` reads another app's data the same way, so its target hears `entered` a turn or two after the drag comes in. As the system's drag does, it moves to the drop's point first and drops only where the target's last answer there was an operation; elsewhere the target is exited. |

# Version 11: web views

LAD draws an attached SVG file off screen with WebKit, as a page shows an image, and counts on it that the file reaches nothing and runs nothing. Windows' engine is Microsoft Edge WebView2, whose package the bridge already fetches for WinUI's metadata. The additions are the header's section "Web views"; what was measured is notes 172 to 176 and 178.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| W1 off screen | `wsu_web_view_create`, `wsu_web_view_set_size`, `wsu_web_view_capture` | `WebEngine`, `PlatformWebEngine.makePage`, `PlatformWebPage` | A view is a WebView2 in a message-only window: never on screen, never active. Its size is in pixels with a scale; a capture is a PNG of what it shows after the calls before it. |
| W2 a thread each | every function | | Any thread, at once, in the order called; callbacks on the view's own thread, which runs WebView2's message loop. Nothing here needs `wsu_application_run`, so a view works under the headless platform, where an app's tests run. |
| W3 its own browser | `wsu_release`, `closed`, `wsu_web_view_browser_process` | `PlatformWebPage.close` | An environment of its own: a data folder `WSUWebView-<process>-<its start>-<n>` in the temporary folder, InPrivate. The browser's processes are in a job that ends them when the program ends, however it ends; those the browser started before it was in the job are ended one by one. Releasing the view ends them at once, each at a high priority and its threads at an ordinary one for the disk and, once ended, the highest for the processor, so that a busy machine does not keep it (note 178), waits until they are gone, removes the folder, then calls `closed`. `will_terminate` does the same for every view left, and so does the bridge as it is unloaded with a program that ends without it, each waiting five seconds at most. A folder left then, or by a program that was ended from outside, is removed by the next program's first view. |
| W4 decisions | `navigation_starting`, `wsu_web_view_decide`, `navigation_finished` | `PlatformWebPageDelegate` | Asked for the page's navigations and frames', and again for each redirect. The view's thread waits for the answer, since WebView2's event has no deferral. Every request for a document waits for its navigation's answer and is sent only if that was yes (note 173). A refused navigation is not reported as failed. |
| W5 nothing ahead | | | Network prediction is off in the view's profile, so no connection is made before the answer (note 174); the browser asks nothing on its own account (note 176), and no reputation service about what the page loads. |
| W6 the app's schemes | `WSUWebViewOptions.schemes`, `resource_requested`, `wsu_web_view_respond` | `WebPageOptions.schemes`, `webPage(_:didRequest:respond:)` | Registered with a host and as secure, for any origin to ask. An answer is a whole response, now or later; status 0 fails the request. |
| W7 page scripts | `page_scripts_enabled`, `wsu_web_view_call_devtools` | `allowsPageScripts`, `callAsyncFunction` | Off stops what the page brings; the DevTools protocol still runs functions, with which the Swift side makes worlds of scripts and carries values. How they are stopped is version 12's. |
| W8 nothing on the desktop | | | New windows, script dialogs, downloads, permission requests, sign-in and certificate prompts and other programs' URL schemes are refused. |
| W9 no runtime | `ready` | `WebNavigationFailure.Reason.engineUnavailable` | Where the WebView2 Runtime is not installed `ready` says so, and the Swift side fails every load with that message. |

- **The loader.** `WebView2LoaderStatic.lib` is linked into the bridge: no loader DLL goes beside it. A packaged app carries its licence text.
- **Headless.** The headless platform has no engine and needs none: the engine is not a part of a platform (`WebEngine` in WSUPlatform), and the bridge's serves whichever platform is in force.
- **Not offered.** A view shown in a window; data kept between launches; an answer to a request in parts as it comes; word of a request the page itself gave up; pages from the network with their scripts stopped (version 12).
- **Known differences from WebKit.** An SVG `<image>` whose file could not be loaded is drawn as the engine's broken-image mark, where WebKit draws nothing. In an SVG shown as an image, which loads no file it links to, every linked image is such a mark; no script reaches inside that image and no setting of the engine removes the mark. And an `<img>` of an SVG that states a size under a pixel has a natural size with a side of zero (0.5 by 0.25 is 1 by 0), one that states more than 33,554,428 pixels has that for both sides, its proportions lost: `drawImage` draws nothing of either onto a canvas.
- **Tests.** WebKitTests, in Swift, against the built bridge: they drive the header's functions through the seam and WSUWebKit, under the headless platform.

# Version 12: page scripts in web views

LAD draws on a canvas in a page whose scripts it does not allow, and its picture came out empty: version 11 stopped a page's scripts with WebView2's own switch, which also stops every timer and shows a canvas's fallback content (note 175). No function changes; what `page_scripts_enabled` false does, and one more error.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| S1 by policy | `WSUWebViewOptions.page_scripts_enabled` | `WebPageOptions.allowsPageScripts` | Scripting stays on. The view adds `Content-Security-Policy: script-src 'none'` to every document it answers for of its own schemes: the page's script elements, event handler attributes and `javascript:` URLs do not run, and protocol functions, timers and canvases do. Revises W7. |
| S2 only its own documents | `WSUWebErrorScriptsNotStopped` | `WebNavigationFailure.Reason.scriptsNotStopped` | The view cannot add the policy to a document it does not answer for, so with page scripts off it loads none: a navigation of the page to another scheme ends with this error once the delegate has allowed it, and a frame's is not started. What a document of the view's makes itself has its policy: `about:blank`, and in a frame `data:` and `blob:`. |

# Version 13: a window asks for the user's attention

AppKit's `NSApp.requestUserAttention(_:)` and `cancelUserAttentionRequest(_:)`, which LAD calls when an agent waits for the user's permission while the user works in another app. A Mac bounces the app's Dock icon; Windows has a taskbar button for each window, and flashes it. What Windows was measured to do is in note 177.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| A1 informational | `wsu_window_request_attention` with `WSUAttentionInformational` | `PlatformWindow.requestAttention(.informational)` | `FlashWindowEx` with `FLASHW_ALL`, three times: the taskbar button and the title bar flash, and the button stays lit until the window is the foreground window. A Mac's icon bounces for a second and its request stands until the app is active. |
| A2 critical | `WSUAttentionCritical` | `.critical` | `FLASHW_ALL` with `FLASHW_TIMERNOFG`: they flash until the window is the foreground window. |
| A3 none | `WSUAttentionNone` | `nil` | `FLASHW_STOP`: the flashing stops and the button is put out. |
| A4 in front | | | A window that is the foreground window shows nothing when asked, and Windows ends what a window shows when it comes to the foreground. Nothing is activated, and no focus moves. |

- **AppKit.** A request made while the app is active is not made, and its number is zero. Otherwise each request has a number of its own; the most urgent one that stands is what one window shows, the main window if the app has one, else the key window, else the frontmost one that is visible or minimized, and that window shows it until no request stands. The app's becoming active ends every request, as on a Mac, whichever of its windows came forward.
- **One window, not all.** The taskbar groups an app's windows under one button by default, which flashes when any of them does; with the buttons apart, the window the user last worked in is the one to go back to.
- **Headless.** A window records what it is asked and what it shows (`attention`, `attentionRequests`), and shows nothing once it is active.
- **Tests.** `attention` in the bridge's tests flashes a window of its own that is not in front and counts what the shell reports of that window alone (`HSHELL_FLASH`, through a hidden shell hook window of the test's); AppKitTests check the requests on the headless platform.

# Version 14: a text run's background; an image's contents on any thread

SwiftUI's `Text` of an attributed string with a `backgroundColor`, which LAD marks found titles with; and an image's size, pixels and encoded forms, which an app reads on its workers while its main thread may be waiting for those workers. What a text block's own highlighter was measured to do is in note 179.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| T1 a background | `WSUTextRun.background`, an alpha of 0 for none | `TextRun.backgroundColor`, nil for none | On each line the run is on, a rectangle as wide as the run is there and as high as the line, the tallest of the line's fonts, without the line spacing; under the text of every run. No measurement changes. |
| T2 how wide | | | The run's characters with their tracking; not the white space a line ends in, which takes no room in the text's width either. Rectangles of one colour that touch are one, so that no seam shows between two runs. |
| T3 cut text | | | The ellipsis of a line that is cut has the background of the text it stands for: of the first character cut, with head truncation the last. Its font and colour stay those of the text beside it. Clipped text's backgrounds end at the frame, as the text does. |
| T4 where | `wsu_text_set`, `wsu_canvas_draw_text`, `wsu_element_render_image` | `PlatformTextElement.setText`, `DrawCommand.text` | A canvas fills the rectangles before it draws the text. A text element has them as rectangles under its text block, placed by the DirectWrite layout a canvas draws the same text with (`place_backgrounds`): the block's highlighter fills more than T1 and T2 say. |
| I1 an image's contents | `wsu_image_size`, `wsu_image_read_pixels`, `wsu_image_encode`, unchanged | `PlatformImage.size`, `pixels`, `encoded(as:quality:)`, now `nonisolated`; the protocol is `Sendable` | Read on any thread, and the reading never waits for the main thread. |

- **The ellipsis' background** (T3) was at first that of the text beside it. LAD's tests, which pass on a Mac, require that a title cut just before or just after a marked match shows the match's colour behind the match alone. That inside a marked run the ellipsis is marked too follows from the rule; nothing has been compared with a Mac there.
- **Nonisolated, not a copy.** The bridge keeps an image's pixels unchanged from the moment it is made, and its three reading functions were any thread's already: they touch no object of WinUI's, and the encoder joins the process's multithreaded apartment. So the Swift object asks the bridge on whichever thread wants to know. A copy of the pixels handed over when an image is made would double every image's memory for readers that mostly never come. Whether an image is a template changes, and stays the main actor's, as making an image does.
- **Headless.** A `HeadlessImage`'s contents are constants. A run's background is kept with the run, and drawn with the headless text by Core Graphics, by the same rules (`CGTextRun.backgroundColor`); `cg-text` in the platform's scenarios compares the two, pixel by pixel.
- **Tests.** `canvas-text` in the bridge's tests: with backgrounds, the text element's ink, the canvas's and the synchronous render's agree, and a background by itself, the text in its colour, is where T1 to T3 say, in the element and on the canvas. The platform's scenarios: `text`, a background is behind its run and changes no measurement; `images`, a worker reads an image's size, pixels and encoding while the main thread waits for it.

# Version 15: what a review of the web views found

Revisions of versions 11 and 12, each with a test that failed before it. What was measured is note 180.

| Item | Header | Swift | Rule in brief |
| --- | --- | --- | --- |
| R1 blank pages | `page_scripts_enabled` | `allowsPageScripts` | A blank page that nobody made has no policy against scripts: the one the engine starts a view with, and one loaded by an about: address. With page scripts off the view starts with a blank page of its own whose markup carries the policy, before `ready`, and shows it for an about: address it is given. Revises S1. |
| R2 every frame | | | The filters that hold requests back name the kinds of source (`AddWebResourceRequestedFilterWithRequestSourceKinds`), which takes in frames the engine draws in another process. A runtime without the call fails to start. Revises W4. |
| R3 asking the page first | `navigation_starting`, `wsu_web_view_decide` | `webPage(_:decidePolicyFor:decide:)` | The shim is asked about a load of its own before the engine knows of it: no thread waits, and whoever decides can ask the page shown first. For a navigation the engine tells of (the page's own, a frame's, a redirect) the view's thread waits as before, since only the event can stop it; the engine answers nothing about the page meanwhile in any case. So what asks the page then (`wsu_web_view_call_devtools`, `wsu_web_view_capture`) waits a quarter of a second for the answer and is failed after that, where it waited for good. Revises W2 and W4. |
| R4 within the document | `WSUWebNavigation.same_document` | `WebNavigation.isSameDocument` | A load of the page shown at another of its parts: the engine tells of no navigation, so the view asks by itself, and no end is reported. WKWebView keeps its document's tasks and tells its delegate of no finish, as WebKit does. |
| R5 stopped at once | `wsu_web_view_stop` | `stopLoading` | A load stopped before the engine began it, or while its answer is awaited, ends as cancelled. |
| R6 printing | | | Refused with the rest of W8: the browser starts with printing off in its preferences, and a page's `print` is a function that does nothing. Checked by what a page finds at `print`; the engine's printing is never called in a test. |
| R7 let go while starting | `wsu_release` | `PlatformWebPage.close` | The view's thread sees the start through, for thirty seconds at most, until the browser can be named, and ends it as W3 says. |
| R8 a call after the process | | `callAsyncFunction`, `snapshot` | After the page's process has ended the engine answers nothing until a navigation ends: the Swift side fails such calls at once. |
| R9 tasks | | `WKURLSchemeHandler.webView(_:stop:)` | Tasks still awaited are stopped when the web view is let go and when the page's process ends. |
| R10 the ellipsis' place | | | T3's ellipsis is where the layout has the first character cut: at the left of text that runs from right to left. |

- **Old data.** The first view's sweep of what ended programs left runs outside the view's lock, which the shim's calls take.

## Not in this revision

- **Full screen.** Windows has no full-screen space; an app's full screen is a borderless window over its monitor, which the shim can make from what exists, and LAD does not use it. *Superseded by the second amendment above (3.19), which adds full screen through WinUI's full-screen presenter.*
- **A screens-changed callback.** The shim can read `wsu_screen_info` again when a window's scale or position changes; nothing needs monitors' arrival on its own yet.
- **Hiding the cursor.** `NSCursor.hide()` needs a process-wide count kept in step with WinUI's own cursor handling; no caller needs it yet. *Superseded by version 6 above, which adds it.*
- **The double-click interval.** The bridge counts clicks itself (note 15); `NSEvent.doubleClickInterval` can read the system setting without the seam.
- **Clipboard items as a list.** The flat list of types covers every pasteboard use found; several items need formats of their own in Windows' clipboard, a design of its own.
- **Cap insets and tiling for images.** The shim can draw a nine-part image with a canvas today; a native form waits for a measured cost.
- **Split buttons.** WinUI's SplitButton reports its two parts apart, which the seam would have to carry; a SwiftUI `Menu` with a primary action works as a button with a menu meanwhile.
- **A file dialog's callbacks while open.** The system dialog's events can feed them, but they run inside its modal loop and need a design for re-entrancy.
- **A drag's moves reported to its source.** Windows reports them to the source only through `IDropSource::GiveFeedback`; no caller needs them yet.
- **The application's exit status.** `will_terminate` can call `ExitProcess` with a status today (3.15).
- Also waiting, from the reports: z-order between windows, a will-resize callback, screen names and refresh rates, key-repeat settings, a corner radius on a background, draw commands that replace the clip or transform or composite, a menu's highlight callback, and a count of live bridge objects (a `wsu_testing_*` export the bridge may add under ruling 59).
