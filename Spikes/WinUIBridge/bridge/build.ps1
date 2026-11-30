# Builds SpikeBridge.dll with the Visual Studio C++ compiler.
#
# Inputs it expects (see Docs/winui-bridge-spike.md for how they got there):
#   Bridge\packages\microsoft.windowsappsdk.<version>   unpacked NuGet package
#   Bridge\generated                                    C++/WinRT headers from cppwinrt.exe
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Resolve-Path (Join-Path $here '..\..\..')
$sdk = Get-ChildItem (Join-Path $root 'Bridge\packages') -Directory -Filter 'microsoft.windowsappsdk.*' | Select-Object -First 1
if (-not $sdk) { throw 'Windows App SDK package not found under Bridge\packages' }
$generated = Join-Path $root 'Bridge\generated'
$out = Join-Path $here 'build'
New-Item -ItemType Directory -Force $out | Out-Null

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'

$include = Join-Path $here '..\Sources\CSpikeBridge\include'
$bootstrapLib = Join-Path $sdk.FullName 'lib\win10-x64\Microsoft.WindowsAppRuntime.Bootstrap.lib'
$command = @(
    'cl', '/nologo', '/std:c++20', '/EHsc', '/MD', '/O2', '/bigobj', '/DUNICODE', '/D_UNICODE', '/DNOMINMAX',
    "/I`"$generated`"", "/I`"$(Join-Path $sdk.FullName 'include')`"", "/I`"$include`"",
    "`"$(Join-Path $here 'SpikeBridge.cpp')`"",
    '/LD', "/Fo`"$out\\`"", "/Fe`"$out\SpikeBridge.dll`"",
    '/link', "/IMPLIB:`"$out\SpikeBridge.lib`"", "`"$bootstrapLib`"", 'WindowsApp.lib', 'd3d11.lib', 'dxgi.lib'
) -join ' '
# vcvars writes harmless notes to stderr; do not let PowerShell treat them as failure.
$ErrorActionPreference = 'Continue'
$log = Join-Path $out 'cl.log'
cmd /c "`"$vcvars`" >nul 2>&1 && $command > `"$log`" 2>&1"
if ($LASTEXITCODE -ne 0) {
    Get-Content $log | Where-Object { $_ -match 'error' } | Select-Object -First 20
    throw "cl failed with exit code $LASTEXITCODE; full output in $log"
}

Copy-Item (Join-Path $sdk.FullName 'runtimes\win-x64\native\Microsoft.WindowsAppRuntime.Bootstrap.dll') $out -Force
"built $out\SpikeBridge.dll"
