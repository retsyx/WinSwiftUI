# Paths as a Mac app sees them

The lead's design, 2026-11-30. Work package 2.8 builds it.

## The problem

On a Mac every absolute path starts with `/`, and Mac code relies on it. LAD does in three places, each a real fault on Windows, where every path the shim gives out is `C:/…`:

- `RecentProjects.init` keeps a stored path only if `path.hasPrefix("/")`. Every recent project is dropped at launch.
- `ProjectSaveLocation.directory` uses the stored save location only if `path.hasPrefix("/")`. The user's choice is ignored.
- `CADAgentWorkspace.url` treats a path as absolute only if it starts with `/`. An absolute path the app gives an agent, and gets back, is appended to the workspace root: `<root>/C:/Users/…`. The descriptor walk below the root then fails, with "Workspace output directories must not contain symbolic links". This is the cause of 8 of LAD's test failures, and of agents' tool calls failing in the real app.

Other Mac code does the same: `path.first == "/"`, `components(separatedBy: "/")` with the first one empty, a root of `"/"`.

## Measured: Windows Foundation already accepts `/C:/…`

The probe was a program built against Windows Foundation, run on this machine. Every one of these accepted `/C:/Windows` as it accepts `C:/Windows`:

- `fileExists`, `contentsOfDirectory`, `attributesOfItem`;
- `Data(contentsOf:)`, `String(contentsOfFile:)`, `FileHandle(forReadingAtPath:)`;
- `createDirectory`, `write(to:)`, `write(toFile:atomically:)`, `moveItem`, `removeItem`;
- `NSString.isAbsolutePath`, `fileSystemRepresentation`.

`URL(fileURLWithPath: "/C:/Windows")` equals `URL(fileURLWithPath: "C:/Windows")`. Its `absoluteString` is `file:///C:/WINDOWS/`, and its `pathComponents` are already `["/", "C:", "WINDOWS"]`, as a Mac's begin with `"/"`. The URL's own path, the part after `file://`, is `/C:/WINDOWS`. It is Windows Foundation's `URL.path` that drops the slash. The shim's Darwin layer already takes `/C:/…` too (`windowsPath` in `Sources/Darwin/Support.swift`).

## The rule

**Every absolute path the shim gives app code starts with `/`: a drive path is written `/C:/Users/me/…`, forward slashes, the drive letter kept.** That is the file URL's own path. A UNC path is `//server/share/…`, which starts with `/` already.

**Every place that takes a path from app code accepts that form, as well as the Windows forms it accepts today.**

`PATH` keeps its own form, `/c/Users/…` (`Docs/process-and-sandbox.md`). It is a list split on `:`, so its entries cannot contain one. Both forms are accepted wherever a path is.

## What gives out paths, and is pinned in app modules

This is done through the standard overlay, as `FileManager`'s lookups are pinned. Code in `Sources/` keeps Windows Foundation's form, which Win32 takes.

- `URL.path`, and `path(percentEncoded:)` and `relativePath` where the URL is a file URL with an absolute path.
- `NSTemporaryDirectory()`, `NSHomeDirectory()` and `FileManager.currentDirectoryPath`. The last one is given out with backslashes today.
- `Bundle`'s `bundlePath`, `resourcePath`, `executablePath`, `path(forResource:ofType:)` and the like.
- The `NSString` path methods that return a path: `standardizingPath`, which drops the slash today, `resolvingSymlinksInPath`, `expandingTildeInPath`, and `abbreviatingWithTildeInPath`, which must recognise the home directory in either form.
- The Darwin layer's paths: `getcwd`, `realpath`, `mkdtemp`'s result.
- `ProcessInfo.environment`'s `HOME` and `TMPDIR`, if Mac code reads them. LAD's runtime is told `TMPDIR` by LAD, so check.

## What takes paths from app code, and must accept the form

- Foundation: measured above. The package checks every path-taking Foundation member LAD uses.
- Everything in `Sources/` that hands a path string to Win32 or to another program goes through one function that turns `/C:/…` into `C:/…`. That covers:
  - the `FileManager` pins and `DirectoryLookups`;
  - `Process`'s executable, current directory, arguments and environment values;
  - the sandbox profile's parameters and rules;
  - file icons, `NSWorkspace`, Quick Look, file dialogs' directory URLs;
  - anything else found by searching `Sources/` for `fileSystemRepresentation`, `withCString(encodedAs: UTF16.self)` on a path, and `.path`.
- **A child process is a Windows program.** An argument, or an environment value, that is exactly `/X:` or starts with `/X:/` or `/X:\` (one ASCII letter) is passed without its first slash. Such a string cannot be a Windows path in any other reading, because `:` cannot appear in a file name. That is how LAD's `--request` and `--output` arguments, its `TMPDIR`, and `sandbox-exec`'s `-D` parameters reach the worker.

## LAD's worker (app-specific, in `Apps/LAD/Runtime`)

The worker reports paths that LAD compares, as text, with `folder.appendingPathComponent("model.brep").path`. With the pin, that path is `/C:/…`. `lad_worker_paths.py` makes pathlib write Foundation's separators today. Two parts stay as they are:

- Python on Windows cannot open `/C:/…`: Win32 reads it as a rooted path on the current drive.
- OpenCascade and the other native libraries are given paths as strings.

So `__fspath__` and `__str__` keep `C:/…`, which every library opens. The worker's results, written as JSON, give the Mac form: a JSON string value that is a drive path (`X:/…`) gets the leading slash when the worker writes its result files and replies. The package finds the narrowest place to do that, the worker's own JSON writing, and tests it with LAD's engine tests.

## What it does not change

- Paths shown to the user: a full path reads `/C:/Users/me/…`, and one under the home directory still abbreviates to `~/…`. Accepted.
- A path stored before this change, as `C:/…`, is still not taken by LAD's `hasPrefix("/")` checks. Such paths were already being dropped.
- Code in `Sources/`, which is not an app module, sees Windows Foundation's form, as it does today.
