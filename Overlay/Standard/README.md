# Standard overlay

Swift files here are compiled into every target app module by `objc-lower`.
They pin names that would otherwise be ambiguous between a shim module and the
Windows C runtime or Foundation. See DESIGN.md section 5.2.

| File | Pins |
| --- | --- |
| `DarwinPins.swift` | Every name that both `WSUDarwin` and the C runtime declare: `close`, `read`, `write`, `open`, `stat`, `errno`, the `E...` numbers, `O_RDONLY` and so on. |
| `FoundationPins.swift` | `FileHandle.fileDescriptor`, `FileHandle(fileDescriptor:closeOnDealloc:)`, `FileHandle(fileDescriptor:)`, `close()` and `closeFile()`, which tie Foundation's file handles to the Darwin shim's descriptors; the `FileManager` members that take or report `.posixPermissions` (`createDirectory`, `createFile`, `setAttributes`, `attributesOfItem`), so that a mode is a real access control list (both in `Docs/darwin-descriptors.md`); and both forms of `NotificationCenter.removeObserver`. Also the directory lookups (`temporaryDirectory`, `NSTemporaryDirectory()`, `urls(for:in:)`, `url(for:in:appropriateFor:create:)`, `homeDirectoryForCurrentUser`, `homeDirectory(forUser:)`, `NSHomeDirectory()`), which return each directory in the file system's own spelling (long names, real case, upper-case drive letter; links not followed), as a Mac's do: `Sources/FoundationCompat/DirectoryLookups.swift`. |

## How a pin works

A declaration in the app's own module wins over an imported one **with the
same signature**. That has three consequences for anyone adding a pin:

- A function the C runtime declares with other parameter types needs a pin of
  that signature too, or a call with literal arguments stays ambiguous. Those
  pins are marked `@_disfavoredOverload` so that Darwin's form is preferred.
  `open`, `read` and `write` have them.
- A pin must not call the member it pins, because inside the app module that
  call finds the pin again. It forwards to a qualified name (`Darwin.close`) or
  to a `_wsu` function in FoundationCompat.
- A module can hold a type and a function of one name only if they come from
  C. `stat` is therefore the structure, and the function `stat(_:_:)` is not
  available to apps; `lstat` and `fstat` are.

Files here use Apple's module names (`import Darwin`), as app code does.

## Checking the pins

`Overlay/StandardTests` is a test target built the way an app module is: with
the module aliases, with these files inside it, and with source written as Mac
code writes it. Run it with `swift test --filter StandardOverlayTests`. Apps do
not get that folder.

To find new clashes after adding to `WSUDarwin`, compile a file that imports
`Foundation` and `WSUDarwin` and names each new declaration unqualified; every
"ambiguous use" is a pin to add.
