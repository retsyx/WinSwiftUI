# Runs LAD's XCTest suite against the shim, every test in its own process, and
# sorts the results: passed, failed, skipped, trapped on an unimplemented shim
# member, crashed, or timed out.
#
#   .\Scripts\run-lad-tests.ps1 [-Jobs <n>] [-TimeoutSeconds <n>] [-Filter <regex>]
#                               [-ScratchPath <dir>] [-OutputPath <dir>]
#
# Build the tests first with Scripts\test-lad.ps1. Results go to
# Apps\LAD\test-results (ignored by git): results.jsonl with one record per
# test, output\ with each test's raw output, and summary.md.
#
# Why one process per test: an unimplemented shim member traps, a trap ends
# the process, and XCTest on Windows runs every test in one process. One gap
# would hide every test after it.
#
# What keeps a run off the user's desktop:
# - Each test runs with its own empty folder as working directory, as TEMP and
#   TMP, and as the profile folders (USERPROFILE, APPDATA, LOCALAPPDATA), so
#   that what Foundation derives from those lands there. The folder is deleted
#   when the test ends.
# - Foundation writes `UserDefaults.standard` to %LOCALAPPDATA%\<executable
#   name>.plist of the real profile whatever the environment says. Each worker
#   therefore runs the tests through its own hard link to the test product,
#   whose name no other program uses, and the runner deletes that link's
#   preferences file after every test. (The link also gives the product the
#   .exe extension, without which neither PowerShell nor cmd will start it.)
# - Each test's processes are held in a job object and ended with the test.
# - Before and after the run the script lists the places a stray file would
#   land (the drive root, the profile folder, Documents, Desktop, AppData) and
#   reports anything new.
# - Tests listed in Apps\LAD\test-exclusions.txt are not run.
param(
    [string]$ScratchPath,
    # Tests run at once.
    [int]$Jobs = 4,
    # A test still running after this long is ended and recorded as timed out.
    [int]$TimeoutSeconds = 120,
    # Run only the tests whose name ("LADTests.Class/testName") matches.
    [string]$Filter,
    [string]$ExclusionsPath,
    [string]$OutputPath
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

$adapter = Join-Path $root 'Apps\LAD'
$scratch = if ($ScratchPath) { $ScratchPath } else { Join-Path $adapter '.build' }
$binDir = Join-Path $scratch 'x86_64-unknown-windows-msvc\debug'
$product = Join-Path $binDir 'LADPackageTests.xctest'
if (-not (Test-Path $product)) { throw "Test product not found at $product; run Scripts\test-lad.ps1 first" }
if (-not $ExclusionsPath) { $ExclusionsPath = Join-Path $adapter 'test-exclusions.txt' }
if (-not $OutputPath) { $OutputPath = Join-Path $adapter 'test-results' }

# XCTest and Testing are not beside the Swift runtime; `swift test` adds them
# to the path, and so must anything else that starts the test product.
$developer = Split-Path -Parent (Split-Path -Parent $env:SDKROOT.TrimEnd('\'))
$testLibraries = @(Get-ChildItem (Join-Path $developer 'Library') -Directory |
    ForEach-Object { Join-Path $_.FullName 'usr\bin64' } | Where-Object { Test-Path $_ })
$childPath = (@($testLibraries) + @($env:Path)) -join ';'

# ---------------------------------------------------------------------------
# Native helpers: a job object per test, and no crash dialogs.

Add-Type -Namespace WSU -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern IntPtr CreateJobObjectW(IntPtr attributes, string name);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool TerminateJobObject(IntPtr job, uint exitCode);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool CloseHandle(IntPtr handle);
[DllImport("kernel32.dll")]
public static extern uint SetErrorMode(uint mode);
'@
# SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX,
# inherited by every process started from here: a crashing test must not put
# a dialog on the screen.
[void][WSU.Native]::SetErrorMode(0x8003)

# ---------------------------------------------------------------------------
# The tests.

function Get-TestNames {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $product
    $psi.Arguments = '--list-tests'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['Path'] = $childPath
    $process = [System.Diagnostics.Process]::Start($psi)
    $errorTask = $process.StandardError.ReadToEndAsync()
    $text = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    $names = @($text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[\w.]+\.[\w]+/[\w]+$' })
    if (-not $names) { throw "The test product listed no tests. Its output was:`n$text`n$($errorTask.Result)" }
    return $names
}

$allTests = Get-TestNames
$excluded = @{}
if (Test-Path $ExclusionsPath) {
    foreach ($line in Get-Content $ExclusionsPath) {
        $entry = ($line -split '#', 2)
        $name = $entry[0].Trim()
        if ($name) { $excluded[$name] = if ($entry.Count -gt 1) { $entry[1].Trim() } else { '' } }
    }
}
$selected = @($allTests | Where-Object { -not $Filter -or $_ -match $Filter })
$toRun = @($selected | Where-Object { -not $excluded.ContainsKey($_) })
"tests in the product: $($allTests.Count); selected: $($selected.Count); excluded: $($selected.Count - $toRun.Count); to run: $($toRun.Count)"

# ---------------------------------------------------------------------------
# LAD's tests write diagnostic files to /tmp and /private/tmp by literal path.
# Until the shim translates those paths, Foundation reads them as folders at
# the root of the working directory's drive. They do not exist on a normal
# Windows drive, so the writes fail and leave nothing; if one does exist, the
# tests would fill it, so the run does not start.

$sandboxDrive = (Split-Path -Qualifier ([IO.Path]::GetTempPath())) + '\'
foreach ($unixFolder in 'tmp', 'private', 'var') {
    $rooted = Join-Path $sandboxDrive $unixFolder
    if (Test-Path -LiteralPath $rooted) {
        throw "$rooted exists. LAD's tests write to /$unixFolder by literal path and would leave files there; the run was not started."
    }
}

# ---------------------------------------------------------------------------
# Places a stray file would land. Listed before and after the run.

$realProfile = [Environment]::GetFolderPath('UserProfile')
$realLocal = [Environment]::GetFolderPath('LocalApplicationData')
$realRoaming = [Environment]::GetFolderPath('ApplicationData')
$watched = @(
    (Split-Path -Qualifier $realProfile) + '\', $realProfile, (Join-Path $realProfile 'Documents'),
    (Join-Path $realProfile 'Desktop'), (Join-Path $realProfile 'Downloads'), (Join-Path $realProfile 'Library'),
    $realLocal, $realRoaming, (Join-Path $realProfile 'Documents\LAD'), 'C:\tmp', 'C:\private', 'C:\var'
) | Select-Object -Unique
function Get-WatchedEntries {
    $entries = New-Object System.Collections.Generic.HashSet[string]
    foreach ($folder in $watched) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($item in Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue) { [void]$entries.Add($item.FullName) }
    }
    return ,$entries
}
$before = Get-WatchedEntries

# ---------------------------------------------------------------------------
# Running.

$runRoot = Join-Path ([IO.Path]::GetTempPath()) ("wsu-lad-tests-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $runRoot | Out-Null
if (Test-Path $OutputPath) { Remove-Item -Recurse -Force $OutputPath }
$rawDir = Join-Path $OutputPath 'output'
New-Item -ItemType Directory -Force $rawDir | Out-Null

# One hard link to the product per worker. See the note on UserDefaults above.
$workers = @()
for ($index = 0; $index -lt $Jobs; $index++) {
    $link = Join-Path $binDir "LADPackageTests-worker$index.exe"
    if (Test-Path $link) { Remove-Item -Force $link }
    New-Item -ItemType HardLink -Path $link -Target $product | Out-Null
    $workers += [pscustomobject]@{ Link = $link; Preferences = (Join-Path $realLocal ((Split-Path -Leaf $link) + '.plist')); Running = $null }
}

function Start-Test($worker, [string]$name, [int]$number) {
    $box = Join-Path $runRoot ("t$number")
    foreach ($sub in '', 'tmp', 'AppData\Local', 'AppData\Roaming', 'Documents', 'Desktop', 'Downloads') {
        New-Item -ItemType Directory -Force (Join-Path $box $sub) | Out-Null
    }
    $outFile = Join-Path $rawDir (($name -replace '[\\/:]', '.') + '.txt')
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    $psi.Arguments = "/d /s /c `"`"$($worker.Link)`" `"$name`" > `"$outFile`" 2>&1`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $box
    $environment = @{
        Path = $childPath; TEMP = (Join-Path $box 'tmp'); TMP = (Join-Path $box 'tmp'); TMPDIR = (Join-Path $box 'tmp')
        USERPROFILE = $box; HOME = $box; CFFIXED_USER_HOME = $box
        APPDATA = (Join-Path $box 'AppData\Roaming'); LOCALAPPDATA = (Join-Path $box 'AppData\Local')
        # No backtrace on a crash: the trap message is what is wanted, at once.
        SWIFT_BACKTRACE = 'enable=no'
    }
    foreach ($key in $environment.Keys) { $psi.EnvironmentVariables[$key] = $environment[$key] }
    $job = [WSU.Native]::CreateJobObjectW([IntPtr]::Zero, $null)
    $process = [System.Diagnostics.Process]::Start($psi)
    [void][WSU.Native]::AssignProcessToJobObject($job, $process.Handle)
    $worker.Running = [pscustomobject]@{
        Name = $name; Process = $process; Job = $job; Box = $box; Output = $outFile
        Started = [DateTime]::UtcNow; HadPreferences = (Test-Path -LiteralPath $worker.Preferences)
    }
}

function Complete-Test($worker, [bool]$timedOut) {
    $run = $worker.Running
    $worker.Running = $null
    # Ends anything the test started and left behind, and the test itself on a timeout.
    [void][WSU.Native]::TerminateJobObject($run.Job, 1)
    $run.Process.WaitForExit()
    [void][WSU.Native]::CloseHandle($run.Job)
    $seconds = [Math]::Round(([DateTime]::UtcNow - $run.Started).TotalSeconds, 2)
    $exitCode = $run.Process.ExitCode
    $run.Process.Dispose()

    $wrotePreferences = $false
    if ((Test-Path -LiteralPath $worker.Preferences) -and -not $run.HadPreferences) {
        $wrotePreferences = $true
        Remove-Item -LiteralPath $worker.Preferences -Force
    }
    for ($attempt = 0; $attempt -lt 5 -and (Test-Path -LiteralPath $run.Box); $attempt++) {
        try { Remove-Item -LiteralPath $run.Box -Recurse -Force -ErrorAction Stop } catch { Start-Sleep -Milliseconds 200 }
    }

    $text = if (Test-Path -LiteralPath $run.Output) { [IO.File]::ReadAllText($run.Output) } else { '' }
    $record = [ordered]@{
        test = $run.Name; outcome = ''; seconds = $seconds; exitCode = $exitCode; message = ''
        member = ''; site = ''; wrotePreferences = $wrotePreferences
    }
    $caseLine = [regex]::Match($text, "Test Case '[^']+' (passed|failed|skipped) \(")
    $trap = [regex]::Match($text, 'Fatal error: WinSwiftUI: (.+) is not implemented yet \(([^():]+):(\d+)\)')
    $fatal = [regex]::Match($text, '(?m)^.*Fatal error: (.*)$')
    $assertion = [regex]::Match($text, '(?m)^.*?: error: (?:[\w.]+ : )?(.*)$')
    if ($timedOut) {
        $record.outcome = 'timedOut'
        $record.message = "still running after $TimeoutSeconds seconds"
    } elseif ($trap.Success) {
        $record.outcome = 'trapped'
        $record.member = $trap.Groups[1].Value
        $record.site = $trap.Groups[2].Value + ':' + $trap.Groups[3].Value
        $record.message = "WinSwiftUI: $($record.member) is not implemented yet"
    } elseif ($fatal.Success) {
        $record.outcome = 'crashed'
        $record.message = $fatal.Groups[1].Value.Trim()
    } elseif ($caseLine.Success -and $caseLine.Groups[1].Value -eq 'passed' -and $exitCode -eq 0) {
        $record.outcome = 'passed'
    } elseif ($caseLine.Success -and $caseLine.Groups[1].Value -eq 'skipped') {
        $record.outcome = 'skipped'
        $skip = [regex]::Match($text, '(?m)^.*Test skipped(?:: | - )?(.*)$')
        $record.message = $skip.Groups[1].Value.Trim()
    } elseif ($caseLine.Success -and $caseLine.Groups[1].Value -eq 'failed') {
        $record.outcome = 'failed'
        $record.message = $assertion.Groups[1].Value.Trim()
    } else {
        # The process ended without XCTest reporting on the test.
        $record.outcome = 'crashed'
        $record.message = 'exit code 0x{0:X8} with no report from XCTest' -f $exitCode
        $last = @($text -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -Last 1
        if ($last) { $record.message += "; last output: $last" }
    }
    if ($record.message.Length -gt 600) { $record.message = $record.message.Substring(0, 600) + '...' }
    return [pscustomobject]$record
}

$results = New-Object System.Collections.Generic.List[object]
$queue = New-Object System.Collections.Generic.Queue[string]
foreach ($name in $toRun) { $queue.Enqueue($name) }
$resultsFile = Join-Path $OutputPath 'results.jsonl'
$number = 0
$startedAt = Get-Date
try {
    while ($queue.Count -gt 0 -or ($workers | Where-Object { $_.Running })) {
        foreach ($worker in $workers) {
            if ($worker.Running) {
                $run = $worker.Running
                $timedOut = -not $run.Process.HasExited -and
                    ([DateTime]::UtcNow - $run.Started).TotalSeconds -gt $TimeoutSeconds
                if ($run.Process.HasExited -or $timedOut) {
                    $record = Complete-Test $worker $timedOut
                    $results.Add($record)
                    [IO.File]::AppendAllText($resultsFile, ($record | ConvertTo-Json -Compress) + "`n")
                    if ($results.Count % 50 -eq 0) {
                        $counts = ($results | Group-Object outcome | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '
                        "  $($results.Count) of $($toRun.Count) done: $counts"
                    }
                }
            }
            if (-not $worker.Running -and $queue.Count -gt 0) {
                $number++
                Start-Test $worker $queue.Dequeue() $number
            }
        }
        Start-Sleep -Milliseconds 50
    }
} finally {
    foreach ($worker in $workers) {
        if ($worker.Running) { [void](Complete-Test $worker $true) }
        if (Test-Path -LiteralPath $worker.Preferences) { Remove-Item -LiteralPath $worker.Preferences -Force }
        if (Test-Path -LiteralPath $worker.Link) { Remove-Item -LiteralPath $worker.Link -Force }
    }
    if (Test-Path -LiteralPath $runRoot) { Remove-Item -LiteralPath $runRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
$elapsed = (Get-Date) - $startedAt

$after = Get-WatchedEntries
$strays = @($after | Where-Object { -not $before.Contains($_) } | Sort-Object)

# ---------------------------------------------------------------------------
# Summary.

# The type that declares the member at a trap site, read from the shim's source:
# `#function` gives "withUniqueName()", and the ranked list wants
# "NSPasteboard.withUniqueName()".
$sourceCache = @{}
function Resolve-Member([string]$member, [string]$site) {
    # A message written by hand already says what it is about.
    if ($member -cmatch '^[A-Z]\w*[.<]' -or $member -match ' ') { return $member }
    $fileId, $lineText = $site -split ':', 2
    $module, $file = $fileId -split '/', 2
    $folder = Join-Path $root ('Sources\' + ($module -replace '^WSU', ''))
    if (-not (Test-Path $folder)) { $folder = Join-Path $root "Sources\$module" }
    if (-not $sourceCache.ContainsKey($fileId)) {
        $path = Get-ChildItem $folder -Recurse -Filter $file -ErrorAction SilentlyContinue | Select-Object -First 1
        $sourceCache[$fileId] = if ($path) { ,@(Get-Content -LiteralPath $path.FullName) } else { $null }
    }
    $lines = $sourceCache[$fileId]
    if (-not $lines) { return $member }
    $index = [int]$lineText - 1
    $indent = ($lines[$index] -replace '^(\s*).*$', '$1').Length
    $types = @()
    for ($i = $index; $i -ge 0; $i--) {
        $match = [regex]::Match($lines[$i], '^(\s*)(?:[@\w().,: ]*\s)?(?:class|struct|enum|extension|protocol|actor)\s+([\w.]+)')
        if ($match.Success -and $match.Groups[1].Value.Length -lt $indent -and $lines[$i] -notmatch '^\s*//' -and
            $lines[$i] -notmatch '\b(?:class|static)\s+(?:var|func|let)\b') {
            $types = @($match.Groups[2].Value) + $types
            $indent = $match.Groups[1].Value.Length
            if ($indent -eq 0) { break }
        }
    }
    if ($types) { return ($types -join '.') + '.' + $member }
    return $member
}

$trapped = @($results | Where-Object { $_.outcome -eq 'trapped' })
# Grouped by member as well as by site: every primitive SwiftUI view traps
# from one line, naming its own type.
$ranked = $trapped | Group-Object member, site | ForEach-Object {
    $first = $_.Group[0]
    [pscustomobject]@{ Count = $_.Count; Member = (Resolve-Member $first.member $first.site); Site = $first.site }
} | Sort-Object @{ Expression = 'Count'; Descending = $true }, Member

$summary = New-Object System.Collections.Generic.List[string]
$summary.Add("# LAD test run")
$summary.Add('')
$summary.Add("Run on $(Get-Date -Format 'yyyy-MM-dd HH:mm'): $($toRun.Count) tests, $Jobs at a time, $TimeoutSeconds s limit each, $([Math]::Round($elapsed.TotalMinutes, 1)) minutes.")
$summary.Add('')
$summary.Add('| Outcome | Tests |')
$summary.Add('| --- | ---: |')
foreach ($outcome in 'passed', 'failed', 'skipped', 'trapped', 'crashed', 'timedOut') {
    $summary.Add("| $outcome | $(@($results | Where-Object { $_.outcome -eq $outcome }).Count) |")
}
$summary.Add("| excluded, not run | $($selected.Count - $toRun.Count) |")
$summary.Add("| **total** | **$($selected.Count)** |")
$summary.Add('')
$summary.Add('## Unimplemented members, by the number of tests each stopped')
$summary.Add('')
$summary.Add('| Tests | Member | Declared at |')
$summary.Add('| ---: | --- | --- |')
foreach ($entry in $ranked) { $summary.Add("| $($entry.Count) | ``$($entry.Member)`` | $($entry.Site) |") }
foreach ($section in @(@('failed', 'Failed'), @('crashed', 'Crashed'), @('timedOut', 'Timed out'), @('skipped', 'Skipped'))) {
    $group = @($results | Where-Object { $_.outcome -eq $section[0] })
    $summary.Add('')
    $summary.Add("## $($section[1]): $($group.Count)")
    $summary.Add('')
    foreach ($byMessage in ($group | Group-Object message | Sort-Object Count -Descending)) {
        $summary.Add("- $($byMessage.Count) x ``$($byMessage.Name)``")
        foreach ($record in ($byMessage.Group | Select-Object -First 12)) { $summary.Add("  - $($record.test)") }
        if ($byMessage.Count -gt 12) { $summary.Add("  - and $($byMessage.Count - 12) more") }
    }
}
$summary.Add('')
$summary.Add('## Outside the sandbox')
$summary.Add('')
$wrote = @($results | Where-Object { $_.wrotePreferences })
$summary.Add("Tests that wrote UserDefaults.standard, whose file the runner then deleted: $($wrote.Count).")
if ($strays.Count -eq 0) {
    $summary.Add('Nothing new appeared in the watched folders.')
} else {
    $summary.Add('New entries in the watched folders (other programs write here too; check each):')
    foreach ($stray in $strays) { $summary.Add("- $stray") }
}
if ($excluded.Count -gt 0) {
    $summary.Add('')
    $summary.Add('## Excluded')
    $summary.Add('')
    foreach ($name in ($excluded.Keys | Sort-Object)) { $summary.Add("- ${name}: $($excluded[$name])") }
}
$summaryFile = Join-Path $OutputPath 'summary.md'
[IO.File]::WriteAllLines($summaryFile, $summary)

''
"ran $($results.Count) tests in $([Math]::Round($elapsed.TotalMinutes, 1)) minutes"
foreach ($outcome in 'passed', 'failed', 'skipped', 'trapped', 'crashed', 'timedOut') {
    '  {0,-9} {1,5}' -f $outcome, @($results | Where-Object { $_.outcome -eq $outcome }).Count
}
"new entries in watched folders: $($strays.Count)"
"results: $resultsFile"
"summary: $summaryFile"
