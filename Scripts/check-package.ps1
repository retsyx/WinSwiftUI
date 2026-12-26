# Checks that a folder made by Scripts\package-app.ps1 is complete, short of
# a second machine. It copies the folder somewhere else, starts the app from
# the copy through Scripts\snapshot-app.ps1 with a PATH of Windows' own
# folders only and without any environment variable that names the Swift
# toolchain or this repository, pictures its windows, and lists the modules
# the process has loaded: each must come from the copy or from Windows. The
# Microsoft Edge WebView2 Runtime counts as Windows': Windows 11 comes with
# it, in a folder of its own, and an app that has a web view open has the
# runtime's client DLL loaded from there.
#
#   .\Scripts\check-package.ps1 -Package <folder> -Out <folder> [-Copy <folder>] [-Seconds 15]
#                               [-Profile <folder>] [-Arguments <argument>, ...] [-Actions <action>, ...]
#
# -Copy is where the copy goes (default <Out>\app; it is replaced). -Seconds,
# -Profile, -Arguments and -Actions are snapshot-app.ps1's; "modules" is added
# as the last action. The pictures, the app's output and modules.txt go to
# <Out>. Exit code 0 means every loaded module came from the copy or Windows.
param(
    [Parameter(Mandatory = $true)][string]$Package,
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Copy,
    [int]$Seconds = 15,
    [string]$Profile,
    [string[]]$Arguments = @(),
    [string[]]$Actions = @()
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

$Package = (Resolve-Path $Package).Path
$marker = Join-Path $Package 'Package.psd1'
if (-not (Test-Path $marker)) { throw "$Package is not a folder made by package-app.ps1 (no Package.psd1)" }
$description = Import-PowerShellDataFile $marker
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path
if (-not $Copy) { $Copy = Join-Path $Out 'app' }
$Copy = [IO.Path]::GetFullPath($Copy)
if ((Test-Path $Copy) -and -not (Test-Path (Join-Path $Copy 'Package.psd1'))) {
    throw "$Copy exists and is not a copy of a package; give another -Copy"
}
# By rd and robocopy, which take a path past 260 characters; PowerShell's own
# Remove-Item and Copy-Item do not, and a package can hold one.
if (Test-Path $Copy) {
    & cmd.exe /c "rd /s /q `"\\?\$Copy`""
    if (Test-Path -LiteralPath $Copy) { throw "$Copy could not be removed" }
}
"copying $Package to $Copy"
& robocopy.exe $Package $Copy /E /R:2 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "copying $Package to $Copy failed (robocopy's exit code $LASTEXITCODE)" }
$exe = Join-Path $Copy $description.Executable

# Folders that must not be reachable by name: the Swift toolchain (its
# installation, of which env.ps1 puts parts on PATH), this repository and, in
# a git worktree, the main checkout.
$hidden = @($root)
$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$common = & git -C $root rev-parse --path-format=absolute --git-common-dir 2>$null
$ErrorActionPreference = $saved
if ($common) { $hidden += Split-Path -Parent $common }
foreach ($entry in $env:Path -split ';' | Where-Object { $_ -and (Test-Path (Join-Path $_ 'swiftCore.dll')) }) {
    # ...\Swift\Runtimes\<version>\usr\bin: the installation is the folder above Runtimes.
    $hidden += Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $entry.TrimEnd('\'))))
}
$hidden = @($hidden | ForEach-Object { $_.TrimEnd('\').Replace('/', '\') } | Select-Object -Unique)

$system = $env:SystemRoot
$environment = @{
    PATH = "$system\System32;$system;$system\System32\Wbem;$system\System32\WindowsPowerShell\v1.0\"
}
foreach ($variable in Get-ChildItem Env:) {
    if ($variable.Name -eq 'Path') { continue }
    $value = $variable.Value.Replace('/', '\')
    foreach ($folder in $hidden) {
        if ($value.IndexOf($folder, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $environment[$variable.Name] = $null; break }
    }
}
"the app's PATH: $($environment.PATH)"
"removed from its environment, as naming $($hidden -join ', '): $((@($environment.Keys | Where-Object { $null -eq $environment[$_] }) | Sort-Object) -join ', ')"

$snapshot = @{
    Exe = $exe; Out = $Out; Seconds = $Seconds; Environment = $environment
    Arguments = $Arguments; Actions = @($Actions) + @('modules')
}
if ($Profile) { $snapshot['Profile'] = $Profile }
& (Join-Path $PSScriptRoot 'snapshot-app.ps1') @snapshot

$modules = Join-Path $Out 'modules.txt'
if (-not (Test-Path $modules)) { throw 'the app did not run long enough to list its modules' }
$elsewhere = @(Get-Content $modules | Where-Object { $_ -match '^\s*ELSEWHERE' })
if ($elsewhere) {
    "modules from outside the copy and Windows:"
    $elsewhere
    exit 1
}
"every module came from the copy ($Copy) or from Windows ($system, and the WebView2 Runtime)"
