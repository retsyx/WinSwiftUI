# The automation channel

A tool drives an app's own windows from inside the app's process: presses, drags, wheels, pinches, keys and typing reach custom-drawn views and gestures as the user's would, without the real pointer or keyboard. `Scripts/snapshot-app.ps1` is its client. The code is in `Sources/WSUBridgePlatform/Automation`.

## Opening and protection

The channel is off unless the environment variable `WSU_AUTOMATION` names a pipe: a plain name, letters, digits, `-` and `_`. Then `BridgePlatform.run`, before the loop starts, takes the variable out of the process's environment (so no child inherits it) and opens `\\.\pipe\<name>`. Without the variable nothing is made and nothing changes.

- The pipe's access list is protected and has one entry: full access for the user the app runs as (`D:P(A;;GA;;;<user SID>)`). A process in an AppContainer, such as the launcher's sandboxed children, or at low integrity, is not let in by it.
- Remote clients are refused (`PIPE_REJECT_REMOTE_CLIENTS`).
- It is made as the name's first instance (`FILE_FLAG_FIRST_PIPE_INSTANCE`) with one instance: when the name is taken, the app says so on standard error and runs on without the channel; one client is served at a time.
- A client checks that the pipe's server (`GetNamedPipeServerProcessId`) is the process it started.

## Protocol

One JSON object per line; each is answered with one line, `{"ok":true,...}` or `{"ok":false,"error":"..."}`, carrying the request's `"id"` back. Points are in a window's content coordinates, in points. `window` is an identifier from `windows`; without it, the active window, or the first visible one. `button` is `primary` (default), `secondary` or `middle`; `modifiers` lists `shift`, `control`, `alt`, `windows`.

| Command | Fields | Does |
| --- | --- | --- |
| `windows` | | Each open window: `window`, `title`, `frame`, `content`, `insets`, `scale`, `contentOrigin` (content's top left on screen, in pixels), `visible`, `active`, `minimized`, `focused`. |
| `pointer` | `phase` (`down`, `move`, `up`, `leave`), `x`, `y`, `button`, `modifiers` | One pointer event. Replies with the element under the point. |
| `click` | `x`, `y`, `button`, `modifiers`, `count` (1) | Presses and releases `count` times at once: 2 is a double click. |
| `drag` | `from`, `to` (`[x, y]`), `steps` (10), `interval` (16 ms), `button`, `modifiers` | A press, the moves, the release, with the app's loop running between them. |
| `drop` | `x`, `y`, `text`, `files` (paths), `from` (`[x, y]`, the point itself), `steps` (4) | Another app's drag of the text and files comes in at `from`, moves to the point and is dropped there. Replies with what the drag's target there would do; the drop completes a turn or two later, once its data is read. |
| `scroll` | `x`, `y`, `dx`, `dy`, `precise` (false), `modifiers` | A wheel's turn, in points (a notch is 48 with Windows' 3 lines; positive away from the user), or a touchpad's precise scroll. |
| `magnify` | `x`, `y`, `scale`, `steps` (1), `modifiers` | A pinch to `scale` in equal steps, then its end. |
| `key` | `key`, `phase` (`press`, `down`, `up`), `modifiers` | A key: a name (`return`, `escape`, `tab`, `space`, `backspace`, `delete`, arrows, `home`, `end`, `pageup`, `pagedown`, `f1`–`f24`, modifier keys), a letter or digit, another character (the key that types it on the layout, with the Shift it needs), or a virtual-key code. |
| `type` | `text` | Types into the focused element. |
| `at` | `x`, `y` | The element a press there reaches (`PlatformWindow.element(at:)`): `kind`, `control`, `label`, `identifier`, `role`, `title`, `value`, a text field's `text`, `frame` in content coordinates. |
| `idle` | `timeout` (10000 ms), `quiet` (100 ms) | Waits until the loop has drained after the request and stayed quiet; `idle` false when the timeout came first. |
| `wait` | `ms` | Waits. |

Commands run on the main actor, between the app's events; waiting happens on the pipe's thread.

## What reaches what

- **Pointer, wheel, pinch** enter the bridge's own handling where WinUI's events do (`wsu_testing_pointer`, `wsu_testing_wheel`, `wsu_testing_scroll`, `wsu_testing_magnify`): its hit test, hover, capture, click counting and cancelling, as for the user. Custom-drawn views, gestures and scroll elements get them.
- **Drops** enter the bridge's drag-and-drop handling where WinUI's drag events do (`wsu_testing_drag`), as a drag from another app offering copy, link and move: text as text, files as Explorer's drag of them reads (file URLs).
- **Stock controls** take a press only from real input, which the channel does not make. So the channel operates the control under a primary press itself, through the bridge's handling of the control (`wsu_testing_control`): a slider takes the value under the pointer while it is held, and a button, switch, check box, radio button or toggle button is pressed by a click released on it. A press on a field focuses it. Pickers, segmented controls, steppers, colour wells, menus and an alert's buttons are not operated by a press; UI Automation does that from outside (`snapshot-app.ps1`'s `invoke`, `select`, `expand`, `set`).
- **Modifiers** are held for the bridge's own reading (`wsu_testing_modifiers`): the events it makes, `wsu_current_modifiers`, the characters of a key. WinUI's own controls read the keyboard themselves and do not see them (a field's Control+A).
- **Keys** are sent to the window's own input site (`wsu_testing_key`), and WinUI routes them as a keyboard's: the key preview, the menu bar's shortcuts, the focused element and its ancestors, a field's own editing. With Alt they come as system keys. Dead keys and input-method composition are not played.
- **Typing** presses, for each character, the key that types it on the keyboard layout; a character no key types is given as an input method gives it (`wsu_testing_type`), which a text control takes and no `key_down` sees.
- **Activation.** The channel's commands do not activate a window. The app may: focusing an element in a window that is not active (`wsu_element_focus`, as `makeFirstResponder` does, which AppKit views do in `mouseDown`) gives WinUI the focus, which activates the window and, when Windows lets the process, takes the foreground.
- **Idle** is the bridge's `will_wait` coming after the request and not again for `quiet`: an app that animates or polls never goes idle, and `idle` reports false at the timeout.
