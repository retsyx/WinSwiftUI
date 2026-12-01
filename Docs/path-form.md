# Paths as a Mac app sees them

The lead's design, 2026-11-30, as built in work package 2.8. Where the build departs from the design, the section says so and why.

## The problem

On a Mac every absolute path starts with `/`, and Mac code relies on it. LAD does in three places, each a real fault on Windows, where every path the shim gave out was `C:/…`:

- `RecentProjects.init` keeps a stored path only if `path.hasPrefix("/")`. Every recent project was dropped at launch.
- `ProjectSaveLocation.directory` uses the stored save location only if `path.hasPrefix("/")`. The user's choice was ignored.
- `CADAgentWorkspace.url` treats a path as absolute only if it starts with `/`. An absolute path the app gives an agent, and gets back, was appended to the workspace root: `<root>/C:/Users/…`. The descriptor walk below the root then failed, with "Workspace output directories must not contain symbolic links". This was the cause of 8 of LAD's test failures, and of agents' tool calls failing in the real app.

Other Mac code does the same: `path.first == "/"`, `components(separatedBy: "/")` with the first one empty, a root of `"/"`.

## The rule

**Every absolute path the shim gives app code starts with `/`: a drive path is written `/C:/Users/me/…`, forward slashes, the drive letter kept.** That is the file URL's own path (`file:///C:/Users/me/…`). A UNC path is `//server/share/…`, which starts with `/` already.

**Every place that takes a path from app code accepts that form, as well as the Windows forms it accepts today.**

`PATH` keeps its own form, `/c/Users/…` (`Docs/process-and-sandbox.md`). It is a list split on `:`, so its entries cannot contain one. Both forms are accepted wherever a path is.

### The conversion, both ways

Two functions are the whole of it. They are WSUDarwin's (`Sources/Darwin/PathForm.swift`), because Darwin's own calls need them and Darwin cannot import FoundationCompat; FoundationCompat re-exports WSUDarwin, so the rest of the general layer, and the pins, use the same two.

- `_wsuWin32Path(_:)`, for everything in `Sources/` that hands a path string to Win32 or to another program: a string that starts `/X:/` or `/X:\` (one ASCII letter) loses its first slash. Nothing else changes.
- `_wsuMacPath(_:)`, for everything that gives a path to app code: `X:\…` and `X:/…` become `/X:/…` with forward slashes, `/X:\…` gets forward slashes, `\\server\share\…` becomes `//server/share/…`. Anything else is returned as it is: a relative path, `C:` and `C:name` (relative to the drive's current directory), a Mac location such as `/usr/bin`, and a device name (`\\?\…`, `\\.\pipe\…`).

**One departure from the design.** The design has a string that is exactly `/X:` lose its first slash, giving `X:`. Built: it becomes `X:/`, the drive's root. Measured: Windows Foundation itself reads `/C:` as the root (`URL(fileURLWithPath: "/C:").path` is `C:/`, `absoluteString` `file:///C:/`), and `NSString.deletingLastPathComponent` of `/C:/Users` gives `/C:`, so `/C:` is what Mac code gets for the parent of a folder at a drive's root. `C:` alone means the drive's current directory to Win32, to a child's C runtime and to Python (`os.path.isabs("C:")` is false); `lstat("/C:")` would have reported the working directory. `DarwinTests.PathFormTests.testTheDriveAloneIsItsRoot` checks it.

## Measured in full

Windows Foundation, without the shim, given the same paths in three forms: Windows' own (`C:/…`), a Mac app's (`/C:/…`), and a Mac app's with Windows separators after the drive (`/C:\…`). The probe is `Scripts/path-form-probe.swift`, built with `swiftc` alone and run on this machine (Windows 11 build 26300, Swift 6.4.3); its header says how. It works in one folder of its own in the temporary directory and removes it, and runs each row in a child process of itself, so that a member that traps is a result. Folders are shortened: `…` is the probe's folder, `C:/…/exe` the folder of its executable, `C:\…\cwd` the working directory, `me` the user.

| Takes a path | Given `C:/…` | Given `/C:/…` | Given `/C:\…` |
| --- | --- | --- | --- |
| `fileExists(atPath:)` | true | true | true |
| `fileExists(atPath:isDirectory:)` | true, isDirectory true | true, isDirectory true | true, isDirectory true |
| `isReadableFile(atPath:)` | true | true | true |
| `isWritableFile(atPath:)` | true | true | true |
| `isDeletableFile(atPath:)` | true | true | true |
| `contentsOfDirectory(atPath:)` | [`a b`, `file.txt`, `sub`] | [`a b`, `file.txt`, `sub`] | [`a b`, `file.txt`, `sub`] |
| `contentsOfDirectory(at:includingPropertiesForKeys:)`, then `.path` | [`C:/…/dir/a b`, `C:/…/dir/file.txt`, `C:/…/dir/sub`] | [`C:/…/dir/a b`, `C:/…/dir/file.txt`, `C:/…/dir/sub`] | [`C:/…/dir/a b`, `C:/…/dir/file.txt`, `C:/…/dir/sub`] |
| `attributesOfItem(atPath:)[.size]` | `5` | `5` | `5` |
| `contents(atPath:)` | `hello` | `hello` | `hello` |
| `contentsEqual(atPath:andPath:)` | true | true | true |
| `enumerator(atPath:)` | [`a b`, `a b\space.txt`, `file.txt`, `sub`, `sub\inner.txt`] | [`a b`, `a b\space.txt`, `file.txt`, `sub`, `sub\inner.txt`] | [`a b`, `a b\space.txt`, `file.txt`, `sub`, `sub\inner.txt`] |
| `enumerator(at:includingPropertiesForKeys:)`, then `.path` | [`C:/…/dir/a b`, `C:/…/dir/a b/space.txt`, `C:/…/dir/file.txt`, `C:/…/dir/sub`, `C:/…/dir/sub/inner.txt`] | [`C:/…/dir/a b`, `C:/…/dir/a b/space.txt`, `C:/…/dir/file.txt`, `C:/…/dir/sub`, `C:/…/dir/sub/inner.txt`] | [`C:/…/dir/a b`, `C:/…/dir/a b/space.txt`, `C:/…/dir/file.txt`, `C:/…/dir/sub`, `C:/…/dir/sub/inner.txt`] |
| `subpathsOfDirectory(atPath:)` | [`a b`, `a b/space.txt`, `file.txt`, `sub`, `sub/inner.txt`] | [`a b`, `a b/space.txt`, `file.txt`, `sub`, `sub/inner.txt`] | [`a b`, `a b/space.txt`, `file.txt`, `sub`, `sub/inner.txt`] |
| `subpaths(atPath:)` | [`a b`, `a b/space.txt`, `file.txt`, `sub`, `sub/inner.txt`] | [`a b`, `a b/space.txt`, `file.txt`, `sub`, `sub/inner.txt`] | [`a b`, `a b/space.txt`, `file.txt`, `sub`, `sub/inner.txt`] |
| `displayName(atPath:)` | `file.txt` | `file.txt` | `file.txt` |
| `componentsToDisplay(forPath:)` | [`/`, `C:`, `Users`, `me`, …] | [`/`, `C:`, `Users`, `me`, …] | [`/`, `C:`, `Users`, `me`, …] |
| `createDirectory(atPath:withIntermediateDirectories:)` | true | true | true |
| `createFile(atPath:contents:)` | true | true | true |
| `copyItem(atPath:toPath:)` | `hello` | `hello` | `hello` |
| `copyItem(at:to:)`, a folder | [`a b`, `file.txt`, `sub`] | [`a b`, `file.txt`, `sub`] | [`a b`, `file.txt`, `sub`] |
| `moveItem(atPath:toPath:)` | true | true | true |
| `removeItem(atPath:)` | `removed` | `removed` | `removed` |
| `replaceItemAt(_:withItemAt:)` | traps (exit 1d) | | |
| `setAttributes([.modificationDate:], ofItemAtPath:)` | true | true | true |
| `createSymbolicLink(atPath:withDestinationPath:)` | throws NSCocoaErrorDomain 512 | throws NSCocoaErrorDomain 512 | throws NSCocoaErrorDomain 512 |
| `destinationOfSymbolicLink(atPath:)`, a junction to `dir` | `C:\…\dir` | `C:\…\dir` | `C:\…\dir` |
| `URL.resolvingSymlinksInPath()` through a junction to `dir`, `path` | `C:/…/dir/sub` | `C:/…/dir/sub` | `C:/…/dir/sub` |
| `NSString.resolvingSymlinksInPath` through a junction to `dir` | `C:\…\dir/sub` | `C:\…\dir/sub` | `C:\…\dir/sub` |
| `changeCurrentDirectoryPath(_:)`, then `currentDirectoryPath` | true, `C:\…\dir` | true, `C:\…\dir` | true, `C:\…\dir` |
| `Data(contentsOf: URL(fileURLWithPath:))` | `hello` | `hello` | `hello` |
| `NSData(contentsOfFile:)` | `hello` | `hello` | `hello` |
| `String(contentsOfFile:encoding:)` | `space` | `space` | `space` |
| `Data.write(to:)` | true | true | true |
| `String.write(toFile:atomically:encoding:)` | true | true | true |
| `FileHandle(forReadingAtPath:)` | true | true | true |
| `FileHandle(forWritingAtPath:)` | true | true | true |
| `FileHandle(forReadingFrom:)` | true | true | true |
| `InputStream(fileAtPath:)`, opened | read 5 | read 5 | read 5 |
| `Bundle(path:)`, then `bundlePath` | `C:/…/dir` | `C:/…/dir` | `C:/…/dir` |
| `Bundle(path:)`, then `path(forResource:ofType:)` | `C:/…/dir/file.txt` | `C:/…/dir/file.txt` | `C:/…/dir/file.txt` |
| `URL(fileURLWithPath:)`, `absoluteString` | `file:///C:/…/dir/a%20b/` | `file:///C:/…/dir/a%20b/` | `file:///C:/…/dir/a%20b/` |
| `URL(fileURLWithPath:)`, `path` | `C:/…/dir/a b` | `C:/…/dir/a b` | `C:/…/dir/a b` |
| `URL(fileURLWithPath:)`, `path(percentEncoded: false)` | `/C:/…/dir/a b/` | `/C:/…/dir/a b/` | `/C:/…/dir/a b/` |
| `URL(fileURLWithPath:)`, `path(percentEncoded: true)` | `/C:/…/dir/a%20b/` | `/C:/…/dir/a%20b/` | `/C:/…/dir/a%20b/` |
| `URL(fileURLWithPath:)`, `relativePath` | `C:/…/dir/a b` | `C:/…/dir/a b` | `C:/…/dir/a b` |
| `URL(fileURLWithPath:)`, `pathComponents` | [`/`, `C:`, `Users`, `me`, …] | [`/`, `C:`, `Users`, `me`, …] | [`/`, `C:`, `Users`, `me`, …] |
| `URL(fileURLWithPath:)`, `lastPathComponent` | `a b` | `a b` | `a b` |
| `URL(fileURLWithPath:)`, `hasDirectoryPath` (an existing folder) | true | true | true |
| `URL(fileURLWithPath:)` ==  the same URL from `C:/…` | true | true | true |
| `URL(fileURLWithPath:isDirectory: true)`, `path` | `C:/…/dir` | `C:/…/dir` | `C:/…/dir` |
| `URL(fileURLWithPath: "sub", relativeTo:)`, `path` | `C:/…/dir/sub` | `C:/…/dir/sub` | `C:/…/dir/sub` |
| `URL(fileURLWithPath: "sub", relativeTo:)`, `relativePath` | `sub` | `sub` | `sub` |
| `URL(fileURLWithPath:relativeTo:)`, an absolute path | `C:/…/dir/sub` | `C:/…/dir/sub` | `C:/…/dir/sub` |
| `URL(filePath:)`, `path` | `C:/…/dir` | `C:/…/dir` | `C:/…/dir` |
| `URL(string: "file://" + path)`, `path` | `C:/…/dir` | `C:/…/dir` | `/C:\…/dir` |
| `appendingPathComponent("x/y")`, `path` | `C:/…/dir/x/y` | `C:/…/dir/x/y` | `C:/…/dir/x/y` |
| `appending(path: "x")`, `path` | `C:/…/dir/x` | `C:/…/dir/x` | `C:/…/dir/x` |
| `deletingLastPathComponent()`, `path` | `C:/…/dir` | `C:/…/dir` | `C:/…/dir` |
| `deletingLastPathComponent()` up to the drive, `path` | `C:/`, components [`/`, `C:`], once more `/` | `C:/`, components [`/`, `C:`], once more `/` | `C:/`, components [`/`, `C:`], once more `/` |
| `standardized`, `path` (with `..`) | `C:/…/dir/a b` | `C:/…/dir/a b` | `C:/…/dir/a b` |
| `standardizedFileURL`, `path` | `C:/…/dir/sub` | `C:/…/dir/sub` | `C:/…/dir/sub` |
| `resolvingSymlinksInPath()`, `path` | `C:/…/dir/sub` | `C:/…/dir/sub` | `C:/…/dir/sub` |
| `checkResourceIsReachable()` | true | true | true |
| `resourceValues(forKeys: [.isDirectoryKey])` | true | true | true |
| `withUnsafeFileSystemRepresentation` | `C:\…\dir\sub` | `C:\…\dir\sub` | `C:\…\dir\sub` |
| `FileManager.fileSystemRepresentation(withPath:)` | `C:\…\dir\sub` | `C:\…\dir\sub` | `C:\…\dir\sub` |
| `FileManager.string(withFileSystemRepresentation:length:)` of `C:/…` text | `C:/…/dir` | `/C:/…/dir` | `/C:\…/dir` |
| `NSString.isAbsolutePath` | true | true | true |
| `NSString.standardizingPath` | `C:/…/dir/sub` | `C:/…/dir/sub` | `C:/…/dir/sub` |
| `NSString.resolvingSymlinksInPath` | `C:/…/dir/sub` | `/C:/…/dir/sub` | `/C:\…/dir/sub` |
| `NSString.expandingTildeInPath` | `C:/…/dir` | `/C:/…/dir` | `/C:\…/dir` |
| `NSString.appendingPathComponent("x")` | `C:/…/x` | `/C:/…/x` | `/C:\…/x` |
| `NSString.deletingLastPathComponent` | `C:/…` | `/C:/…` | `/C:\…` |
| `NSString.deletingLastPathComponent` of the drive | `C:` then `` | `/C:` then `/` | `/C:` then `/` |
| `NSString.lastPathComponent` | `file.txt` | `file.txt` | `file.txt` |
| `NSString.pathComponents` | [`C:`, `Users`, `me`, …] | [`/`, `C:`, `Users`, …] | [`/`, `C:\…`, `dir`, …] |
| `NSString.pathExtension` | `txt` | `txt` | `txt` |
| `NSString.deletingPathExtension` | `C:/…/dir/file` | `/C:/…/dir/file` | `/C:\…/dir/file` |
| `NSString.appendingPathExtension("x")` | `C:/…/dir/file.x` | `/C:/…/dir/file.x` | `/C:\…/dir/file.x` |
| `NSString.fileSystemRepresentation` | `C:\…\dir` | `C:\…\dir` | `C:\…\dir` |
| `NSString.path(withComponents:)` of `pathComponents` | `C:/…/dir` | `/C:/…/dir` | `/C:\…/dir` |

| Gives a path | Gives |
| --- | --- |
| `NSTemporaryDirectory()` | `C:\Users\me\AppData\Local\Temp\` |
| `NSHomeDirectory()` | `C:\Users\me` |
| `NSHomeDirectoryForUser(nil)` | `C:\Users\me` |
| `NSSearchPathForDirectoriesInDomains(.cachesDirectory, .userDomainMask, true)` | [`C:/Users/me/AppData/Local/Temp`] |
| `FileManager.currentDirectoryPath` | `C:\…\cwd` |
| `FileManager.temporaryDirectory.path` | `C:/Users/me/AppData/Local/Temp` |
| `FileManager.homeDirectoryForCurrentUser.path` | `C:/Users/me` |
| `urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path` | `C:/Users/me/AppData/Local` |
| `ProcessInfo.environment["HOME"]`, `["TMPDIR"]` | nil, nil |
| `ProcessInfo.arguments[0]` | `C:\…\exe\path-form-probe.exe` |
| `CommandLine.arguments[0]` | `C:\…\exe\path-form-probe.exe` |
| `Bundle.main.bundlePath` | `C:/…/exe` |
| `Bundle.main.bundleURL.path` | `C:/…/exe` |
| `Bundle.main.resourcePath` | `C:/…/exe` |
| `Bundle.main.executablePath` | `C:/…/exe/path-form-probe.exe` |
| `Bundle.main.executableURL?.path` | `C:/…/exe/path-form-probe.exe` |
| `Bundle.main.privateFrameworksPath` | `C:/…/exe/Frameworks` |
| `Bundle.main.builtInPlugInsPath` | `C:/…/exe/PlugIns` |
| `Bundle.main.sharedSupportPath` | `C:/…/exe/SharedSupport` |
| `URL(fileURLWithPath: "C:\\")`, `path` | `C:/` |
| `URL(fileURLWithPath: "/C:")`, `path`, `absoluteString` | `C:/`, `file:///C:/` |
| `URL(fileURLWithPath: "/C:/")`, `path` | `C:/` |
| `URL(fileURLWithPath: "c:/windows")`, `path` | `c:/windows` |
| `URL(fileURLWithPath: "/c:/windows")`, `path` | `c:/windows` |
| `URL(fileURLWithPath: "\\\\server\\share\\x")`, `path`, `absoluteString` | `//server/share/x`, `file:////server/share/x` |
| `URL(fileURLWithPath: "//server/share/x")`, `path`, `absoluteString` | `//server/share/x`, `file:////server/share/x` |
| `URL(fileURLWithPath: "/usr/bin/env")`, `path`, `absoluteString` | `/usr/bin/env`, `file:///usr/bin/env` |
| `URL(fileURLWithPath: "relative/x")`, `path` | `C:/…/cwd/relative/x` |
| `NSString("/C:").isAbsolutePath`, `"/usr"`, `"C:"`, `"C:x"` | true, true, true, true |
| `NSString("~/x").expandingTildeInPath` | `C:\Users\me/x` |
| `NSString("/C:/Users").deletingLastPathComponent`, twice | `/C:`, `/` |
| `fileExists(atPath: "/C:")`, `"/C:/"`, `"C:"` | true, true, true |

What follows from it:

- **Every path-taking member accepts all three forms**, with the same result: `FileManager`'s reading and writing members, `Data`, `NSData`, `String`, `FileHandle`, `InputStream`, `Bundle(path:)`, `URL(fileURLWithPath:)` (the URL is equal whichever form made it), `relativeTo:`, `appendingPathComponent`, `standardized`, `resolvingSymlinksInPath()`, `checkResourceIsReachable`, `resourceValues`, `withUnsafeFileSystemRepresentation`, and `NSString`'s members. Nothing in Foundation needs a pin to take the Mac form.
- **Foundation's `URL.path` drops the slash**, and so does `relativePath`: they give `C:/…`. Both are pinned.
- **`path(percentEncoded:)` gives the Mac form already**, `/C:/…/a b/`, with a trailing slash for a folder as on a Mac. Not pinned.
- **`pathComponents`** is `["/", "C:", …]` already, as a Mac's begins with `"/"`. Not pinned.
- **The lookups give Windows' form, some with backslashes**: `NSTemporaryDirectory()` and `NSHomeDirectory()` (`C:\Users\me…`), `currentDirectoryPath` (backslashes), `NSSearchPathForDirectoriesInDomains`, `Bundle`'s paths, `ProcessInfo.arguments[0]`. All pinned except `CommandLine.arguments` (below).
- **`destinationOfSymbolicLink` gives backslashes**, `C:\…\dir`. Pinned.
- **`NSString`'s members keep the form they are given**, except three: `standardizingPath` drops the slash (`/C:/…` gives `C:/…`); `expandingTildeInPath` writes the home directory with backslashes before a rest with slashes (`C:\Users\me/x`); `resolvingSymlinksInPath`, through a junction, gives the resolved part with backslashes (`C:\…\dir/sub`). Those three are pinned. `appendingPathComponent`, `deletingLastPathComponent`, `deletingPathExtension`, `appendingPathExtension` and `path(withComponents:)` keep the Mac form when given it, and are not.
- **`replaceItemAt(_:withItemAt:)` traps in Windows Foundation**, whatever the form ("not yet implemented"). LAD calls it (`ProjectAutosaveStore`); it is a gap of its own, not of the path form.
- **`enumerator(atPath:)` gives relative paths with backslashes** (`a b\space.txt`), where `subpathsOfDirectory(atPath:)` and `subpaths(atPath:)` give `a b/space.txt`. A separator matter, not an absolute path; not pinned (LAD does not use it).
- **`Bundle.path(forResource:ofType:inDirectory:)`, the class method, traps** in Windows Foundation. Not pinned: a pin would only move the trap.
- Python and Node on Windows cannot open the Mac form (measured with the system's Python 3.12 and Node 20): Python's `open("/C:/…")` fails with `EINVAL`, and `pathlib.Path("/C:/…").is_absolute()` is false; Node resolves it to `C:\C:\…`. Hence the launcher's rule for children, the LAD worker's shim, and the limit at the end of this document.

## What gives out paths, and is pinned in app modules

Through the standard overlay (`Overlay/Standard/FoundationPins.swift`, `DarwinPins.swift`), forwarding to FoundationCompat (`Sources/FoundationCompat/PathForm.swift`, `DirectoryLookups.swift`). Each gives an absolute drive or UNC path in the Mac form and anything else as Foundation gives it. Code in `Sources/` keeps Windows Foundation's form, which Win32 takes.

| Pinned | Forwards to | Note |
| --- | --- | --- |
| `URL.path`, `URL.relativePath` | `_wsuPath`, `_wsuRelativePath` | File URLs only; a path relative to a base stays relative |
| `NSTemporaryDirectory()`, `NSHomeDirectory()` | `_wsuNSTemporaryDirectory()`, `_wsuNSHomeDirectory()` | Also in the disk's spelling (2.7B); the temporary directory keeps a Mac's trailing slash |
| `NSHomeDirectoryForUser(_:)`, `NSSearchPathForDirectoriesInDomains` | `_wsuNSHomeDirectoryForUser`, `_wsuNSSearchPathForDirectoriesInDomains` | In the disk's spelling too |
| `FileManager.currentDirectoryPath`, `changeCurrentDirectoryPath(_:)` | `_wsuCurrentDirectoryPath`, `_wsuChangeCurrentDirectoryPath` | The second only so that it takes the POSIX drive form too |
| `FileManager.destinationOfSymbolicLink(atPath:)` | `_wsuDestinationOfSymbolicLink` | A relative destination as the link holds it |
| `Bundle`'s `bundlePath`, `resourcePath`, `executablePath`, `privateFrameworksPath`, `sharedFrameworksPath`, `sharedSupportPath`, `builtInPlugInsPath`, `path(forAuxiliaryExecutable:)`, `path(forResource:ofType:)` and its `inDirectory:` and `forLocalization:` forms, `paths(forResourcesOfType:inDirectory:)` and its `forLocalization:` form | `_wsu…` of the same name | |
| `NSString.standardizingPath`, `resolvingSymlinksInPath`, `expandingTildeInPath` | `_wsuStandardizingPath`, `_wsuResolvingSymlinksInPath`, `_wsuExpandingTildeInPath` | `~` expands to `NSHomeDirectory()` as pinned |
| `ProcessInfo.arguments` | `_wsuArguments` | The first, the program's own path; the rest are what it was given |
| `ProcessInfo.environment` | `_wsuEnvironment` | `PATH` in POSIX form as before; `HOME` and `TMPDIR`, when set, in the Mac form |
| `getcwd` | `Darwin.getcwd` | The C runtime declares one with an `Int32` size, so it is pinned in both signatures |

Not a pin, but FoundationCompat's own: `NSString.abbreviatingWithTildeInPath`, which Windows Foundation lacks, recognises the home directory in either form, in Windows' spelling and the disk's, and writes what follows `~` with forward slashes. `Process.launchPath` and `Process.currentDirectoryPath`, the shim's own `Process`, give the Mac form.

The Darwin layer: `realpath` gives the Mac form (`/C:/Users/me/…`: long names, the disk's case, an upper-case drive letter). `getcwd` and `mkdtemp`, which WSUDarwin did not have, are added: `getcwd` gives the Mac form; `mkdtemp` makes a private (`0700`) directory and returns its template, changed in place, in the form the template was written in (a template made from `NSTemporaryDirectory()` is in the Mac form). Every Darwin call that takes a path reads it through `windowsPath`, which is `_wsuWin32Path`.

Not pinned, with the reason:

- `CommandLine.arguments`: the standard library's, an enumeration's static property; `ProcessInfo.arguments` is the Foundation spelling, and is pinned. LAD uses neither.
- `withUnsafeFileSystemRepresentation` and `fileSystemRepresentation`: they give the system's own representation (`C:\…`) for a system call, and every Darwin call takes it.
- `enumerator(atPath:)`'s relative paths with backslashes, and the two traps above.
- `ProcessInfo.environment`'s other variables (`LAD_ROOT` and the like): whatever the parent set; `URL(fileURLWithPath:)` takes any form.

## What takes paths from app code, and accepts the form

- **Foundation**: measured above; every member LAD uses.
- **Everything in `Sources/` that hands a path string to Win32 or to another program** goes through `_wsuWin32Path`, directly or through `_wsuWindowsPath` (which also turns the POSIX drive form `/c/…` into `C:/…`) or Darwin's `windowsPath`:
  - Darwin: `open`, `openat`, `lstat`, `mkdirat`, `unlinkat`, `rename`, `renameat`, `renamex_np`, `mkfifo` and the FIFO lookups, `realpath`, `copyfile`, `getxattr`, `setxattr`, `_wsuChangeMode`, `mkdtemp`.
  - FoundationCompat's `FileManager` members behind pins: `_wsuCreateDirectory` (both), `_wsuCreateFile`, `_wsuSetAttributes`, `_wsuAttributesOfItem`, `_wsuFileExists` (both), `_wsuIsExecutableFile`, `_wsuChangeCurrentDirectoryPath`, `_wsuDestinationOfSymbolicLink`; the lookups' `_wsuCanonicalSpelling(ofPath:)`.
  - `Process`: the executable (`ProcessLaunch.resolve`), `sandbox-exec`'s `-f` profile, the current directory, every argument (`ProcessLaunch.windowsArguments`), every environment value but `PATH`'s (`ProcessLaunch.windowsValues`), `TMPDIR` to `TEMP` and `TMP`, `HOME` to `USERPROFILE`, `PATH` (`SearchPath`), FIFO arguments (`replacingFIFOs`).
  - The sandbox profile: `-D` parameters and literal paths in `subpath`, `literal` and `process-exec` rules (`SandboxProfile.windowsLocation`), and the `home` of a virtual environment's `pyvenv.cfg`.
  - What reaches Win32 in `Sandbox.swift`, `ProcessLaunch.finalPath` and `Process.create` has already been through one of those.
- **Outside FoundationCompat and Darwin**, the general layer takes path strings from apps in two places, both AppKit's: `NSWorkspace.selectFile(_:inFileViewerRootedAtPath:)` hands `fullPath` to `Platform.revealInFileManager`, and `NSWorkspace.icon(forFile:)` hands it to `Platform.makeFileIcon(forPath:)`, unconverted. They are for the AppKit package (below). Everything else there takes URLs, and reads them with Foundation's `.path`, which is Windows' form inside `Sources/`.

### A child process is a Windows program

An argument, or an environment value, that is exactly `/X:` or starts with `/X:/` or `/X:\` (one ASCII letter) is passed without its first slash (`/X:` as `X:/`). Such a string cannot be a Windows path in any other reading, because `:` cannot appear in a file name. That is how LAD's `--request` and `--output` arguments, its worker's script path, its `HOME`, `TMPDIR`, `MPLCONFIGDIR`, `XDG_CACHE_HOME` and `LAD_MODEL_OUTPUT`, and the agents' `LAD_WORKSPACE` reach their programs. An inherited environment that holds such a value (the app set one in its own) is passed explicitly, converted.

Only a whole argument is converted: `--output=/C:/…` and `KEY=/C:/…` are passed as they are. `sandbox-exec`'s `-D KEY=VALUE` parameters are read by the launcher itself (above), and never reach the child.

`PATH` keeps its own translation. An app that joins a `PATH` from URLs' paths, as LAD does for its agents (`executable.deletingLastPathComponent().path + ":" + …`), now joins `/C:/Users/me/.local/bin`, which the split on `:` cuts into `/C` and `/Users/me/.local/bin`; a slash and one letter followed by a piece that starts with a slash is put together again, as a one-letter piece already was. (`/c` alone is the POSIX form of drive C's root; a `PATH` that names that root and then a Mac location, `/c:/usr/bin`, is now read as the one path `C:/usr/bin`, which does not exist.)

## LAD's worker (app-specific, in `Apps/LAD/Runtime`)

`Apps/LAD/Runtime/shims/lad_worker_paths.py`, installed by `sitecustomize.py` in LAD's worker (`worker.py` with `script.sb` beside it) and nowhere else:

- `__fspath__` and `__str__` keep `C:/…`, which Python and every library the worker uses open (as before).
- **The worker's own JSON is written in the Mac form**: `json.dumps` and `json.dump`, when called from the worker's own file, write a string value that is an absolute drive path (`C:/…`, `C:\…`) as `/C:/…`, and a UNC path as `//server/share/…`. That is `result.json` (`brepPath`, `stepPath`), `error.json` and the replies of `--serve`. A module the worker loads, and every other program, writes JSON as Python does. Keys and text that merely contains a path are left alone.
- **pathlib reads the Mac form**, which the design did not list and LAD needs: in `--serve` the app hands the worker `{"request": …, "output": …}` on its standard input, inside JSON, where the launcher's argument rule cannot reach; read the usual way, `/C:/…` is a folder called `C:` at the root of the current drive. `PureWindowsPath("/C:/x")` is now `PureWindowsPath("C:/x")`, and `/C:` is the drive's root. LAD's agent server (`agent_server.py` with `agent-tools.json` beside it) gets this reading alone: it reads the paths of the images the app renders for an agent (`image_path`) from the app's JSON, and would otherwise refuse them as outside the workspace.

Tested by `Apps/LAD/Runtime/tests/test_shims.py` (`WorkerPathTests`) on an installed runtime, and by LAD's engine tests and its Swift tests with the runtime installed.

## What it does not change, and what it costs

- Paths shown to the user: a full path reads `/C:/Users/me/…`, and one under the home directory still abbreviates to `~/…`. Accepted.
- A path stored before this change, as `C:/…`, is still not taken by LAD's `hasPrefix("/")` checks. Such paths were already being dropped.
- Code in `Sources/`, which is not an app module, sees Windows Foundation's form, as it does today.
- **Paths an app writes into text for another program reach it in the Mac form**, which a Windows program cannot open (measured above). The launcher converts arguments and environment values; it does not see the contents of files, pipes or JSON. In LAD:
  - the configuration of its fake agents in LAD's tests, base64 JSON inside a `#!/usr/bin/python3` script, read by the system's Python (`FakeCodex`);
  - Claude Code's MCP server configuration, JSON in an argument (`ClaudeCodeJob`: `{"command": python, "args": [server.path, "--workspace", workspace.path]}`);
  - Codex's app server, JSON-RPC on its standard input (`CodexAppServerJob`: `cwd`, `writableRoots`);
  - the task text LAD gives an agent (`TASK WORKSPACE: /C:/…`), and the paths in tool results, which an agent may open with its own file tools.

  - the text of a CAD program, when it holds an absolute path: the worker runs it in Python, whose `open("/C:/…")` fails with `EINVAL`. LAD's own tests write the path of a file the sandbox must refuse into a program this way (`EngineServiceTests.sandboxProbe`), and get `OSError` where they expect `PermissionError`.

  LAD's own worker and agent server read the form where pathlib does (above). The rest is not handled; the package's report lists each, its effect on LAD's tests, and what could be done.
