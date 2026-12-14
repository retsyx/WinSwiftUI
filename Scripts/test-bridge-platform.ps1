# Runs the scenarios of the platform over the native bridge.
#
#   .\Scripts\test-bridge-platform.ps1                 # build everything, run everything
#   .\Scripts\test-bridge-platform.ps1 -NoBuild        # run what is built
#   .\Scripts\test-bridge-platform.ps1 window input    # selected scenarios only
#
# Builds WSUBridge.dll (Bridge\build.ps1) and, at the same time, the scenario
# program (WSUBridgePlatformCheck), puts the DLL, the Windows App Runtime's bootstrap
# DLL and an application manifest beside the program, and runs, in order:
#
#   1. the program with no DLL to be found: it must stop with the loader's message;
#   2. the scenarios against the bridge;
#   3. the same scenarios against the headless platform (--headless);
#   4. each pending scenario alone against the bridge, which on a bridge that
#      lacks those functions must stop naming one "not implemented", and
#      against the headless platform, where it must pass;
#   5. the program with WSU_AUTOMATION naming a pipe this script made first:
#      it must say on standard error that the automation channel is not open,
#      and run on.
#
# The runs take the machine-wide lock the bridge's own tests take
# (Global\WSUBridgeTests): the scenarios use the clipboard, which they save
# and put back, and show a few small windows, never activated, in a corner
# of the primary screen. They do not move the pointer or press keys.
# Exit code 0 means every run went as expected.
[CmdletBinding(PositionalBinding = $false)]
param(
    [switch]$NoBuild,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Scenarios
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')
. (Join-Path $PSScriptRoot 'app.ps1')

$pending = @('controls', 'fields', 'scroll', 'menus', 'canvas', 'popover', 'swapchain', 'missing-export')

# MARK: Build

$bridgeOut = Join-Path $root 'Bridge\build\Release'
if (-not $NoBuild) {
    # The bridge builds in the background while Swift does.
    $bridgeBuild = Start-BridgeBuild
    try {
        $ErrorActionPreference = 'Continue'
        $output = swift build --package-path $root --product WSUBridgePlatformCheck 2>&1 | ForEach-Object { "$_" }
        $built = $LASTEXITCODE
        $output | Where-Object { $_ -match 'error:|Build complete' }
        $ErrorActionPreference = 'Stop'
    } finally {
        Wait-BridgeBuild $bridgeBuild
    }
    if ($built -ne 0) { throw 'WSUBridgePlatformCheck did not build' }
}
$ErrorActionPreference = 'Continue'
$bin = (swift build --package-path $root --show-bin-path 2>$null | Select-Object -Last 1)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $bin 'WSUBridgePlatformCheck.exe'
if (-not (Test-Path $exe)) { throw "$exe is not built" }
foreach ($file in 'WSUBridge.dll', 'Microsoft.WindowsAppRuntime.Bootstrap.dll') {
    Copy-Item (Join-Path $bridgeOut $file) $bin -Force
}
# A Swift-built executable has no manifest: without one the process is not
# DPI-aware and Windows scales its windows as bitmaps.
Copy-Item (Join-Path $root 'Bridge\tests\app.manifest') "$exe.manifest" -Force

# MARK: Running

function Invoke-Check([string]$program, [string[]]$arguments, [hashtable]$environment = @{}, [int]$timeoutSeconds = 300) {
    $info = New-Object Diagnostics.ProcessStartInfo $program
    $info.Arguments = (@($arguments) | Where-Object { $_ } | ForEach-Object { "`"$_`"" }) -join ' '
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.WorkingDirectory = Split-Path $program
    # The bridge's background mode: it activates no window at the system's
    # level, whatever a scenario asks (Bridge\INTERFACE-NOTES.md, 160).
    $info.EnvironmentVariables['WSU_BACKGROUND'] = '1'
    foreach ($name in $environment.Keys) { $info.EnvironmentVariables[$name] = $environment[$name] }
    $process = [Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($timeoutSeconds * 1000)) {
        $process.Kill()
        throw "$program $($info.Arguments) did not finish within $timeoutSeconds s"
    }
    $process.WaitForExit()
    return @{ Code = $process.ExitCode; Out = $stdout.Result; Err = $stderr.Result }
}

function Show([hashtable]$result) {
    if ($result.Out) { Write-Host $result.Out.TrimEnd() }
    if ($result.Err) { Write-Host $result.Err.TrimEnd() }
}

$failed = @()
$lock = New-Object Threading.Mutex($false, 'Global\WSUBridgeTests')
$held = $false
try {
    try { $held = $lock.WaitOne(900000) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (-not $held) { throw 'Another run of the bridge tests has held the machine-wide lock for 15 minutes' }

    # 1. No DLL: a copy of the program in a folder of its own, pointed nowhere.
    Write-Host '== no DLL'
    $alone = Join-Path ([IO.Path]::GetTempPath()) "WSUBridgePlatformCheck-$PID"
    New-Item -ItemType Directory -Force $alone | Out-Null
    try {
        Copy-Item $exe $alone
        $result = Invoke-Check (Join-Path $alone 'WSUBridgePlatformCheck.exe') @('launch') @{ WSU_BRIDGE_PATH = (Join-Path $alone 'nowhere\WSUBridge.dll') } 60
        $message = ($result.Err -split "`n" | Where-Object { $_ -match 'was not found' } | Select-Object -First 1)
        if ($result.Code -ne 0 -and $message) {
            Write-Host "  ok   the first use of the platform stops with the loader's message (exit $($result.Code)):"
            Write-Host "       $($message.Trim())"
        } else {
            Show $result
            Write-Host "  FAIL the program without a DLL exited $($result.Code) without the loader's message"
            $failed += 'no DLL'
        }
    } finally {
        Remove-Item -Recurse -Force $alone -ErrorAction SilentlyContinue
    }

    # 2 and 3. The scenarios, both ways.
    foreach ($mode in @('bridge', 'headless')) {
        Write-Host "== $mode"
        $arguments = @($Scenarios | Where-Object { $_ -notin $pending })
        # Only pending scenarios were named: they run below.
        if ($Scenarios -and $arguments.Count -eq 0) { continue }
        if ($mode -eq 'headless') { $arguments = @('--headless') + $arguments }
        $result = Invoke-Check $exe $arguments
        Show $result
        if ($result.Code -ne 0) { $failed += $mode }
    }

    # 4. The pending scenarios, one at a time.
    $selectedPending = if ($Scenarios) { @($Scenarios | Where-Object { $_ -in $pending }) } else { $pending }
    foreach ($scenario in $selectedPending) {
        Write-Host "== $scenario (pending), bridge"
        $result = Invoke-Check $exe @($scenario) @{} 120
        $trap = ($result.Err -split "`n" | Where-Object { $_ -match 'is not implemented' } | Select-Object -First 1)
        if ($result.Code -eq 0) {
            Write-Host '  ok   passes on this bridge'
        } elseif ($trap) {
            Write-Host "  ok   not implemented yet, and says so (exit $($result.Code)):"
            Write-Host "       $($trap.Trim())"
        } else {
            Show $result
            Write-Host "  FAIL exited $($result.Code) without naming a function that is not implemented"
            $failed += "$scenario (bridge)"
        }
        if ($scenario -eq 'missing-export') { continue }
        Write-Host "== $scenario (pending), headless"
        $result = Invoke-Check $exe @('--headless', $scenario) @{} 120
        if ($result.Code -eq 0) {
            ($result.Out -split "`n" | Where-Object { $_ -match '^\s+(ok|skip|FAIL)' }) | ForEach-Object { Write-Host $_.TrimEnd() }
        } else {
            Show $result
            $failed += "$scenario (headless)"
        }
    }

    # 5. A pipe of the channel's name made first by someone else.
    if (-not $Scenarios) {
        Write-Host '== automation, its pipe name taken'
        $taken = "wsu-platform-check-taken-$PID"
        $squatter = New-Object IO.Pipes.NamedPipeServerStream($taken, [IO.Pipes.PipeDirection]::InOut, 4)
        try {
            $result = Invoke-Check $exe @('launch') @{ WSU_AUTOMATION = $taken } 120
            $message = ($result.Err -split "`n" | Where-Object { $_ -match 'automation channel is not open' } | Select-Object -First 1)
            if ($result.Code -eq 0 -and $message) {
                Write-Host '  ok   the launch says why it has no channel, and runs on:'
                Write-Host "       $($message.Trim())"
            } else {
                Show $result
                Write-Host "  FAIL exited $($result.Code); the message was not on standard error"
                $failed += 'automation, its pipe name taken'
            }
        } finally {
            $squatter.Dispose()
        }
    }
} finally {
    if ($held) { $lock.ReleaseMutex() }
    $lock.Dispose()
}

if ($failed) { Write-Host "FAILED: $($failed -join ', ')"; exit 1 }
Write-Host 'PASSED'
exit 0
