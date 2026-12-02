# Installs this app for the current user. Put in an app's folder by
# WinSwiftUI's Scripts\package-app.ps1; the app's name and executable are in
# Package.psd1 beside it.
#
#   powershell -ExecutionPolicy Bypass -File install.ps1
#
# It copies this folder to %LOCALAPPDATA%\Programs\<App> (a copy there is
# replaced), and puts a shortcut to the app in the Start menu. For an app
# whose documents are folders (Package.psd1's FolderExtensions, such as a LAD
# design, a folder named *.lad), it adds "Open in <App>" to the context menu
# of folders with those names, for the current user only
# (HKCU\Software\Classes\Directory\shell): Windows associates files with apps,
# not folders. It needs no administrator rights and changes nothing outside
# the current user's profile. uninstall.ps1 removes all of it.
#
# Everything it writes can be redirected, so that it can be tried without
# touching the real Start menu or registry:
#
#   install.ps1 -Root <folder> -StartMenu <folder> -ClassesKey <registry path>
#
# -Root replaces %LOCALAPPDATA%\Programs, -StartMenu the Start menu's Programs
# folder, and -ClassesKey HKCU:\Software\Classes (for example
# HKCU:\Software\Classes\WSUTest-1234, under which nothing is read by
# Windows). uninstall.ps1 takes the same three.
param(
    [string]$Root = (Join-Path $env:LOCALAPPDATA 'Programs'),
    [string]$StartMenu = [Environment]::GetFolderPath('Programs'),
    [string]$ClassesKey = 'HKCU:\Software\Classes'
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$package = Import-PowerShellDataFile (Join-Path $here 'Package.psd1')
$Root = [IO.Path]::GetFullPath($Root)
$destination = Join-Path $Root $package.App
$executable = Join-Path $destination $package.Executable

# A copy that is running cannot be replaced.
$running = @(Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($package.Executable)) -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($destination + '\', [StringComparison]::OrdinalIgnoreCase) })
if ($running) { throw "$($package.DisplayName) is running from $destination; quit it and install again" }

# MARK: The files

if ($here.TrimEnd('\') -ne $destination.TrimEnd('\')) {
    if ((Test-Path $destination) -and -not (Test-Path (Join-Path $destination 'Package.psd1'))) {
        throw "$destination exists and is not an installed copy of an app; move it away first"
    }
    if (Test-Path (Join-Path $destination 'Package.psd1')) {
        $installed = Import-PowerShellDataFile (Join-Path $destination 'Package.psd1')
        if ($installed.App -ne $package.App) { throw "$destination holds $($installed.App), not $($package.App)" }
    }
    # Copied beside the old copy first, which is replaced only once the new
    # one is complete.
    # By robocopy and rd, which take a path past 260 characters; PowerShell's
    # own Copy-Item and Remove-Item do not, and an app's folder can hold one.
    function Remove-Tree([string]$path) {
        & cmd.exe /c "rd /s /q `"\\?\$path`""
        if (Test-Path -LiteralPath $path) { throw "$path could not be removed" }
    }
    $staging = "$destination.installing"
    if (Test-Path $staging) { Remove-Tree $staging }
    New-Item -ItemType Directory -Force $staging | Out-Null
    "copying $here to $destination"
    & robocopy.exe $here $staging /E /R:2 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "copying $here to $staging failed (robocopy's exit code $LASTEXITCODE)" }
    if (Test-Path $destination) { Remove-Tree $destination }
    Rename-Item $staging (Split-Path -Leaf $destination)
}

# MARK: The Start menu

New-Item -ItemType Directory -Force $StartMenu | Out-Null
$shortcut = Join-Path $StartMenu "$($package.DisplayName).lnk"
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut($shortcut)
$link.TargetPath = $executable
$link.WorkingDirectory = $destination
$link.IconLocation = "$executable,0"
$link.Description = $package.DisplayName
$link.Save()
"shortcut: $shortcut"

# MARK: Folders the app opens

if (@($package.FolderExtensions).Count -gt 0) {
    $verb = Join-Path $ClassesKey "Directory\shell\$($package.App).Open"
    New-Item -Path $verb -Force | Out-Null
    Set-ItemProperty -Path $verb -Name '(default)' -Value "Open in $($package.DisplayName)"
    Set-ItemProperty -Path $verb -Name 'Icon' -Value "$executable,0"
    # Shown only for folders with the app's extensions (an Advanced Query
    # Syntax condition on the item's name).
    $conditions = @($package.FolderExtensions | ForEach-Object { "System.FileName:`"*.$_`"" })
    Set-ItemProperty -Path $verb -Name 'AppliesTo' -Value ($conditions -join ' OR ')
    New-Item -Path (Join-Path $verb 'command') -Force | Out-Null
    Set-ItemProperty -Path (Join-Path $verb 'command') -Name '(default)' -Value "`"$executable`" `"%1`""
    "folder command: $verb"
}
"installed $($package.DisplayName) in $destination"
