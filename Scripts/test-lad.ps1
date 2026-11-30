# Lowers LAD's sources and its XCTest suite, and builds the adapter's test product.
#
#   .\Scripts\test-lad.ps1 [-Upstream <LAD sources>] [-UpstreamTests <LAD tests>]
#                          [-ScratchPath <dir>] [-LowerOnly]
#
# Prints the number of compiler errors and the most common missing names, the
# way build-lad.ps1 does for the app. The full log goes to
# Apps\LAD\build-tests.log. Run the built tests with Scripts\run-lad-tests.ps1.
param(
    [string]$ScratchPath,
    # Where LAD's sources are (the folder holding LADApp.swift). Defaults to the
    # submodule in this checkout; a git worktree without the submodule passes
    # the main checkout's copy.
    [string]$Upstream,
    # Where LAD's tests are (the folder holding the XCTest files). Defaults to
    # Tests\LADTests beside the sources.
    [string]$UpstreamTests,
    [switch]$LowerOnly
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

$adapter = Join-Path $root 'Apps\LAD'
$upstream = if ($Upstream) { $Upstream } elseif ($env:WSU_LAD_UPSTREAM) { $env:WSU_LAD_UPSTREAM } else { Join-Path $adapter 'Upstream\Sources\LAD' }
$upstreamTests = if ($UpstreamTests) { $UpstreamTests } elseif ($env:WSU_LAD_UPSTREAM_TESTS) { $env:WSU_LAD_UPSTREAM_TESTS } else {
    Join-Path (Split-Path -Parent (Split-Path -Parent $upstream)) 'Tests\LADTests'
}
if (-not (Test-Path (Join-Path $upstream 'LADApp.swift'))) { throw "LAD sources not found at $upstream" }
if (-not (Get-ChildItem $upstreamTests -Filter *Tests.swift -ErrorAction SilentlyContinue)) { throw "LAD tests not found at $upstreamTests" }

# The app's sources, exactly as build-lad.ps1 lowers them.
& (Join-Path $PSScriptRoot 'build-lad.ps1') -Upstream $upstream -LowerOnly

# The tests. They get the standard overlay too: the name pins are internal to
# the module they are compiled into, and `@testable import LAD` would otherwise
# make the app's copies one more candidate instead of the winner.
$ErrorActionPreference = 'Continue'
$bin = (swift build --package-path $root --show-bin-path 2>$null | Select-Object -Last 1)
& (Join-Path $bin 'objc-lower.exe') `
    --output (Join-Path $adapter 'Generated\LADTests') `
    --input $upstreamTests `
    --input (Join-Path $root 'Overlay\Standard') `
    --runtime 'ObjectiveC' `
    --prelude 'FoundationCompat' `
    --xctest-entry-point (Join-Path $adapter 'Generated\XCTMain.swift') `
    --module-name 'LADTests'
if ($LASTEXITCODE -ne 0) { throw 'lowering the tests failed' }
if ($LowerOnly) { return }

# The adapter manifest declares the test target only when asked, so that the
# app builds in a checkout where the tests have never been lowered.
$env:WSU_LAD_TESTS = '1'

# As in build-lad.ps1: keep compiling after errors, use the native backend so
# that every file's errors are listed, and drop its cached plan, which misses
# new files and targets and then reports "0 errors" on a build that failed.
$buildArgs = @('build', '--package-path', "`"$adapter`"", '--build-tests',
               '--build-system', 'native', '-Xswiftc', '-continue-building-after-errors')
if ($ScratchPath) { $buildArgs += @('--scratch-path', "`"$ScratchPath`"") }
$scratch = if ($ScratchPath) { $ScratchPath } else { Join-Path $adapter '.build' }
Get-ChildItem $scratch -Recurse -Filter description.json -ErrorAction SilentlyContinue | Remove-Item -Force
$product = Join-Path $scratch 'x86_64-unknown-windows-msvc\debug\LADPackageTests.xctest'
$before = if (Test-Path $product) { (Get-Item $product).LastWriteTimeUtc } else { [datetime]::MinValue }
$log = Join-Path $adapter 'build-tests.log'
cmd /c "swift $($buildArgs -join ' ') > `"$log`" 2>&1"
$status = $LASTEXITCODE

# Each error is reported once per file and line; the build system repeats some.
$errorLines = Select-String -Path $log -Pattern '^(.*?\.swift:\d+:\d+): error: (.*)$' |
    ForEach-Object { $_.Matches[0].Groups[1].Value + '|' + $_.Matches[0].Groups[2].Value } | Sort-Object -Unique
$errors = $errorLines | ForEach-Object { ($_ -split '\|', 2)[1] }
$files = $errorLines | ForEach-Object { (($_ -split '\|', 2)[0] -replace ':\d+:\d+$', '') } | Sort-Object -Unique
"LAD test build exit code: $status"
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
# "0 errors" means something only together with a zero exit code and a test
# product that this run linked.
if ((Test-Path $product) -and ((Get-Item $product).LastWriteTimeUtc -gt $before)) {
    "test product linked: $product"
} elseif (Test-Path $product) {
    "test product NOT relinked by this run (up to date, or the build failed): $product"
} else {
    'test product NOT linked'
}
exit $status
