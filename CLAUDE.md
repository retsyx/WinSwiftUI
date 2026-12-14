# WinSwiftUI

A general shim layer that lets unmodified macOS Swift apps compile and run on Windows. LAD is the first target app.

- [DESIGN.md](DESIGN.md): what is being built and why.
- [PLAN.md](PLAN.md): order of work and current status. Read its status table before doing anything.
- [AGENTS.md](AGENTS.md): the user's rules for every agent. They bind. @AGENTS.md

## Rules

- Never edit anything under `Apps/*/Upstream`. Those are the target apps' clones, at their recipes' commits.
- `Sources/` is the general layer: Apple's documented behaviour, nothing app-specific. App-specific code goes in the app's recipe, outside this repository (LAD's: `..\WinSwiftUI-LAD`).
- A shim module's real name is Apple's with a `WSU` prefix (`WSUAppKit`). App targets see Apple's names through `-module-alias`. Inside `Sources/`, import shims by real name; inside `Overlay/`, by Apple's name. Never add a module that is really named after an Apple framework: it breaks third-party packages' `canImport` checks.
- An unimplemented member calls `unimplemented()` so it traps with its name. No silent no-ops.
- Write declarations from Apple's public documentation. Do not copy SDK interface files.
- Commit locally at least every 10 minutes. Never push.
- **Tests and tools stay inside what they made.** A test may act only on windows, dialogs and processes it created itself, found by handle or by its own process identifier, never by "whatever has focus" or "whatever is in front": no focused element, no foreground window, no real pointer or keyboard input, no clipboard change that is not put back, and nothing written outside its own temporary folder. This is the user's working machine. A window found by title is checked to belong to the test's own process before anything is sent to it.

## Building

The Swift toolchain is not on the default PATH of tool shells. Dot-source the environment script first:

```powershell
. .\Scripts\env.ps1
swift build                      # the general layer
swift test --parallel            # its tests, each in its own process, several at once
.\Scripts\build-app.ps1 ..\WinSwiftUI-LAD   # lower LAD's sources, build it, print the error census
```

Parallel builds must each pass their own `--scratch-path`.

With `--parallel` a test runs in a process of its own, so it sets up everything it uses, and tests that use something of the whole machine take a lock for it (`Global\WSUBridgeTests`, `Global\WSUSandboxTests`). Only a failing test's output is shown; to read a passing test's, run it without `--parallel`.

In PowerShell, .NET file calls (`[IO.File]::WriteAllText`, `[IO.Directory]`, `New-Object IO.StreamWriter`) resolve a relative path against the process's directory, which is the main checkout, not against `Set-Location`. In a worktree, give them absolute paths.

Without `--parallel`, `swift test --filter` turns the filter into a list of every matching test on the command line, and Windows refuses a command line that long (the run ends with "The file name is invalid", error 206, and no test output): filter by one test class (`--filter SwiftUITests.HostingTests`), not by a whole large suite. With `--parallel` any filter works (`--filter SwiftUITests`).

```powershell
.\Scripts\build-app.ps1 Examples\Hello   # an app given by its package folder, git URL or recipe (Scripts\app.ps1)
.\Scripts\test-app.ps1 ..\WinSwiftUI-LAD  # build the app's own tests and run each in a sandbox
.\Scripts\snapshot-app.ps1 -Exe <exe> -Out <folder>   # run it briefly and save a picture of its own window
.\Scripts\package-app.ps1 ..\WinSwiftUI-LAD   # a release build as a folder that runs with nothing installed (DESIGN.md 5.4)
```

From a git worktree, LAD's recipe is not `..\WinSwiftUI-LAD`: give its full path: `WinSwiftUI-LAD` beside the main checkout, the first path `git worktree list` prints. A worktree's first build clones the app from the main checkout's `Apps\<Name>\Upstream`, with no network.
