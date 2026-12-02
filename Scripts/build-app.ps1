# Lowers a target app's sources and builds its adapter.
#
#   .\Scripts\build-app.ps1 -App Hello [-Sources <dir>] [-ScratchPath <dir>] [-NoBridge] [-LowerOnly]
#
# -LowerOnly stops after lowering, as Scripts\package-app.ps1 uses it.
#
# The app's adapter is Apps\<App>\Package.swift; its sources are in
# Apps\<App>\Source unless -Sources says otherwise. The sources are never
# edited: objc-lower writes lowered copies to Apps\<App>\Generated\<App>, and
# the adapter compiles those. See "Build pipeline for a target app" in PLAN.md.
#
# The app's own Info.plist, when it has one, is put beside the executable,
# where Windows Foundation reads it for Bundle.main (Scripts\app-info-plist.ps1
# says where an app's is).
#
# Unless -NoBridge is given, the native bridge is built (Bridge\build.ps1,
# which is incremental), and WSUBridge.dll, the Windows App Runtime's
# bootstrap DLL and an application manifest are put beside the executable,
# which is all it needs to run. The bridge is built every time, so that the
# DLL given to the app is the one its header describes: the shim refuses a
# DLL of another version.
#
# LAD has a script of its own (build-lad.ps1), which also prints the census
# of compiler errors.
param(
    [Parameter(Mandatory = $true)][string]$App,
    [string]$Sources,
    [string]$ScratchPath,
    [switch]$NoBridge,
    [switch]$LowerOnly
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

$adapter = Join-Path $root "Apps\$App"
if (-not (Test-Path (Join-Path $adapter 'Package.swift'))) { throw "no adapter at $adapter" }
$source = if ($Sources) { $Sources } else { Join-Path $adapter 'Source' }
if (-not (Test-Path $source)) { throw "sources not found at $source" }

$ErrorActionPreference = 'Continue'
swift build --package-path $root --product objc-lower 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "objc-lower failed to build; run 'swift build --product objc-lower' to see why" }
$tools = (swift build --package-path $root --show-bin-path 2>$null | Select-Object -Last 1)

$lowerArgs = @('--output', (Join-Path $adapter "Generated\$App"),
               '--input', $source,
               '--input', (Join-Path $root 'Overlay\Standard'),
               '--runtime', 'ObjectiveC', '--prelude', 'FoundationCompat')
$overlay = Join-Path $adapter 'Overlay'
if (Test-Path $overlay) { $lowerArgs += @('--input', $overlay) }
& (Join-Path $tools 'objc-lower.exe') @lowerArgs
if ($LASTEXITCODE -ne 0) { throw 'lowering failed' }
if ($LowerOnly) { return }

$buildArgs = @('build', '--package-path', "`"$adapter`"", '--product', $App)
if ($ScratchPath) { $buildArgs += @('--scratch-path', "`"$ScratchPath`"") }
$log = Join-Path $adapter 'build.log'
cmd /c "swift $($buildArgs -join ' ') > `"$log`" 2>&1"
$status = $LASTEXITCODE
Select-String -Path $log -Pattern 'error:' | Select-Object -First 40 | ForEach-Object { $_.Line }
"$App build exit code: $status"
if ($status -ne 0) { exit $status }

$binArgs = @('build', '--package-path', $adapter, '--show-bin-path')
if ($ScratchPath) { $binArgs += @('--scratch-path', $ScratchPath) }
$bin = (swift @binArgs 2>$null | Select-Object -Last 1)
$exe = Join-Path $bin "$App.exe"
if (-not (Test-Path $exe)) { throw "$exe was not produced" }
$plist = & (Join-Path $PSScriptRoot 'app-info-plist.ps1') -App $App
if ($plist) { Copy-Item $plist (Join-Path $bin 'Info.plist') -Force }

if (-not $NoBridge) {
    $bridgeOut = Join-Path $root 'Bridge\build\Release'
    & (Join-Path $root 'Bridge\build.ps1') -NoTests | Select-Object -Last 1
    # The bridge's build takes over PATH with the compiler's environment.
    . (Join-Path $PSScriptRoot 'env.ps1')
    foreach ($file in 'WSUBridge.dll', 'Microsoft.WindowsAppRuntime.Bootstrap.dll') {
        Copy-Item (Join-Path $bridgeOut $file) $bin -Force
    }
    # A Swift-built executable has no manifest: without one the process is not
    # DPI-aware and Windows scales its windows as bitmaps.
    Copy-Item (Join-Path $root 'Bridge\tests\app.manifest') "$exe.manifest" -Force
}
"built: $exe"
exit 0
