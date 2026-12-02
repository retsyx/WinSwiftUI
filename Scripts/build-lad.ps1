# Lowers LAD's sources and builds the LAD adapter.
#
#   .\Scripts\build-lad.ps1 [-ScratchPath <dir>] [-LowerOnly]
#
# Prints the number of compiler errors and the most common missing names,
# which is the progress measure for milestone 1 (see PLAN.md). The full log
# goes to Apps\LAD\build.log.
param(
    [string]$ScratchPath,
    # Where LAD's sources are. Defaults to the submodule in this checkout; a git
    # worktree without the submodule passes the main checkout's copy.
    [string]$Upstream,
    [switch]$LowerOnly
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

$adapter = Join-Path $root 'Apps\LAD'
$upstream = if ($Upstream) { $Upstream } elseif ($env:WSU_LAD_UPSTREAM) { $env:WSU_LAD_UPSTREAM } else { Join-Path $adapter 'Upstream\Sources\LAD' }
if (-not (Test-Path (Join-Path $upstream 'LADApp.swift'))) { throw "LAD sources not found at $upstream" }

$ErrorActionPreference = 'Continue'
swift build --package-path $root --product objc-lower 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) { throw "objc-lower failed to build; run 'swift build --product objc-lower' to see why" }
$bin = (swift build --package-path $root --show-bin-path 2>$null | Select-Object -Last 1)

& (Join-Path $bin 'objc-lower.exe') `
    --output (Join-Path $adapter 'Generated\LAD') `
    --input $upstream `
    --input (Join-Path $root 'Overlay\Standard') `
    --input (Join-Path $adapter 'Overlay') `
    --exclude 'Platform.swift' `
    --runtime 'ObjectiveC' `
    --prelude 'FoundationCompat' `
    --copy "$(Join-Path $upstream 'Resources')=Resources"
if ($LASTEXITCODE -ne 0) { throw 'lowering failed' }
if ($LowerOnly) { return }

# Keep compiling after errors so the log lists every file's errors, not just
# the first batch's. Captured through cmd so that long lines are not wrapped.
# The native backend is used because the default one stops at the first failed
# batch of files, which hides most of a module's errors.
$buildArgs = @('build', '--package-path', "`"$adapter`"", '--product', 'LAD',
               '--build-system', 'native', '-Xswiftc', '-continue-building-after-errors')
if ($ScratchPath) { $buildArgs += @('--scratch-path', "`"$ScratchPath`"") }
# The native backend caches its build plan and misses new source files and new
# dependency edges in the root package. Drop the cache so every run plans afresh;
# a stale plan shows up as "0 errors" with a failing exit code.
$scratch = if ($ScratchPath) { $ScratchPath } else { Join-Path $adapter '.build' }
Get-ChildItem $scratch -Recurse -Filter description.json -ErrorAction SilentlyContinue | Remove-Item -Force
$log = Join-Path $adapter 'build.log'
cmd /c "swift $($buildArgs -join ' ') > `"$log`" 2>&1"
$status = $LASTEXITCODE

# Each error is reported once per file and line; the build system repeats some.
$errorLines = Select-String -Path $log -Pattern '^(.*?\.swift:\d+:\d+): error: (.*)$' |
    ForEach-Object { $_.Matches[0].Groups[1].Value + '|' + $_.Matches[0].Groups[2].Value } | Sort-Object -Unique
$errors = $errorLines | ForEach-Object { ($_ -split '\|', 2)[1] }
$files = $errorLines | ForEach-Object { (($_ -split '\|', 2)[0] -replace ':\d+:\d+$', '') } | Sort-Object -Unique
# What LAD.exe needs beside it to show windows: the native bridge, the Windows
# App Runtime's bootstrap DLL and an application manifest. The bridge is built
# first (Bridge\build.ps1, which is incremental), so that the DLL copied is the
# one its header describes: the shim refuses a DLL of another version. Without
# them LAD still runs on the headless platform (WSU_PLATFORM=headless), as its
# tests do. And LAD's own Info.plist, unedited (Scripts\app-info-plist.ps1),
# which Windows Foundation reads beside the executable for Bundle.main: the
# bundle identifier, and the .lad design type, a package.
if ($status -eq 0) {
    $bridgeOut = Join-Path $root 'Bridge\build\Release'
    $binArgs = @('build', '--package-path', $adapter, '--show-bin-path', '--build-system', 'native')
    if ($ScratchPath) { $binArgs += @('--scratch-path', $ScratchPath) }
    $bin = (swift @binArgs 2>$null | Select-Object -Last 1)
    if ($bin -and (Test-Path (Join-Path $bin 'LAD.exe'))) {
        & (Join-Path $root 'Bridge\build.ps1') -NoTests | Select-Object -Last 1
        # The bridge's build takes over PATH with the compiler's environment.
        . (Join-Path $PSScriptRoot 'env.ps1')
        foreach ($file in 'WSUBridge.dll', 'Microsoft.WindowsAppRuntime.Bootstrap.dll') {
            Copy-Item (Join-Path $bridgeOut $file) $bin -Force
        }
        Copy-Item (Join-Path $root 'Bridge\tests\app.manifest') (Join-Path $bin 'LAD.exe.manifest') -Force
        # The checkout holds the sources at Sources\LAD.
        $checkout = Split-Path (Split-Path (Resolve-Path $upstream).Path)
        $plist = & (Join-Path $PSScriptRoot 'app-info-plist.ps1') -App LAD -Upstream $checkout
        if ($plist) { Copy-Item $plist (Join-Path $bin 'Info.plist') -Force }
    }
}
"LAD build exit code: $status"
"compiler errors: $(@($errors).Count) in $(@($files).Count) files"
$missing = $errors | ForEach-Object {
    if ($_ -match "cannot find (?:type )?'([^']+)' in scope") { "scope   $($Matches[1])" }
    elseif ($_ -match "has no member '([^']+)'") { "member  $($Matches[1])" }
    elseif ($_ -match "no such module '([^']+)'") { "module  $($Matches[1])" }
}
if ($missing) {
    'most common missing names:'
    $missing | Group-Object | Sort-Object Count -Descending | Select-Object -First 40 |
        ForEach-Object { '  {0,5}  {1}' -f $_.Count, $_.Name }
}
exit $status
