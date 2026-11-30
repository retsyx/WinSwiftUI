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
