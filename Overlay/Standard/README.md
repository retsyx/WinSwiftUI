# Standard overlay

Swift files here are compiled into every target app module by `objc-lower`.
They pin names that would otherwise be ambiguous between a shim module and the
Windows C runtime or Foundation. See DESIGN.md section 5.2.

| File | Pins |
| --- | --- |
| `DarwinPins.swift` | Every name that both `WSUDarwin` and the C runtime declare: `close`, `read`, `write`, `open`, `stat`, `rename`, `unlink`, `rmdir`, `errno`, the `E...` numbers, `O_RDONLY` and so on; and `getcwd`, whose path is in a Mac app's form (below). |
| `GeometryPins.swift` | `CGRect.contains(_:)` for a rectangle, which compares edges as Core Graphics does; Windows Foundation asks whether the union is the first rectangle, which rounding makes false for one well inside, far from the origin. |
| `JSONPins.swift` | `JSONSerialization.data(withJSONObject:options:)`, which writes every floating-point number as Apple's does (`%.17g`: `0.1` is `0.10000000000000001`), forwarding to `JSONSerialization._wsuData` in `Sources/FoundationCompat/JSONNumbers.swift`. And `jsonObject(with:options:)`, which reads a number below a double's range as negative infinity, refuses one above it with its place, and says where a mistake is by line and column, as Apple's does, forwarding to `_wsuJSONObject` in `JSONReading.swift`. An app adapter that changes what its app writes or reads pins `_wsuData` or `_wsuJSONObject` in its module, not these members (LAD's `AgentMessages.swift`). `Docs/mac-file-semantics.md`, "Numbers in JSON". |
| `FoundationPins.swift` | Foundation's members, in groups: below. |

## What `FoundationPins.swift` pins

- **File handles and descriptors** (`Docs/darwin-descriptors.md`): `FileHandle.fileDescriptor`, `FileHandle(fileDescriptor:closeOnDealloc:)`, `FileHandle(fileDescriptor:)`, `close()`, `closeFile()`; and `FileManager`'s `createDirectory`, `createFile`, `setAttributes` and `attributesOfItem`, whose `.posixPermissions` is a real access control list.
- **Directory lookups**, each directory in the file system's own spelling, as a Mac's are (`DirectoryLookups.swift`): `temporaryDirectory`, `NSTemporaryDirectory()`, `urls(for:in:)`, `url(for:in:appropriateFor:create:)`, `homeDirectoryForCurrentUser`, `homeDirectory(forUser:)`, `NSHomeDirectory()`, `NSHomeDirectoryForUser(_:)`, `NSSearchPathForDirectoriesInDomains`. The home lookups and `ProcessInfo.environment`'s `HOME` answer with `CFFIXED_USER_HOME` when it is set.
- **Paths given in a Mac app's form** (`PathForm.swift`): `URL.path`, `URL.relativePath`, `URL.standardizedFileURL`, `URL.resolvingSymlinksInPath()`, the lookups above, `FileManager`'s `currentDirectoryPath`, `changeCurrentDirectoryPath` and `destinationOfSymbolicLink(atPath:)`, `Bundle`'s paths, `ProcessInfo.arguments`, and `NSString`'s `standardizingPath`, `resolvingSymlinksInPath` and `expandingTildeInPath`.
- **Paths taken**, in a Mac's `/tmp` (`TemporaryFolder.swift`), of a Mac's application (`Docs/applications.md`) and past 260 characters (`LongPaths.swift`): `Data(contentsOf:options:)`, `Data.write(to:options:)`, `String(contentsOf:encoding:)`, `String(contentsOfFile:encoding:)`, `String`'s `write(to:atomically:encoding:)` and `write(toFile:atomically:encoding:)`, `FileManager`'s `contents(atPath:)`, `contentsOfDirectory`, `enumerator`, `removeItem`, `copyItem` and `moveItem`, `FileHandle`'s six initialisers by path and URL, `URL.resourceValues(forKeys:)`, `checkResourceIsReachable()`, `Bundle(path:)` and `Bundle(url:)`.
- **Files as a Mac treats them** (`Docs/mac-file-semantics.md`): the six `FileHandle` initialisers share deletion (`FileHandleOpening.swift`); `moveItem` and `removeItem` are tried again while Windows refuses them for a moment (`MomentaryRefusals.swift`); `FileManager.replaceItemAt(_:withItemAt:backupItemName:options:)` traps in Windows Foundation (`ItemReplacement.swift`). What a file is (`FileFacts.swift`, `Quarantine.swift`): `URL.resourceValues(forKeys:)` and `URLResourceValues`' `isExecutable`, `isApplication`, `quarantineProperties`, `volume`, `volumeName`, `volumeLocalizedName`, `volumeUUIDString`, `volumeIsLocal`, `isUbiquitousItem` and `allValues`; `URL.setResourceValues(_:)`; `FileManager.displayName(atPath:)`.
- **Names Windows refuses** (`Docs/path-form.md`, "Names Windows refuses"; `NamePaths.swift`). Every member under "Paths taken" writes such a name as Windows takes it and lists it back as the app's, through the forwarders it already had. Pinned for it besides: the members that make a file URL from a path or lengthen one, which keep a `\` in a name where Windows Foundation's make it a separator (`URL(fileURLWithPath:)` and its three forms, `URL(filePath:)`, `appendingPathComponent`, `appending(path:)`, `appending(component:)` and the mutating form of each), and `NSString`'s `lastPathComponent` and `deletingLastPathComponent` for the same reason; `URLResourceValues`' `name`, `localizedName` and `parentDirectory`, which answer with the app's names; `subpathsOfDirectory`, `subpaths`, `createSymbolicLink` and `linkItem`, which take and give them. An app adapter that pins `appendingPathComponent(_:)` pins `_wsuAppendingPathComponent(_:)` in its place.
- **Run loops** (`RunLoopModes.swift`), with AppKit's `.eventTracking` and `.modalPanel` run as the default mode: `run(mode:before:)`, `acceptInput(forMode:before:)`, `limitDate(forMode:)`, `add(_:forMode:)` for a timer, `perform(inModes:block:)`, `currentMode`.
- **Defaults** (`UserDefaultsPersistence.swift`): `UserDefaults.standard`, `init?(suiteName:)`, which give a store that is saved moments after it changes, and the three persistent-domain members. The setters are not pinned: "A pin and a subclass" below.
- **Blocks imported from Objective-C on a Mac** (`SendableBlocks.swift`), `@preconcurrency` as there: `NotificationCenter.addObserver(forName:object:queue:using:)`, `Thread(block:)`. And both forms of `NotificationCenter.removeObserver`.
- **Values Windows Foundation gives differently**: `XMLParser.parse()` ends at the first fatal error (`XMLParsing.swift`); `NumberFormatter.number(from:)` gives nil for a string it does not read to its end (`NumberParsing.swift`); `CharacterSet.controlCharacters` is the categories Cc and Cf (`CharacterCategories.swift`); `CharacterSet`'s operations between two sets keep every plane (`CharacterSetAlgebra.swift`, which says what is left); `NSTextCheckingResult`'s types and `adjustingRanges(offset:)` (`DataDetector.swift`).

`run(mode:before:)` and `parse()` are `@discardableResult`, as a Mac imports them from Objective-C.

## Paths in a Mac app's form

On a Mac every absolute path starts with `/`, and Mac code relies on it (`path.hasPrefix("/")`). Inside an app module every absolute path the shim gives out is therefore written `/C:/Users/me/...`: the drive letter kept, forward slashes, which is a file URL's own path. A UNC path is `//server/share/...`. Windows Foundation takes that form wherever it takes a path, and so does everything in `Sources/` (through `_wsuWin32Path`), so app code can hand it back anywhere. Code in `Sources/` is not an app module and sees Windows Foundation's form. The design, what was measured and what is not covered are in `Docs/path-form.md`.

Not pinned, because Windows Foundation gives the Mac form already or keeps the form it is given: `URL.path(percentEncoded:)`, `pathComponents`, and `NSString`'s `appendingPathComponent`, `deletingLastPathComponent` and the like.

## A Mac's /tmp

On a Mac `/tmp` is a symbolic link to `/private/tmp`, and Mac code writes there by literal path. A path in `/tmp`, `/private/tmp`, `/var/tmp` or `/private/var/tmp` names the same path in the user's temporary folder, and keeps its spelling as on a Mac (`URL(fileURLWithPath: "/tmp/x").path` is `/tmp/x`) until it reaches the file system: every pin above that takes a path, the `/tmp` pins, the Darwin calls and `Process`. Windows Foundation alone reads `/tmp/x` as `\tmp\x` at the root of the drive. A pin takes Foundation's member's place only if its type is the same, so three initialisers are pinned with Windows Foundation's `__shared` parameter. See `Docs/path-form.md`, "A Mac's /tmp".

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
  C. `stat` is a structure in `WSUDarwin`. The pins make both of its uses in an
  expression functions, `stat()` and `stat(path, &information)`. As a type the
  name is ambiguous with the C runtime's; write `Darwin.stat`.

Files here use Apple's module names (`import Darwin`), as app code does.

## A pin and a subclass

A pin is a member of an extension, so in an app's own subclass of the pinned class:

- an `override` of a pinned method does not compile ("declared in extension … and cannot be overridden"), since the pin has taken the place of Foundation's open method;
- an initializer cannot call a pinned initializer for its superclass's, since an extension's is a convenience initializer ("must call a designated initializer of the superclass").

So what an app may override is not pinned. It is done by a class of the shim's that the pins which make an object give, and `objc-lower` makes an app's subclass a subclass of that class (`ObjCNaming.shimSuperclasses`). `UserDefaults` is done this way: `_WSUUserDefaults` saves a store after `set(_:forKey:)` and `removeObject(forKey:)`, which every other setter of Foundation's calls, and declares `init?(suiteName:)` as a designated initializer.

The other open classes with pinned members are not done this way: `FileManager`, `FileHandle`, `Bundle`, `NotificationCenter`, `RunLoop`, `XMLParser`, `NumberFormatter`, `NSString`, `NSCharacterSet`, `ProcessInfo`, `JSONSerialization` and `NSTextCheckingResult`, and of `UserDefaults` its `standard` and persistent-domain members. A subclass in an app that overrides a member pinned on one of them, or whose initializer calls a pinned initializer of `FileHandle` or `Bundle` for its superclass's, does not compile until its class is. (`Thread(block:)` is a convenience initializer on a Mac too.)

## Checking the pins

`Overlay/StandardTests` is a test target built the way an app module is: with
the module aliases, with these files inside it, and with source written as Mac
code writes it. Run it with `swift test --filter StandardOverlayTests`. Apps do
not get that folder.

To find new clashes after adding to `WSUDarwin`, compile a file that imports
`Foundation` and `WSUDarwin` and names each new declaration unqualified; every
"ambiguous use" is a pin to add.
