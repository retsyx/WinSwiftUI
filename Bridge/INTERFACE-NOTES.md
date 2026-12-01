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

## Notes from version 1

Work package 3.9 brought the bridge to version 1 of the header. These are the questions it raised, numbered on from the first set. Each says what the bridge does now and, where it matters, proposes a change.

### Input

56. **Hit testing runs over the bridge's own model.** WinUI's hit test (`FindElementsInHostCoordinates`) fails for a window that has never been shown, and its answer waits on WinUI's layout. The bridge applies the headless platform's algorithm to its own frames, transforms and clips instead, so the stated rules hold by construction. WinUI's hit test now only decides where WinUI shows cursors and tooltips, and what UI Automation finds at a point.
57. **Clips are part of hit testing.** As in the headless platform, a point outside an element's clip skips the element and its subtree. The header's hit-testing paragraph does not mention clips. *Proposal:* add "and points outside an element's clip".
58. **Cursors and tooltips show without callbacks.** An element with a cursor or a tooltip, but no input callbacks, is transparent to routing as the rules say, but WinUI is still told to hit it so that it shows its cursor and tooltip over its frame, as AppKit's cursor rects do. *Proposal:* state that cursors and tooltips do not depend on input callbacks.
59. **Testing pointer input without moving the pointer.** The bridge exports `wsu_testing_pointer`, which is not in the header. It enters the bridge's pointer handling where WinUI's events do, with the bridge's hit test, so routing, hover, capture and cancelling are tested without real input. Only WinUI's own delivery to the root is left to `ManualInput.exe`. *Proposal:* allow test-only exports named `wsu_testing_*`; the export check counts the header's functions only.
60. **A drag starting is the one cancel cause this slice cannot raise.** The internal `input_drag_started(source)` cancels the press and tells the source too, as `HeadlessWindow.pointerTakenByDrag` does, ready for the drag-and-drop slice.
61. **WinUI's own focus changes are ignored.** The interface's focus changes only through `wsu_element_focus`, through the user's click or Tab, or when the focused element can no longer hold focus. WinUI also moves focus by itself (for example when a window is activated); the bridge ignores that, as "nothing else is focused" requires.
62. **With nothing focused, the root holds WinUI's focus,** so that keys still arrive. To WinUI's own Tab navigation the root is then one more tab stop; when the user tabs onto it, the interface has nothing focused. An unhandled Tab moves WinUI's focus to the next focusable element, which becomes the interface's focus. The headless platform does the same in tree order; WinUI's order is its own. *Proposal:* state that an unhandled Tab moves focus, without promising an order.
63. **Where later slices hook into key order.** The menu bar's shortcuts must run after the key preview and before the focused control, so they belong in the root's tunnelling `PreviewKeyDown` (`on_preview_key` in Input.cpp). A WinUI control handles its own keys before the root's `KeyDown` sees them, which gives "the focused control's own handling, then `key_down`" without further work.
64. **Controls mark pointer events handled.** A WinUI button handles and captures its own presses, so the root never sees them and the bridge's press state does not either. The controls slice must watch handled events too (`AddHandler(..., handledEventsToo: true)`), or route a control's presses through the bridge, so that `pointer_canceled` and hover stay right.
65. **`WSUMagnifyEvent.modifiers`** is read when the event is delivered, not taken from the gesture.

### Application

66. **`will_wait` follows the shim's activity, not WinUI's.** It is armed by messages for the bridge's windows (input, sizing, activation), by work posted with `wsu_post` and by drained events, and runs once nothing more urgent is pending. Work WinUI does by itself (animations, its own layout and rendering) does not call it. An idle loop stays idle (the tests count one call in 600 ms). *Proposal:* state that it follows "work that reached the app".
67. **A further launch with nothing to open tells the first instance nothing.** The single instance is a named mutex in the user's session, with `WM_COPYDATA` to the first instance's hidden notification window. A launch with files or URLs hands them over and exits; a bare relaunch just exits. macOS asks `applicationShouldHandleReopen` instead, and apps show a window. *Proposal:* add a `reopen` callback.

### Windows

68. **A hidden window's invisible border is inferred.** Windows reports the border only for a shown window. Until a window of the same style and DPI has been shown, the bridge infers it from the style; the tests show the result is exact at 150% for titled windows. After that, the reported value is remembered.

### Text

69. **The last baseline assumes uniform lines.** `wsu_text_baselines` puts the last baseline as far below the first as the text's height less one line. That is exact for text in one font, and approximate when the last line holds only smaller runs. Being exact would need DirectWrite's line metrics from a second layout that must agree with XAML's.
70. **With line spacing, every line has the same height**: the text's tallest line plus the spacing. XAML's block line height gives no per-line heights, so a line of small text below a line of large text is as tall as the large one.

### Paint and images

71. **An angular gradient outside its angles.** Between `end_angle` and a full turn the end colours hold, meeting halfway round. *Proposal:* state it.
72. **A cursor image wins while it is set.** `wsu_element_set_cursor` stores its cursor, which shows again once the image cursor is set to NULL; this matches the header.
73. **Making a shown image a template** redraws the elements showing it on the UI thread soon after the call, so a little later when the call comes from another thread.
74. **Toggling through UI Automation** calls `accessibility_activated`; the shim reports the new state with `wsu_element_set_accessibility`.

### Clipboard

75. **Type mapping.** `public.utf8-plain-text` is Unicode text. `public.file-url` is a file drop list and takes only file URLs; anything else is refused. `public.png` is the "PNG" format plus a 32-bit bitmap for apps that read only bitmaps. Read back from a bitmap with no PNG beside it, the alpha channel is ignored. "HTML Format" and "Rich Text Format" read as `public.html` and `public.rtf`. Other types are "WSUBridge:<type>" formats holding the exact bytes. Other apps' registered formats are listed under their own names (for example "Shell IDList Array" when Explorer copies files).
76. **Keeping things out of clipboard history.** The nspasteboard.org types `org.nspasteboard.TransientType` and `org.nspasteboard.ConcealedType` add Windows' markers that keep content out of clipboard history and the cloud clipboard. The markers themselves are not listed as types. *Proposal:* state it, since password-style fields need it.
77. **`wsu_clipboard_set` with no items empties the clipboard.**

### Threads

78. **The Debug thread check now covers the system services and `wsu_watch_event`**, which are not marked "any thread". `wsu_retain` and `wsu_release` check only windows and elements, since paths, fonts and images may be released anywhere.

## Notes from 3.14A

### Controls and input

79. **A control's own handling comes before the element's input callbacks.** WinUI's control takes the presses that operate it (the primary button) before they bubble to the window's root, so the control element's `pointer_down`, `pointer_up` and `pointer_moved` do not hear them; the headless platform offers them to those callbacks first. The bridge watches handled events too (note 64): such a press makes the control the press's handler and capturer, keeps hover frozen while it lasts, ends at the release, and is cancelled like any other (the control lets go of its capture, and a slider's drag ends with `editing_changed(false)`). Presses with other buttons, and presses on a progress indicator, go through the bridge's routing as before. *Proposal:* state that a control's own pointer handling comes first.
80. **Which WinUI control each kind is.** Button: Button. Toggle: ToggleSwitch, with the title as its content in place of "On" and "Off". Check box: CheckBox. Slider: Slider. Picker: ComboBox. Segmented: SelectorBar (WinUI has no segmented control; SelectorBar is its stock control for choosing one of a few views). Progress: ProgressBar, or ProgressRing when circular. Colour well: a DropDownButton showing the colour, with a ColorPicker in its flyout (macOS opens the shared colour panel instead). Stepper: two RepeatButtons, up above down, one tab stop that takes the Up and Down keys. Text field and editor: TextBox. Secure field: PasswordBox.
81. **A click does not focus a control other than a field**, as on macOS: the controls do not take focus on interaction. They are tab stops and take focus from `wsu_element_focus`; a focused control handles its own keys (Space flips a toggle, the arrows move a slider) before `key_down`. Every control but a progress indicator is focusable from creation, as in the headless platform.
82. **Control size** sets the font size from the headless platform's table (regular is WinUI's 14) and, for buttons and colour wells, a smaller or larger padding. WinUI has no size variants of its own.
83. **Prominence.** Prominent is WinUI's AccentButtonStyle. Borderless and destructive use WinUI's lightweight styling: borderless removes the background and border until hovered; destructive draws the title in the system's critical colour. Neither is a style WinUI ships. Only buttons show prominence; other controls keep it.
84. **`wsu_control_measure` is the template's measure**, with two exceptions where the template reports its minimum: a slider, a field, a secure field and a progress bar take a finite proposed width, and an editor a finite proposed height too, as their templates stretch to fill them. A control does not report more than it is offered, as XAML clamps a measure to the space available.
85. **A user's slider value is snapped as the headless platform snaps it** (to the range, then to the nearest step from the minimum). With no step, WinUI's slider still steps by a ten-thousandth of the range; the arrow keys move it by a hundredth.
86. **Testing.** `wsu_testing_control(element, action, value)` operates a control as a user would, through its UI Automation patterns where WinUI has them (Invoke, Toggle, RangeValue) and otherwise by changing what a user changes (a picker's selected index, a colour picker's colour, a slider drag's press and release). `wsu_testing_wheel(window, point, dx, dy)` enters the wheel route where WinUI's wheel event does.

### Fields

87. **Line breaks.** A TextBox keeps a line break as "\r"; the bridge reads it as "\n" and turns "\r\n" into "\n" when text is set, so a break is one UTF-16 unit both ways and offsets agree. Text set with "\r\n" reads back with "\n".
88. **A selection boundary inside a surrogate pair moves to the pair's start**, as TextBox will not split a character; the headless platform keeps the number as given.
89. **The order of a user's edit** (`editing_changed(true)`, `text_changed`, `selection_changed`) is the bridge's: TextBox raises its text and selection events in an order of its own, so each of them compares the field with what the shim last knows and reports the difference in the header's order.
90. **Keys a field types are the field's.** A printable key typed into an editable field does not reach `key_down`, as in the headless platform; WinUI would otherwise pass it on, since TextBox takes text from character messages, not from the key event.
91. **A secure field is a PasswordBox, which has less to offer.** It has no selection: `wsu_field_set_selection` is kept and reported back clamped, and after an edit the insertion point is taken to be the end of what changed. It has no read-only mode: when not editable, a change is undone at once. It has no alignment of its own: the bridge aligns its text host. It has no undo, so `wsu_field_insert` replaces the text. It never copies its text, as macOS does not.
92. **`wsu_field_insert` sets TextBox's selected text,** which TextBox records in its undo history. Undo is checked by hand (Ctrl+Z after an insertion), since the tests post keys without modifiers.
93. **`wsu_field_content_height`** measures the text in the field's font, wrapped at the width, as a text block measures it: one line for empty text, and one more for a trailing line break, as the editor shows. It does not include the field's padding or border.
94. **Plain fields and text colours use lightweight styling** (TextBox's own resources for its background, border and text in each state). Set after the control has loaded, they are read again through a change of the control's theme and back; applying the template again would not reach the style's setters, and loses the colour of text set afterwards.
95. **`wsu_field_scroll_selection_to_visible`** scrolls an editor's own scroll viewer to the end of the selection. A single-line field and a secure field keep their insertion point in view themselves.

### Scroll elements

96. **`offset_changed` after `wsu_scroll_set_offset` comes after the call returns, once,** with the offset as it is then; several calls in a row report only where they ended, and nothing when that is where the shim was last told the offset was. The headless platform calls it inside the call; the brief's rule ("never inside the call that caused it") decides. *Proposal:* state it in the header.
97. **The offset is the bridge's at once.** `wsu_scroll_offset` returns an offset set without animation as soon as the call returns, and hit testing and `wsu_element_convert_to_window` use it before WinUI has laid anything out. An animated offset follows WinUI's animation, reported step by step as it moves, without `interaction_changed`; a scroll element not yet in a shown window jumps.
98. **The mouse wheel goes through the bridge's route**: the elements under the pointer first, then the nearest scroll element their callbacks leave it to, which scrolls itself (without WinUI's smooth animation) and reports `interaction_changed(true)`, `offset_changed`, `interaction_changed(false)`, as in the headless platform. At its limit it lets the event go on to its ancestors. Touch and touchpad panning and the scroll bars are WinUI's own; they report `interaction_changed(true)` when they start, the offset as it moves, and `interaction_changed(false)` when they end.
99. **The scrollable extent is the child's frame size**, and the child sits at its frame's origin inside it. A scroll element with no child has no extent. Setting the axes limits the offset to them at once, as in the headless platform.

## Notes from 3.14C

Work package 3.14C implemented the canvas and the swap-chain element. Numbered on from the notes from 3.14A.

### Canvas

100. **Opacity is set, not multiplied.** `wsu_canvas_set_opacity` sets the drawing state's alpha, as `CGContextSetAlpha` does; `wsu_canvas_restore` puts back the saved one. Each drawing takes it by itself, so two overlapping half-transparent fills are darker where they overlap: it is not a transparency layer. *Proposal:* say "sets the alpha of later drawing, as `CGContextSetAlpha`; saved and restored with the state".
101. **Where a canvas's paints are.** A shape's paint is in unit coordinates of its frame. In a canvas, a paint is in unit coordinates of the canvas size given to `wsu_canvas_begin`, in the coordinates current when the fill or stroke is issued, so a transform moves a gradient with the path it paints. Radii are points in those coordinates. The shim converts SwiftUI's and Core Graphics's absolute gradient points by dividing by the canvas size. *Proposal:* state it at `WSUPaint`.
102. **A canvas is drawn at its own size.** The list is drawn from the element's top-left corner at the size given to `wsu_canvas_begin`, neither stretched to the frame nor cut at it; nothing outside the canvas size is drawn. A snapshot is the canvas size times the scale, rounded up to whole pixels.
103. **Recording.** The list shown stays until the new list ends: between `wsu_canvas_begin` and `wsu_canvas_end` the element shows, renders and snapshots the previous list. Drawing outside begin and end fails with a message, as does a restore with nothing saved; saves left open at the end are closed. `wsu_canvas_snapshot` of a canvas never drawn, or drawn with no area, returns NULL with a message, where the headless platform returns an empty placeholder: the bridge has no image of no pixels.
104. **Text in a canvas** is laid out by the text element's own decision for a frame the size of `bounds` (shrinking, line limits, a height that limits lines, head and middle truncation, line spacing, all measured with XAML as `wsu_text_measure` measures), then drawn with DirectWrite from the same fonts, its first baseline where the text element puts its first baseline and its lines XAML's line height apart (XAML's lines are closer than DirectWrite's default for the same font). The tests compare the ink of the two for fourteen kinds of text and find the same bounding box. One known difference: when lines of one text are in fonts of different sizes, XAML makes each line as tall as its own fonts, and the canvas makes every line as tall as the tallest (the same limit as note 70). The colour of text with no runs is the theme's when the text is recorded, as a text element's is when it is set.
105. **A tint and whether an image is a template are read when the image is recorded.** Making the image a template later does not change a list already recorded; the next list the shim records picks it up.
106. **A canvas's shadow** (`wsu_element_set_shadow`) is the coverage of what it draws, and follows each new list. The header lists the coverage of the other kinds only. *Proposal:* add "a canvas's drawing".

### Shapes, found while making the canvas agree with them

107. **XAML maps both of a shape's brushes from the bounds of what the shape draws,** its geometry widened by the stroke when there is one, not from the geometry alone. Gradients on a stroked shape were therefore off by half the line width (more past long miters). The shape element now maps them from the widened bounds, and the tests compare shapes and canvases with the same paints, including gradient strokes and gradient fills under wide strokes.
108. **XAML interpolates gradients with straight alpha,** so a stop with alpha 0 still tints its neighbours, as in Core Graphics. The canvas does the same. The bridge's own angular gradients (`angular_gradient_pixels`) interpolate premultiplied, so a transparent stop behaves differently in an angular gradient than in a linear or radial one. *Proposal:* make angular gradients straight too; shapes and canvases share the code, so they stay in agreement.
109. **Miter joins.** XAML cuts a miter off at the limit, where Core Graphics turns it into a bevel; the canvas follows XAML. The limit is passed through unchanged. Whether XAML's limit is, like Core Graphics's, a ratio to the line width or, like WPF's, to half of it, is not settled; if the latter, both shapes and canvases cut miters sooner than macOS would.

### Swap chain

110. **The bridge stretches the swap chain itself.** WinUI 3's composition interop has no surface for a swap chain (`ICompositorInterop` there offers only `CreateGraphicsDevice`), so the element shows it in a `SwapChainPanel`. A panel shows one buffer pixel per point, times the matrix the owner may set with `IDXGISwapChain2::SetMatrixTransform`; the bridge scales the panel by the frame over that size. It reads the buffer size and matrix when the swap chain is set, when the frame changes, and four times a second while a swap chain is shown, because nothing tells it when the owner resizes the buffers. A resize can therefore show stretched wrongly for up to a quarter of a second. The Metal shim's layer (`Sources/Metal/Direct3D/DrawableStore.swift`) sizes its buffers to its bounds times its scale and sets the inverse of the scale as the matrix, as `Docs/renderer-architecture.md` says; the bridge takes the matrix into account, so its stretch is then 1 and pixels map one to one. A layer that set no matrix would be stretched to the frame just the same.
111. **Releasing.** `wsu_swap_chain_set(NULL)`, a replacement, and the element's destruction let go of the element's references at once; the panel's own reference goes when WinUI next renders. The tests count the swap chain's references back to the owner's.
112. **What the bridge cannot check.** Any COM object is queried for `IDXGISwapChain1` and refused with a message if it is not one, and a swap chain not made for composition is refused by the panel; a pointer that is not a COM object at all cannot be detected.
113. **A test-only export, `wsu_testing_swap_chain_fit`,** reads back how the panel is sized and scaled, since swap-chain content does not appear in `wsu_element_render`.

### Devices

114. **Canvases draw on a device of the bridge's own.** The header says the bridge makes no device for the swap chain, and it does not. A canvas needs one for Direct2D: the bridge makes a Direct3D 11 device on first use (hardware, or WARP when there is none) and makes it again if it is lost, drawing every canvas again; the same happens when XAML reports that surface contents were lost.

## Notes from 3.14B

Work package 3.14B implemented menus, popovers, sheets, alerts, file dialogs, the colour panel, drag and drop and file icons. These are its questions and the places where the bridge differs from the headless platform.

### Menus

115. **Menus are WinUI's.** A pop-up or context menu is a MenuFlyout made for each showing; a window's menu bar is a MenuBar. Items are MenuFlyoutItem, ToggleMenuFlyoutItem (an item that is a toggle or has a state), MenuFlyoutSubItem and MenuFlyoutSeparator. A shortcut is only shown (`KeyboardAcceleratorTextOverride`, written as Windows writes them: "Ctrl+Shift+S"); the bridge matches it itself in the root's key preview, after the window's key preview and before the focused control (note 63). WinUI's own keyboard accelerators are not used, since WinUI runs them in an order of its own.
116. **`will_open` for a submenu or a menu bar menu.** WinUI raises no event when a submenu or a menu of the menu bar opens. Each such menu's first XAML item is a collapsed separator whose Loaded and Unloaded say when its menu opens and closes; `will_open` therefore runs while WinUI loads the menu, before it is drawn, and changes made in it show. A pop-up's `will_open` runs inside `wsu_menu_popup`, as the header says. A shortcut opens the menus on the way to its item without showing them (`will_open`, then `closed`), as the headless platform does.
117. **Mixed state** has no WinUI form: ToggleMenuFlyoutItem is on or off, and a mixed item shows as off. Choosing a toggle flips the bridge's record of it (mixed becomes on), as in the headless platform. Template images are drawn in the theme's text colour.
118. **The menu bar sits in the window, above the content area.** It is WinUI's own height (MenuBarHeight, 40 points). Setting it grows the window by that much and taking it away shrinks it, so the content area keeps its size; a maximized window cannot grow, so its content shrinks and `resized` is called. The content size, `wsu_window_title_bar_height` (which includes the bar), the minimum content size, the drag region and the root's render all leave the bar out. *Proposal:* say in the header that the content area is below the menu bar.
119. **Modal loops.** `wsu_menu_popup_modal` and `wsu_alert_run_modal` run a message loop of the bridge's own, with WinUI's `ContentPreTranslateMessage`, until the menu or alert closes. WinUI's `DispatcherQueue.RunEventLoop` cannot be nested so: after one exit request it returns at once every time it is entered. Loops nest; one that ends while another runs inside it returns once that one has.
120. **The keyboard's context-menu key and Shift+F10 show nothing.** The header's rule is about the secondary button only, as is the headless platform's. *Proposal:* show the focused element's context menu (or its nearest ancestor's) at its top-left corner for those keys.
121. **A button's menu** drops down from the button's bottom-left corner, through the pop-up path, when the user presses the button (a click, Space, or Invoke from assistive technology); the button's `activated` is not called then. It is a hook in 3.14A's button (Controls.cpp). Any other kind of element refuses a menu.

### Popovers and sheets

122. **Popovers and sheets are drawn inside the window**, as layers above the root (children of the root's XAML host, above every element by their z-index), with WinUI's resources: a flyout's surface for a popover, a dialog's surface over the smoke layer for a sheet. WinUI's Flyout and ContentDialog would put them in WinUI's popup layer, where the bridge would neither see their input as the root's nor know where they are before WinUI lays them out; as layers, hit testing, keys, focus and coordinates follow the headless platform's layers exactly and at once.
123. **Where a popover goes.** As in the headless platform, against the preferred edge of the anchor rectangle, centred along it; then moved inside the content area if it would leave it, as WinUI keeps a flyout inside its window. It does not flip to another edge, and it cannot extend outside the window as an NSPopover can. The content's own frame origin is not added (the layer's origin places it), where the headless platform adds it.
124. **`dismissed`** is called during the event when the user dismisses a popover (a press outside every popover, an unhandled Escape), and on a later turn when a call does (`wsu_popover_dismiss`, hiding, minimizing or closing the window), by the brief's rule that a callback never runs inside the call that caused it. The headless platform calls it at once in both cases. A popover is not dismissed when its window is deactivated, as in the headless platform; WinUI's flyouts and macOS's transient popovers are. *Proposal:* decide whether deactivation dismisses.
125. **A sheet** sits at the top of the content area, centred across it, with no top border, over a smoke layer that takes every press elsewhere in the window. Keys go to it unless focus is in it or in a popover. Tab cycles inside it once WinUI's focus is in it, but showing it does not move WinUI's focus into it.

### Alerts

126. **An alert is a ContentDialog.** WinUI shows one ContentDialog at a time, so alerts wait their turn, and an alert shown while the last one is still closing is tried again for up to two seconds. Buttons follow Windows' order: the first two buttons without the cancel role are the dialog's primary and secondary buttons, the first with the cancel role is its close button (Escape chooses it), and any more go in a row under the message. The first button with the default role is the accent-coloured default. Without a cancel button, Escape does nothing. The destructive role is not drawn differently. Warnings and critical alerts carry the system's caution and error glyphs beside the title.
127. **The accessory** sits under the message, above the suppression check box, at the size given. It belongs to the alert's window while shown (`wsu_element_window` returns it, and its elements can take focus), but the dialog is in WinUI's popup layer, outside the root's events: WinUI controls in it work, while the bridge's own pointer and key callbacks inside it are not called. *Proposal:* say that an accessory is for controls.
128. **An app-wide alert** shows over the active window, or the first visible one; with no visible window, it gets a window of its own, which it closes when answered.

### File dialogs and the colour panel

129. **File dialogs are the system's** (IFileOpenDialog, IFileSaveDialog). The paths reported are file system paths. With both `can_choose_files` and `can_choose_directories` the dialog chooses files: it chooses one or the other. `can_create_directories` has no switch and is ignored. `message` is a line of text in the dialog's own area for added controls; `file_name` is used by open dialogs too. Other types allowed add "All files (*.*)"; for saving, the first type's first extension is added to a name typed without one.
130. **The colour panel** is WinUI's ColorPicker in a tool window of its own, titled "Colors", shown without taking activation and placed at the top right of the work area. Closing it hides it. It is not owned by the app's window, since Windows destroys an owned window with its owner.

### Drag and drop

131. **Drops come through WinUI's drag events on each window's root**, which accepts drops everywhere; the bridge finds the target with its own hit testing, as for the pointer, among elements with drop callbacks (DragDrop.cpp keeps a copy of Input.cpp's hit test with drop callbacks as the test). Before a drop the target hears `updated` at the drop's position, as the headless platform's `drop(at:)` does.
132. **Another app's data can be read only once it is dropped.** WinUI's DataPackageView reads asynchronously, so the bridge reads everything when the drag is dropped and then calls `dropped`; in `entered` and `updated`, `wsu_drag_read` of another app's data fails with "can be read only once it is dropped". The app's own drags can be read at any time. Types follow the clipboard's mapping (note 75): text, files (newline-separated file URLs), images as PNG, HTML, RTF, URLs, and the app's own types as "WSUBridge:<type>" formats. When another app's drag leaves the windows without a drop, the drag is over as far as the app knows: its targets hear `ended`.
133. **A drag the app starts** is the system's (OLE) drag of a shell data object holding the items in the clipboard's formats, with the preview as its drag image at the system's scale. It starts on the next turn, after the pointer callback that asked for it returns, and only while a pointer button is held: without one, the system would drop at once wherever the pointer is, so `wsu_drag_begin` refuses.
134. **Testing.** `wsu_testing_menu(menu, action, tag)` chooses, opens and dismisses menus through WinUI's automation peers; `wsu_testing_color_panel(color)` picks a colour; `wsu_testing_drag(window, action, point, items, count, allowed)` moves another app's drag (offered through a WinRT DataPackage) or one the app started, without the system's drag loop, which follows the real pointer. Alerts and file dialogs are answered through UI Automation from a thread of the test's own, touching only elements inside them.

### File icons

135. **`wsu_image_create_file_icon`** is the shell's icon (never a thumbnail of the content) at the point size times the system's scale. A `file:` URL is accepted as well as a path.

## Notes from 3.14D

136. **`wsu_control_measure` measures a twin.** WinUI gives a control its style and template only in a live tree, and a control in none measures as its bare content (a button as its title, a slider and a picker as nothing). Each control measured gets a twin: a second XAML control of the same kind, kept in the measuring host, a canvas in a window that is never shown, and brought up to the control's look (title, image, size, prominence, items, range and value, progress style, a field's font, colour, plainness, placeholder and text) before it is measured, applying only what changed. The answer is the same whether or not the control is, or has been, in a window, and whether or not any window exists; measuring never moves the control, touches its state or calls its callbacks. The host lays out without rounding, as the elements' hosts do, so the sizes are those a loaded control has in a window. They are the primary screen's: a window on a screen at another scale lays out its controls at that scale. *Proposal:* state that the size is the control's own, independent of where it is.
137. **The app starts once the measuring host is live.** WinUI makes a window's content live on its own next turn, not when the content is set, and the shim measures from `launched` on, before it has any window. The bridge therefore makes the host first and calls `launched` when the host has loaded (at most two seconds later, should it never report so); posts made before then, and the event watches, wait as they did before launch.
138. **What one measurement costs.** A control whose look and proposal have not changed is answered from its last measurement (about 0.02 µs). After a change, the twin is brought up to date, given one pass of layout (a selector bar realizes its items in it) and measured: 0.1 to 0.5 ms in the tests, depending on the machine's load. The twin doubles the memory of a measured control while the control lives.
139. **A text box holding text, measured with no width proposed, may come out up to a point wider** than the same text box after WinUI has drawn it once: the text box settles its text's layout only after the first frame. A finite proposed width, the usual case for fields, is unaffected.
140. **A picker is as wide as its widest item needs.** WinUI's combo box measures the item it shows; the bridge measures the twin with each item shown and takes the widest.

## Notes from 3.16B

Work package 3.16B brought controls, fields, menus, alerts, accessibility and rendering to version 2 of the header. Numbered on from the notes from 3.14D (3.16A, in parallel, may have numbered from the same place).

141. **The miter limit is not doubled.** The header (at `WSUStrokeStyle.miter_limit`) and ruling 109 say Direct2D and XAML measure the limit against half the line width, so that the bridge passes them twice the Core Graphics limit. Measured, they do not need it: a join whose Core Graphics ratio (miter length over line width, 1 / sin of the half-angle) is 4, stroked 8 points wide, is drawn whole with a limit of 4.4 and cut off with 3.6 (at 14.5 points above the apex, of 16) and with 2.0 (at 8 points) when the limit is passed unchanged; passed doubled, all three draw the whole miter. Direct2D's and XAML's "miter length" runs from the path's vertex to the tip, which over half the width is the same number as Core Graphics's ratio. The bridge passes the limit unchanged, to canvases, shapes and the synchronous render alike (`drawing-2` checks the three limits and that shapes and canvases agree). *Proposal:* correct the header's parenthesis: "Direct2D and XAML take the same ratio; past it a join is cut off, as XAML cuts it."
