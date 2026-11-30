# Builds Harness\build\d3dcheck.exe with the Visual Studio C++ compiler.
# Skips the build when the executable is newer than its source.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$out = Join-Path $here 'build'
$source = Join-Path $here 'd3dcheck.cpp'
$exe = Join-Path $out 'd3dcheck.exe'
New-Item -ItemType Directory -Force $out | Out-Null

if ((Test-Path $exe) -and ((Get-Item $exe).LastWriteTimeUtc -gt (Get-Item $source).LastWriteTimeUtc)) {
    "up to date: $exe"
    return
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { throw 'vswhere.exe not found; Visual Studio with the C++ tools is required' }
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'no Visual Studio installation with the x64 C++ tools' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'

$command = @(
    'cl', '/nologo', '/std:c++17', '/EHsc', '/MD', '/O2', '/W3', '/DUNICODE', '/D_UNICODE',
    "`"$source`"", "/Fo`"$out\\`"", "/Fe`"$exe`"",
    '/link', 'd3d11.lib', 'd3dcompiler.lib', 'dxgi.lib'
) -join ' '
# vcvars writes harmless notes to stderr; do not let PowerShell treat them as failure.
$ErrorActionPreference = 'Continue'
$log = Join-Path $out 'cl.log'
cmd /c "`"$vcvars`" >nul 2>&1 && $command > `"$log`" 2>&1"
if ($LASTEXITCODE -ne 0) {
    Get-Content $log | Select-Object -First 30
    throw "cl failed with exit code $LASTEXITCODE; full output in $log"
}
Get-Content $log | Where-Object { $_ -match 'warning' } | Select-Object -First 20
"built $exe"
