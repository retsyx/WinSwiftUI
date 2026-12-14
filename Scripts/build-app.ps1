# Builds a macOS Swift app for Windows.
#
#   .\Scripts\build-app.ps1 <app> [-ScratchPath <dir>] [-LowerOnly]
#
# <app> is a recipe folder, a Swift package folder or a git URL (Scripts\app.ps1
# says what each is). The app's sources are never edited: objc-lower writes
# lowered copies to Apps\<Name>\Generated, and a manifest written here,
# Apps\<Name>\Package.swift, compiles them against the general layer. -LowerOnly
# stops after lowering.
#
# The build keeps going after errors, so that Apps\<Name>\build.log lists every
# file's; the script prints how many there are and the names most often
# missing. The recipe's Icon is linked into the executable, as in a package.
# A build that succeeds gets, beside the executable, what it needs to show
# windows: the native bridge (built every time, so that the DLL is the one its
# header describes: the shim refuses a DLL of another version; in the
# background, while the app is lowered and compiled), the Windows App
# Runtime's bootstrap DLL, an application manifest (without one the process is
# not DPI-aware and Windows scales its windows as bitmaps). The
# recipe's AfterBuild script then runs, given -Exe, and the app's Info.plist
# goes where Windows Foundation reads it for Bundle.main (Get-InfoPlistPath in
# app.ps1). The last line printed is the executable's path.
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$App,
    [string]$ScratchPath,
    [switch]$LowerOnly
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')
. (Join-Path $PSScriptRoot 'app.ps1')

$target = Resolve-App $App
$bridgeBuild = if (-not $LowerOnly) { Start-BridgeBuild -Fetch }
try {
    Invoke-Lowering $target
    Write-AdapterManifest $target
    if ($LowerOnly) { return }

    $bin = Get-AdapterBin $target $ScratchPath
    $exe = Join-Path $bin "$($target.Product).exe"
    $extra = @('--product', $target.Product)
    # The recipe's icon, linked into the executable. SwiftPM does not know the
    # resource file as an input, so an executable older than it is removed, to
    # be linked again.
    $scratch = if ($ScratchPath) { $ScratchPath } else { Join-Path $target.Work '.build' }
    $res = New-AppResources $target (Join-Path $scratch 'resources')
    if ($res) {
        $extra += @('-Xlinker', $res)
        if ((Test-Path $exe) -and (Get-Item $res).LastWriteTimeUtc -gt (Get-Item $exe).LastWriteTimeUtc) { Remove-Item -Force $exe }
    }

    $log = Join-Path $target.Work 'build.log'
    "building $($target.Product) (the log is $log)"
    $status = Invoke-AdapterBuild $target $ScratchPath $log $extra
    Write-Census $log
    "$($target.Product) build exit code: $status"
} finally {
    # Also when lowering or the build stopped: no build of the bridge is left
    # running.
    if ($bridgeBuild) { Wait-BridgeBuild $bridgeBuild }
}
if ($status -ne 0) { exit $status }

if (-not (Test-Path $exe)) { throw "$exe was not produced" }
foreach ($file in 'WSUBridge.dll', 'Microsoft.WindowsAppRuntime.Bootstrap.dll') {
    Copy-Item (Join-Path $root "Bridge\build\Release\$file") $bin -Force
}
Copy-Item (Join-Path $root 'Bridge\tests\app.manifest') "$exe.manifest" -Force
if ($target.Recipe.AfterBuild) {
    "running the recipe's $($target.Recipe.AfterBuild)"
    Invoke-RecipeHook $target 'AfterBuild' @{ Exe = $exe }
}
# Where Foundation reads it, which may depend on what AfterBuild put there.
Install-InfoPlist $target $bin
"built: $exe"
exit 0
