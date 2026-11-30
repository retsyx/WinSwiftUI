# WSUBridge.h: notes from the first implementation

Work package 3.3 implemented the header's first slice without changing it. These are the places where the header turned out to be wrong, unclear or insufficient. Each item says what the bridge does now and proposes a change to the header.

## Verification

1. **`wsu_element_render` calls `receive` later, not before it returns.** WinUI's `RenderTargetBitmap` is asynchronous and needs the UI loop to run a frame, so the bridge cannot render synchronously without a nested message loop. `receive` runs on the UI thread after `wsu_element_render` has returned; only argument errors call it at once, with NULL. *Proposal:* say so: "`receive` is called once, on the UI thread, usually after this function returns; `context` must stay valid until then."
2. **Scale and extent of the result are unspecified.** The bridge renders at the element's window scale (`XamlRoot.RasterizationScale`; the system DPI for an element in no window) and returns exactly the element's frame, `(0, 0, width, height)` in its own coordinates, without its own transform. Content outside the frame is cut off. *Proposal:* state this, and either add a `double scale` parameter or pass the scale used to `receive`, so callers do not infer it from the width.
3. **Elements in no window.** `RenderTargetBitmap` refuses elements outside a live tree. The bridge lends a detached element (its topmost ancestor) to a hidden window for the capture and takes it back afterwards. Worth stating, since it makes `wsu_element_render` usable for off-screen snapshots.
4. **What a render cannot show.** Window opacity, and shadows built on XAML alpha masks (the bridge uses one only for text shadows), do not appear in `RenderTargetBitmap` output. Swap-chain content is already noted in the header.

## Elements

5. **The window's root element ignores `wsu_element_set_frame`** (it always fills the content area); the call fails with a message. *Proposal:* say so next to `wsu_window_root`.
6. **`wsu_element_set_enabled` on elements that are not controls.** The header describes controls ("dimmed and take no input"). For a container, text, shape or image the bridge stops delivering input callbacks to the element and its descendants and removes it from the tab order, without dimming. *Proposal:* say that disabling applies to the subtree's input and that dimming is the shim's job for non-controls.
7. **Cursors with no Windows equivalent.** Windows has no open or closed hand cursor; `WSUCursorOpenHand` and `WSUCursorClosedHand` show the four-way move cursor. *Proposal:* add `wsu_element_set_cursor_image(element, WSUImage, hot_spot)` for app-supplied cursors.
8. **`wsu_element_convert_to_window` is computed from frames and transforms**, so it is correct immediately after a change, before WinUI lays out. Worth stating as a guarantee.
9. **Pixel snapping.** Frames are applied exactly (WinUI's layout rounding is off for every element), so a frame at a fractional pixel draws blurred edges. Snapping is the shim's decision, using `wsu_window_scale`. *Proposal:* say so in the header's opening comment.

## Accessibility

10. **Roles without a direct UI Automation counterpart.** `Header` is reported as text with heading level 1; `Toggle` as a button (no Toggle pattern yet, since there is no toggle state in `WSUAccessibility`). *Proposal:* add a toggle state (`off`, `on`, `mixed`) and a range (`minimum`, `maximum`) for sliders, so the Toggle and RangeValue patterns can be exposed.
11. **`value` is exposed through a read-only Value pattern.** If assistive technology should be able to set values, the header needs a callback for it.
12. **`hidden` hides the element and its subtree** (its automation peer reports no children), as the header says. Elements with role `None` and no label stay out of the control view; their children are promoted to the parent.

## Input events

13. **Modifier keys alone are not key presses.** As AppKit sends `flagsChanged`, the bridge reports Shift, Control, Alt, the Windows keys and Caps Lock only through `modifiers_changed`, never through `key_down`/`key_up`. *Proposal:* say so in `WSUInputCallbacks`.
14. **Focus changes arrive asynchronously.** `wsu_element_focus` returns `true` before `focus_changed(true)` is called; WinUI raises focus events on a later turn of the loop. *Proposal:* say so.
15. **Click counting.** WinUI does not count clicks; the bridge counts presses of the same button within the system double-click time and distance.
16. **Scroll deltas in points.** For wheel notches the bridge uses the system's lines per notch (default 3) at 16 points per line. Positive `delta_x` is a wheel tilted left (content moves right, towards its start), mirroring the header's rule for `delta_y`. *Proposal:* state the notch-to-points rule, or report notches and let the shim choose.
17. **Magnify.** `magnified` is driven by touch pinch (XAML manipulation). A precision touchpad pinch reaches Windows apps that do not use DirectManipulation as Control+wheel, so it currently arrives as `scrolled` with `WSUModifierControl`. *Proposal:* decide whether the bridge should turn Control+wheel from a touchpad into `magnified`.
18. **`wsu_element_capture_pointer` needs a press.** WinUI captures a specific pointer; the bridge uses the one from the latest press, so the call fails when no button is down. *Proposal:* say "call from `pointer_down` or while a button is held".
19. **Timestamps** are seconds from `QueryPerformanceCounter`, the same clock for pointer, key and scroll events.

## Fonts and text

20. **Measurement precision.** `wsu_text_measure` rounds up to 1/256 point, which a float holds exactly, so the size survives storage in the shim and still fits the text. A text element lays out with 1/64 point of slack beyond its frame. A text element given the measured size shows exactly what was measured (checked by the tests). *Proposal:* state "use the returned size unmodified as the frame".
21. **A finite proposed height truncates.** When the text needs more lines than fit the proposed height, the bridge shows the lines that fit, the last ending in an ellipsis, as AppKit does with a fixed frame. The header does not say what a finite height means.
22. **Head and middle truncation** are implemented for single lines (a line limit of 1, or a height that fits one line). For several lines the bridge truncates the tail. *Proposal:* say so, or allow head and middle only with `line_limit == 1`.
23. **`line_spacing`** is added to every line, including the last (XAML's `LineHeight`), not only between lines as in AppKit. Measurement and drawing agree, but a paragraph is `line_spacing` taller than on macOS. *Proposal:* accept, or define it as XAML does.
24. **`minimum_scale_factor`** shrinks in steps of 1% down to the factor.
25. **Defaults.** Text with no runs, and runs with a NULL font, use the system font at 13 points (AppKit's default); text with no runs is black, or white in the dark theme. *Proposal:* state these defaults.
26. **Fonts.** The system UI font is Segoe UI Variable (Text below 20 points, Display from 20). Monospaced is Cascadia Mono, then Consolas; serif is Cambria. Windows has no rounded system face, so `WSUFontDesignRounded` gives the system font. An unknown `family` makes `wsu_font_create` return NULL with a message, as `NSFont(name:size:)` does; SwiftUI's `Font.custom` falls back instead, so the shim must retry with NULL. `monospaced_digits` uses tabular figures.
27. **`wsu_text_measure` needs WinUI running** (it measures with a XAML TextBlock), so it fails before `launched`.

## Paths and shapes

28. **Arc direction is ambiguous in y-down coordinates.** The bridge measures angles from +x towards +y and, like SwiftUI's `Path` (whose y axis also points down), treats `clockwise` as decreasing angle, which appears counter-clockwise on screen. *Proposal:* state this convention explicitly.
29. **"Unit coordinates of the shape's bounds"** is read as the element's frame, `(0, 0, width, height)`, not the path's bounding box, matching SwiftUI's shape fills. (XAML maps brushes from the geometry's bounds; the bridge corrects for it.) *Proposal:* say "of the element's frame".
30. **Radial gradients.** The bridge uses `end` as the centre of the outer circle and `start` as the focal point (`GradientOrigin`); `start_radius` moves the stops outwards. SwiftUI's single centre is `start == end`. *Proposal:* document.
31. **Angular gradients have no angles.** `WSUPaint` has no start or end angle. The bridge centres the gradient on `start`, points angle 0 from `start` towards `end` (along +x when they are equal), and spreads the stops over one clockwise turn. It is drawn into a bitmap, since XAML has no conic brush. *Proposal:* add `double start_angle, end_angle` (radians) to `WSUPaint`.
32. **Materials** fall back to a translucent solid in the theme's background colour, more opaque for thicker materials, as the brief allows.
33. **Dashes** are converted to XAML's multiples of the line width; a dash pattern with a zero line width is ignored.
34. **Shadows.** A shadow is drawn behind the element in its parent's coordinate space, outside the element's clip. For shapes, images and containers the bridge draws it itself (the exact coverage, blurred with a Gaussian of standard deviation `radius / 2`, and tinted); a container's shadow takes the shape of its clip, or its frame. For text it uses XAML's alpha mask with a composition drop shadow, which `wsu_element_render` cannot show. A container's shadow does not follow its children's content. *Proposal:* define `radius` (blur radius versus standard deviation) and whether a container's shadow follows its children.

## Images

35. **Template images.** "A tint ... recolours template images and symbols", but a pixel or decoded image cannot be marked as a template. The bridge applies a non-transparent tint to any image, as a template: the image's coverage filled with the tint. *Proposal:* add `bool is_template` to `wsu_image_set`, or `wsu_image_set_template(WSUImage, bool)`.
36. **Decoded images have scale 1.** `wsu_image_create_encoded` has no scale and ignores the file's DPI. *Proposal:* add a `scale` parameter.
37. **Symbols.** `weight` is ignored: Segoe Fluent Icons has one weight. Names come from a table of about a hundred common Segoe Fluent Icons names; any glyph can be named as `"U+E8A5"`. Symbols are drawn at twice the point size. *Proposal:* document that names outside the table need the `U+` form.
38. **Interpolation.** XAML's `Image` has no interpolation setting. `WSUImageInterpolationNone` is honoured by resampling to the element's pixel size with nearest neighbour; `Default` and `High` both use WinUI's own filtering.
39. **Paths, fonts and images do not need the UI thread** for creation, metrics, size, pixel reading and encoding; they touch no WinUI object until shown. *Proposal:* mark those functions "any thread", which lets the shim decode images off the main actor.

## Windows

40. **Frames include the invisible resize border.** `wsu_window_frame` and `wsu_window_set_frame` use the `AppWindow` rectangle, which on Windows 10 and 11 includes an invisible resize border of about 7 pixels on the left, right and bottom. macOS frames are the visible window. *Proposal:* decide whether the frame should be the visible bounds (`DWMWA_EXTENDED_FRAME_BOUNDS`).
41. **Screen coordinates in points are ambiguous with per-monitor DPI.** The virtual desktop is in pixels and each monitor has its own scale. The bridge divides each monitor's rectangle, and the pointer position, by that monitor's scale, so monitors with different scales no longer tile exactly. *Proposal:* define the mapping, or give screen geometry in pixels with each screen's scale.
42. **Window lifetime.** An open window holds a reference to itself until it closes, so releasing the handle does not close it. After closing, calls on the handle fail with "the window is closed" until it is released. *Proposal:* say so.
43. **Closing the last window ends the app** unless `keeps_running_without_windows`; it consults `should_terminate`, as AppKit's `applicationShouldTerminateAfterLastWindowClosed` does. A refusal leaves the app running with no windows.
44. **Unsaved changes** are shown, by Windows convention, as an asterisk before the title.
45. **Styles.** `Titled` off means no title bar; `Borderless` removes the frame entirely; `Utility` is a tool window (small caption, no taskbar or Alt+Tab entry) and stays above its owner only once `wsu_window_set_owner` gives it one; `Closable` off greys out Close, which also disables the caption button and Alt+F4. *Proposal:* say that `Utility` needs an owner to float.
46. **Window opacity** uses a layered window. It is applied (the tests read it back from Win32) but cannot be seen in a render.
47. **`occlusion_changed`** is WinUI's `Window.VisibilityChanged`, which reports minimising and hiding but not being covered by other windows.
48. **`wsu_window_set_menu_bar`** accepts only NULL until menus exist.

## Application and run loop

49. **Files and URLs opened after launch are not delivered yet.** At launch the bridge passes command-line arguments that are existing files (as `file:` URLs) or contain `://` to `open_urls`, after `launched`. A second launch of the app is a second process; forwarding its request to the first needs single-instance registration (`AppInstance`), which needs an app key. *Proposal:* add `const char *single_instance_key` to `WSUApplicationOptions`.
50. **Order at launch.** `launched` runs first, then `open_urls`, then functions posted with `wsu_post` before the loop started. `wsu_watch_event` may be called before `wsu_application_run`; the watch starts at launch.
51. **`appearance_changed`** is called once for a burst of changes to the theme, accent colour, high contrast or animation setting.
52. **Theme.** `WSUApplicationOptions.theme` is applied at startup; `wsu_application_set_theme` later changes each window's content and title bar, since WinUI fixes the application theme at launch.

## Basic types

53. **`wsu_last_error_message` is not cleared by success.** It describes the most recent failure on the thread, however long ago; a caller must check the return value first. *Proposal:* say so. (Clearing it on every successful call would cost a thread-local write per call.)
54. **The returned pointer is invalidated by the next failing call**, not merely the next call. A C caller that formats the message in the same expression as another bridge call can read freed memory; the tests hit this. The header's wording ("valid until the next bridge call") is the safe rule; worth keeping.
55. **Text run lengths.** If the runs' lengths do not add up to the text's length, the bridge stretches the last run over the rest and sets an error message. A run boundary inside a UTF-8 sequence produces U+FFFD.
