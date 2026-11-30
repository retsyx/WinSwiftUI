# Writes summary.md from the results of Scripts\run-lad-tests.ps1.
#
#   .\Scripts\summarize-lad-tests.ps1 [-ResultsPath <dir>]
#
# The runner calls this when it finishes. It can be run again on its own, for
# instance after the shim's sources have moved and the members need naming anew.
param(
    # The folder holding results.jsonl, run.json and output\. Defaults to Apps\LAD\test-results.
    [string]$ResultsPath
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $ResultsPath) { $ResultsPath = Join-Path $root 'Apps\LAD\test-results' }

$results = @(Get-Content -LiteralPath (Join-Path $ResultsPath 'results.jsonl') -Encoding UTF8 |
    Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
$run = Get-Content -LiteralPath (Join-Path $ResultsPath 'run.json') -Raw -Encoding UTF8 | ConvertFrom-Json

# ---------------------------------------------------------------------------
# Naming the member at a trap site.
#
# The trap message carries `#function`, which is the member's name without its
# type: "withUniqueName()", "screens", "init(frame:)". The type is read from
# the shim's source at the file and line the message gives: the declarations
# that enclose that line.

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
    $index = [int]$lineText - 1
    if (-not $lines -or $index -ge $lines.Count) { return $member }
    # Walking up, a line indented less than everything seen so far opens a
    # scope around the trap. Those that declare a type give the name.
    $limit = ($lines[$index] -replace '^(\s*).*$', '$1').Length
    $types = @()
    # Set when the opening brace stood on a line of its own: the declaration
    # it belongs to starts on the next line up with the same indentation.
    $braceAlone = $false
    for ($i = $index - 1; $i -ge 0 -and ($limit -gt 0 -or $braceAlone); $i--) {
        $line = $lines[$i]
        if (-not $line.Trim() -or $line -match '^\s*//') { continue }
        $indent = ($line -replace '^(\s*).*$', '$1').Length
        if ($braceAlone -and $indent -eq $limit) {
            $braceAlone = $false
        } elseif ($indent -ge $limit) {
            continue
        } else {
            $limit = $indent
            if ($line.Trim() -eq '{') { $braceAlone = $true; continue }
        }
        $match = [regex]::Match($line, '^\s*(?:[@\w().,: ]*\s)?(?:class|struct|enum|extension|protocol|actor)\s+([\w.]+)')
        if ($match.Success -and $line -notmatch '\b(?:class|static)\s+(?:var|func|let|subscript)\b') {
            $types = @($match.Groups[1].Value) + $types
        }
    }
    if ($types) { return ($types -join '.') + '.' + $member }
    return $member
}

# The function of the app's own code that led to a trap: the first frame of
# the backtrace that lies in the app's sources and not in its tests.
function Get-AppCaller($record) {
    $leaf = if ($record.output) { $record.output } else { ($record.test -replace '[\\/:]', '.') + '.txt' }
    $file = Join-Path $ResultsPath "output\$leaf"
    if (-not (Test-Path -LiteralPath $file)) { return '' }
    foreach ($line in [IO.File]::ReadLines($file)) {
        $frame = [regex]::Match($line, '^\s*\d+\s+(?:\[\w+\]\s+)?0x[0-9a-fA-F]+\s+(.+?) \+ \d+ in \S+ at (.+?):(\d+):\d+\s*$')
        if (-not $frame.Success) { continue }
        $path = $frame.Groups[2].Value
        # The app's sources, wherever its checkout is; the shim's own sources
        # are under this repository's root.
        if ($path -match '[\\/]Sources[\\/]' -and -not $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) {
            $name = $frame.Groups[1].Value -replace '^(?:closure #\d+ (?:@Sendable )?in )+', ''
            return "$name ($(Split-Path -Leaf $path):$($frame.Groups[3].Value))"
        }
    }
    return ''
}

# One spelling for messages that differ only in a sandbox path, an
# identifier or an address.
function Get-MessageKey([string]$message) {
    $key = $message -replace '(?:file:///)?[A-Za-z]:[\\/][^"'']*?[\\/]wl-\w{4}[\\/]\d+', '<sandbox>'
    $key = $key -replace '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}', '<uuid>'
    $key = $key -replace '\b[0-9a-f]{64}\b', '<hash>'
    $key = $key -replace '0x[0-9A-Fa-f]{6,}', '<address>'
    # The entries of an error's userInfo come out in any order.
    $key = $key -replace 'UserInfo=\{.*$', 'UserInfo={...}'
    return $key
}

# ---------------------------------------------------------------------------

$outcomes = 'passed', 'failed', 'skipped', 'trapped', 'crashed', 'timedOut'
$summary = New-Object System.Collections.Generic.List[string]
$summary.Add('# LAD test run')
$summary.Add('')
$filterNote = if ($run.filter) { ", filter ``$($run.filter)``" } else { '' }
$summary.Add("Finished $($run.finished): $($results.Count) tests run of $($run.testsInProduct) in the product$filterNote, $($run.jobs) at a time, $($run.timeoutSeconds) s limit each, $($run.minutes) minutes.")
$summary.Add('')
$summary.Add('| Outcome | Tests |')
$summary.Add('| --- | ---: |')
foreach ($outcome in $outcomes) {
    $summary.Add("| $outcome | $(@($results | Where-Object { $_.outcome -eq $outcome }).Count) |")
}
$summary.Add("| excluded, not run | $(@($run.excluded).Count) |")
$summary.Add("| **total** | **$($run.selected)** |")

# Grouped by member as well as by site: every primitive SwiftUI view traps
# from one line, naming its own type.
$trapped = @($results | Where-Object { $_.outcome -eq 'trapped' })
$ranked = @($trapped | Group-Object member, site | ForEach-Object {
    $first = $_.Group[0]
    $callers = $_.Group | ForEach-Object { Get-AppCaller $_ } | Where-Object { $_ } | Group-Object |
        Sort-Object Count -Descending | Select-Object -First 1
    [pscustomobject]@{
        Count = $_.Count; Member = (Resolve-Member $first.member $first.site); Site = $first.site
        Caller = if ($callers) { "$($callers.Name), $($callers.Count) of $($_.Count)" } else { 'the tests themselves' }
    }
} | Sort-Object @{ Expression = 'Count'; Descending = $true }, Member)
$summary.Add('')
$summary.Add('## Unimplemented members, by the number of tests each stopped')
$summary.Add('')
$summary.Add("$($trapped.Count) tests stopped at $($ranked.Count) members. A test stops at the first unimplemented member it reaches, so the members behind that one do not show until it is implemented.")
$summary.Add('')
$summary.Add('| # | Tests | Member | Declared at | Most often reached from |')
$summary.Add('| ---: | ---: | --- | --- | --- |')
$position = 0
foreach ($entry in $ranked) {
    $position++
    $summary.Add("| $position | $($entry.Count) | ``$($entry.Member)`` | $($entry.Site) | $($entry.Caller) |")
}

foreach ($section in @(@('failed', 'Failed'), @('crashed', 'Crashed'), @('timedOut', 'Timed out'), @('skipped', 'Skipped'))) {
    $group = @($results | Where-Object { $_.outcome -eq $section[0] })
    $summary.Add('')
    $summary.Add("## $($section[1]): $($group.Count)")
    $summary.Add('')
    $byMessage = $group | Group-Object { Get-MessageKey $_.message } | Sort-Object Count -Descending
    foreach ($entry in $byMessage) {
        $summary.Add("- $($entry.Count) x ``$($entry.Name)``")
        foreach ($record in ($entry.Group | Select-Object -First 8)) { $summary.Add("  - $($record.test -replace '^LADTests\.', '')") }
        if ($entry.Count -gt 8) { $summary.Add("  - and $($entry.Count - 8) more") }
    }
}

$summary.Add('')
$summary.Add('## Outside the sandbox')
$summary.Add('')
$wrote = @($results | Where-Object { $_.wrotePreferences })
$summary.Add("Tests after which the test host's own preferences file existed, and was deleted: $($wrote.Count).")
if (@($run.strays).Count -eq 0) {
    $summary.Add('Nothing new appeared in the watched folders (drive root, profile, Documents, Desktop, Downloads, AppData).')
} else {
    $summary.Add('New entries in the watched folders (other programs write here too; check each):')
    foreach ($stray in $run.strays) { $summary.Add("- $stray") }
}
if (@($run.excluded).Count -gt 0) {
    $summary.Add('')
    $summary.Add('## Excluded, not run')
    $summary.Add('')
    foreach ($entry in $run.excluded) { $summary.Add("- $($entry.test): $($entry.reason)") }
}
[IO.File]::WriteAllLines((Join-Path $ResultsPath 'summary.md'), $summary)
