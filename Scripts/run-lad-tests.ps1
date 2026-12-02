# Runs LAD's XCTest suite against the shim, every test in its own process, and
# sorts the results: passed, failed, skipped, trapped on an unimplemented shim
# member, crashed, or timed out.
#
#   .\Scripts\run-lad-tests.ps1 [-Jobs <n>] [-TimeoutSeconds <n>] [-Filter <regex>]
#                               [-ScratchPath <dir>] [-OutputPath <dir>] [-UpstreamRoot <dir>]
#                               [-RuntimePayload <dir> [-InstalledRuntime <dir>]]
#
# With -RuntimePayload (and an installed copy, -InstalledRuntime), the tests
# that build with LAD's real CAD worker find its runtime; see
# Apps\LAD\Runtime\README.md. Those tests also need LAD_RUN_ENGINE_TESTS=1 in
# the environment.
#
# Build the tests first with Scripts\test-lad.ps1. Results go to
# Apps\LAD\test-results (ignored by git): results.jsonl with one record per
# test, output\ with each test's raw output, run.json with the facts of the
# run, and summary.md, which Scripts\summarize-lad-tests.ps1 writes from them.
# A trap's raw output ends with the Swift runtime's backtrace, which shows the
# path from the test to the unimplemented member. Producing it takes several
# seconds, and is most of the time a run takes.
#
# Why one process per test: an unimplemented shim member traps, a trap ends
# the process, and XCTest on Windows runs every test in one process. One gap
# would hide every test after it.
#
# What keeps a run off the user's desktop:
# - Each test runs with its own empty folder as working directory, as TEMP and
#   TMP, as the profile folders (USERPROFILE, APPDATA, LOCALAPPDATA), so
#   that what Foundation derives from those lands there, and as its home
#   (HOME, and CFFIXED_USER_HOME, which the shim's home lookups answer with,
#   as a Mac's do). The folder is deleted when the test ends.
# - Its PATH holds the test libraries, the Swift runtime and the system's own
#   folders, and none of the user's: no test finds the user's programs.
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
    [string]$OutputPath,
    # LAD's checkout: the folder holding Engine, Sources and Tests. Defaults to
    # the one the lowered tests were made from.
    [string]$UpstreamRoot,
    # LAD's CAD runtime, for the tests that build with the real worker. The
    # folder holding a built payload's manifest.json and payload.tar.gz
    # (Apps\LAD\Runtime\build\payload): LAD finds it as its bundled runtime in
    # <LAD_ROOT>\CADRuntime.
    [string]$RuntimePayload,
    # That payload already installed, the folder LAD's installer named by the
    # payload's identifier. Each test's own Application Support gets a
    # junction to it, so that LAD finds it installed instead of unpacking a
    # gigabyte and warming its bytecode in every test. The junction is removed
    # before the test's folder is, and what it names is left as it was.
    [string]$InstalledRuntime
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
if (-not $UpstreamRoot) {
    # Every lowered file starts by naming its original: <root>/Tests/LADTests/<file>.
    $lowered = Get-ChildItem (Join-Path $adapter 'Generated\LADTests') -Filter '*Tests.lowered.swift' | Select-Object -First 1
    $origin = [regex]::Match((Get-Content -LiteralPath $lowered.FullName -TotalCount 4 | Out-String), '#sourceLocation\(file: "([^"]+)"')
    $UpstreamRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $origin.Groups[1].Value))
}
if (-not (Test-Path (Join-Path $UpstreamRoot 'Engine\agent-tools.json'))) { throw "LAD's checkout not found at $UpstreamRoot" }

# XCTest and Testing are not beside the Swift runtime; `swift test` adds them
# to the path, and so must anything else that starts the test product. The
# tests' PATH is those, the Swift runtime's folders (which env.ps1 put on
# PATH) and the system's own folders, and nothing else of the user's: a test
# must not find the user's programs, an agent least of all.
$developer = Split-Path -Parent (Split-Path -Parent $env:SDKROOT.TrimEnd('\'))
$testLibraries = @(Get-ChildItem (Join-Path $developer 'Library') -Directory |
    ForEach-Object { Join-Path $_.FullName 'usr\bin64' } | Where-Object { Test-Path $_ })
$system = [Environment]::GetFolderPath('System')
$childPath = (@($testLibraries) + @($env:Path -split ';' | Where-Object { $_ -match '\\Swift\\' }) +
    @($system, [Environment]::GetFolderPath('Windows'), (Join-Path $system 'Wbem'),
      (Join-Path $system 'WindowsPowerShell\v1.0')) | Select-Object -Unique) -join ';'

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

# Short names: LAD's design packages hold files named by a 64-digit hash two
# folders down, and Foundation's atomic write fails past 260 characters.
$runRoot = Join-Path ([IO.Path]::GetTempPath()) ("wl-" + [Guid]::NewGuid().ToString('N').Substring(0, 4))
New-Item -ItemType Directory -Force $runRoot | Out-Null

# A Mac's shell finds python3 on its PATH, and LAD's test scenarios call it by
# that bare name from the shell that /bin/sh is mapped to (Git's sh), which
# finds no python3 on Windows. When the environment maps /usr/bin/python3 to a
# Windows Python (WSU_VIRTUAL_EXECUTABLES), the run gets a folder of its own,
# first on every test's PATH, holding a python3 that runs that Python. Git's
# sh runs a file that begins with #! as a script. The Python it starts
# inherits the environment of whoever ran the shell, so the Mac's Python that
# a mapped launch gets (its site folder on PYTHONPATH) reaches it too.
$runBin = $null
$mappedPython = @($env:WSU_VIRTUAL_EXECUTABLES -split ';' | ForEach-Object {
    $pair = $_ -split '=', 2
    if ($pair.Count -eq 2 -and $pair[0].Trim() -eq '/usr/bin/python3' -and $pair[1].Trim()) { $pair[1].Trim() }
}) | Select-Object -First 1
if ($mappedPython) {
    $runBin = Join-Path $runRoot 'bin'
    New-Item -ItemType Directory -Force $runBin | Out-Null
    $script = "#!/bin/sh`n# python3 as a Mac's shell finds it: the Python this test run maps /usr/bin/python3 to.`n" +
        "exec '$($mappedPython -replace '\\', '/')' `"`$@`"`n"
    [IO.File]::WriteAllText((Join-Path $runBin 'python3'), $script, (New-Object Text.UTF8Encoding($false)))
}

# LAD reads its engine scripts and tool catalogue from <root>\Engine, where the
# root is the working directory unless LAD_ROOT names another. Under
# `swift test` the working directory is LAD's checkout. Here it is the test's
# sandbox, so the tests get a copy of Engine and LAD_ROOT pointing at it;
# nothing a test writes beside it can then land in the checkout.
$ladRoot = Join-Path $runRoot 'root'
New-Item -ItemType Directory -Force $ladRoot | Out-Null
Copy-Item -LiteralPath (Join-Path $UpstreamRoot 'Engine') -Destination (Join-Path $ladRoot 'Engine') -Recurse
# Some engine tests read LAD's sample designs from <root>\Examples, as they
# would from the checkout.
Copy-Item -LiteralPath (Join-Path $UpstreamRoot 'Examples') -Destination (Join-Path $ladRoot 'Examples') -Recurse

# The CAD runtime, when asked for: the payload where LAD looks for its bundled
# one, and the installed copy that each test's junction will name.
$runtimeIdentifier = $null
if ($InstalledRuntime -and -not $RuntimePayload) { throw '-InstalledRuntime needs -RuntimePayload, the payload it was installed from' }
if ($RuntimePayload) {
    $manifestPath = Join-Path $RuntimePayload 'manifest.json'
    $archive = Join-Path $RuntimePayload 'payload.tar.gz'
    if (-not (Test-Path $manifestPath) -or -not (Test-Path $archive)) { throw "No built payload at $RuntimePayload" }
    $runtimeIdentifier = (Get-Content -Raw $manifestPath | ConvertFrom-Json).identifier
    $bundled = Join-Path $ladRoot 'CADRuntime'
    New-Item -ItemType Directory -Force $bundled | Out-Null
    Copy-Item -LiteralPath $manifestPath -Destination $bundled
    # A hard link where the volumes allow, so that the archive is not copied.
    try { New-Item -ItemType HardLink -Path (Join-Path $bundled 'payload.tar.gz') -Target $archive | Out-Null }
    catch { Copy-Item -LiteralPath $archive -Destination $bundled }
}
if ($InstalledRuntime) {
    $InstalledRuntime = (Resolve-Path -LiteralPath $InstalledRuntime).Path
    if ((Split-Path -Leaf $InstalledRuntime) -ne $runtimeIdentifier) {
        throw "$InstalledRuntime is not named by the payload's identifier, $runtimeIdentifier"
    }
    $ready = Join-Path $InstalledRuntime '.ready'
    $manifestHash = (Get-Content -Raw (Join-Path $RuntimePayload 'manifest.json') | ConvertFrom-Json).sha256
    if (-not (Test-Path $ready) -or (Get-Content -Raw $ready).Trim() -ne $manifestHash) {
        throw "$InstalledRuntime is not a complete installation of the payload at $RuntimePayload"
    }
}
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

# Windows PowerShell's Remove-Item cannot delete a path longer than 260
# characters, and LAD's design packages make such paths. .NET can, given the
# long-path prefix. Only this run's own folder, or one inside it, is removed.
function Remove-Tree([string]$path) {
    if (-not $path -or -not $path.StartsWith($runRoot, [StringComparison]::OrdinalIgnoreCase)) { return }
    if (-not (Test-Path -LiteralPath $path)) { return }
    try { [IO.Directory]::Delete('\\?\' + $path, $true) } catch { }
}

function Start-Test($worker, [string]$name, [int]$number) {
    $box = Join-Path $runRoot "$number"
    foreach ($sub in '', 't', 'AppData\Local', 'AppData\Roaming', 'Documents', 'Desktop', 'Downloads') {
        New-Item -ItemType Directory -Force (Join-Path $box $sub) | Out-Null
    }
    if ($InstalledRuntime) {
        # Where LAD installs its runtime: Application Support\LAD\Runtimes\<identifier>.
        $runtimes = Join-Path $box 'AppData\Local\LAD\Runtimes'
        New-Item -ItemType Directory -Force $runtimes | Out-Null
        New-Item -ItemType Junction -Path (Join-Path $runtimes $runtimeIdentifier) -Target $InstalledRuntime | Out-Null
    }
    # Named after the test, and cut short where the whole path would pass
    # what cmd can redirect to; the record says which file is the test's.
    $leaf = $name -replace '[\\/:]', '.'
    $room = 240 - $rawDir.Length - 5
    if ($leaf.Length -gt $room) { $leaf = $leaf.Substring(0, [Math]::Max(8, $room - 8)) + "~$number" }
    $outFile = Join-Path $rawDir ($leaf + '.txt')
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $env:ComSpec
    $psi.Arguments = "/d /s /c `"`"$($worker.Link)`" `"$name`" > `"$outFile`" 2>&1`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $box
    $environment = @{
        Path = if ($runBin) { "$runBin;$childPath" } else { $childPath }
        TEMP = (Join-Path $box 't'); TMP = (Join-Path $box 't'); TMPDIR = (Join-Path $box 't')
        USERPROFILE = $box; HOME = $box; CFFIXED_USER_HOME = $box; LAD_ROOT = $ladRoot
        APPDATA = (Join-Path $box 'AppData\Roaming'); LOCALAPPDATA = (Join-Path $box 'AppData\Local')
        # The tests show windows and ask for screens; they get the platform
        # that shows nothing (see Platform.current in Sources/WSUPlatform).
        WSU_PLATFORM = 'headless'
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

# A test's output, read while a process it started may still be ending and
# hold the redirected stream: ending a job's processes is not instantaneous.
# Opened sharing reading, writing and deletion, which such a holder allows.
function Read-Output([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    $stream = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read,
        ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
    try {
        $reader = New-Object IO.StreamReader($stream)
        return $reader.ReadToEnd()
    } finally {
        $stream.Dispose()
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
    if ($InstalledRuntime) {
        # The link alone (removing a directory that is a junction removes the
        # junction): the runtime it names is every test's.
        $link = Join-Path $run.Box "AppData\Local\LAD\Runtimes\$runtimeIdentifier"
        $item = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            try { [IO.Directory]::Delete($link, $false) } catch { }
        }
        if (Test-Path -LiteralPath $link) {
            # Never let the recursive removal below reach through it.
            Write-Warning "could not remove the runtime junction $link; leaving $($run.Box)"
            $run.Box = $null
        }
    }
    for ($attempt = 0; $attempt -lt 5 -and $run.Box -and (Test-Path -LiteralPath $run.Box); $attempt++) {
        Remove-Tree $run.Box
        if (Test-Path -LiteralPath $run.Box) { Start-Sleep -Milliseconds 200 }
    }

    $text = Read-Output $run.Output
    $record = [ordered]@{
        test = $run.Name; outcome = ''; seconds = $seconds; exitCode = $exitCode; message = ''
        member = ''; site = ''; wrotePreferences = $wrotePreferences; output = (Split-Path -Leaf $run.Output)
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
# LAD's Info.plist, which build-lad.ps1 puts beside LAD.exe in this folder, is
# set aside for the run: Foundation reads the Info.plist beside an executable
# as Bundle.main's, so the workers would have LAD's bundle identifier, and
# with it one UserDefaults file for all of them (%LOCALAPPDATA%\<identifier>.plist,
# which no worker's cleanup removes). `swift test` on a Mac runs the tests
# without the app's Info.plist too.
$appPlist = Join-Path $binDir 'Info.plist'
$appPlistAside = Join-Path $binDir 'Info.plist.set-aside'
if (Test-Path -LiteralPath $appPlist) { Move-Item -LiteralPath $appPlist $appPlistAside -Force }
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
    Remove-Tree $runRoot
    if (Test-Path -LiteralPath $runRoot) { "could not remove the sandbox folder $runRoot" }
    if (Test-Path -LiteralPath $appPlistAside) { Move-Item -LiteralPath $appPlistAside $appPlist -Force }
}
$elapsed = (Get-Date) - $startedAt

$after = Get-WatchedEntries
$strays = @($after | Where-Object { -not $before.Contains($_) } | Sort-Object)

# What the summary needs besides the per-test records.
$run = [ordered]@{
    finished = (Get-Date -Format 'yyyy-MM-dd HH:mm'); jobs = $Jobs; timeoutSeconds = $TimeoutSeconds
    minutes = [Math]::Round($elapsed.TotalMinutes, 1); testsInProduct = $allTests.Count; selected = $selected.Count
    filter = "$Filter"; strays = $strays
    excluded = @($selected | Where-Object { $excluded.ContainsKey($_) } |
        ForEach-Object { [ordered]@{ test = $_; reason = $excluded[$_] } })
}
[IO.File]::WriteAllText((Join-Path $OutputPath 'run.json'), ($run | ConvertTo-Json -Depth 4))
& (Join-Path $PSScriptRoot 'summarize-lad-tests.ps1') -ResultsPath $OutputPath

''
"ran $($results.Count) tests in $([Math]::Round($elapsed.TotalMinutes, 1)) minutes"
foreach ($outcome in 'passed', 'failed', 'skipped', 'trapped', 'crashed', 'timedOut') {
    '  {0,-9} {1,5}' -f $outcome, @($results | Where-Object { $_.outcome -eq $outcome }).Count
}
"new entries in watched folders: $($strays.Count)"
"results: $resultsFile"
"summary: $(Join-Path $OutputPath 'summary.md')"
