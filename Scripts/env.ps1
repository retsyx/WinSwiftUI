# Puts the Swift toolchain on PATH for the current PowerShell session.
# Dot-source it:  . .\Scripts\env.ps1
#
# Tool shells are started with the environment captured before the toolchain
# was installed, so they do not see the installer's changes to PATH: the
# user's, or the machine's for an installation for all users.

$swiftEntries = foreach ($scope in 'User', 'Machine') {
    [Environment]::GetEnvironmentVariable('Path', $scope) -split ';' | Where-Object { $_ -match '\\Swift\\' -and $_ -ne '' }
}
if (-not $swiftEntries) {
    throw "Swift toolchain not found in PATH. Install it with: winget install --id Swift.Toolchain -e"
}
foreach ($entry in $swiftEntries) {
    if (($env:Path -split ';') -notcontains $entry) { $env:Path = "$entry;$env:Path" }
}
$sdkRoot = [Environment]::GetEnvironmentVariable('SDKROOT', 'User')
if (-not $sdkRoot) { $sdkRoot = [Environment]::GetEnvironmentVariable('SDKROOT', 'Machine') }
if ($sdkRoot) { $env:SDKROOT = $sdkRoot }
