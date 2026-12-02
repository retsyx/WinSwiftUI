# Prints the path of an app's own Info.plist, or nothing for an app without
# one. The build and packaging scripts put it beside the app's executable:
# Windows Foundation reads an Info.plist there as Bundle.main's (the bundle
# identifier, the keys, and the types the app declares, which
# Sources\UniformTypeIdentifiers loads), as a Mac reads a bundle's. It is
# copied unedited.
#
#   $plist = & .\Scripts\app-info-plist.ps1 -App <name> [-Upstream <checkout>]
#
# An adapter says where its app's Info.plist is with the key InfoPlist in
# Apps\<App>\Packaging\package.psd1: a path in the app's source checkout
# (-Upstream, else Apps\<App>\Upstream when it is not empty; a git worktree,
# which has no submodule, passes the main checkout's), or in Apps\<App> for an
# app without one. Without the key, it is Apps\<App>\Info.plist when there is
# one. A declared file that is not there is an error.
param(
    [Parameter(Mandatory = $true)][string]$App,
    [string]$Upstream
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$adapter = Join-Path $root "Apps\$App"
$declarationFile = Join-Path $adapter 'Packaging\package.psd1'
$declared = @{}
if (Test-Path $declarationFile) { $declared = Import-PowerShellDataFile $declarationFile }
if (-not $declared.ContainsKey('InfoPlist')) {
    $own = Join-Path $adapter 'Info.plist'
    if (Test-Path $own) { return (Resolve-Path $own).Path }
    return
}
if (-not $Upstream) {
    $candidate = Join-Path $adapter 'Upstream'
    if ((Test-Path $candidate) -and (Get-ChildItem -Force $candidate | Select-Object -First 1)) { $Upstream = $candidate }
}
$base = if ($Upstream) { $Upstream } else { $adapter }
$plist = Join-Path $base $declared['InfoPlist']
if (-not (Test-Path $plist)) { throw "$declarationFile names InfoPlist = $($declared['InfoPlist']), which is not in $base" }
(Resolve-Path $plist).Path
