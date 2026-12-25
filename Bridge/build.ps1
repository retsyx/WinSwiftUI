# Builds WSUBridge.dll, its import library and the bridge's test programs
# with the Visual Studio C++ compiler.
#
#   .\Bridge\build.ps1                     # Release, incremental
#   .\Bridge\build.ps1 -Configuration Debug  # with UI-thread checks
#   .\Bridge\build.ps1 -Clean              # rebuild everything
#
# Output goes to Bridge\build\<Configuration>. The packages and generated
# C++/WinRT headers come from Bridge\packages and Bridge\generated in this
# checkout when present, otherwise from the main checkout's
# (see fetch-dependencies.ps1 to recreate them).
param(
    [ValidateSet('Release', 'Debug')][string]$Configuration = 'Release',
    [switch]$Clean,
    [switch]$NoTests
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$started = Get-Date

# MARK: Dependencies

function Find-Dependencies {
    $candidates = @($here)
    # A worktree falls back to the main checkout's copies.
    $common = & git -C $here rev-parse --path-format=absolute --git-common-dir 2>$null
    if ($LASTEXITCODE -eq 0 -and $common) {
        $candidates += Join-Path (Split-Path $common -Parent) 'Bridge'
    }
    foreach ($bridge in $candidates) {
        $packages = Join-Path $bridge 'packages'
        $generated = Join-Path $bridge 'generated'
        $sdk = Get-ChildItem $packages -Directory -Filter 'microsoft.windowsappsdk.*' -ErrorAction SilentlyContinue | Select-Object -First 1
        # WebView2's interfaces and its loader, which web views are made with (WebView.cpp).
        $webView = Get-ChildItem $packages -Directory -Filter 'microsoft.web.webview2.*' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($sdk -and $webView -and (Test-Path (Join-Path $generated 'winrt\base.h'))) {
            return @{ Sdk = $sdk.FullName; Generated = $generated; WebView = (Join-Path $webView.FullName 'build\native') }
        }
    }
    throw 'Windows App SDK packages or generated headers not found; run Bridge\fetch-dependencies.ps1'
}
$deps = Find-Dependencies
"dependencies: $($deps.Sdk)"

# MARK: Compiler environment

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual Studio with the C++ x64 tools was not found' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
# Import the compiler environment into this process. Running vcvars64.bat
# takes seconds, so its result is kept in build\ until Visual Studio changes.
$environmentCache = Join-Path $here 'build\vcvars64-environment.txt'
if ((Test-Path $environmentCache) -and (Get-Item $environmentCache).LastWriteTimeUtc -gt (Get-Item $vcvars).LastWriteTimeUtc) {
    $environment = Get-Content $environmentCache
} else {
    $environment = cmd /c "`"$vcvars`" >nul 2>&1 && set"
    New-Item -ItemType Directory -Force (Split-Path $environmentCache) | Out-Null
    Set-Content -Path $environmentCache -Value $environment
}
foreach ($line in $environment) {
    if ($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2]) }
}

# MARK: Paths and flags

$src = Join-Path $here 'src'
$tests = Join-Path $here 'tests'
$include = Join-Path $here 'include'
$out = Join-Path $here "build\$Configuration"
$obj = Join-Path $out 'obj'
if ($Clean -and (Test-Path $out)) { Remove-Item -Recurse -Force $out }
New-Item -ItemType Directory -Force $obj | Out-Null

$common = @('/nologo', '/std:c++20', '/EHsc', '/permissive-', '/bigobj', '/utf-8', '/W3', '/WX', '/Z7',
    '/DUNICODE', '/D_UNICODE', '/DNOMINMAX', '/DWIN32_LEAN_AND_MEAN',
    "/I$($deps.Generated)", "/I$(Join-Path $deps.Sdk 'include')", "/I$(Join-Path $deps.WebView 'include')", "/I$include")
if ($Configuration -eq 'Debug') {
    $common += @('/Od', '/MDd', '/D_DEBUG', '/DWSU_DEBUG')
} else {
    $common += @('/O2', '/MD', '/DNDEBUG')
}
$flagStamp = Join-Path $obj 'flags.txt'
$flagText = $common -join ' '
if (-not (Test-Path $flagStamp) -or (Get-Content $flagStamp -Raw) -ne $flagText) {
    Get-ChildItem $obj -Filter '*.obj' | Remove-Item -Force
    Get-ChildItem $obj -Filter '*.pch' | Remove-Item -Force
    Set-Content -Path $flagStamp -Value $flagText -NoNewline
}

function Invoke-Tool([string]$tool, [string[]]$arguments, [string]$what) {
    $log = Join-Path $out "$what.log"
    $timer = [Diagnostics.Stopwatch]::StartNew()
    & $tool @arguments *> $log
    $code = $LASTEXITCODE
    $timer.Stop()
    if ($code -ne 0) {
        Get-Content $log | Where-Object { $_ -match 'error|warning C4' } | Select-Object -First 40 | ForEach-Object { Write-Host $_ }
        throw "$what failed with exit code $code; full output in $log"
    }
    Get-Content $log | Where-Object { $_ -match 'warning' } | Select-Object -First 20
    '{0,-28} {1,7:N1} s' -f $what, $timer.Elapsed.TotalSeconds
}

function Newest([string[]]$paths) {
    ($paths | Where-Object { Test-Path $_ } | ForEach-Object { (Get-Item $_).LastWriteTimeUtc } | Measure-Object -Maximum).Maximum
}

# MARK: Precompiled header

$pch = Join-Path $obj 'pch.pch'
$pchObj = Join-Path $obj 'pch.obj'
$pchInputs = @((Join-Path $src 'pch.h'), (Join-Path $src 'pch.cpp'))
if (-not (Test-Path $pch) -or (Newest $pchInputs) -gt (Get-Item $pch).LastWriteTimeUtc) {
    Invoke-Tool 'cl.exe' ($common + @('/c', '/Ycpch.h', "/Fp$pch", "/Fo$pchObj", (Join-Path $src 'pch.cpp'))) 'precompiled header'
}

# MARK: Bridge sources

$headers = @(Get-ChildItem $src -Filter '*.h' | ForEach-Object FullName) + @((Join-Path $include 'WSUBridge.h'), $pch)
$headerTime = Newest $headers
$sources = Get-ChildItem $src -Filter '*.cpp' | Where-Object { $_.Name -ne 'pch.cpp' }
$stale = @()
foreach ($source in $sources) {
    $objectFile = Join-Path $obj ($source.BaseName + '.obj')
    if (-not (Test-Path $objectFile) -or
        $source.LastWriteTimeUtc -gt (Get-Item $objectFile).LastWriteTimeUtc -or
        $headerTime -gt (Get-Item $objectFile).LastWriteTimeUtc) {
        $stale += $source.FullName
    }
}
if ($stale.Count -gt 0) {
    Invoke-Tool 'cl.exe' ($common + @('/c', '/MP', '/Yupch.h', "/Fp$pch", "/Fo$obj\") + $stale) "compile $($stale.Count) source(s)"
}

$dll = Join-Path $out 'WSUBridge.dll'
$lib = Join-Path $out 'WSUBridge.lib'
$objects = @($pchObj) + ($sources | ForEach-Object { Join-Path $obj ($_.BaseName + '.obj') })
# The Windows App Runtime's bootstrapper is not linked: the bridge loads it
# only when the app does not carry the runtime itself (Core.cpp,
# start_windows_app_runtime), so a packaged app need not have it.
$systemLibs = @('WindowsApp.lib', 'kernel32.lib', 'user32.lib', 'gdi32.lib', 'ole32.lib', 'oleaut32.lib',
    'shell32.lib', 'shlwapi.lib', 'shcore.lib', 'comctl32.lib', 'dwmapi.lib', 'd2d1.lib', 'dwrite.lib',
    'windowscodecs.lib', 'd3d11.lib', 'dxgi.lib', 'CoreMessaging.lib',
    # WebView2's loader, linked in: it finds the installed runtime, and the
    # bridge needs no WebView2Loader.dll beside it.
    (Join-Path $deps.WebView 'x64\WebView2LoaderStatic.lib'), 'advapi32.lib', 'version.lib')
if (-not (Test-Path $dll) -or (Newest $objects) -gt (Get-Item $dll).LastWriteTimeUtc) {
    Invoke-Tool 'link.exe' (@('/nologo', '/DLL', '/WX', '/DEBUG', '/INCREMENTAL:NO', "/OUT:$dll", "/IMPLIB:$lib", "/PDB:$(Join-Path $out 'WSUBridge.pdb')") +
        $objects + $systemLibs) 'link WSUBridge.dll'
}
# Beside the bridge for programs that use the installed runtime.
Copy-Item (Join-Path $deps.Sdk 'runtimes\win-x64\native\Microsoft.WindowsAppRuntime.Bootstrap.dll') $out -Force

# MARK: Test programs

if (-not $NoTests) {
    $manifest = Join-Path $tests 'app.manifest'
    $testFlags = @('/nologo', '/std:c++20', '/EHsc', '/permissive-', '/utf-8', '/W3', '/WX', '/Z7', '/DUNICODE', '/D_UNICODE',
        '/DNOMINMAX', "/I$include")
    if ($Configuration -eq 'Debug') { $testFlags += @('/Od', '/MDd') } else { $testFlags += @('/O2', '/MD') }
    # BridgeTests.exe is every .cpp in tests\ but ManualInput.cpp, which is a
    # program of its own: a new scenario file is picked up by being there.
    $testSources = Get-ChildItem $tests -Filter '*.cpp' | Where-Object { $_.Name -ne 'ManualInput.cpp' } | ForEach-Object FullName
    $programs = @(
        @{ Name = 'BridgeTests'; Sources = $testSources; Headers = @(Get-ChildItem $tests -Filter '*.h' | ForEach-Object FullName) },
        @{ Name = 'ManualInput'; Sources = @(Join-Path $tests 'ManualInput.cpp'); Headers = @() }
    )
    $testObj = Join-Path $obj 'tests'
    New-Item -ItemType Directory -Force $testObj | Out-Null
    foreach ($program in $programs) {
        $exe = Join-Path $out "$($program.Name).exe"
        $inputs = @($program.Sources) + @($program.Headers) + @((Join-Path $include 'WSUBridge.h'), $manifest, $lib)
        if (-not (Test-Path $exe) -or (Newest $inputs) -gt (Get-Item $exe).LastWriteTimeUtc) {
            Invoke-Tool 'cl.exe' ($testFlags + @('/MP') + @($program.Sources) + @("/Fo$testObj\", "/Fe$exe", '/link', '/WX', '/DEBUG', '/INCREMENTAL:NO',
                '/SUBSYSTEM:CONSOLE', '/MANIFEST:EMBED', "/MANIFESTINPUT:$manifest", $lib, 'kernel32.lib', 'user32.lib',
                'ole32.lib', 'oleaut32.lib', 'uuid.lib', 'psapi.lib', 'shlwapi.lib', 'dwmapi.lib')) "build $($program.Name).exe"
        }
    }
}

'built {0} in {1:N1} s' -f $out, ((Get-Date) - $started).TotalSeconds
