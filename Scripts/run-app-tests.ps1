# Runs an app's XCTest suite against the shim, every test in its own process,
# and sorts the results: passed, failed, skipped, trapped on an unimplemented
# shim member, crashed, or timed out.
#
#   .\Scripts\run-app-tests.ps1 <app> [-Jobs <n>] [-TimeoutSeconds <n>] [-Filter <regex>]
#                               [-ScratchPath <dir>] [-OutputPath <dir>] [-Setup <hashtable>]
#
# <app> is what Scripts\build-app.ps1 takes. Scripts\test-app.ps1 builds the
# tests and then runs this. Results go to Apps\<Name>\test-results (ignored by
# git): results.jsonl with one record per test, output\ with each test's raw
# output, run.json with the facts of the run, and summary.md, which
# Scripts\summarize-app-tests.ps1 writes from them.
# A trap's raw output ends with the Swift runtime's backtrace, which shows the
# path from the test to the unimplemented member. Producing it takes several
# seconds, and is most of the time a run takes.
#
# Why one process per test: an unimplemented shim member traps, a trap ends
# the process, and XCTest on Windows runs every test in one process. One gap
# would hide every test after it.
#
# What keeps a run off the user's desktop:
# - Each test runs in its own empty folder, its working directory. In it are
#   its home, h (HOME and USERPROFILE, with APPDATA and LOCALAPPDATA inside, so
#   that what Foundation derives from those lands there, and
#   CFFIXED_USER_HOME, which the shim's home lookups answer with, as a Mac's
#   do), and its temporary folder, t (TEMP and TMP), which is not in the home:
#   a Mac's is not, and a path in the home is written with a tilde. The folder
#   is deleted when the test ends.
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
# - Tests listed in the recipe's test-exclusions.txt are not run. One per
#   line, "<Module>.<Class>/<testName>   # why". A test belongs there when
#   running it on a developer's desktop would do something outside its own
#   sandbox folder; a test that merely fails or traps does not.
#
# What the app's tests need besides, its recipe's TestSetup script provides.
# It runs once before the tests, given -Folder (a folder of the run's own,
# deleted after it, a junction made in it alone and not what it leads to) and
# what Scripts\app.ps1 says recipe scripts are given, and
# the entries of -Setup as further parameters. It returns a hashtable:
#   Environment   variables set for every test
#   Links         @{ <path in a test's profile folder> = <folder> }: a junction
#                 made in every test's home, removed (the junction alone)
#                 before the test's folder is
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$App,
    [string]$ScratchPath,
    # Tests run at once.
    [int]$Jobs = 4,
    # A test still running after this long is ended and recorded as timed out.
    [int]$TimeoutSeconds = 120,
    # Run only the tests whose name ("<Module>.<Class>/<testName>") matches.
    [string]$Filter,
    [string]$ExclusionsPath,
    [string]$OutputPath,
    # Further parameters for the recipe's TestSetup.
    [hashtable]$Setup = @{}
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')
. (Join-Path $PSScriptRoot 'app.ps1')

$application = Resolve-App $App
$adapter = $application.Work
$binDir = Get-AdapterBin $application $ScratchPath
$product = Join-Path $binDir "$($application.Name)PackageTests.xctest"
if (-not (Test-Path $product)) { throw "Test product not found at $product; build it with Scripts\test-app.ps1" }
if (-not $ExclusionsPath) { $ExclusionsPath = $application.TestExclusions }
if (-not $OutputPath) { $OutputPath = Join-Path $adapter 'test-results' }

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
if ($ExclusionsPath -and (Test-Path $ExclusionsPath)) {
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
# A Mac app's tests may write diagnostic files to /tmp and /private/tmp by
# literal path (LAD's do). Until the shim translates those paths, Foundation
# reads them as folders at the root of the working directory's drive. They do
# not exist on a normal Windows drive, so the writes fail and leave nothing;
# if one does exist, the tests would fill it, so the run does not start.

$sandboxDrive = (Split-Path -Qualifier ([IO.Path]::GetTempPath())) + '\'
foreach ($unixFolder in 'tmp', 'private', 'var') {
    $rooted = Join-Path $sandboxDrive $unixFolder
    if (Test-Path -LiteralPath $rooted) {
        throw "$rooted exists. Tests that write to /$unixFolder by literal path would leave files there; the run was not started."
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
    $realLocal, $realRoaming, (Join-Path $realProfile "Documents\$($application.Name)"), 'C:\tmp', 'C:\private', 'C:\var'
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

# Short names: an app's files can lie deep (LAD's design packages hold files
# named by a 64-digit hash two folders down), and Foundation's atomic write
# fails past 260 characters.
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

# A Mac's shell finds its tools (sleep, cat) by name, in /bin and /usr/bin.
# Git's real shell, usr\bin\sh.exe, has them beside it and finds them only
# through PATH; its wrapper, bin\sh.exe, sets that up, but starts the shell as
# a second process and keeps the streams the first was given, so that a script
# that closes its output is not seen to (measured: the output of
# `exec 1>&- 2>&-; exec sleep 4` ends after 0.8 s through the real shell and
# after 6 s through the wrapper). So when /bin/sh is mapped to a shell with
# its tools beside it, that folder goes last on every test's PATH, after the
# system's own, which it must not stand before (find, sort, tar).
$shellTools = @($env:WSU_VIRTUAL_EXECUTABLES -split ';' | ForEach-Object {
    $pair = $_ -split '=', 2
    if ($pair.Count -eq 2 -and $pair[0].Trim() -eq '/bin/sh' -and $pair[1].Trim()) { Split-Path -Parent $pair[1].Trim() }
}) | Where-Object { Test-Path (Join-Path $_ 'sleep.exe') } | Select-Object -First 1

# What the recipe's TestSetup provides (see the header).
$testEnvironment = @{}
$testLinks = @{}
if ($application.Recipe.TestSetup) {
    $shared = Join-Path $runRoot 'root'
    New-Item -ItemType Directory -Force $shared | Out-Null
    $prepared = @(Invoke-RecipeHook $application 'TestSetup' (@{ Folder = $shared } + $Setup)) |
        Where-Object { $_ -is [hashtable] } | Select-Object -Last 1
    if ($prepared.Environment) { $testEnvironment = $prepared.Environment }
    if ($prepared.Links) { $testLinks = $prepared.Links }
    foreach ($path in $testLinks.Keys) {
        if ([IO.Path]::IsPathRooted($path) -or $path -match '(^|[\\/])\.\.([\\/]|$)') { throw "TestSetup's link $path is not a path inside a test's folder" }
        if (-not (Test-Path -LiteralPath $testLinks[$path] -PathType Container)) { throw "TestSetup's link $path names $($testLinks[$path]), which is not a folder" }
    }
}
if (Test-Path $OutputPath) { Remove-Item -Recurse -Force $OutputPath }
$rawDir = Join-Path $OutputPath 'output'
New-Item -ItemType Directory -Force $rawDir | Out-Null

# One hard link to the product per worker. See the note on UserDefaults above.
$workers = @()
for ($index = 0; $index -lt $Jobs; $index++) {
    $link = Join-Path $binDir "$($application.Name)PackageTests-worker$index.exe"
    if (Test-Path $link) { Remove-Item -Force $link }
    New-Item -ItemType HardLink -Path $link -Target $product | Out-Null
    $workers += [pscustomobject]@{ Link = $link; Preferences = (Join-Path $realLocal ((Split-Path -Leaf $link) + '.plist')); Running = $null }
}

# Windows PowerShell's Remove-Item cannot delete a path longer than 260
# characters, and an app's files can make such paths. .NET can, given the
# long-path prefix. Only this run's own folder, or one inside it, is removed.
function Remove-Tree([string]$path) {
    if (-not $path -or -not $path.StartsWith($runRoot, [StringComparison]::OrdinalIgnoreCase)) { return }
    if (-not (Test-Path -LiteralPath $path)) { return }
    # A junction or link to a folder, which a recipe's TestSetup may have made
    # in its folder to something every run shares, goes first and alone: what
    # it leads to is not the run's. With one that cannot be removed, the
    # folder stays.
    if (-not (Remove-Links ('\\?\' + $path))) {
        Write-Warning "could not remove a link inside $path; leaving the folder"
        return
    }
    try { [IO.Directory]::Delete('\\?\' + $path, $true); return } catch { }
    # A read-only file (an app's read-only copy of a document) or a folder that
    # nobody may list (a test's `chmod(folder, 0)`) stops the deletion: make the
    # folder's own files and folders deletable and try again.
    Unlock-Tree ('\\?\' + $path)
    if (-not (Remove-Links ('\\?\' + $path))) {
        Write-Warning "could not remove a link inside $path; leaving the folder"
        return
    }
    try { [IO.Directory]::Delete('\\?\' + $path, $true) } catch { }
}

# Removes every junction and link to a folder inside a folder, each alone
# (removing a directory that is a link removes the link), following none.
# False if one could not be removed. A folder that cannot be listed is left
# for now: the deletion stops at it too, and it is looked at again once
# Unlock-Tree has opened it.
function Remove-Links([string]$folder) {
    try { $entries = @((New-Object IO.DirectoryInfo $folder).EnumerateDirectories()) } catch { return $true }
    foreach ($entry in $entries) {
        if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            try { [IO.Directory]::Delete($entry.FullName, $false) } catch { return $false }
        } elseif (-not (Remove-Links $entry.FullName)) {
            return $false
        }
    }
    return $true
}

# Clears the read-only attribute of everything in a folder, and gives a folder
# that may not be listed its parent's access again, following no link or
# junction: what a junction leads to is not the run's. What cannot be changed
# stays as it is: the run goes on, and says at its end what it left.
function Unlock-Tree([string]$folder) {
    $readOnly = [IO.FileAttributes]::ReadOnly
    try { $entries = @((New-Object IO.DirectoryInfo $folder).EnumerateFileSystemInfos()) }
    catch {
        try {
            $inherited = New-Object Security.AccessControl.DirectorySecurity
            $inherited.SetAccessRuleProtection($false, $false)
            [IO.Directory]::SetAccessControl($folder, $inherited)
            $entries = @((New-Object IO.DirectoryInfo $folder).EnumerateFileSystemInfos())
        } catch { return }
    }
    foreach ($entry in $entries) {
        $isLink = ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
        if (($entry.Attributes -band $readOnly) -ne 0) {
            try { $entry.Attributes = [IO.FileAttributes]($entry.Attributes -band -bnot $readOnly) } catch { }
        }
        if (-not $isLink -and ($entry.Attributes -band [IO.FileAttributes]::Directory) -ne 0) { Unlock-Tree $entry.FullName }
    }
}

function Start-Test($worker, [string]$name, [int]$number) {
    $box = Join-Path $runRoot "$number"
    $profileFolder = Join-Path $box 'h'
    foreach ($sub in 't', 'h\AppData\Local', 'h\AppData\Roaming', 'h\Documents', 'h\Desktop', 'h\Downloads') {
        New-Item -ItemType Directory -Force (Join-Path $box $sub) | Out-Null
    }
    foreach ($path in $testLinks.Keys) {
        $link = Join-Path $profileFolder $path
        New-Item -ItemType Directory -Force (Split-Path $link) | Out-Null
        New-Item -ItemType Junction -Path $link -Target $testLinks[$path] | Out-Null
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
        Path = (@($runBin, $childPath, $shellTools) | Where-Object { $_ }) -join ';'
        TEMP = (Join-Path $box 't'); TMP = (Join-Path $box 't'); TMPDIR = (Join-Path $box 't')
        USERPROFILE = $profileFolder; HOME = $profileFolder; CFFIXED_USER_HOME = $profileFolder
        APPDATA = (Join-Path $profileFolder 'AppData\Roaming'); LOCALAPPDATA = (Join-Path $profileFolder 'AppData\Local')
        # The tests show windows and ask for screens; they get the platform
        # that shows nothing (see Platform.current in Sources/WSUPlatform).
        WSU_PLATFORM = 'headless'
    }
    foreach ($key in $testEnvironment.Keys) { $psi.EnvironmentVariables[$key] = [string]$testEnvironment[$key] }
    foreach ($key in $environment.Keys) { $psi.EnvironmentVariables[$key] = $environment[$key] }
    $job = [WSU.Native]::CreateJobObjectW([IntPtr]::Zero, $null)
    $process = [System.Diagnostics.Process]::Start($psi)
    [void][WSU.Native]::AssignProcessToJobObject($job, $process.Handle)
    $worker.Running = [pscustomobject]@{
        Name = $name; Process = $process; Job = $job; Box = $box; Profile = $profileFolder; Output = $outFile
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
    foreach ($path in $testLinks.Keys) {
        # The link alone (removing a directory that is a junction removes the
        # junction): what it names is every test's.
        $link = Join-Path $run.Profile $path
        $item = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            try { [IO.Directory]::Delete($link, $false) } catch { }
        }
        if (Test-Path -LiteralPath $link) {
            # Never let the recursive removal below reach through it.
            Write-Warning "could not remove the junction $link; leaving $($run.Box)"
            $run.Box = $null
            break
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
# The app's Info.plist, which build-app.ps1 puts in this folder where
# Foundation reads it as Bundle.main's (Get-InfoPlistPath), is set aside for the
# run: the workers would have the app's bundle identifier, and
# with it one UserDefaults file for all of them (%LOCALAPPDATA%\<identifier>.plist,
# which no worker's cleanup removes). `swift test` on a Mac runs the tests
# without the app's Info.plist too.
$appPlist = Get-InfoPlistPath $binDir
$appPlistAside = "$appPlist.set-aside"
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
    app = $application.Name
    finished = (Get-Date -Format 'yyyy-MM-dd HH:mm'); jobs = $Jobs; timeoutSeconds = $TimeoutSeconds
    minutes = [Math]::Round($elapsed.TotalMinutes, 1); testsInProduct = $allTests.Count; selected = $selected.Count
    filter = "$Filter"; strays = $strays
    excluded = @($selected | Where-Object { $excluded.ContainsKey($_) } |
        ForEach-Object { [ordered]@{ test = $_; reason = $excluded[$_] } })
}
[IO.File]::WriteAllText((Join-Path $OutputPath 'run.json'), ($run | ConvertTo-Json -Depth 4))
& (Join-Path $PSScriptRoot 'summarize-app-tests.ps1') -ResultsPath $OutputPath

''
"ran $($results.Count) tests in $([Math]::Round($elapsed.TotalMinutes, 1)) minutes"
foreach ($outcome in 'passed', 'failed', 'skipped', 'trapped', 'crashed', 'timedOut') {
    '  {0,-9} {1,5}' -f $outcome, @($results | Where-Object { $_.outcome -eq $outcome }).Count
}
"new entries in watched folders: $($strays.Count)"
"results: $resultsFile"
"summary: $(Join-Path $OutputPath 'summary.md')"
