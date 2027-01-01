# Paths as a Mac app sees them

The lead's design, 2026-11-30, as built in work packages 2.8 and 2.8B, which merge together. Where the build departs from the design, the section says so and why.

The principle: **the Mac form inside the app, Windows' form at every boundary to a Windows program.** 2.8 gives app code the Mac form and takes it back everywhere; 2.8B converts it back to Windows' form wherever a path leaves for another program: in arguments and environment values, whole or embedded (the launcher), in the messages LAD writes to its agents (LAD's adapter), and in what LAD's agent server returns to an agent (LAD's runtime).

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

Three functions are the whole of it. They are WSUDarwin's (`Sources/Darwin/PathForm.swift`), because Darwin's own calls need them and Darwin cannot import FoundationCompat; FoundationCompat re-exports WSUDarwin, so the rest of the general layer, and the pins, use the same ones.

- `_wsuWin32Path(_:)`, for everything in `Sources/` that hands a path to Win32: a string that starts `/X:/` or `/X:\` (one ASCII letter) loses its first slash (`_wsuWin32DrivePath`, which code that compares paths as text uses alone), and since 2.9 a path in a Mac's `/tmp` is the same path in the user's temporary folder (below, "A Mac's /tmp"), and a path in one of a Mac's own applications (`/System/Applications/TextEdit.app`) is in the bundle of the program that plays its part (Docs/applications.md, "A Mac's applications"). Nothing else changes.
- `_wsuWin32Text(_:)`, for a text that goes to another program and may hold paths anywhere in it: every argument and environment value the launcher passes a child, and the messages an adapter converts (below). The rule:
  - An occurrence of `/X:`, X one ASCII letter, followed by `/`, `\` or the end of the text, is a path in the Mac form when its `/` is at the start of the text or follows whitespace (space, tab, line feed, carriage return, vertical tab, form feed), `"`, `'`, `=`, `,`, `(`, `[`, `{` or `:`.
  - Such an occurrence loses its `/`. At the end of the text, `/X:` becomes `X:/`, as `_wsuWin32Path` reads it. The separator after the drive belongs to the path, and is not the start of another, though it follows a colon: `list:/C:/a:/D:/b` is `list:C:/a:D:/b`.
  - JSON's escaped slash counts as a slash: `\/X:` followed by `\/` (or `/`, `\`, the end) loses its `\/` when the character before the `\` is one of those. JSON written with `.withoutEscapingSlashes` has plain slashes and is covered by the first rule.
  - A `/` that follows a letter, a digit, another `/` or anything else not listed is left alone: `file:///C:/x`, `http://host/C:/x`, `a/C:/x` do not change. Nothing else in the text changes.
  - Since 2.9, for what the launcher passes a child (`includingTemporaryFolder`), a path in a Mac's `/tmp`, under a narrower condition: its `/` is the start of the text or comes directly after `=` (below, "A Mac's /tmp"). The messages an adapter converts keep `/tmp` as written.
  - Examples, from `DarwinTests.PathFormTests.testAPathEmbeddedInATextLosesItsFirstSlash`: `{"command":"/C:/rt/python","args":["/C:/LAD/agent_server.py","--workspace","/C:/ws"]}` becomes `{"command":"C:/rt/python","args":["C:/LAD/agent_server.py","--workspace","C:/ws"]}`; `{"cwd":"\/C:\/Users\/me"}` becomes `{"cwd":"C:\/Users\/me"}`; `--output=/C:/out` becomes `--output=C:/out`; `'/C:/a b'` becomes `'C:/a b'`; `list:/C:/a:/D:/b` becomes `list:C:/a:D:/b`; `TASK WORKSPACE: /C:/ws` becomes `TASK WORKSPACE: C:/ws`.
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
- **`replaceItemAt(_:withItemAt:)` traps in Windows Foundation**, whatever the form ("not yet implemented"). LAD calls it (`ProjectAutosaveStore`); it is a gap of its own, not of the path form. Since 2.10 it is pinned (Docs/mac-file-semantics.md, "Replacing an item"), and takes every form, `/tmp` included.
- **`enumerator(atPath:)` gives relative paths with backslashes** (`a b\space.txt`), where `subpathsOfDirectory(atPath:)` and `subpaths(atPath:)` give `a b/space.txt`. Since it was pinned for long paths (Docs/mac-file-semantics.md, "Long paths"), it gives them with `/`, as a Mac does.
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
| `ProcessInfo.environment` | `_wsuAppEnvironment` (`_wsuEnvironment`) | `PATH` in POSIX form as before; `HOME` and `TMPDIR`, when set, in the Mac form; `HOME` the home `CFFIXED_USER_HOME` fixes, when that is set (Docs/mac-file-semantics.md) |
| `URL.standardizedFileURL`, `URL.resolvingSymlinksInPath()` | `_wsuStandardizedFileURL`, `_wsuResolvingSymlinksInPath()` | Windows Foundation's lose the slash of a drive's root, and `file:///C:/` becomes `C:` in the working directory |
| `getcwd` | `Darwin.getcwd` | The C runtime declares one with an `Int32` size, so it is pinned in both signatures |

Not a pin, but FoundationCompat's own: `NSString.abbreviatingWithTildeInPath`, which Windows Foundation lacks, recognises the home directory in either form, in Windows' spelling and the disk's, and writes what follows `~` with forward slashes. `Process.launchPath` and `Process.currentDirectoryPath`, the shim's own `Process`, give the Mac form.

The Darwin layer: `realpath` gives the Mac form (`/C:/Users/me/…`: long names, the disk's case, an upper-case drive letter). `getcwd` and `mkdtemp`, which WSUDarwin did not have, are added: `getcwd` gives the Mac form; `mkdtemp` makes a private (`0700`) directory and returns its template, changed in place, in the form the template was written in (a template made from `NSTemporaryDirectory()` is in the Mac form). Every Darwin call that takes a path reads it through `windowsPath`, which is `_wsuWin32Path`, and hands Win32 the extended-length form made from it (`_wsuExtendedPath`, Docs/mac-file-semantics.md, "Long paths").

Not pinned, with the reason:

- `CommandLine.arguments`: the standard library's, an enumeration's static property; `ProcessInfo.arguments` is the Foundation spelling, and is pinned. LAD uses neither.
- `withUnsafeFileSystemRepresentation` and `fileSystemRepresentation`: they give the system's own representation (`C:\…`) for a system call, and every Darwin call takes it.
- The two traps above.
- `ProcessInfo.environment`'s other variables (`LAD_ROOT` and the like): whatever the parent set; `URL(fileURLWithPath:)` takes any form.

## What takes paths from app code, and accepts the form

- **Foundation**: measured above; every member LAD uses.
- **Everything in `Sources/` that hands a path string to Win32 or to another program** goes through `_wsuWin32Path`, directly or through `_wsuWindowsPath` (which also turns the POSIX drive form `/c/…` into `C:/…`) or Darwin's `windowsPath`:
  - Darwin: `open`, `openat`, `lstat`, `mkdirat`, `unlinkat`, `rename`, `renameat`, `renamex_np`, `mkfifo` and the FIFO lookups, `realpath`, `copyfile`, `getxattr`, `setxattr`, `removexattr`, `listxattr`, `_wsuChangeMode`, `mkdtemp`.
  - FoundationCompat's `FileManager` members behind pins: `_wsuCreateDirectory` (both), `_wsuCreateFile`, `_wsuSetAttributes`, `_wsuAttributesOfItem`, `_wsuFileExists` (both), `_wsuIsExecutableFile`, `_wsuChangeCurrentDirectoryPath`, `_wsuDestinationOfSymbolicLink`; the lookups' `_wsuCanonicalSpelling(ofPath:)`.
  - `Process`: the executable (`ProcessLaunch.resolve`), `sandbox-exec`'s `-f` profile, the current directory, every argument (`ProcessLaunch.windowsArguments`), every environment value but `PATH`'s (`ProcessLaunch.windowsValues`), `TMPDIR` to `TEMP` and `TMP`, `HOME` to `USERPROFILE`, `PATH` (`SearchPath`), FIFO arguments (`replacingFIFOs`).
  - The sandbox profile: `-D` parameters and literal paths in `subpath`, `literal` and `process-exec` rules (`SandboxProfile.windowsLocation`), and the `home` of a virtual environment's `pyvenv.cfg`.
  - What reaches Win32 in `Sandbox.swift`, `ProcessLaunch.finalPath` and `Process.create` has already been through one of those.
- **Outside FoundationCompat and Darwin**, the general layer takes path strings from apps in two places, both AppKit's: `NSWorkspace.selectFile(_:inFileViewerRootedAtPath:)` hands `fullPath` to `Platform.revealInFileManager`, and `NSWorkspace.icon(forFile:)` hands it to `Platform.makeFileIcon(forPath:)`, unconverted. They are for the AppKit package (below). Everything else there takes URLs, and reads them with Foundation's `.path`, which is Windows' form inside `Sources/`.

### A child process is a Windows program

Every argument and every environment value but `PATH`'s goes through `_wsuWin32Text` (2.8B): a path in the Mac form loses its first slash wherever it is in the string, by the rule above. A whole argument `/C:/…` becomes `C:/…`, as in 2.8; an embedded one does too: `--output=/C:/…`, `KEY=/C:/…`, a prompt that names a folder, a JSON configuration passed in one argument. That is how LAD's `--request` and `--output` arguments, its worker's script path, its `HOME`, `TMPDIR`, `MPLCONFIGDIR`, `XDG_CACHE_HOME` and `LAD_MODEL_OUTPUT`, the agents' `LAD_WORKSPACE`, Claude Code's `--mcp-config` (`{"mcpServers":{"lad":{"command":…,"args":[…agent_server.py,"--workspace",…]}}}`, whose `command` Node could not spawn in the Mac form) and its `--append-system-prompt` reach their programs. An inherited environment that holds such a value (the app set one in its own) is passed explicitly, converted.

Such an occurrence cannot be a Windows path in any other reading, because `:` cannot appear in a file name; the condition on what comes before its `/` keeps URLs (`file:///C:/x`) and paths that merely contain `/C:` as a folder's name out. `sandbox-exec`'s `-D KEY=VALUE` parameters are read by the launcher itself (`SandboxProfile.windowsLocation`), and never reach the child.

`PATH` keeps its own translation. An app that joins a `PATH` from URLs' paths, as LAD does for its agents (`executable.deletingLastPathComponent().path + ":" + …`), now joins `/C:/Users/me/.local/bin`, which the split on `:` cuts into `/C` and `/Users/me/.local/bin`; a slash and one letter followed by a piece that starts with a slash is put together again, as a one-letter piece already was. (`/c` alone is the POSIX form of drive C's root; a `PATH` that names that root and then a Mac location, `/c:/usr/bin`, is now read as the one path `C:/usr/bin`, which does not exist.)

## A Mac's /tmp (work package 2.9)

On a Mac `/tmp` is a symbolic link to `/private/tmp`, a folder every program may write, and `/var/tmp` (in `/private/var`) is another, kept between restarts (hier(7)). Mac code writes there by literal path. LAD's tests do, 23 of them failing on it: a picture or a JSON file for a person to look at (`URL(fileURLWithPath: "/tmp/lad-agent-arbitrary-camera-roll.png")`, `"/private/tmp/lad-parts-sidebar-native.txt"`), a folder of pictures (`/private/tmp/lad-orientation-cube-preview`, through `createDirectory(at:withIntermediateDirectories: true)`).

### Measured

Windows Foundation alone (`Scripts/tmp-path-probe.swift`, built with `swiftc` alone; it refuses to start if `\tmp`, `\private` or `\var` exists at the root of the current drive, calls nothing that makes intermediate folders, and checks at the end that it made none):

| Given `/tmp/x.txt` (and alike `/private/tmp/x.txt`) | Gives |
| --- | --- |
| `URL(fileURLWithPath:)`, `path`, `standardized.path`, `resolvingSymlinksInPath().path` | `/tmp/x.txt` |
| … `absoluteString` | `file:///tmp/x.txt` |
| … `withUnsafeFileSystemRepresentation` | `\tmp\x.txt` |
| `Data.write(to:)`, with and without `.atomic`; `String.write(toFile:atomically:encoding:)` | throws NSCocoaErrorDomain 4 (Win32 error 3, path not found) |
| `FileManager.createFile(atPath:contents:)` | false |
| `FileHandle(forWritingAtPath:)` | nil |
| `Data(contentsOf:)`, `String(contentsOfFile:encoding:)`, `contentsOfDirectory(atPath: "/tmp")` | throws NSCocoaErrorDomain 260 |
| `fileExists(atPath: "/tmp")` | false |
| `NSString.standardizingPath` | `/tmp/x.txt` |

Windows Foundation reads `/tmp/x` as `\tmp\x`, a folder at the root of the current drive, which does not exist; a member that made intermediate folders would make `C:\tmp`. Windows' Python 3.12 does the same (`os.path.abspath("/tmp/x")` is `C:\tmp\x`; `open` raises `FileNotFoundError`). Git for Windows' shell mounts `/tmp` on the user's temporary folder (`none /tmp usertemp` in its `/etc/fstab`).

### Where it is mapped: where the path reaches the file system

Mapping in the URL initialisers would make `URL(fileURLWithPath: "/tmp/x").path` read `/C:/Users/me/AppData/Local/Temp/x`. Mac code would notice: a Mac gives `/tmp/x`, and keeps it through `standardized`, `standardizedFileURL` and even `resolvingSymlinksInPath()` (which strips `/private` again); code that builds a URL from a literal and compares its path, or shows it, or deduplicates `file:///tmp/x` against `/tmp/x`, sees another string. LAD's `SourceImportTests.testExtractsFileURLsTildeAndDeduplicatesWithoutReading`, which passes now, would fail (`["/tmp/My Part.fs", …]`), and so would `URL(string: "file:///tmp/x")` against `URL(fileURLWithPath: "/tmp/x")` unless every initialiser were pinned alike.

So `/tmp` is mapped where a Mac follows the link, where the path reaches the file system or another program, and the path keeps its spelling until then. What Mac code notices: a path that went through the file system and back comes back resolved, `/C:/Users/me/AppData/Local/Temp/x` where a Mac gives `/private/tmp/x` (`realpath`, `getcwd` after `chdir("/tmp")`, `contentsOfDirectory(at:)` and `enumerator(at:)`, which on a Mac list `/tmp` as `/private/tmp/…`). Mac code already meets a resolved path that differs from the one it wrote there.

- **The folder** is the user's temporary folder itself, the one Windows gives the process (`GetTempPathW`: `TMP`, else `TEMP`, else the profile's), in the disk's long spelling, forward slashes, an upper-case drive letter (`_wsuMacTemporaryFolder()`, WSUDarwin). Not a folder inside it: a Mac's `/tmp` is shared by every program, not one app's, and the user's temporary folder is what every program of the user's shares; it always exists, so nothing has to make a folder on the way, which a conversion must not do; Git's shell reads `/tmp` as the same folder, so a path the app gives a script and the script's own `/tmp` agree; and a test that is given a temporary folder of its own, as LAD's runner gives each test, keeps its `/tmp` inside it. The cost: on a Mac `/tmp`, `/var/tmp` and `NSTemporaryDirectory()` (`/var/folders/…/T/`) are three folders; here they are one, so `/tmp/x` and `NSTemporaryDirectory() + "x"` are the same file.
- **The names**: `/tmp`, `/private/tmp`, `/var/tmp`, `/private/var/tmp`, alone or followed by a separator and the rest. Case as written (`/TMP` is not). `/tmpx`, `/tmp.x`, `/usr/tmp` are not.
- **`_wsuWin32Path`** maps it (`_wsuTemporaryFolderPath(forMacPath:)`), with either separator, so the system's own spelling `\tmp\x`, which Mac code hands a Darwin call through `withUnsafeFileSystemRepresentation`, reaches the same place; to Win32 `\tmp` would be the root of the current drive, which is never meant. So every Darwin call, and everything in `Sources/` behind `_wsuWin32Path` or `_wsuWindowsPath`: the `FileManager` pins (`createDirectory` both, `createFile`, `setAttributes`, `attributesOfItem`, `fileExists` both, `isExecutableFile`, `changeCurrentDirectoryPath`, `destinationOfSymbolicLink`), and `Process` (the executable, a script's path, the working directory, `TMPDIR` to `TEMP`, `HOME`, `PATH` entries, FIFOs).
- **`_wsuWin32Text(_:includingTemporaryFolder: true)`**, for a child's arguments and environment values (the launcher's, and the Mac Python's for its own children): an occurrence of one of the four names whose `/` is the start of the text or comes directly after `=`, followed by a slash, the end, whitespace, a quote, `,`, `;`, `:`, `)`, `]` or `}`; JSON's escaped `\/tmp\/x` alike. The name is replaced by the folder with forward slashes and the rest kept: `/tmp/x` becomes `C:/Users/me/AppData/Local/Temp/x`, and `--out=/tmp/x` becomes `--out=C:/Users/me/AppData/Local/Temp/x`. A Windows child given `/tmp/x` unchanged would read `C:\tmp\x`, and one that makes folders would make `C:\tmp`. If the folder's path holds whitespace, a quote, `$` or a backquote, which would split or end it inside a command line, a script or a quoted string, its short (8.3) name is given in a text instead, when that holds none.
  - **Narrower than a drive path's rule, on purpose.** 2.9 converted `/tmp` wherever a drive path is converted: after whitespace, a quote, a colon, a bracket or a comma too. A drive path in a Mac app's form can be nothing else, so finding it anywhere is safe; `/tmp` is also a word people write, a folder on another machine and part of an address. That rule rewrote `host:/tmp/x`, `ssh host 'ls /tmp'`, a commit message that mentions `/tmp` and a JSON body for a server, and put the user's own temporary folder, with the user's name in it, into each. Now the whole argument or value converts, and a `/tmp` directly after `=` (`--out=/tmp/x`, `KEY=/tmp/x`); elsewhere in a text it is left as written, and a child that must open it reads it itself (Git's `sh` and a Mac's Python do) or is given it as an argument of its own. What remains: `=` is also how an address writes a query (`?dir=/tmp/x`), which still converts.
- **Not in an adapter's messages.** `_wsuWindowsFormStrings`, which LAD's adapter applies to what LAD writes to its agents (below), converts drive paths only, as 2.8B built it. Measured: with `/tmp` converted there too, five of LAD's `CodexServiceTests` that pass on `main` failed (`testCurrentSourcesTakePriorityOverOlderSourcesAndContextIsBounded` and four like it): they compare the attachment paths the fake agent received in its prompt, `/tmp/LAD-test-imports/…`, with what LAD wrote. LAD itself never writes `/tmp` to an agent (its sources do not name it), and the test environment's agents, a Mac's python3, open `/tmp` themselves; so converting there would cost those tests and buy nothing. An adapter whose app hands a real agent a path in `/tmp` can ask for it (`_wsuWin32Text(_:includingTemporaryFolder: true)`).
- **The pins** (`Overlay/Standard/FoundationPins.swift`, forwarding to `Sources/FoundationCompat/TemporaryFolder.swift`), for the Foundation members Mac code most often hands such a path or URL to, which Windows Foundation would read as `\tmp`: `Data(contentsOf:options:)`, `Data.write(to:options:)`; `String(contentsOf:encoding:)`, `String(contentsOfFile:encoding:)`, `String.write(to:atomically:encoding:)`, `String.write(toFile:atomically:encoding:)`; `FileManager`'s `contents(atPath:)`, `contentsOfDirectory(atPath:)` and `(at:includingPropertiesForKeys:options:)`, `enumerator(atPath:)` and `(at:includingPropertiesForKeys:options:errorHandler:)`, `removeItem`, `copyItem` and `moveItem` (path and URL forms); `FileHandle`'s six initialisers for reading, writing and updating by path and URL; `URL.resourceValues(forKeys:)` and `checkResourceIsReachable()`. Each converts only a path in a Mac's `/tmp` and hands every other path or URL to Foundation as the app wrote it. Three of the initialisers are declared with a `__shared` parameter, as Windows Foundation declares them: a pin takes the member's place only if its type is the same.
- **Not mapped**: `NSString`'s `standardizingPath`, `resolvingSymlinksInPath`, `abbreviatingWithTildeInPath` keep `/tmp/x` (they use `_wsuWin32DrivePath`), as a Mac's do. The sandbox profile (`SandboxProfile.windowsLocation`) drops a rule or a `-D` value naming `/tmp` as a Mac location, as before: granting it would let the child read or write the whole of the user's temporary folder, every program's files in it, where on a Mac it grants a folder kept for sharing. A child denied it is denied, not widened.

What is not covered: Foundation members not pinned (`NSData(contentsOfFile:)`, `NSString(contentsOfFile:)`, `InputStream` and `OutputStream`, `Bundle(path:)`, `URL.setResourceValues`, `FileManager`'s `subpathsOfDirectory`, `linkItem`, `createSymbolicLink`) read `/tmp/x` as `\tmp\x` and fail as before (`replaceItemAt`, pinned since 2.10, takes it); none of them makes intermediate folders. Inside `Sources/`, a module that hands an app's URL to Foundation itself, not through `_wsuWin32Path` (ImageIO's `CGImageDestinationCreateWithURL`, AppKit's image loading), reads it so too.

Tests: `DarwinTests.PathFormTests` (the folder, the conversion, a text, a folder with a space, Darwin calls through `/tmp` and `\tmp`); `FoundationCompatTests.MacEnvironmentTests` (the forwarders, the sandbox rule, a program in `/tmp`, a real child's arguments and `TEMP`); `StandardOverlayTests.TemporaryFolderPinsTests` (each pin as app code calls it, the spelling kept, LAD's diagnostics as written).

## Names Windows refuses

A Mac's file name may hold any character but `/`. LAD names files after what its user typed: a design titled `3" bracket` is kept in `3" bracket.lad`, a part named `Bob's \lid` is exported as `Bob's \lid.step`. On a Mac those are ordinary names.

### Measured

Windows 11 (build 26300), Win32 and Windows Foundation alone, in a folder of the probe's own:

| Name | What Windows makes of it |
| --- | --- |
| `3" x`, `Lid?`, `A\|B`, `a<b`, `star*`, a tab in a name | Refused: error 123, `NSCocoaErrorDomain` 514 |
| `a:b` | A hidden stream `b` of a file `a`, also by the `\\?\` path; `fileExists("a:b")` is then true, and the folder lists `a` |
| `dot.`, `space ` | Written as `dot` and `space`; by the `\\?\` path under the very name, which Explorer cannot open or remove |
| `NUL` (also `NUL.`, `NUL `, `NUL:`) | The device: `Data.write` succeeds and nothing is on the disk |
| `NUL.txt`, `CON`, `CON.lad`, `COM1`, `AUX.step`, `PRN`, `LPT1` | Ordinary files on this build; devices on Windows 10 |
| `Bob's \lid.step` in `URL(fileURLWithPath:)`, `URL(filePath:)`, `appendingPathComponent`, `appending(path:)`, `appending(component:)` | Two components, `Bob's ` and `lid.step`: Windows Foundation takes `\` for a separator wherever it makes or lengthens a file URL, and in `standardizedFileURL`, `resolvingSymlinksInPath()` and `NSString`'s `lastPathComponent` and `deletingLastPathComponent` |
| The same name in a URL made from a string with `%5C` | Kept, through `path`, `lastPathComponent`, `pathComponents`, `deletingLastPathComponent`, `deletingPathExtension`, `appendingPathExtension`, `standardized`, an archive and JSON |

In LAD, before: a design with such a title was written under its former file name and never renamed; the header said "Not saved: The design's file could not be renamed. … No such file or directory", LAD went on retrying, and the design counted as unsaved at every quit. Exporting parts one by one failed for `Bob's \lid`.

### The rule

A name crosses into Windows with each such character written as another that looks like it, and comes back with the original. The app always sees its own name; Explorer shows one that reads the same.

| Forbidden | Written | |
| --- | --- | --- |
| `"` | `ʺ` U+02BA | modifier letter double prime |
| `*` | `∗` U+2217 | asterisk operator |
| `?` | `ॽ` U+097D | Devanagari letter glottal stop |
| `<` `>` | `˂` U+02C2, `˃` U+02C3 | modifier letter arrowheads |
| `\|` | `⎜` U+239C | left parenthesis extension |
| `\` | `⧵` U+29F5 | reverse solidus operator |
| `:` | `꞉` U+A789 | modifier letter colon |
| U+0001 to U+001F | U+2401 to U+241F | the control pictures |
| a name's last `.` | `․` U+2024 | one dot leader |
| a name's last space | U+2004 | three-per-em space |

**Why these.** Each was chosen from a picture of the candidates drawn with Segoe UI and the fonts GDI falls back to, which is what Explorer draws names with: it reads as the original at its size and in its place. None is a fullwidth or CJK form (`？`, `：`), which Japanese and Chinese names really hold and which would come back changed. Each is unchanged by NFC, NFD and the case mappings, and was made on NTFS, listed back the same and found again in upper case. `?` has no look-alike with a dot outside the fullwidth and small forms, so it is the dotless one that nobody types (`ʔ` U+0294 looks the same and is a letter of several languages).

**One to one.** A name that really holds one of those characters is written with U+2060 WORD JOINER before it, which shows nothing, and the joiners a name really holds before such a character or a forbidden one are doubled: `a:b` is `a꞉b`, and the look-alike itself is written joiner, `꞉`. Every Mac name has one written name, and every name Windows takes is the written form of one Mac name, but for two: a one dot leader alone, and one after a dot, would be `.` and `..`, and are given as they are.

**Devices.** A name this Windows takes for a device is written with a joiner before it, and one that really begins with joiners before such a name has those doubled first. Windows is asked, not a list (`GetFullPathNameW` answers `\\.\NUL`), after a test of the first letters that nearly every name fails; so `CON.lad` is itself here and written with a joiner on Windows 10.

**An item that is there under the very name is the one named**, as before (Docs/mac-file-semantics.md, "Long paths"): what a program that goes past Win32 left with a real dot at its end is still reached, by a whole path and relative to a folder's descriptor. Foundation's own members cannot reach such an item and go by the written name.

**Never touched**: the drive's colon of `/C:/…`, `.` and `..`, and the stream names the layer's own extended attributes and quarantine add behind a path, which are opened relative to the file's handle after its path is made.

A length is counted on the name as written: 255 UTF-16 units, a joiner one of them.

### Which strings hold a Mac app's names

- **A path in a Mac app's form (`/…`) and a relative path**: only `/` separates, and `\` and `:` are part of a name. `C:name`, which Windows would read against the drive's current directory, is a name.
- **`X:\…`, `\…`, `\\server\…`, `.\…`, `/X:\…`**: Windows' own. They hold the names Windows gave, and are never touched.
- **`X:/…`**: Windows Foundation's spelling of a file URL's path, which the layer's own code holds. What Windows forbids is replaced there too, since no name Windows gave holds it, but `\` separates and a look-alike is left as it is, since such a path may as well hold Windows' names. The layer's code that turns a URL the app gave into a path uses `URL._wsuPath`, the Mac form, so that a `\` in a name stays one.

A path whose names were rewritten comes out in one of Windows' own forms (`X:/…`, backslashes, `.\…`), so a second pass leaves it alone.

### Where names cross

Into Windows:

- `_wsuWin32Path`, and so `_wsuExtendedPath`, `_wsuWindowsPath`, every Darwin call, also relative to a directory's descriptor, and everything in `Sources/` behind them (`NameForm.swift`).
- `_wsuFileSystemPath` and `_wsuFileSystemURL`, which every Foundation pin of "A Mac's /tmp" goes through, and `resourceValues`, `setResourceValues`, `displayName(atPath:)`, `replaceItemAt`; the pins of `subpathsOfDirectory`, `subpaths`, `createSymbolicLink` and `linkItem`, with the names alone.
- A child's argument or environment value that is, as a whole, the path of an item that is there (`_wsuWin32Text`).
- The save panel's suggested name and folder; the names of promised files; file URLs on the clipboard and in a drag (`_NSFlatPasteboard`); `NSWorkspace`'s calls; a file URL a web view loads; `NSImage(contentsOf:)` and an attributed string read from a URL.

Back from Windows:

- `_wsuMacPath`, for a path Windows gave: `realpath`, `getcwd`, the directory lookups, `Bundle`'s paths, a link's destination; `_wsuMacName`, for one name: the tree walk, `contentsOfDirectory(atPath:)`, `URLResourceValues.name` and `localizedName`, `displayName(atPath:)`.
- `_wsuAppURL`, for a URL the file system gave: `contentsOfDirectory(at:)`, both enumerators, `resolvingSymlinksInPath()`, `URLResourceValues.parentDirectory`, the panels' chosen URLs and the name the user left or typed in a save panel, the files the application is started with or handed, file URLs from the clipboard and a drop, the place a promised file is written to, what a presented item's watcher tells its presenter.
- `_wsuMacFormPaths`, for another program's JSON: absolute paths as before, and a relative path that Windows separates with `\` (`Sources\LAD\x.swift` is `Sources/LAD/x.swift`), told from other text by its look alone. That is where such a path is separated, never later: a relative path the app holds is a Mac app's.

`URL.path`'s pin changes the form and no name (`_wsuMacForm(ofURLPath:)`); it used to turn every `\` into `/`. The members that make a file URL from a path or lengthen one are pinned (`FoundationCompat/NamePaths.swift`): each makes the URL with `%5C` when the path is a Mac app's and a name holds a `\`, and is Foundation's own otherwise. An app adapter that pins `appendingPathComponent(_:)` pins `_wsuAppendingPathComponent(_:)` in its place, as LAD's does.

### What it costs, and what stays uncovered

A path whose names need nothing costs one pass over its bytes, and is the very string it was: 500 ordinary names in Hebrew, Japanese, emoji, decomposed accents and the rest give byte for byte the paths they gave before (`DarwinTests.NameFormTests`, `StandardOverlayTests.NamePinsTests`).

Not covered:

- **A path inside a longer text for another program** only loses its first slash, as before: nothing says where it ends, and a text that begins with a path and goes on is as likely a command line, whose quotes are not a name's. So is the path of an item the other program is to make. That program is refused the name, as before.
- **Names a Mac wrote over SMB** (the private use characters U+F020 to U+F029) are left as they are: read as their originals, they would be written back as other files, and finding them again would cost a second lookup on every miss.
- Names a shell script or a Python program reads and writes itself: Git's `sh` writes `:` as U+F03A, a Mac's python3 stand-in and LAD's worker open the names they are given.
- `ProcessInfo.arguments` after the first, `CommandLine.arguments`, and environment values: what the program was given, in Windows' names.
- Foundation members not pinned (`NSURL(fileURLWithPath:)`, `NSData(contentsOfFile:)`, the streams, `Bundle(path:)`, `FileManager.componentsToDisplay`), ImageIO's and Core Graphics' functions that take a URL, and `URLResourceValues.path` and `canonicalPath`.
- The path in an error's `userInfo` is the written one.
- A `\` in a name through code in `Sources/` that still takes `url.path`; every other forbidden character is covered there.
- Names stored inside an app's own files, archive entries and JSON, stay the Mac's: they are text, not names on this disk.

Tests: `DarwinTests.NameFormTests` (the characters, one to one over random names, the forms, devices, the Darwin calls on the disk, an attribute on `a:b"?.txt`, the very name, lengths), `FoundationCompatTests.NamePathsTests` (another program's paths, a child's argument, URLs), `StandardOverlayTests.NamePinsTests` (each pin as an app calls it, a design's package, ordinary names).

## LAD's agents (app-specific, in `WinSwiftUI-LAD/Overlay/AgentMessages.swift`)

What LAD writes to an agent's standard input, and the responses of its MCP endpoint for external agents, are JSON that the launcher does not see: Codex's app server gets `cwd` and `writableRoots` in `thread/start` and `turn/start`, the paths of `localImage` inputs, and the task's text, on its standard input (`CodexAppServerJob`); Claude Code gets the task's text in stream-json (`ClaudeCodeJob`); an external MCP client gets tool results over HTTP (`ExternalAgentServer`).

LAD builds those messages in private functions of its own (`frame`) and writes them with a qualified `Darwin.write`, which no overlay reaches. The one call every one of them goes through is `JSONSerialization.data(withJSONObject:options:)`, which LAD also uses for its stored files, its workspace files and its worker's JSON. So the adapter pins that call, and changes only messages of an agent protocol, recognised by shape:

- JSON-RPC as Codex's app server speaks it, without a version: a string `method` with no keys beside it but `id` and `params`, or exactly `id` and `result`, or exactly `id` and `error`;
- Claude Code's stream-json input: `type` is `user`, `control_request` or `control_response`;
- JSON-RPC 2.0 (MCP over HTTP): `jsonrpc` is `2.0`.

In those, every string goes through `_wsuWin32Text` (`_wsuWindowsFormStrings`, FoundationCompat). LAD's other JSON has none of those shapes and is written as it was.

The other direction is pinned too, on `JSONSerialization.jsonObject(with:options:)`, for the JSON-RPC shapes: a string that is, as a whole, an absolute Windows drive path is read in the Mac form (`_wsuMacFormPaths`). Codex reports the image an `imageView` item shows as `C:\…`, and LAD reads it through `CADAgentWorkspace`, which takes a path as absolute only if it starts with `/`; this was broken before 2.8 as well, since a Windows path never starts with `/`. An external agent hands back as tool arguments the paths it was given, now in Windows' form. Claude Code's events are not changed: LAD only shows the paths in them (`describeTool`).

Both pins are `@_disfavoredOverload`, as the adapter's `AgentSearch.swift` is, so that LAD's tests, which see LAD's internal members through `@testable import`, keep Foundation's.

## LAD's runtime installer (app-specific, in `WinSwiftUI-LAD/Overlay/VirtualEnvironment.swift`)

LAD's installer writes its virtual environment's `pyvenv.cfg` itself, `home = <runtime>/python/bin` and `executable = <runtime>/python/bin/python3`, from `URL.path`, with `String.write(to:atomically:encoding:)`. Python reads that file: the environment's `python.exe`, CPython's redirector, starts `<home>\python.exe`, and the interpreter finds its installation from `home`. Given the Mac form, the redirector fails ("did not find executable at '/C:/…/python/bin\python.exe'"), so LAD could install no runtime and build nothing.

The adapter writes a file named `pyvenv.cfg` with its paths in Windows' form, as the launcher gives a child its arguments (`_wsuWin32Text`, with a Mac's `/tmp`): `home = C:/Users/me/…`. (Under the launcher's rule for `/tmp`, the whole text or directly after `=`, a `home = /tmp/…`, with its space, is left as written; LAD installs no runtime there.) The standard overlay pins `write(to:atomically:encoding:)` already and forwards it to `_wsuWrite(to:atomically:encoding:)`, so that is the member the adapter pins, forwarding to FoundationCompat's by module selector (`FoundationCompat::_wsuWrite`). LAD reads `home` back for the sandbox's read rules (`EngineService.pythonBaseDirectory`, through `URL(fileURLWithPath:)`), which takes either form, and so does the launcher's redirector check.

## LAD's worker and agent server (app-specific, in `WinSwiftUI-LAD/Runtime`)

`WinSwiftUI-LAD/Runtime/shims/lad_worker_paths.py`, installed by `sitecustomize.py` in LAD's worker (`worker.py` with `script.sb` beside it) and LAD's agent server (`agent_server.py` with `agent-tools.json` beside it), and nowhere else:

- **In the worker, `__fspath__` and `__str__` keep `C:/…`**, which Python and every library the worker uses open (as before).
- **The worker's own JSON is written in the Mac form**: `json.dumps` and `json.dump`, when called from the worker's own file, write a string value that is an absolute drive path (`C:/…`, `C:\…`) as `/C:/…`, and a UNC path as `//server/share/…`. That is `result.json` (`brepPath`, `stepPath`), `error.json` and the replies of `--serve`. A module the worker loads, and every other program, writes JSON as Python does. Keys and text that merely contains a path are left alone.
- **Both processes read the Mac form** wherever Python takes a path: pathlib (`PureWindowsPath("/C:/x")` is `PureWindowsPath("C:/x")`, and `/C:` is the drive's root), `open` and `io.open`, and the `os` functions a program reaches a file with (`os.open`, `stat`, `lstat`, `listdir`, `scandir`, `mkdir`, `makedirs`, `remove`, `unlink`, `rmdir`, `rename`, `replace`, `chdir`, `access`, `utime`, `chmod`, and `os.path`'s `exists`, `lexists`, `isfile`, `isdir`, `islink`, `getsize`, `getmtime`, `abspath`, `realpath`). Only an argument that is, as a whole, in the Mac form is read differently; read the usual way, it could name nothing. The worker needs it in `--serve`, where the app hands it `{"request": …, "output": …}` on its standard input, and for a program an agent wrote that holds a path the app gave it (LAD's own sandbox test writes such a path into a program, `EngineServiceTests.sandboxProbe`); the agent server reads the paths of the images the app renders for an agent (`image_path`) from the app's JSON.
- **The agent server's JSON goes both ways.** What it returns to the agent (its function `reply`, on standard output) is written in Windows' form: every string through the same rule as `_wsuWin32Text`, since the agent opens those paths with its own tools. What it passes the app (its function `call`, the request files of `.lad-tools`) gives a string value that is an absolute Windows drive path in the Mac form, as the worker's JSON does: an agent hands back the paths it was given, now in Windows' form, and LAD's `CADAgentWorkspace` takes a path as absolute only if it starts with `/`.

Tested by `WinSwiftUI-LAD/Runtime/tests/test_shims.py` (`WorkerPathTests`) on an installed runtime, and by LAD's engine tests and its Swift tests with the runtime installed.

## What it does not change, and what it costs

- Paths shown to the user: a full path reads `/C:/Users/me/…`, and one under the home directory still abbreviates to `~/…`. Accepted.
- A path stored before this change, as `C:/…`, is still not taken by LAD's `hasPrefix("/")` checks. Such paths were already being dropped.
- Code in `Sources/`, which is not an app module, sees Windows Foundation's form, as it does today.
- **Paths an app writes into files for another program reach it in the Mac form.** The launcher sees arguments and environment; an adapter can convert what it can recognise. In LAD what remains is:
  - the configuration of its fake agents in LAD's tests: base64 JSON inside a `#!/usr/bin/python3` script (`FakeCodex` and the like). The system's Python cannot open `/C:/…`; since 2.9 the test environment's `/usr/bin/python3` is a Mac's python3, which does (`Docs/process-and-sandbox.md`, "A Mac's Python"). The real agents are not configured this way: they get their paths in arguments, environment and standard input, all converted;
  - a path in a Mac app's form inside a shell script run by Git's `sh`, which cannot read it (`ls /C:/Windows`: no such file; `/c/Windows` and `C:/Windows` it reads, and `/tmp` it reads as the user's temporary folder, as the shim does). LAD's `CodexServiceTests.testFinalAgentMessageIsAuthoritativeOverUnrelatedWorkspaceLinks` writes one into a scenario (`/bin/ln -s '/C:/…'`). Converting a script's text before the shell reads it is not narrow: the launcher sees only the script's path, and `sh` reads the file itself;
  - the files LAD stages in an agent's workspace with absolute paths inside, which Codex and Claude Code open with their own tools (Node reads `/C:/x` as `C:\C:\x`): the selection files (`selection.json`, `selections.json`, `selection-geometry-inputs.json`: `readPath`, `selectionPath`, the origin model's paths) and the version and artifact metadata (`programPath`, `metadataPath`, `modelPath` and the like). `CADAgentWorkspace.write` writes them through a descriptor (`openat`, `FileHandle.write(contentsOf:)`, `renameat`), where no Foundation call sees both a file's name and its text, so the adapter cannot recognise them narrowly. The two indexes `CodexFileContext.prepare` writes with `FileManager.createFile`, `context/images.json` and `context/geometry-inputs.json` (`readPath`), it does convert (`WinSwiftUI-LAD/Overlay/AgentWorkspaceFiles.swift`). A path an agent hands back as a tool argument works in either form (`CADAgentWorkspace.url`, the agent server's `call`); one it opens itself does not. What LAD writes for its worker (`request.json`: bare asset names, and `nativeIdentity`, a key never opened) and for its agent server (`.lad-tools` responses) is read by the runtime's shim, which takes the Mac form;
  - native libraries the worker hands a Mac-form string to without going through Python's file functions.
- An app that splits on `:` a `PATH` it joined itself from URLs' paths cuts every drive path in two, `/C` and `/Users/me/…`: the launcher puts the two together again for a child (above), but the app's own split does not. The `PATH` the app reads from its environment is in POSIX form, `/c/Users/me/…`, which has no colon, so LAD's search of it (`CodexExecutable.searchDirectories`) is whole; `CodexExecutableDiscoveryTests/testSearchIgnoresRelativeAndDuplicatePATHEntries` joins its `PATH` from `url.path` and finds `/C` first. Only a Mac form with no colon (`/c/Users/me/…` for every path) would cover it.
- A test of LAD's that checks the exact text an agent or a child received against `url.path` sees Windows' form where it expects the Mac form, because the other program is now given the form it can open. Seen: `ClaudeCodeJobTests.testTaskEnvironmentNeverUpdatesTheInstallationOrInheritsAnotherSession` (the `TMPDIR` the fake Claude received) and `CADAgentBridgeTests.testNativeBuildInspectMeasureRenderAndExportRoundTripThroughMCP` (the runtime's path in a tool result relayed by the agent server); both failed on `main` too, earlier. `CodexAppServerJobTests` on `writableRoots` and `CodexImageInputTests` on `localImage` paths check the same way, and fail before they get there.
