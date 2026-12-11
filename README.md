# WinSwiftUI

Compiles unmodified macOS Swift apps (SwiftUI, AppKit) for Windows and runs them there.

## Once: the tools

Windows 10 or 11 (x64) with Git. In PowerShell:

```powershell
winget install --id Microsoft.VisualStudio.2022.BuildTools -e --custom "--add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.Windows11SDK.22621"
winget install --id Swift.Toolchain -e
```

## Build an app

```powershell
git clone https://github.com/retsyx/WinSwiftUI
cd WinSwiftUI
.\Scripts\build-app.ps1 <app>
```

`<app>` is the app's git URL, or a folder holding its `Package.swift`. The last line printed is the path of the app's `.exe`; run it. What the build makes for the app goes to `Apps\<Name>`; what every app shares, the lowering tool and the native bridge with the packages it downloads, goes to `.build` and `Bridge`.

The build reads the app's own manifest and compiles its executable target. The app's sources are never edited.

## Recipes

An app that does not build as it is needs a recipe: a folder, kept in a repository of its own, that holds `recipe.psd1`. Give the build the recipe instead of the app:

```powershell
git clone https://github.com/retsyx/WinSwiftUI-LAD ..\WinSwiftUI-LAD
.\Scripts\build-app.ps1 ..\WinSwiftUI-LAD
```

A recipe needs one key, the app's source; the rest only as needed. [LAD](https://github.com/retsyx/LAD)'s begins:

```powershell
@{
    Source = 'https://github.com/retsyx/LAD'
    Commit = '42d43fef44c3b3ecc717206bdb2d4e1e5e90dc93'   # the commit built
    Exclude = @('Platform.swift')                         # files not compiled on Windows
}
```

Two things are found by name in the recipe's folder: `Overlay\`, Swift files compiled into the app, and `test-exclusions.txt`, tests not run. [Scripts/app.ps1](Scripts/app.ps1) lists every key.

## More

```powershell
.\Scripts\test-app.ps1 <app>       # build the app's own tests and run each in a sandbox
.\Scripts\package-app.ps1 <app>    # a folder that runs on a machine with nothing installed (Apps\<Name>\Package)
```

[DESIGN.md](DESIGN.md) says how it works, [PLAN.md](PLAN.md) how far it has got.
