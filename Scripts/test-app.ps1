# Builds an app's own XCTest suite against the shim and runs it.
#
#   .\Scripts\test-app.ps1 <app> [-Filter <regex>] [-Jobs <n>] [-BuildOnly] [-ScratchPath <dir>]
#
# <app> is what Scripts\build-app.ps1 takes. The app's sources and its tests
# (the test target that depends on its executable target) are lowered as
# build-app.ps1 lowers the app, and the adapter's test product is built. The
# script prints the census of compiler errors as build-app.ps1 does; the log
# goes to Apps\<Name>\build-tests.log. Then Scripts\run-app-tests.ps1 runs the
# tests, each in its own process, unless -BuildOnly is given.
#
# The native bridge is built too, while Swift builds, and put beside the test
# product. The tests run on the headless platform, which shows no window and
# needs no bridge for that; but a web view's engine is the bridge's
# (Microsoft Edge WebView2) whichever platform is in force, and the tests
# load the bridge for it.
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$App,
    # Run only the tests whose name ("<Module>.<Class>/<testName>") matches.
    [string]$Filter,
    # Tests run at once.
    [int]$Jobs = 4,
    [switch]$BuildOnly,
    [string]$ScratchPath
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')
. (Join-Path $PSScriptRoot 'app.ps1')

$target = Resolve-App $App
if (-not $target.Tests) { throw "$($target.Name) has no test target that depends on $($target.Product)" }
$bridgeBuild = Start-BridgeBuild -Fetch
try {
    Invoke-Lowering $target

    # The tests get the standard overlay too: the name pins are internal to the
    # module they are compiled into, and `@testable import <App>` would otherwise
    # make the app's copies one more candidate instead of the winner.
    $arguments = @('--output', (Join-Path $target.Work "Generated\$($target.Tests)"),
                   '--input', $target.TestsFolder, '--input', (Join-Path $root 'Overlay\Standard'))
    foreach ($file in $target.TestsExclude) { $arguments += @('--exclude', $file) }
    $arguments += @('--runtime', 'ObjectiveC', '--prelude', 'FoundationCompat',
                    '--xctest-entry-point', (Join-Path $target.Work 'Generated\XCTMain.swift'),
                    '--module-name', $target.Tests)
    & (Get-Lowerer) @arguments
    if ($LASTEXITCODE -ne 0) { throw 'lowering the tests failed' }
    Write-AdapterManifest $target

    $product = Join-Path (Get-AdapterBin $target $ScratchPath) "$($target.Name)PackageTests.xctest"
    $before = if (Test-Path $product) { (Get-Item $product).LastWriteTimeUtc } else { [datetime]::MinValue }
    $log = Join-Path $target.Work 'build-tests.log'
    "building $($target.Tests) (the log is $log)"
    $status = Invoke-AdapterBuild $target $ScratchPath $log @('--build-tests')
    Write-Census $log
    "$($target.Tests) build exit code: $status"
} finally {
    # Also when lowering or the build stopped: no build of the bridge is left running.
    Wait-BridgeBuild $bridgeBuild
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
if ($status -ne 0) { exit $status }
Copy-Item (Join-Path $root 'Bridge\build\Release\WSUBridge.dll') (Split-Path -Parent $product) -Force
if ($BuildOnly) { exit 0 }

$runArguments = @{ App = $App; Jobs = $Jobs }
if ($Filter) { $runArguments['Filter'] = $Filter }
if ($ScratchPath) { $runArguments['ScratchPath'] = $ScratchPath }
& (Join-Path $PSScriptRoot 'run-app-tests.ps1') @runArguments
