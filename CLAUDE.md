# WinSwiftUI

A general shim layer that lets unmodified macOS Swift apps compile and run on Windows. LAD is the first target app.

- [DESIGN.md](DESIGN.md): what is being built and why.
- [PLAN.md](PLAN.md): order of work and current status. Read its status table before doing anything.

## Rules

- Never edit anything under `Apps/*/Upstream`. Those are pinned submodules of the target apps.
- `Sources/` is the general layer: Apple's documented behaviour, nothing app-specific. App-specific code goes under `Apps/<App>/`.
- A shim module's real name is Apple's with a `WSU` prefix (`WSUAppKit`). App targets see Apple's names through `-module-alias`. Inside `Sources/`, import shims by real name; inside `Overlay/`, by Apple's name. Never add a module that is really named after an Apple framework: it breaks third-party packages' `canImport` checks.
- An unimplemented member calls `unimplemented()` so it traps with its name. No silent no-ops.
- Write declarations from Apple's public documentation. Do not copy SDK interface files.
- Commit locally at least every 10 minutes. Never push.

## Building

The Swift toolchain is not on the default PATH of tool shells. Dot-source the environment script first:

```powershell
. .\Scripts\env.ps1
swift build                      # the general layer
swift test                       # its tests
.\Scripts\build-lad.ps1          # lower LAD's sources, build the adapter, print the error census
```

Parallel builds must each pass their own `--scratch-path`.
