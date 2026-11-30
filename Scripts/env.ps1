# Puts the Swift toolchain on PATH for the current PowerShell session.
# Dot-source it:  . .\Scripts\env.ps1
#
# Tool shells are started with the environment captured before the toolchain
# was installed, so they do not see the installer's changes to the user PATH.

$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$swiftEntries = $userPath -split ';' | Where-Object { $_ -match '\\Swift\\' -and $_ -ne '' }
if (-not $swiftEntries) {
    throw "Swift toolchain not found in the user PATH. Install it with: winget install --id Swift.Toolchain -e"
}
foreach ($entry in $swiftEntries) {
    if (($env:Path -split ';') -notcontains $entry) { $env:Path = "$entry;$env:Path" }
}
$sdkRoot = [Environment]::GetEnvironmentVariable('SDKROOT', 'User')
if ($sdkRoot) { $env:SDKROOT = $sdkRoot }
