# A Mac's file and run-loop semantics, the rest

Work package 2.10, 2026-11-30. After 2.8 and 2.9 app code sees Mac paths and a Mac's `/tmp`. Four Mac behaviours were still missing, and LAD reaches each of them: removing a file the app holds open, `FileManager.replaceItemAt` (LAD's autosave), extended attributes, and running the main run loop in AppKit's event-tracking mode. Each is built here from Apple's documentation, on what Windows was measured to do. Four more followed on 2026-12-01: paths past 260 characters, a rename or removal Windows refuses for a moment, a home directory fixed by `CFFIXED_USER_HOME`, and numbers in the JSON `JSONSerialization` writes.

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
| Any other pair: a directory on either side | The original renamed aside (under the backup name, or, in the folder the new item comes from, `.<name>.wsu-replaced-<UUID>`) and the new item renamed into its place, in one NTFS transaction (WSUDarwin's `_wsuRenameTogether`, `MoveFileTransactedW`). The original set aside is then removed, unless it is a backup to keep. | Yes: nobody sees either rename before both are committed, and a program that ends before that leaves everything as it was. |
| The same where there is no transaction | The two renames one after the other, the original set aside beside its own place; if the second fails, the original is renamed back. | No: between them the original's name is absent, and a program that ends there leaves the original beside it, as `.<name>.wsu-replaced-<UUID>`. |

NTFS renames neither a file over a directory, nor a directory over a file or over a directory with anything in it (measured above), and has no exchange of two names, so one rename does not replace a directory; a Mac exchanges them. A new item on another volume is first copied beside the original, and removed from where it was afterwards.

**What is left if the program or the machine ends between the two renames** decides where an original goes: it may be somebody's only copy of a document, and the new item's folder is usually the system's temporary one (`url(for: .itemReplacementDirectory, ...)` gives `%TEMP%\TemporaryItems\(A Document Being Saved By <program>)`), where nobody looks and Windows' own clean-up removes what is old. In a transaction nothing is left there before the new item is in place, so the original can go there, as a Mac's exchange leaves it, and its own folder shows nothing unfinished (iCloud hides what begins with a dot, and keeps it hidden under its next name). Without one it stays in its own folder. Measured with a process that ended after the first and after the second rename, before the commit: both items as before. Times: 9 ms for the transaction, 4 ms for two plain renames. Microsoft advises against transactions in new code and may remove them; FAT, exFAT, ReFS and network volumes have none; any failure of one falls back on the two renames. `ReplaceFileW` (the second row) is no single step either, so its original is set aside beside itself too. WSUDarwin's `RENAME_SWAP` is done the same way (Docs/darwin-descriptors.md).

In a folder that takes no new items nothing is moved and the error is "no permission": Windows would let the original go, by the right to remove the item itself, and then take neither the new item nor the original back. It is the same error for a directory that may not itself be written when the new item comes from another folder: on a Mac a directory goes to another parent only for who may write it (its `..` changes), and Windows asks nothing of it; WSUDarwin's `rename` does not ask either. An original that was set aside and cannot be removed stays under its temporary name; the replacement has succeeded and is reported so.

LAD's autosave (`ProjectAutosaveStore.writeCopy`, a package by a package) and `ProjectDevelopmentMigrationTests/testAtomicReplacementSupportsLegacyFilesPackagesAndRollback` (a file by a package and back) take the transaction.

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

## Long paths

A Mac takes a path of up to 1024 characters (`PATH_MAX`). Win32 takes 259 unless the machine's `LongPathsEnabled` is on, and on most machines, this one included, it is off. Thirteen of LAD's tests failed on it, on paths of 273 to 502 characters: an explicit copy of a design writes its package beside the destination (`.LAD-copy-<UUID>.lad/revisions/<UUID>/recipe-<64 hex>.json`), and with the test's temporary folder in front the paths pass 260. Each of the thirteen was run under a debugger with a stop at every Swift throw: all thirteen fail at `FileHandle(forWritingTo:)` in LAD's `ProjectPackage.writeAtomic` (`ProjectPackage.swift:1192`), right after a `Data.write(to:options: .atomic)` that succeeded. The standard overlay's pin opened the file through WSUDarwin's `lstat` and `open`, which called `CreateFileW` without the extended-length form and failed, and then Foundation's own initialiser, which fails past MAX_PATH too ("The file doesn't exist", NSCocoaErrorDomain 4 over POSIX 2). LAD's `safeURL` and `requireRegularFile` read the package back with `URL.resourceValues(forKeys:)`, which failed as well (under `try?`, unseen).

### Measured

`Scripts/longpath-probe.swift`, Windows Foundation alone, every path-taking member LAD calls in its sources and tests, at about 150, 300 and 1000 characters:

| Past MAX_PATH | Members |
| --- | --- |
| Work | `createDirectory` (both), `createFile`, `Data.write` (plain and atomic), `String.write` (both), `fileExists` (both), `isReadableFile` and the rest, `attributesOfItem`, `setAttributes`, `Data(contentsOf:)` (mapped too), `String(contentsOf:)`, `String(contentsOfFile:)`, `contents(atPath:)`, `contentsOfDirectory` (both), `enumerator(at:...)`, `subpathsOfDirectory`, `FileHandle`'s three path initialisers, `checkResourceIsReachable`, `resolvingSymlinksInPath`, `standardizedFileURL`, `copyItem`, `moveItem`, `removeItem` (a folder of folders too), `url(for: .itemReplacementDirectory, appropriateFor:create:)` |
| Fail | `URL.resourceValues(forKeys:)` (NSCocoaErrorDomain 4 over Win32 error 3, for every key LAD asks for); `FileHandle(forReadingFrom:)`, `(forWritingTo:)`, `(forUpdating:)` (NSCocoaErrorDomain 260 or 4 over POSIX 2); `enumerator(atPath:)` lists what is past MAX_PATH but does not descend into it |
| Win32 | `CreateFileW` and `CreateDirectoryW` fail with error 3 without the `\\?\` prefix and work with it; `GetFullPathNameW` takes a long path without it |
| A `\\?\` URL | `resourceValues` and `FileHandle(forReadingFrom:)` work; `path` is `//?/C:/...`; `enumerator(atPath:)` of a `\\?\` path lists nothing |
| At any length | `linkItem` and `createSymbolicLink` fail (Win32 error 1314: Windows Foundation's `linkItem` makes a symbolic link, which needs a privilege, where Apple's makes a hard link); `.totalFileAllocatedSizeKey` gives no value |

### Built

**One function makes the extended-length form**, `_wsuExtendedPath` (WSUDarwin, `Sources/Darwin/PathForm.swift`). It takes a path in every form the shim takes (`_wsuWin32Path` first: the Mac form, a Mac's `/tmp`), makes it what Windows would have made of it with `GetFullPathNameW` (separators, `.` and `..`, a trailing dot or space, a relative or drive-relative path against the current directory), since the extended form is passed on unparsed, and writes it `\\?\C:\...` or `\\?\UNC\server\share\...`. A path already extended and a device name (`\\.\pipe\x`) are kept. It is used always, not only past 260 characters, so that every test of the layer runs through it.

**An item that is there under the very name given is the one named.** What Windows makes of a name is not always the name: it drops a dot or a space at a name's end and takes `NUL` and its like for devices, while the file system keeps such names, and a program can make them, by the extended form or the native API. A Mac app that lists a folder and removes what it found, name by name, must reach each: LAD deletes a build folder so, whatever the sandboxed program in it left, when `FileManager.removeItem` gives up (`lstat`, `lchflags`, `fchmodat`, `rename`, `unlink`, `rmdir` on each path). Measured before this: files named `ends in a dot.`, `ends in a space `, `...` and `NUL` stayed, and their folder with them. So where a path has a name Windows would rewrite and an item of exactly that name exists, `_wsuExtendedPath` gives that item's path, unrewritten; where none does, the path is what Windows makes of it, as before, which is also the file Foundation, going through Win32, made under the name. Two files `x` and `x.` in one folder are then two files to the layer, as on a Mac. `LeftoverRemovalTests` removes, with the calls LAD makes, read-only, hidden and system items, a tree forty folders deeper than a path can name, such names, and a file with a data stream and forty names.

**What takes it**: every Win32 and native call of the Darwin layer on a path that is absolute or relative to the working directory (`open`, `openat` with `AT_FDCWD`, `lstat`, `realpath`, `copyfile`, `mkfifo` and the FIFO lookups, the extended attributes, `chmod` for `FileManager`, and the parent a `Location` opens for `rename`, `renameat`, `renamex_np`, `unlinkat`, `mkdirat`); a lookup relative to a directory descriptor is a short name below a handle and needs nothing. In FoundationCompat: `replaceItemAt`'s `ReplaceFileW`, `CreateHardLinkW` and `CreateFileW`, and the lookups' `FindFirstFileW` (which had a prefix of its own). Everything behind `_wsuWindowsPath` that reaches Win32 goes through one of those.

**Windows Foundation's three failures**, each already pinned for `/tmp`: the `FileHandle` initialisers open through WSUDarwin's `open`, and so reach the file; `resourceValues(forKeys:)` gives Foundation the item's extended-length path as a URL when its path is 248 characters or more (MAX_PATH less the twelve Win32 keeps for a name below a folder), and the path as given otherwise, so that a key that gives back a path or a URL (`.pathKey`, `.parentDirectoryURLKey`) gives what it gave before for a short path and the extended form for a long one; an error names the URL as it was given. `enumerator(atPath:)` lists through `enumerator(at:...)`, each item by its path relative to the folder with `/` between components, as on a Mac (Windows Foundation's own wrote `\`); `fileAttributes`, `directoryAttributes`, `level` and `skipDescendants()` are as Foundation's. `Sources/FoundationCompat/LongPaths.swift`.

**What cannot be made long**, while `LongPathsEnabled` is off: a child's working directory and the process's own (`SetCurrentDirectoryW` takes no more than MAX_PATH in any form), a program's own path for `CreateProcessW`, a library's path for `LoadLibraryW`, and whatever a child does with a long path it is given (an argument stays as written: the extended form is for the shim's own calls). The launcher (`Process*.swift`) and the sandbox (`Sandbox*.swift`) are another package's; they still call `CreateFileW`, `FindFirstFileW`, `GetFileAttributesW`, `DeleteFileW` and `RemoveDirectoryW` on plain paths (`ProcessLaunch.finalPath`, `Sandbox.open`, `descendants`, `exists`, `removeWithoutFollowing`), and should take `_wsuExtendedPath` there too. Not changed: `linkItem` (not a matter of length).

Tests: `DarwinTests.LongPathTests` (the function's forms; every Darwin call at 300, 1000 and 1500 characters, by path, in the Mac form and through a descriptor), `FoundationCompatTests.LongPathFoundationTests` (the `FileHandle` initialisers, `resourceValues`, the enumerator, the permission pins, `replaceItemAt` of files and packages, the lookups' spelling, at 300 and 1000), `StandardOverlayTests.LongPathPinsTests` (LAD's `writeAtomic` and `readFile` as LAD calls them, and the Darwin calls in the Mac form).

## Refused for a moment

A Mac never refuses to rename or remove a file because another process has it open. Windows does while a handle somebody holds does not share deletion, and refuses to rename a folder while anything inside it is open, however it was opened (Docs/darwin-descriptors.md). The search indexer and virus scanners open new files for a moment: moving a freshly unpacked folder under `Documents` failed with "access denied" for 150 to 350 ms in 4 of 7 tries, and LAD's runtime installer then failed with "You don't have permission"; a retry always succeeded. A process holds its working directory until it ends, which is how a dying worker's build folder resists removal (above, "A file held open").

### Measured

`Scripts/held-item-probe.swift`, Windows Foundation and the native API alone; the handles in the way are the probe's own:

| What | Opened for deletion (`NtCreateFile`, sharing all) | `moveItem` | `removeItem` |
| --- | --- | --- | --- |
| A file held without sharing deletion | sharing violation (`0xC0000043`) | 513 over Win32 32, at once | 513 over 32, at once |
| A folder with a file inside held, sharing deletion or not | succeeds | 513 over Win32 5 | (held without sharing deletion) 513 over 32, naming the file inside by its name alone |
| A folder that is a running child's working directory | sharing violation | 513 over 32 | 513 over 32 |
| A read-only file | succeeds | done | done |
| A file whose list and whose folder's list refuse deleting it | access denied (`0xC0000022`) | 513 over 5 | 513 over 5, and over a folder holding it, 513 naming the file alone |
| A file renamed over an empty folder (`MoveFileExW`) | | Win32 error 5 | |

So Foundation reports a holder and a refusal by the lists alike (NSCocoaErrorDomain 513, "no permission"), and so does Win32 (error 5) for a folder with something open inside it.

### Built

A rename or a removal that Windows refuses for a moment is tried again, for about two seconds (a first pause of 10 ms, doubling to 200 ms, and no try begun after two seconds), and its last failure reported. Where: WSUDarwin's `rename`, `renameat`, `renamex_np` (each rename of a `RENAME_SWAP` alike), `unlinkat`, and `unlink` and `rmdir`, which WSUDarwin did not have and now does (pinned in `DarwinPins.swift`, as the C runtime declares both); the pinned `moveItem` and `removeItem` (path and URL forms), and `replaceItemAt` (its `ReplaceFileW`, its renames, and its removals of what it set aside). `Sources/Darwin/Refusals.swift`, `Sources/FoundationCompat/MomentaryRefusals.swift`.

**Telling a holder from a refusal, without waiting.** The item is opened for deletion, sharing everything. A sharing violation, or a deletion already pending, is a holder: momentary. "Access denied" is the access control lists, the item's own granting no deletion and its folder's no deletion of its children: final, at once. When the item opens for deletion and the system still refuses with "access denied" (or "cannot delete", a running program's image), the lists did not refuse it; for a rename, the folder it goes to must grant adding an entry (else final), an item in the way must open for deletion too (a holder: momentary; the lists: final), and a file renamed over a folder is final. What remains is a holder (inside a folder being renamed, say): momentary. Anything else (no such item, a folder not empty, a name in the way when none may be replaced, a read-only file on a volume without POSIX deletion) is final. WSUDarwin reads the system's own status at each step; for Foundation's members, which report only "no permission", the item it names is looked at the same way (`_wsuRemovalIsMomentary`, `_wsuRenameIsMomentary`), and an item inside a folder, which Foundation names by its name alone, is looked for below the folder.

**What a real refusal costs**, measured by the tests on this machine, 100 to 200 calls each: `unlink` of a file the lists refuse, 389 µs a call against 295 µs for the same calls without retrying (the parent opened and the item opened for deletion, which is what it did before); the pinned `removeItem`, 412 µs against 264 µs for Foundation's own. Neither waits.

**What a Mac app can notice**: a removal or rename that a holder blocks for longer than two seconds now fails after two seconds rather than at once. One the lists refuse fails at once, as before.

Tests: `DarwinTests.MomentaryRefusalTests` (a file and a folder held by a handle of the test's own and released after 300 ms: removed and renamed once released, through a path and a descriptor; a folder with a file held inside renamed; a holder that stays: `EACCES` after about two seconds; a file and folder whose lists refuse, a folder that refuses adding, a file over a folder, a folder not empty: at once; the cost), `FoundationCompatTests.MomentaryRefusalFoundationTests` (the same through `moveItem`, `removeItem` and `replaceItemAt`, LAD's installer's move of an unpacked folder, a held file inside a folder being removed, and a refusal by the lists inside a folder).

## A home directory fixed by the environment

On a Mac, Core Foundation takes the current user's home directory from the environment variable `CFFIXED_USER_HOME` when it is set, and tools give a program a home of its own that way. Apple does not document the variable. Windows Foundation ignores it, and `HOME` and `USERPROFILE` too: measured with every one of them set to a folder of the probe's, `NSHomeDirectory()`, `NSHomeDirectoryForUser`, `homeDirectoryForCurrentUser` and `homeDirectory(forUser:)` still gave `C:\Users\me`. So LAD run "in an empty profile" by `Scripts\run-app-tests.ps1` or `snapshot-app.ps1` still found the user's real Codex and Claude installations under the real home.

**Built**: when `CFFIXED_USER_HOME` is an absolute path (in any form the launcher takes: Windows', the Mac form, the POSIX drive form, a Mac's `/tmp`), the pinned home lookups answer with it, in a Mac app's form and the disk's spelling: `NSHomeDirectory()`, `NSHomeDirectoryForUser` and `homeDirectory(forUser:)` for the current user (without a name, and by name; Core Foundation reads the variable only for the former, and a program is given one home here by either: a choice), `homeDirectoryForCurrentUser`, and so `expandingTildeInPath` (`~` and `~<the user>`), `abbreviatingWithTildeInPath` (the fixed home alone), and `ProcessInfo.environment["HOME"]` as the app sees it. Another user's home is the account's. A relative or empty value is ignored. `Sources/FoundationCompat/DirectoryLookups.swift`; the pin of `ProcessInfo.environment` forwards to `_wsuAppEnvironment`, which is `_wsuEnvironment` with that `HOME`.

**The user domain's other directories** (`urls(for:in:)`) need nothing: on a Mac they are folders inside the home (`~/Library/Application Support`), so `CFFIXED_USER_HOME` moves them; on Windows they are the profile's known folders, which Windows Foundation finds through `USERPROFILE`, `APPDATA`, `LOCALAPPDATA` and `TMP` in the environment (measured: with those set to a box, Application Support is `<box>/AppData/Local`, the caches `<box>/t`, and Documents, Desktop and Downloads are reported only when the box has them), as a child program finds them. A tool that boxes a program sets those too, as both scripts do; moving them under `CFFIXED_USER_HOME` would put the app's folders where its children do not look.

**The two scripts' isolation**: each program they start gets the box as `HOME` and `CFFIXED_USER_HOME` (`run-app-tests.ps1` a folder in the box, beside the temporary folder: on a Mac that is not in the home, and an app that shortens a path in the home to `~` leaves it as it is) and a `PATH` of the Swift runtime's folders, the test libraries (`run-app-tests.ps1`) and the system's own folders, and nothing else of the user's. Checked with a program of its own built through the Hello adapter and run by `snapshot-app.ps1`: every lookup above gave the box, and `PATH` was the Swift toolchain's and runtime's folders, `system32`, the Windows folder, `Wbem` and Windows PowerShell's.

Tests: `FoundationCompatTests.FixedHomeTests` (each lookup, with the value in four forms, trailing separator or not; a relative or empty value; another user), `StandardOverlayTests.FixedHomePinsTests` (the pins as app code calls them).

## Numbers in JSON

Apple's `JSONSerialization` writes a floating-point number as `snprintf(buffer, size, "%0.*g", DBL_DECIMAL_DIG, [number doubleValue])`: seventeen significant digits of its value as a double (Itai Ferber of Apple's Foundation team, swift-corelibs-foundation issue 3727, formerly SR-7195, which also shows macOS writing `7.7087009966199993`). Published output agrees: `0.1` is `0.10000000000000001`, `4.18` is `4.1799999999999997` (Swift forums, "JSONEncoder / Encodable: Floating point rounding error", from the time JSONEncoder wrote through JSONSerialization), and a `Float` of 7.6 is `7.5999999046325684` (Apple's developer forums, thread 110414, where an `NSDecimalNumber` of 7.6 is `7.6` and integers are plain). LAD hashes such output (`ProjectPackage.legacyDigest`, with `.sortedKeys`): a design of format 5 or 6 made on a Mac got another identity here, and its saved thumbnail was dropped (`ProjectPackageFormatTests/testEarlierFormatsOpenWithFullHistoryAndTheNextSaveRewritesEveryRecord`).

`Scripts/json-number-probe.swift`, Windows Foundation alone:

| Value | Windows Foundation | `%.17g`, a Mac |
| --- | --- | --- |
| `0.1`, `4.18`, `2.0 / 3.0` | `0.1`, `4.18`, `0.6666666666666666` | `0.10000000000000001`, `4.1799999999999997`, `0.66666666666666663` |
| `1.0`, `0.0`, `-0.0`, `100.0`, `-12.5`, `123.456` | `1`, `0`, `-0`, `100`, `-12.5`, `123.456` | the same |
| `1e16`, `1e17`, `1.5e300` | `1e+16`, `1e+17`, `1.5e+300` | `10000000000000000`, `1e+17`, `1.5000000000000001e+300` |
| `0.0001`, `0.00001`, `1e-7`, `5e-324` | `0.0001`, `1e-05`, `1e-07`, `5e-324` | `0.0001`, `1.0000000000000001e-05`, `9.9999999999999995e-08`, `4.9406564584124654e-324` |
| `Double.greatestFiniteMagnitude` | `1.7976931348623157e+308` | the same |
| `Float(7.6)`, `Float(0.1)` | `7.6`, `0.1` | `7.5999999046325684`, `0.10000000149011612` |
| `CGFloat(0.1)` | refused (3840) | `0.10000000000000001` |
| `NSNumber(value: 0.1)` | `0.1` | `0.10000000000000001` |
| `true`, `NSNumber(value: true)`, `3`, `Int.max`, `UInt64.max`, `Int8(-5)` | `true`, `true`, `3`, `9223372036854775807`, `18446744073709551615`, `-5` | the same |
| `Decimal(string: "7.6")`, `NSDecimalNumber(string: "0.1")` | `7.6`, `0.1` | the same |
| NaN, infinity | refused (NSCocoaErrorDomain 3840) | refused (an exception) |

**Built**: in app modules `JSONSerialization.data(withJSONObject:options:)` writes every floating-point number, a `Double`, a `Float`, a `CGFloat` or an `NSNumber` of one (`objCType` `d` or `f`), as `%.17g` of its value as a double; everything else is Windows Foundation's text. Each such number is replaced by a string that cannot occur in the app's own (a private-use character and a fresh UUID with the number's index), Foundation writes the object with the options asked for, and each such string with its quotes is replaced in the text by the number; an object without one is written untouched. A number that is not finite is refused as Foundation refuses it (a Mac's raises an exception, which an app cannot catch in Swift). Reading is Foundation's. `Overlay/Standard/JSONPins.swift` forwards to `JSONSerialization._wsuData(withJSONObject:options:)`, `Sources/FoundationCompat/JSONNumbers.swift`.

**With LAD's adapter**, which converted the paths in LAD's agent messages by pinning the same member: two pins of one signature in one module are a redeclaration, so the adapter now pins the function the standard pin forwards to, `_wsuData(withJSONObject:options:)`, converts an agent message's paths, and forwards to FoundationCompat's by module selector (`WinSwiftUI-LAD/Overlay/AgentMessages.swift`), as `VirtualEnvironment.swift` does for `_wsuWrite`. An agent message so gets Windows-form paths and a Mac's numbers; LAD's tests, which see the adapter's member beside FoundationCompat's through `@testable import`, keep FoundationCompat's, as before.

**`JSONEncoder` is not changed.** On Windows it is swift-foundation's, the same code as Apple's own `JSONEncoder` since macOS 14 and iOS 17, and writes the shortest text that reads back alike (`0.1`, `1e-05`, a `Float` of 7.6 as `7.6`; the probe's last column); before that Apple's wrote through `JSONSerialization` and gave seventeen digits. Apple documents neither, so it is not plainly wrong.

Tests: `FoundationCompatTests.JSONNumberTests` (each value above, in a `Double` and an `NSNumber`; `Float` and `CGFloat`; integers, booleans and decimals unchanged and equal to Foundation's text; nested containers, `.sortedKeys`, `.prettyPrinted`, Foundation's own containers, a string that resembles the marker; non-finite values refused), `StandardOverlayTests.JSONNumberPinsTests`.

**Reading.** Windows Foundation reads JSON as Apple's `JSONSerialization` does but for two things, neither documented by Apple; both are what LAD's tests, which pass on a Mac, expect.

| Document | Windows Foundation | A Mac |
| --- | --- | --- |
| `{"a":-1e999}`, `-1e309`, `-1.8e308`: a number below a double's range | refused: "Number -1e999 is not representable in Swift." | read, the number negative infinity, which `isValidJSONObject` then refuses and the writer raises an exception for |
| `{"a":[1,1e999]}`: one above it | refused the same way | refused: "Number wound up as NaN around line 1, column 8.", the place the number's first character |
| a mistake, such as `{"a":1,` newline `"b" 2}` | "Invalid value around character 12.", bytes from the start | "… around line 2, column 4." |

In app modules `JSONSerialization.jsonObject(with:options:)` is pinned to `_wsuJSONObject(with:options:)` (`JSONReading.swift`), which is Foundation's reader with those two made a Mac's. A document Foundation refuses for a number it cannot hold is read again with each number whose value as a double is infinite replaced by a string no document holds (found by a scan that skips strings); the strings of numbers below the range are then negative infinities, and a number above the range is Apple's refusal, unless a mistake comes before it in the document. A place is given as a line, from one, and a column, from nought and in bytes, as the one message known exactly has them; the words before it are Windows Foundation's. Text that is not UTF-8 is left to Foundation. An adapter that pins reading pins `_wsuJSONObject`, as for writing. Tests: `FoundationCompatTests.JSONReadingTests`, `StandardOverlayTests.FoundationReadingPinsTests`.

## Listing a folder that is changing

A Mac lists a folder's names as they are at the moment (`readdir`), and `contentsOfDirectory(at:includingPropertiesForKeys:options:)` fails only when the folder cannot be read. Windows Foundation's fails when an entry is renamed or removed while it lists: measured (`swiftc` alone, a thread creating, renaming and removing a file in the folder), 998 of 13,439 listings threw with `.skipsHiddenFiles` and 1,011 without options (NSCocoaErrorDomain 260 over Win32 error 2, or 257 over 5), and `contentsOfDirectory(atPath:)` none of 22,414. LAD's agent bridge (`CADAgentBridge.scan`) lists its requests folder while the agent server writes a request and renames it into place; on the error the bridge stopped, and every later tool call of the task failed ("The LAD task has stopped"). That was `CADAgentBridgeTests/testNativeBuildInspectMeasureRenderAndExportRoundTripThroughMCP`'s second fault, behind its comparison of path forms.

**Built**: the pinned `contentsOfDirectory(at:includingPropertiesForKeys:options:)` lists the names (`contentsOfDirectory(atPath:)`) and makes each a URL of the folder, a directory's with a directory's path; an entry gone by then is listed as a file, and is no failure. Keys are not fetched ahead (a URL's values are read when asked for). `.skipsHiddenFiles` skips a name beginning with a dot, as a Mac does, and what Windows marks hidden; Windows Foundation skipped only the latter. Options that change the URLs' form (`.producesRelativePathURLs`) and a folder that cannot be listed go to Foundation's own. `Sources/FoundationCompat/DirectoryListing.swift`; tests `FoundationCompatTests.DirectoryListingTests`.

`enumerator(at:includingPropertiesForKeys:options:errorHandler:)` has the same fault (it tells the handler "the file doesn't exist" for an entry that went, and without a handler ends early). The pinned one is the layer's own (`FolderEnumerator`, `Sources/FoundationCompat/FolderEntries.swift`): it lists a folder when the enumeration goes on past it, as a Mac's does, so what the caller did to the folder meanwhile counts; an entry that went is no error, and without a handler it goes on past every error, as Apple documents for nil. Options that change the URLs' form or the order (`.producesRelativePathURLs`, `.includesDirectoriesPostOrder`) go to Foundation's own.

## An item that may not be read

On a Mac, whether an item is there and what it is are its folder's to say; its own mode counts only when it is opened. Windows Foundation opens an item for reading to answer either, so for a file or folder with mode 0, or one that another program holds without sharing it, `fileExists(atPath:)` and `checkResourceIsReachable()` were false, `attributesOfItem(atPath:)` threw 257, and `enumerator(at:...)` left it out. LAD took a design whose package may not be read for one that is gone, and its tests, which give everything they enumerate its mode back before they remove it, never reached the locked package. `removeItem` of a folder with such a folder in it never returned: Foundation tries to remove the folder, finds it not empty, finds nothing in it to remove, and tries again.

**Built**, in the pinned members: what Foundation refuses is asked of `stat` and `lstat` (`_wsuIsThere`, `_wsuAttributesOfItem`), which need no right to read; `setAttributes` sets the dates of such an item, as its owner may, and a creation date at all, which Foundation leaves alone without a word; the enumerator gives every entry, and tells its handler of a folder that may not be listed (257) when it comes to list it; `removeItem` looks for a folder that holds something and may not be listed first, and throws "no permission" (513) with nothing removed. Tests: `FoundationCompatTests.UnreadableItemTests`. **Not covered:** `resourceValues(forKeys:)` of such an item, for the keys that are Foundation's.

## Moving an item

Windows Foundation's `moveItem` throws "unknown" (512, over Win32 error 0) whenever something has the destination's name, and takes the item itself for that when only the capitals of its name change. The pinned one renames in that case (WSUDarwin's `renamex_np` with `RENAME_EXCL`), and otherwise says "the file exists" (516), as a Mac does.

## The name a coordinated read is given

`NSFileCoordinator` gives a reader the item's name as the disk keeps it, when the URL asked for differs from it in capitals alone: Mac code compares it with a folder's listing to tell a new spelling of a file's own name from another file's. That a Mac does so is inferred from such code and its tests, not measured. A writer is given the URL as asked, which may be the item's next name. Test: `FoundationCompatTests.FoundationCompatTests/testAReaderIsGivenTheNameAsTheDiskKeepsIt`.

## A presented item that changes

A Mac tells a registered `NSFilePresenter` of every change to its item, by any program, coordinated or not: an app that shows a file brings in, or asks about, what another program or a sync client wrote, instead of writing over it. Before, a presenter here heard only of what a coordinator of its own process said it moved, so LAD never saw a design changed outside it.

**Built** (`Sources/FoundationCompat/PresentedItemWatcher.swift`): from `addFilePresenter` on, the folder the item is in is watched with Windows' change notifications (`ReadDirectoryChangesW`), with everything below it when the item is a folder. What came is told together, on the presenter's queue, once nothing more came for 100 ms, or half a second after the first of it; what a coordinated write of this process does, once that write is over:

- `presentedItemDidChange()`: a file's contents or attributes, an item replaced by another of its name, one that is gone, and one that is there again.
- `presentedSubitemDidAppear(at:)`, `presentedSubitemDidChange(at:)`, `presentedSubitem(at:didMoveTo:)`: what is below a folder. Something that came and went meanwhile is not told. A presenter of a package that has none of the three hears `presentedItemDidChange()`, as Apple documents.
- `presentedItemDidMove(to:)`: an item that is no more in its place after 250 ms, and is found by its file number elsewhere on the volume (or, on a volume without such numbers, by its renaming in the folder). It is watched there from then on, or where the presenter then says its item is.

The handle is on the item's folder and never on the item: an open handle on a folder keeps the folders *around* it from being renamed (not itself), so the folder the item's folder is in cannot be renamed while the item is presented. A folder that is not there, or is removed, is looked for every two seconds. Nobody waits for a share that does not answer: each item is looked at on a queue of its own, and `addFilePresenter` returns before the watch has begun when the item is on another machine or takes longer than a second to be reached; its presenter is then told that it changed. While nothing changes the watch costs nothing measurable (a thread that waits; 0 ms of processor time in 20 s), and each change in the folder that is not the item's about 0.2 ms.

**Different from a Mac:** a presenter hears of what its own coordinator writes too. A presenter whose item changes without a coordinated write (`presentedItemURL`, which a Mac observes) is followed from the next coordinated write in the process, or the next change in the former folder. An item whose *folder* is renamed is not told as moved until something happens in it. Tests: `FoundationCompatTests.PresentedItemTests`.

## What a failure is called

Mac code tells its user what went wrong by the error's number, and some of Windows' are not the Mac's:

- **A name that is too long** (over 255 UTF-16 units; a Mac's limit is 255 bytes) is "invalid" to every Windows file system, like one with a character it does not allow. WSUDarwin's calls fail with `ENAMETOOLONG`, and the pinned `createDirectory` and `write` throw 514 over that error.
- **`strerror`** gives Darwin's words. The C runtime's differ for many errors ("Resource device" for `EBUSY`), and Foundation's `localizedDescription` of a POSIX error still has those.
- **`error as? POSIXError`** of an `NSError` with the domain `NSPOSIXErrorDomain` gave nil, and `catch let error as POSIXError` did not catch it, because Windows Foundation does not bridge the type; FoundationCompat does (`POSIXErrors.swift`). Foundation's own bridge to `CocoaError` takes an `NSError` of any domain; that is left.

Tests: `FoundationCompatTests.POSIXErrorTests`.

## Markdown in attributed strings

Windows Foundation has no `AttributedString(markdown:)`, `PresentationIntent`, `InlinePresentationIntent` or `markdownSourcePosition`. Apple's Foundation parses with cmark-gfm in the form Apple keeps as [swift-cmark](https://github.com/swiftlang/swift-cmark): that fork has the modes `interpretedSyntax` names (`CMARK_OPT_INLINE_ONLY`, `CMARK_OPT_PRESERVE_WHITESPACE`) and the `^[text](attributes)` syntax. The shim parses with the same library, pinned to 0.8.0, the release Swift 6.4's toolchain is built from, with GitHub's table, strikethrough and autolink extensions (Text on a Mac links `www.` and mail addresses; it leaves `[x] ` task boxes as text, which LAD relies on), and maps cmark's tree to the attributes (`Sources/FoundationCompat/Markdown.swift`).

What LAD's tests fix, and the mapping gives: no text between blocks; identities numbered in document order from 1, a container before its contents, shared by every run of one block; components innermost first; adjacent text one run; a code block's text with its last line break, its position the block's, fences included (an indented block followed by a blank line ends at column 0); a table's header row `.tableHeaderRow`, body rows from 1, cells from 0, an empty cell no run; ordinals from the list's start; positions in lines and UTF-8 columns from 1, the end column the last byte's.

Chosen where nothing documents Apple's output: a soft break is `" "` and a hard break `"\n"`, neither with a position; a thematic break is `"\n"` without a position; a code block's language hint is the whole info string; `languageCode` becomes every run's `languageIdentifier`; `^[text](attributes)` without `allowsExtendedAttributes` is its text. cmark misplaces what its autolink extension links (a web address starts a column early, a mail address has no position); those are placed by their length. In this cmark both inline modes keep whitespace, and every inline position in them is on line 1 (cmark counts no lines there); that is left as cmark gives it. Not built: extended attributes (a `^[text](attributes)` with `allowsExtendedAttributes` traps), `NSAttributedString(markdown:)`.

`ListFormatter` joins with ICU's list pattern for its locale, through Foundation's `ListFormatStyle` (`ListFormatter.swift`).

Tests: `FoundationCompatTests.MarkdownTests`, `FoundationCompatTests.ListFormatterTests`.

## What a file is

Mac code asks `URL.resourceValues(forKeys:)` what an item is before it trusts it. LAD opens a library document only if it is a regular file, not executable, neither an application nor a package, whose `contentType` is the type of its extension; and it marks its copy as received from elsewhere. Measured, Windows Foundation alone: no `contentTypeKey` or `contentType`; `isExecutable` false for every file, an `.exe` included; `isApplication` false for an `.app` folder; `isPackage` true for every folder with a dot in its name; `quarantineProperties` set without error and without effect, and read as nil; `displayName(atPath:)` of an application with its `.app`; `Data.write(to:options: .withoutOverwriting)` over a file throws `NSFileWriteFileExistsError`, as a Mac's.

**Built** (`Sources/FoundationCompat/FileFacts.swift`, `Quarantine.swift`), in the pinned `resourceValues(forKeys:)` and `setResourceValues(_:)`:

- **`contentType`**: a symbolic link is `public.symlink`; a directory is `public.folder`, or the declared package or bundle type of its extension (`.app`, `.rtfd`, the app's own document packages); a file is `UTType(filenameExtension:)` of its extension, the type made up for it when nothing declares it; a file without an extension is `public.data`, or `public.unix-executable` when it may be executed.
- **`isExecutable`**: as access(2) decides from the mode `lstat` reports (Docs/darwin-descriptors.md): the owner's execute bit for the owner. So a file is executable once `0o755` was set on it, and a new file or a `0o444` one is not.
- **`isPackage`** and **`isApplication`**: a directory whose extension is a declared package type's, and one whose type is an application's. A file is neither, whatever it is named.
- **`name`**: the item's name as the disk keeps it. Foundation gives the URL's spelling, which on a volume that ignores case can differ in its capitals.
- **`displayName(atPath:)`** of a directory named `.app` is without the extension.
- **The volume**: `volume`, `volumeName` (its label, or its drive letter when it has none), `volumeIsLocal`, and `volumeUUIDString`, a UUID made from the serial number Windows gave the file system when it was formatted, which stays with it as a Mac's does; nil for a network volume.
- **iCloud**: there is none, so nothing is ubiquitous, `ubiquityIdentityToken` is nil and `startDownloadingUbiquitousItem` fails, as for a Mac's user without iCloud.

**Where the answers travel.** Foundation's `URLResourceValues` cannot be made with values of one's own, and `isExecutable` and `isApplication` have no setter. A type of the layer's own under Foundation's name does not work either: a pin of `resourceValues(forKeys:)` that returns another type does not take Foundation's place (the return type is part of the signature), and every call is ambiguous. The one place the struct lets a caller put anything is its quarantine dictionary, which Windows Foundation never fills; the answers travel there under a private key, and the standard overlay pins the members that read them: `isExecutable`, `isApplication`, `quarantineProperties`, `allValues`. `isPackage` has a setter and is simply set. Code in `Sources/` reads `_wsuIsExecutable` and the like.

### Quarantine

Setting `quarantineProperties` marks the file as Windows marks a download, so that **Windows' own checks apply** (the shell's warning, SmartScreen, Office's protected view), and as a Mac does. Both marks are extended attributes, that is, named streams:

- `Zone.Identifier`: `[ZoneTransfer]`, `ZoneId=3` (the Internet zone), `ReferrerUrl` for `kLSQuarantineOriginURLKey` and `HostUrl` for `kLSQuarantineDataURLKey`.
- `com.apple.quarantine`: a Mac's text, `0081;<time, hexadecimal seconds>;<agent name>;<UUID>`, which Mac code looks for with `getxattr`.

Reading gives the agent's name and time from the second and the URLs from the first; the type is a web download when a URL is recorded, another download otherwise (a Mac keeps the type and the agent's bundle identifier in a database, not on the file). A file Windows itself marked (zone 3 or 4) reads as quarantined too, though `getxattr` finds no Mac attribute on it. Setting nil removes both. A read-only file cannot be marked (`NSFileWriteNoPermissionError`), as its streams cannot be written: LAD marks first and sets `0o444` after. On a volume without named streams marking succeeds and leaves nothing, as Windows' own downloads there carry no mark.

### A mode with group or other bits

`setAttributes([.posixPermissions: 0o444])` then `attributesOfItem` gave `0o600` in a private folder and `0o666` in the temporary folder: such a mode leaves the item its folder's list (Docs/darwin-descriptors.md), and the list says who may reach the folder, not what was asked. LAD reuses a staged copy only if it reads `0o444`, and its tests read `0o444` and `0o644` back. So a mode with group or other bits set through `FileManager` (`setAttributes`, `createFile`, `createDirectory`) is remembered when the lists give another: the extended attribute `wsu.mode` holds the mode asked for and the mode the lists gave at that moment, and `attributesOfItem` reports the first while the lists still give the second. `lstat`, `fstat` and `isExecutable` report what the lists give, always, so no check of privacy made through them changes. What an app can notice: `attributesOfItem` may say others cannot write a file (`0o644`) that the folder's list lets them write; it never says a private mode that is not one. The attribute goes with the file through a rename or a copy, and is lost when the file's streams are (below).

**Not covered:** `isAliasFile` (nil, as before; a shortcut is not reported as an alias), `typeIdentifier` and `localizedTypeDescription` (nil), `localizedName` of an application (with `.app`). `Data.write(to:)` over an existing file removes the file's streams on Windows, so a rewritten file loses its quarantine and its remembered mode, where a Mac keeps both.

Tests: `FoundationCompatTests.FileFactsTests`, `StandardOverlayTests.FileFactsPinsTests`, `StandardOverlayTests.VolumePinsTests`.

## Versions of a file

`NSFileVersion` keeps the versions an app adds itself, under `confstr`'s user folder (Docs/darwin-descriptors.md), by the item's path: an item that is moved leaves them behind. No version is ever in conflict, since only iCloud makes those. The item's presenters in the same process are told of versions added and removed. Tests: `FoundationCompatTests.FileVersionTests`.

## Run-loop sources and message ports

**`CFRunLoopSource`** (version 0, `Sources/CoreFoundation/RunLoopSource.swift`) performs on the run loops it was added to, once however often it was signalled. An app whose loop is the platform's never runs `RunLoop.main`, so a source of the main loop is performed from the main queue too.

**`CFMessagePort`** (`MessagePort.swift`, `MessagePipe.swift`) is a named pipe whose name carries the user, the session and the port's name, open to the user alone; a sender checks that the pipe's owner is the user. A port that exists already gives nil in another process and the same port in this one, and the name is free again when the port is invalidated or its process ends. The port's own threads take messages while its run loop is busy, so `CFMessagePortSendRequest` without a reply returns once the message is there, and a send timeout under a second counts as one second.
- `CFMessagePortCreateLocal` without a name, and `CFMessagePortSetName`, are not there.
- A receiver that invalidates its port while it answers gives the sender success and no data.

Tests: `CoreFoundationTests.MessagePortTests`, with a second process of its own.

## XML

`XMLParser` is Foundation's on a Mac; on Windows it is in `FoundationXML`, which `FoundationCompat` re-exports. Apple's parser stops at the first fatal error: the delegate hears of the error and of nothing after it, and `parse()` returns false. Windows Foundation's recovers and goes on (measured with Windows Foundation alone: `<svg><rect>`, `<svg><rect></svg>` and `<svg>` each report an error, then the rest of the document and its end, and `parse()` returns true), so a check of untrusted XML that refuses what does not parse, as LAD's of a library SVG, accepted it. The standard overlay pins `parse()` to `_wsuParse()` (`Sources/FoundationCompat/XMLParsing.swift`): while it runs, the parser's delegate is a relay that passes each event on until the first parse or validation error, that error included, and none after it, and the parse returns false. Not covered: `parserError` is Windows Foundation's, the last error rather than the first; and a delegate that reads the parser's `delegate` during the parse sees the relay. Tests: `StandardOverlayTests.XMLParserPinsTests`.

## The test environment

`Scripts/run-app-tests.ps1`:
- **`python3` on the shell's `PATH`.** When `WSU_VIRTUAL_EXECUTABLES` maps `/usr/bin/python3`, the run gets `bin\python3` in its own folder, a script (`#!/bin/sh`, `exec` of the mapped Python with the arguments), first on every test's `PATH`; Git's `sh` runs it by that bare name, as LAD's scenarios call it (`python3 - <<'PY'`). Before, `command -v python3` found nothing there. The Python it starts inherits the environment of whoever ran the shell, so a scenario run by a Mac's Python (LAD's fake Codex) passes on its site folder: Docs/process-and-sandbox.md, "A Mac's Python".
- **Reading a test's output** shares reading, writing and deletion: a process a test started may still hold the redirected stream while its job ends, which stopped a whole run once (`ReadAllText`: "being used by another process").

What a run of LAD's tests is given (`WSU_VIRTUAL_EXECUTABLES`, the Mac tools LAD's tests start, each a program of Git for Windows): `/bin/sh` is Git's `bin\sh.exe`; `/usr/bin/python3` a Python 3.12; `/usr/bin/true`, `/usr/bin/false`, `/bin/sleep` and `/usr/bin/unzip` Git's `usr\bin\true.exe`, `false.exe`, `sleep.exe` and `unzip.exe`. With `/usr/bin/unzip` so, `ProjectZIPTests/testStandardUnzipReadsGeneratedArchive` passes (2026-12-02): Git's `unzip` tests and extracts LAD's archive, given its path in Windows' form, as the launcher gives it. Git's `bin\sh.exe` is a launcher: it puts Git's `/usr/bin` first on the shell's `PATH` (which is how a scenario finds `sleep` and `cat` when LAD gives it `PATH=/usr/bin:/bin`), starts `usr\bin\sh.exe`, and keeps the standard streams open until that ends. So a shell that closes its output (`exec 1>&- 2>&-`) closes nothing its reader sees, and `AgentProcessPipesTests/testClosedStreamsDoNotEndLaterWaits` fails; `usr\bin\sh.exe` closes them (measured: the reader sees the end in 0.2 s, against the 5 s the command sleeps through the launcher), but finds no `/usr/bin` tools on such a `PATH`.

`WSU_LAD_UPSTREAM` has one meaning: LAD's `Sources/LAD`, as `SandboxProfileTests` and `RenderLADModifierTests` read it. `LADWorkerSandboxTests`, which read it as the checkout, takes the checkout as the folder two above it, and fails, rather than skips, when there is no `Engine/worker.py` there.

## Not covered

- A folder that is another process's working directory cannot be removed while that process runs (measured above); on a Mac it can. Windows opens a process's working directory itself, without sharing deletion, in the child; the launcher cannot ask otherwise. A removal is tried again for about two seconds ("Refused for a moment"), which covers a process that is ending, as in LAD's build folders; one that keeps running keeps its folder.
- `InputStream`, `OutputStream`, the C runtime's file calls; a folder cannot be renamed while a file inside it is open (Docs/darwin-descriptors.md, "Where Windows differs").
- An extended attribute's write is not atomic; names are compared without case.
- `nextEvent` in `.eventTracking` (above).
