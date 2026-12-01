# A Mac's file and run-loop semantics, the rest

Work package 2.10, 2026-11-30. After 2.8 and 2.9 app code sees Mac paths and a Mac's `/tmp`. Four Mac behaviours were still missing, and LAD reaches each of them: removing a file the app holds open, `FileManager.replaceItemAt` (LAD's autosave), extended attributes, and running the main run loop in AppKit's event-tracking mode. Each is built here from Apple's documentation, on what Windows was measured to do.

## Measured

`Scripts/file-semantics-probe.swift`, built with `swiftc` alone against Windows Foundation (no shim) and run on this machine (Windows 11 build 26300, Swift 6.4.3, NTFS). It works in one folder of its own in the temporary directory and removes it; the one call that traps runs in a child process of the probe, and the children it starts to hold a folder are its own (`PING.EXE` waiting).

### A file held open

| What | Gives |
| --- | --- |
| `FileHandle(forReadingAtPath:)`, `(forWritingAtPath:)`, `(forUpdatingAtPath:)`: rename or remove while held | throws NSCocoaErrorDomain 513 |
| `FileHandle(forReadingFrom:)`, `(forWritingTo:)`, `(forUpdating:)`: rename or remove while held | renamed; removed, name gone |
| `InputStream(fileAtPath:)`, `OutputStream(toFileAtPath:append:)`, opened: rename or remove while held | throws NSCocoaErrorDomain 513 |
| `Data(contentsOf:options: .alwaysMapped)` and `.mappedIfSafe`, `NSData(contentsOfFile:options: .alwaysMapped)`: rename or remove while held | renamed; removed, name gone |
| `Data.write(to:)`, with and without `.atomic`, `String.write(toFile:atomically:)`, `FileManager.contents(atPath:)`, after they return | nothing held: renamed; removed |
| `CreateFileW` sharing read, write and delete: rename or remove while held | renamed; removed, name gone |
| A handle sharing delete, its file removed by `DeleteFileW`, then read through the handle | the name is gone; the contents read |
| A folder holding a file open sharing delete: `removeItem` of the folder | removed, folder gone |
| The same folder: renaming it | throws NSCocoaErrorDomain 513 |
| A folder whose log a running child holds as its standard error (`FileHandle(forWritingTo:)`): `removeItem` | removed |
| A folder that is a running child's working directory: `removeItem` | throws NSCocoaErrorDomain 513 |

### Replacing an item

| What | Gives |
| --- | --- |
| `FileManager.replaceItemAt(_:withItemAt:)` | traps: "replaceItemAt(_:withItemAt:backupItemName:options:) is not yet implemented" |
| Rename with POSIX semantics (`FILE_RENAME_FLAG_POSIX_SEMANTICS`, replacing), a file over a file | done, also while the original is held open sharing delete (the holder reads the old contents) |
| The same, the original held by `FileHandle(forReadingAtPath:)` | Win32 error 32 |
| The same, a folder over a file / a file over an empty folder / a folder over a folder with a file in it | Win32 error 267 / 5 / 145 |
| The same, a folder over an empty folder | done |
| `ReplaceFileW`, a file by a file | done; the replacement is gone; the file ID is the replacement's; the original's creation time and named streams are kept |
| `ReplaceFileW` with a backup name | done; the backup holds the original |
| `ReplaceFileW`, an original that does not exist / is a folder / a replacement that is a folder | Win32 error 2 / 5 / 5 |
| `ReplaceFileW`, the original held by `FileHandle(forReadingFrom:)` / `(forReadingAtPath:)` | done / Win32 error 32 |
| `CreateHardLinkW` of a file | done |

### Alternate data streams

| What | Gives |
| --- | --- |
| The temporary folder's volume has named streams (`FILE_NAMED_STREAMS`) | true |
| A stream on a file, and on a folder | both kept; the file's contents untouched |
| Stream names differing only in case | one stream: the lower-case name reads the upper-case one's |
| A stream name with `%`, space, `*`, `?`, `"`, `<`, `>`, `|`, tab, U+0001, `é` | created |
| A stream name with `/`, `\` or `:` | Win32 error 123 |
| A stream name of 255 / 256 characters | created / Win32 error 123 |
| Writing a stream | changes the file's last write time and change time |
| Writing it through a handle given times of all ones (`SetFileTime`) | changes the change time only |
| Removing a stream | leaves the last write time |
| A stream opened relative to an open file or folder (`NtCreateFile`, the file as root, `:name:$DATA`), even one opened with no access | done |
| A stream on a read-only file | NSCocoaErrorDomain 513 |
| `FileManager.copyItem` of a file / of a folder | keeps the streams / drops the folder's |
| `Data.write(to:options: .atomic)` over a file with a stream | drops it |

### Run-loop modes

| What | Gives |
| --- | --- |
| `currentMode` outside a run | nil |
| `currentMode` in a timer during `run(mode: .default, before:)` | `kCFRunLoopDefaultMode` |
| `run(mode: NSEventTrackingRunLoopMode, before:)` with only a `.common` timer | returns false; the timer does not fire |
| The same with a timer added for that mode | returns true; it fires; `currentMode` is `NSEventTrackingRunLoopMode` |
| `limitDate(forMode: NSEventTrackingRunLoopMode)` with only a default timer | nil |
| `acceptInput(forMode:before:)` | takes the mode's name (`String`), where Apple's takes a `RunLoop.Mode` |
| `currentMode` in a nested run in another mode | that mode, and the outer one again after it |

## A file held open

**Built**, by the lead's ruling 1 of 2.9: the six `FileHandle` initialisers by path and URL, pinned in app modules since 2.9 for `/tmp`, open the file through WSUDarwin's `open`, which shares reading, writing and deletion (Docs/darwin-descriptors.md), and the file handle takes the file over (`init(_wsuFileDescriptor:closeOnDealloc: true)`); the descriptor then goes, so the file handle is the file's one owner, as Foundation's own initialisers leave it. A path in a Mac app's form or in a Mac's `/tmp` is taken as `open` takes it. When `open` fails, Foundation's own initialiser is called instead, so that what cannot be opened gives exactly Foundation's nil or error. A FIFO made by `mkfifo` is left to Foundation: opening its marker through `open` would begin or end its one conversation. `Sources/FoundationCompat/FileHandleOpening.swift`.

Removing or renaming a file the app holds then succeeds, as on a Mac, and the holder keeps reading and writing the file; `fstat` through its descriptor reports no links. A folder holding such a file can be removed, as on a Mac.

**What changes for other programs:** they too may remove or rename a file the app holds open this way, as on a Mac; before, Windows refused them while the app held it. A folder can be opened for reading (`FileHandle(forReadingAtPath:)` of a folder is not nil), as on a Mac.

**Measured first, and what that showed.** Windows Foundation's three URL initialisers already share deletion; its three path initialisers, `InputStream` and `OutputStream` do not; `Data` and `String` hold nothing open after a write, and a mapped `Data` does not stand in the way. LAD uses only the URL initialisers (`FileHandle(forWritingTo:)` for its workers' logs, `(forReadingFrom:)`), so for LAD the pins change nothing measurable; they make the path forms, which other Mac code uses, behave alike.

**`EngineBuildArtifactsTests/testNativePreviewSurvivesServiceReleaseUntilItsLastCopyIsDiscarded`** passed in both of this package's runs, before and after. 2.9's report gave its failure as LAD holding the worker's `stderr.log` through `FileHandle(forWritingTo:)`; measured, that does not stop the removal, not even while a child holds the log as its standard error. What does is a folder that is a running process's working directory (Windows opens a process's working directory without sharing deletion, and a Mac lets it go): LAD starts its worker in the build folder (`process.currentDirectoryURL = artifacts.folder`), and removes the folder when the worker's lease is released, which happens as the worker's process ends. The likely cause of the flake is that order; it is not fixed here (see "Not covered").

**Not covered:** `InputStream`, `OutputStream` (a stream that reads through a descriptor would be a subclass of its own; LAD uses neither), the C runtime's `fopen` and `_wopen`, and files other programs open.

## Replacing an item

**Built**: `FileManager._wsuReplaceItemAt(_:withItemAt:backupItemName:options:)`, pinned in app modules as `replaceItemAt(_:withItemAt:backupItemName:options:)`; `Sources/FoundationCompat/ItemReplacement.swift`. From Apple's documentation:

- The new item takes the original's place and name, and is gone from where it was. **The result** is the URL of the item now at the original's location: the original URL as given, or, when a file replaced a directory or a directory a file, the same path with the new item's kind (a directory's URL ends in `/`).
- **`backupItemName`**: the original is kept under that name in its folder, and whatever had the name is removed first. The backup is removed after success unless `.withoutDeletingBackupItem` is given. A name with a separator, empty, `.` or `..` is `NSFileWriteInvalidFileNameError`.
- **By default** the original's creation date, its permissions (as `chmod` sets them, Docs/darwin-descriptors.md) and its extended attributes, where a Mac keeps the Finder's label and color and the Spotlight comment, carry over to the item that replaces it; an attribute the new item has is its own. Each is attempted, and one that cannot be carried over does not stop the replacement, as Apple's "attempt to preserve" says. **`.usingNewMetadataOnly`** keeps the new item's metadata alone.
- **A directory or a package** may be either item.
- **An original that does not exist** is `NSFileNoSuchFileError` (4), with the original's URL, and nothing changes; so is a new item that does not exist. LAD checks `fileExists` first and moves the item otherwise.
- **Errors** are Cocoa file errors with `NSURLErrorKey` and the POSIX error under `NSUnderlyingErrorKey`: `NSFileNoSuchFileError` (ENOENT), `NSFileWriteNoPermissionError` (EACCES, EPERM), `NSFileWriteFileExistsError`, `NSFileWriteOutOfSpaceError`, `NSFileWriteVolumeReadOnlyError`, `NSFileWriteInvalidFileNameError`, else `NSFileWriteUnknownError`; a URL that is not a file URL is `NSFileWriteUnsupportedSchemeError`. If a failure left the original somewhere other than its own place, `NSFileOriginalItemLocationKey` gives where; Windows Foundation does not declare the key, and FoundationCompat does.

**How, and what is atomic:**

| Original, new item | Built on | Atomic |
| --- | --- | --- |
| File, file, `.usingNewMetadataOnly` | One rename with POSIX semantics over the original (WSUDarwin's `rename`). A backup is a hard link to the original made first, a copy where a link cannot be made. | Yes: the name always names one or the other, even while the original is held open sharing deletion. |
| File, file, the original's metadata kept | `ReplaceFileW`, which keeps the original's creation time, access control list, attributes and the named streams the new file lacks (so its extended attributes). It is always given a backup name, the caller's or a temporary one, so that the original survives a failure at any step under one of the two names, and it is renamed back if it was left under the backup name. | Not documented by Microsoft. |
| Directory, empty directory, no backup | One rename with POSIX semantics over it. | Yes. |
| Any other pair: a directory on either side | The original renamed aside (under the backup name, or `.<name>.wsu-replaced-<UUID>`), then the new item renamed into its place without replacing; if that fails, the original is renamed back. The original set aside is then removed, unless it is a backup to keep. | No: between the two renames the original's name is absent. The original itself is never removed before the new item is in place. |

NTFS renames neither a file over a directory, nor a directory over a file or over a directory with anything in it (measured above), and has no exchange of two names, so a directory cannot be replaced in one step; a Mac exchanges them. A new item on another volume is first copied beside the original, and removed from where it was afterwards. An original set aside that cannot be removed (something inside it is open and does not share deletion) stays under its temporary name; the replacement has succeeded and is reported so.

LAD's autosave (`ProjectAutosaveStore.writeCopy`, a package by a package) and `ProjectDevelopmentMigrationTests/testAtomicReplacementSupportsLegacyFilesPackagesAndRollback` (a file by a package and back) take the last row.

## Extended attributes

**Built**: WSUDarwin's `getxattr`, `setxattr`, `removexattr`, `listxattr` and `fgetxattr`, `fsetxattr`, `fremovexattr`, `flistxattr`, with `XATTR_NOFOLLOW`, `XATTR_CREATE`, `XATTR_REPLACE`, `XATTR_SHOWCOMPRESSION`, `XATTR_MAXNAMELEN`, `XATTR_FINDERINFO_NAME` and `XATTR_RESOURCEFORK_NAME`; `Sources/Darwin/ExtendedAttributes.swift`. Before, `getxattr` failed with `ENOATTR` for everything and `setxattr` trapped.

An attribute is a named data stream of the file or directory. Each call opens the file once, by path (following a final link, or not with `XATTR_NOFOLLOW`) or through the descriptor, and opens the stream relative to that handle without following a reparse point, so the stream is that file's whatever its path does meanwhile, and the path's length is the file's own concern.

As getxattr(2), setxattr(2), removexattr(2) and listxattr(2) document:
- A value is read whole; with a nil buffer `getxattr` returns its size; a buffer too small is `ERANGE`. A value is written whole and replaces the old one, an empty value included.
- `XATTR_CREATE` fails with `EEXIST` if the attribute exists, `XATTR_REPLACE` with `ENOATTR` if it does not, both together with `EINVAL`.
- A missing attribute is `ENOATTR`; a missing file `ENOENT`.
- `listxattr` gives every name followed by a zero byte; with a nil buffer the size needed; `ERANGE` when the buffer is too small; 0 for a file with none.
- `position` is for the resource fork alone (`EINVAL` otherwise): it is read from that offset, as much as fits, and written from it, keeping what lies beyond.
- A name is checked: empty or not UTF-8 is `EINVAL`, longer than `XATTR_MAXNAMELEN` (127) bytes `ENAMETOOLONG`; a value larger than 64 MB is `E2BIG`; an option a call does not take is `EINVAL`, `XATTR_NOFOLLOW` in an `f` form included.
- Directories have attributes. A pipe's descriptor has none (`ENOTSUP`), and a volume without named streams has none (`ENOTSUP`).
- Setting an attribute changes the file's status change time and not its modification time, as on a Mac: the stream's handle is told not to update the times (measured above).

**How a name maps to a stream name.** The stream is `:<stream name>:$DATA`, the stream name being the attribute's name with `%`, `:`, `/` and `\` written as `%25`, `%3A`, `%2F`, `%5C`. NTFS refuses the last three in a stream name; Mac attribute names hold `:` often (`com.apple.metadata:kMDItemWhereFroms`). Writing `%` too keeps the mapping reversible. No prefix: every named data stream is an attribute, Windows' own among them (`Zone.Identifier`, which Windows writes on a download, is listed as an attribute of that name, as a Mac lists `com.apple.quarantine`), and Windows tools see an app's attributes under their own names (`dir /r`). `FileManager.copyItem` of a file and `moveItem` carry them; a copied folder's own are dropped (measured), and an atomic write drops a file's, as a rename over the file does on a Mac.

**What cannot round-trip:**
- Names that differ only in case are one attribute (NTFS compares stream names so): setting `Name` and then `NAME` changes one value, listed under the name first written. On a Mac they are two.
- A stream another program named with `%` and two hexadecimal digits is listed decoded (`a%3Ab` as `a:b`); one whose decoded name is not UTF-8 or longer than 127 bytes is not listed and cannot be reached.
- A name whose escaped form is longer than 255 characters is `ENAMETOOLONG`, though it is within 127 bytes (100 colons).
- A write is not atomic: a reader at the same moment may see part of it.
- `com.apple.FinderInfo` is an attribute like any other: neither its size of 32 bytes nor an all-zero value reading as absent is enforced, as Mac file systems do.

**`com.apple.FinderInfo` and a folder's icon on Windows.** LAD reads the custom-icon flag (`kHasCustomIcon`, bit 0x0400 of the big-endian flags at bytes 8 and 9) to decide whether to give its folder an icon, and preserves an icon the user chose. On Windows a folder's own icon is a `desktop.ini` naming it, honoured by Explorer when the folder is read-only or a system folder; `NSWorkspace.setIcon(_:forFile:options:)` is not built yet (it traps, `Sources/AppKit/NSApplication.swift`), and would write one. Recommended, not built (it is AppKit's, and `Sources/AppKit` is another package's while this one runs):
- `NSWorkspace.setIcon`, when it is built over `desktop.ini`, should also set the flag in the folder's `com.apple.FinderInfo` when it gives a folder an icon, and clear it when it removes one (`setIcon(nil, …)`), keeping the other 30 bytes as they are. Then what the app reads agrees with what it wrote, as on a Mac, and LAD does not give its folder an icon again at every launch. That is small and clearly right once `setIcon` exists.
- `getxattr` of `com.apple.FinderInfo` on a folder whose `desktop.ini` names an icon and is honoured by Explorer (the folder read-only or system) should report the flag set, so that an icon the user chose in Explorer is preserved as LAD intends. This one is not small: it puts `desktop.ini`'s rules into the Darwin layer, and a value read would differ from the stream written. A choice for the lead.

## Run-loop modes

**Built**, by the lead's ruling: in app modules, running the run loop in `.eventTracking` or `.modalPanel` runs the default mode, so that what was added for `.common` runs, as on a Mac (3.18A, item 5, explains why the two cannot be common modes of Windows Foundation's loop). The standard overlay pins the `RunLoop` members that take a mode, forwarding to `Sources/FoundationCompat/RunLoopModes.swift`, which knows the two modes by their names (`NSEventTrackingRunLoopMode`, `NSModalPanelRunLoopMode`):
- `run(mode:before:)`, `limitDate(forMode:)`, and `acceptInput(forMode:before:)` in Apple's form, which takes a `RunLoop.Mode` (Windows Foundation's takes its name), run the default mode for either.
- `add(_:forMode:)` for a timer and `perform(inModes:block:)` add for the default mode what is added for either, so it runs when the loop runs "in" that mode.
- `currentMode` is the mode that was asked for inside such a run, and `.default` inside a run of the default mode nested in it, as on a Mac. Inside a run made by code outside app modules (the general layer's own), it is Foundation's.

**The difference a Mac app can notice:** what was added for the default mode alone (`Timer.scheduledTimer`, a delayed `perform`) fires while the loop runs for tracking or a modal panel too, where on a Mac it waits until tracking ends; and what was added for `.eventTracking` alone fires in the default mode too. Another mode is as Foundation has it. Ports are not pinned.

**Not covered:** AppKit's own `nextEvent(matching:until:inMode:dequeue:)` runs the main loop in the mode it is given, in the general layer, where the pins do not apply: in `.eventTracking` it runs only what was added for that mode by name. Calling `RunLoop._wsuRun(mode:before:)` there would make it alike; that is AppKit's to do.

LAD's `PartsSidebarScrollTests/testStationaryDragScrollsAtBothEdgesAndStopsOnExit` runs `RunLoop.main.run(mode: .eventTracking, before:)` while its drag timer, added for `.common`, scrolls.

## The test environment

`Scripts/run-lad-tests.ps1`:
- **`python3` on the shell's `PATH`.** When `WSU_VIRTUAL_EXECUTABLES` maps `/usr/bin/python3`, the run gets `bin\python3` in its own folder, a script (`#!/bin/sh`, `exec` of the mapped Python with the arguments), first on every test's `PATH`; Git's `sh` runs it by that bare name, as LAD's scenarios call it (`python3 - <<'PY'`). Before, `command -v python3` found nothing there. The Python it starts inherits the environment of whoever ran the shell, so a scenario run by a Mac's Python (LAD's fake Codex) passes on its site folder: Docs/process-and-sandbox.md, "A Mac's Python".
- **Reading a test's output** shares reading, writing and deletion: a process a test started may still hold the redirected stream while its job ends, which stopped a whole run once (`ReadAllText`: "being used by another process").

`WSU_LAD_UPSTREAM` has one meaning: LAD's `Sources/LAD`, as `build-lad.ps1`, `test-lad.ps1`, `SandboxProfileTests` and `RenderLADModifierTests` read it. `LADWorkerSandboxTests`, which read it as the checkout, takes the checkout as the folder two above it, and fails, rather than skips, when there is no `Engine/worker.py` there.

## Not covered

- A folder that is another process's working directory cannot be removed while that process runs (measured above); on a Mac it can. Windows opens a process's working directory itself, without sharing deletion, in the child; the launcher cannot ask otherwise. Retrying a removal that a sharing violation stops, for a short time, would cover a process that is ending, as in LAD's build folders; it is not done.
- `InputStream`, `OutputStream`, the C runtime's file calls; a folder cannot be renamed while a file inside it is open (Docs/darwin-descriptors.md, "Where Windows differs").
- An extended attribute's write is not atomic; names are compared without case.
- `nextEvent` in `.eventTracking` (above).
