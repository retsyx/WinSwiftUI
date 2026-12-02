# Builds the bridge and runs its automated tests.
#
#   .\Bridge\tests\run-tests.ps1                       # Release
#   .\Bridge\tests\run-tests.ps1 -Configuration Debug  # also checks the UI-thread guard
#   .\Bridge\tests\run-tests.ps1 text images           # selected scenarios
#
# The tests open a few small windows on the desktop, never activated or
# always on top, and close them again; the bridge runs in its background
# mode (WSU_BACKGROUND=1). They do not capture the screen or synthesize
# input. Exit code 0 means every check passed.
[CmdletBinding(PositionalBinding = $false)]
param(
    [ValidateSet('Release', 'Debug')][string]$Configuration = 'Release',
    [switch]$NoBuild,
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Scenarios
)
$ErrorActionPreference = 'Stop'
$bridge = Split-Path $PSScriptRoot -Parent
if (-not $NoBuild) { & (Join-Path $bridge 'build.ps1') -Configuration $Configuration }
$out = Join-Path $bridge "build\$Configuration"
$exe = Join-Path $out 'BridgeTests.exe'

function Invoke-Test([string[]]$arguments, [int]$timeoutSeconds) {
    $info = New-Object Diagnostics.ProcessStartInfo $exe
    $info.Arguments = (@($arguments) | Where-Object { $_ } | ForEach-Object { "`"$_`"" }) -join ' '
    $info.UseShellExecute = $false
    # The bridge's background mode: it activates no window at the system's
    # level, whatever a test asks (INTERFACE-NOTES 160).
    $info.EnvironmentVariables['WSU_BACKGROUND'] = '1'
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.WorkingDirectory = $out
    $process = [Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($timeoutSeconds * 1000)) {
        $process.Kill()
        throw "BridgeTests.exe did not finish within $timeoutSeconds s"
    }
    $process.WaitForExit()
    return @{ Code = $process.ExitCode; Out = $stdout.Result; Err = $stderr.Result }
}

# One run at a time on the machine. The tests use things there is one of: the
# clipboard, the active window, the single-instance key. Several checkouts of
# this repository run this script at once (one per work package), and without
# the lock their runs break each other, and could leave the user's clipboard
# holding a test's contents.
$lock = New-Object Threading.Mutex($false, 'Global\WSUBridgeTests')
$held = $false
try {
    try { $held = $lock.WaitOne(900000) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (-not $held) { throw 'Another run of the bridge tests has held the machine-wide lock for 15 minutes' }

    $result = Invoke-Test $Scenarios 300
    Write-Host $result.Out
    if ($result.Err) { Write-Host $result.Err }
    $failed = $result.Code -ne 0

    if ($Configuration -eq 'Debug' -and -not $Scenarios) {
        # A UI-thread function called from another thread must end the process
        # with a fail-fast in a Debug build.
        $violation = Invoke-Test @('--thread-violation') 60
        $code = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$violation.Code), 0)
        Write-Host $violation.Out.Trim()
        Write-Host $violation.Err.Trim()
        if ($code -eq [uint32]3221226505) { # 0xC0000409, STATUS_STACK_BUFFER_OVERRUN: a fail-fast
            Write-Host ('thread check: ok, the process ended with 0x{0:X8} (fail-fast)' -f $code)
        } else {
            Write-Host ('thread check: FAIL, exit code 0x{0:X8}' -f $code)
            $failed = $true
        }
    }
} finally {
    if ($held) { $lock.ReleaseMutex() }
    $lock.Dispose()
}

if ($failed) { Write-Host 'FAILED'; exit 1 }
Write-Host 'PASSED'
exit 0
