# Standard overlay

Swift files here are compiled into every target app module by `objc-lower`.
They pin names that would otherwise be ambiguous between a shim module and the
Windows C runtime or Foundation. See DESIGN.md section 5.2.

| File | Pins |
| --- | --- |
| `DarwinPins.swift` | Every name that both `WSUDarwin` and the C runtime declare: `close`, `read`, `write`, `open`, `stat`, `rename`, `unlink`, `rmdir`, `errno`, the `E...` numbers, `O_RDONLY` and so on; and `getcwd`, whose path is in a Mac app's form (below). |
| `GeometryPins.swift` | `CGRect.contains(_:)` for a rectangle, which compares edges as Core Graphics does; Windows Foundation asks whether the union is the first rectangle, which rounding makes false for one well inside, far from the origin. |
| `JSONPins.swift` | `JSONSerialization.data(withJSONObject:options:)`, which writes every floating-point number as Apple's does (`%.17g`: `0.1` is `0.10000000000000001`), forwarding to `JSONSerialization._wsuData` in `Sources/FoundationCompat/JSONNumbers.swift`. And `jsonObject(with:options:)`, which reads a number below a double's range as negative infinity, refuses one above it with its place, and says where a mistake is by line and column, as Apple's does, forwarding to `_wsuJSONObject` in `JSONReading.swift`. An app adapter that changes what its app writes or reads pins `_wsuData` or `_wsuJSONObject` in its module, not these members (LAD's `AgentMessages.swift`). `Docs/mac-file-semantics.md`, "Numbers in JSON". |
| `FoundationPins.swift` | `FileHandle.fileDescriptor`, `FileHandle(fileDescriptor:closeOnDealloc:)`, `FileHandle(fileDescriptor:)`, `close()` and `closeFile()`, which tie Foundation's file handles to the Darwin shim's descriptors; the `FileManager` members that take or report `.posixPermissions` (`createDirectory`, `createFile`, `setAttributes`, `attributesOfItem`), so that a mode is a real access control list (both in `Docs/darwin-descriptors.md`); and both forms of `NotificationCenter.removeObserver`. Also the directory lookups (`temporaryDirectory`, `NSTemporaryDirectory()`, `urls(for:in:)`, `url(for:in:appropriateFor:create:)`, `homeDirectoryForCurrentUser`, `homeDirectory(forUser:)`, `NSHomeDirectory()`, `NSHomeDirectoryForUser(_:)`, `NSSearchPathForDirectoriesInDomains`), which return each directory in the file system's own spelling (long names, real case, upper-case drive letter; links not followed), as a Mac's do: `Sources/FoundationCompat/DirectoryLookups.swift`. And the members that give a path, which give it in a Mac app's form: `URL.path`, `URL.relativePath`, `URL.standardizedFileURL`, `URL.resolvingSymlinksInPath()`, the lookups above, `FileManager.currentDirectoryPath` (and `changeCurrentDirectoryPath`), `destinationOfSymbolicLink(atPath:)`, `Bundle`'s paths, `ProcessInfo.arguments`, and `NSString`'s `standardizingPath`, `resolvingSymlinksInPath` and `expandingTildeInPath`: `Sources/FoundationCompat/PathForm.swift`. And the members Mac code most often hands a path in a Mac's `/tmp` to, which reach the user's temporary folder: `Data(contentsOf:options:)`, `Data.write(to:options:)`, `String(contentsOf:encoding:)`, `String(contentsOfFile:encoding:)`, `String`'s `write(to:atomically:encoding:)` and `write(toFile:atomically:encoding:)`, `FileManager`'s `contents(atPath:)`, `contentsOfDirectory` and `enumerator` (path and URL forms), `removeItem`, `copyItem`, `moveItem` (path and URL forms), `FileHandle`'s six initialisers by path and URL, `URL.resourceValues(forKeys:)`, `checkResourceIsReachable()`, and `Bundle(path:)` and `Bundle(url:)`: `Sources/FoundationCompat/TemporaryFolder.swift`. The same members, with everything that converts a path, take a Mac application's path as the bundle of the program that plays its part (`Docs/applications.md`, "A Mac's applications"). The six `FileHandle` initialisers also open the file sharing deletion, so that a file the app holds can be removed and renamed as on a Mac (`FileHandleOpening.swift`); `FileManager.replaceItemAt(_:withItemAt:backupItemName:options:)`, which traps in Windows Foundation (`ItemReplacement.swift`); and `RunLoop`'s `run(mode:before:)`, `acceptInput(forMode:before:)` (Apple's signature, with a mode), `limitDate(forMode:)`, `add(_:forMode:)` for a timer, `perform(inModes:block:)` and `currentMode`, which run AppKit's `.eventTracking` and `.modalPanel` as the default mode (`RunLoopModes.swift`). All three in `Docs/mac-file-semantics.md`. Since then, in the same document: the `FileHandle` initialisers, `URL.resourceValues(forKeys:)` and `enumerator(atPath:)` reach past 260 characters (`LongPaths.swift`); `moveItem` and `removeItem` are tried again for about two seconds while Windows refuses them for a moment (`MomentaryRefusals.swift`); the home lookups and `ProcessInfo.environment`'s `HOME` answer with `CFFIXED_USER_HOME` when it is set (`DirectoryLookups.swift`). And `UserDefaults.standard` and `init?(suiteName:)`, which give a store of the shim's class, `_WSUUserDefaults`: it is saved moments after it changes, as a Mac saves it without `synchronize()`, and is kept in the local application data folder the environment names, as the profile's other folders are found, where Windows Foundation takes the account's; and the three persistent-domain members, which name a suite the same way (`UserDefaultsPersistence.swift`). The setters are not pinned: see "A pin and a subclass" below. And `NotificationCenter.addObserver(forName:object:queue:using:)` and `Thread(block:)`, `@preconcurrency` as on a Mac, which imports them from Objective-C: Swift 5 code may give them a block that changes a captured variable or calls the main actor, with no warning (`SendableBlocks.swift`). And what a file is as a Mac says it: `URL.resourceValues(forKeys:)` answers `contentTypeKey`, `isExecutableKey`, `isApplicationKey`, `isPackageKey`, `quarantinePropertiesKey` and the keys of the item's volume itself, `URLResourceValues`' `isExecutable`, `isApplication`, `quarantineProperties`, `volume`, `volumeName`, `volumeLocalizedName`, `volumeUUIDString`, `volumeIsLocal`, `isUbiquitousItem` and `allValues` read those answers, `URL.setResourceValues(_:)` marks a file as received (the Mark of the Web and `com.apple.quarantine`), and `FileManager.displayName(atPath:)` shows an application without `.app` (`FileFacts.swift`, `Quarantine.swift`; `Docs/mac-file-semantics.md`, "What a file is"). And `XMLParser.parse()`, which ends at the first fatal error and then returns false, as Apple's does (`XMLParsing.swift`; `Docs/mac-file-semantics.md`, "XML"). And `NumberFormatter.number(from:)`, which gives nil for a string the formatter does not read to its end, where Windows Foundation gives the number at its start (`NumberParsing.swift`), and `CharacterSet.controlCharacters`, Unicode's categories Cc and Cf and no others, where Windows Foundation's holds thousands of characters of plane 14 besides (`CharacterCategories.swift`), and `CharacterSet`'s operations between two sets (`union`, `intersection`, `subtracting`, `symmetricDifference`, their mutating forms, `isSubset(of:)` and its kin), which keep the members of every plane, where Windows Foundation's lose and add members beyond the basic plane (`CharacterSetAlgebra.swift`, which also says what is left: `insert` and `remove` there). And `NSTextCheckingResult`'s types, which Windows Foundation deprecates, and `adjustingRanges(offset:)`, so that what a data detector finds is read and moved with no warning (`DataDetector.swift`). `run(mode:before:)` and `parse()` are `@discardableResult`, as a Mac imports them from Objective-C. |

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
