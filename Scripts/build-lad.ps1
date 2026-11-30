# Lowers LAD's sources and builds the LAD adapter.
#
#   .\Scripts\build-lad.ps1 [-ScratchPath <dir>] [-LowerOnly]
#
# Prints the number of compiler errors and the most common missing names,
# which is the progress measure for milestone 1 (see PLAN.md). The full log
# goes to Apps\LAD\build.log.
param(
    [string]$ScratchPath,
    [switch]$LowerOnly
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

$adapter = Join-Path $root 'Apps\LAD'
$upstream = Join-Path $adapter 'Upstream\Sources\LAD'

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
    --prelude 'FoundationCompat' `
    --copy "$(Join-Path $upstream 'Resources')=Resources"
if ($LASTEXITCODE -ne 0) { throw 'lowering failed' }
if ($LowerOnly) { return }

$buildArgs = @('build', '--package-path', $adapter, '--product', 'LAD')
if ($ScratchPath) { $buildArgs += @('--scratch-path', $ScratchPath) }
$log = Join-Path $adapter 'build.log'
swift @buildArgs 2>&1 | Out-File -Encoding utf8 $log
$status = $LASTEXITCODE

$errors = Select-String -Path $log -Pattern '^(.*?\.swift):(\d+):(\d+): error: (.*)$' |
    ForEach-Object { $_.Matches[0].Groups[4].Value } 
$unique = $errors | Sort-Object -Unique
"LAD build exit code: $status"
"compiler errors: $(@($errors).Count) lines, $(@($unique).Count) distinct messages"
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
