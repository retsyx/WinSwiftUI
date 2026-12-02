# Removes what install.ps1 installed for the current user: the copy of the
# app in %LOCALAPPDATA%\Programs\<App>, its Start menu shortcut and, for an app
# whose documents are folders, the "Open in <App>" command of their context
# menu. Put in an app's folder by WinSwiftUI's Scripts\package-app.ps1; it may
# be run from the installed copy or from the folder that was installed.
#
#   powershell -ExecutionPolicy Bypass -File uninstall.ps1
#   uninstall.ps1 -Root <folder> -StartMenu <folder> -ClassesKey <registry path>
#
# The three parameters are those given to install.ps1 (see its header). What
# the app itself wrote in the user's profile, such as its settings or a
# runtime it installed, is left alone.
#
# Each thing is removed only if it is the one install.ps1 made: the folder
# must hold this app's Package.psd1, the shortcut must point at its
# executable, and the folder command must start it.
param(
    [string]$Root = (Join-Path $env:LOCALAPPDATA 'Programs'),
    [string]$StartMenu = [Environment]::GetFolderPath('Programs'),
    [string]$ClassesKey = 'HKCU:\Software\Classes'
)
$ErrorActionPreference = 'Stop'
$package = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'Package.psd1')
$Root = [IO.Path]::GetFullPath($Root)
$destination = Join-Path $Root $package.App
$executable = Join-Path $destination $package.Executable

$running = @(Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($package.Executable)) -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($destination + '\', [StringComparison]::OrdinalIgnoreCase) })
if ($running) { throw "$($package.DisplayName) is running from $destination; quit it and uninstall again" }

# MARK: The folder command

$verb = Join-Path $ClassesKey "Directory\shell\$($package.App).Open"
if (Test-Path $verb) {
    $command = (Get-ItemProperty -Path (Join-Path $verb 'command') -ErrorAction SilentlyContinue).'(default)'
    if ($command -and $command.StartsWith("`"$executable`"", [StringComparison]::OrdinalIgnoreCase)) {
        Remove-Item -Path $verb -Recurse -Force
        "removed the folder command $verb"
    } else {
        "left $verb alone: it does not start $executable"
    }
}

# MARK: The Start menu

$shortcut = Join-Path $StartMenu "$($package.DisplayName).lnk"
if (Test-Path -LiteralPath $shortcut) {
    $shell = New-Object -ComObject WScript.Shell
    $target = $shell.CreateShortcut($shortcut).TargetPath
    if ($target -and [string]::Equals($target, $executable, [StringComparison]::OrdinalIgnoreCase)) {
        Remove-Item -LiteralPath $shortcut -Force
        "removed the shortcut $shortcut"
    } else {
        "left $shortcut alone: it points at $target"
    }
}

# MARK: The files

$marker = Join-Path $destination 'Package.psd1'
if (Test-Path $marker) {
    $installed = Import-PowerShellDataFile $marker
    if ($installed.App -ne $package.App) { throw "$destination holds $($installed.App), not $($package.App)" }
    # This script may be running from inside the folder it removes.
    Set-Location ([IO.Path]::GetTempPath())
    # By rd, which takes a path past 260 characters; Remove-Item does not.
    & cmd.exe /c "rd /s /q `"\\?\$destination`""
    if (Test-Path -LiteralPath $destination) { throw "$destination could not be removed" }
    "removed $destination"
} elseif (Test-Path $destination) {
    "left $destination alone: it is not an installed copy of $($package.App)"
}
"uninstalled $($package.DisplayName)"
