# Lowers LAD's sources for Scripts\package-app.ps1, with Scripts\build-lad.ps1.
#
# -Upstream is LAD's checkout (Apps\LAD\Upstream; a git worktree passes the
# main checkout's).
param([string]$Upstream)
$ErrorActionPreference = 'Stop'
if (-not $Upstream -or -not (Test-Path (Join-Path $Upstream 'Sources\LAD\LADApp.swift'))) {
    throw "LAD's sources were not found at '$Upstream'. Pass -Upstream <checkout>\Apps\LAD\Upstream to package-app.ps1 (a git worktree has no submodule)."
}
$root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
& (Join-Path $root 'Scripts\build-lad.ps1') -LowerOnly -Upstream (Join-Path $Upstream 'Sources\LAD')
