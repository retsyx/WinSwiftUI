# The run-time check, end to end:
#   1. build the translator,
#   2. translate LAD's shaders and the probe shaders to HLSL with msl2hlsl,
#   3. build the Direct3D harness,
#   4. run it: it compiles the HLSL with D3DCompile, draws off screen and compares pixels.
#
#   .\Spikes\ShaderTranslator\Harness\run.ps1            hardware device
#   .\Spikes\ShaderTranslator\Harness\run.ps1 -Warp      software rasterizer
#
# Exit code 0 means every check passed.
param([switch]$Warp, [switch]$SkipSwiftBuild)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$package = Resolve-Path (Join-Path $here '..')
$root = Resolve-Path (Join-Path $package '..\..')
. (Join-Path $root 'Scripts\env.ps1')

if (-not $SkipSwiftBuild) {
    # Through cmd, so that swift's notes on stderr are text and not PowerShell errors.
    cmd /c "swift build --package-path `"$package`" --product msl2hlsl 2>&1" | Where-Object { $_ -match 'error:|Build complete' }
    if ($LASTEXITCODE -ne 0) { throw 'swift build failed' }
}
$binPath = (cmd /c "swift build --package-path `"$package`" --show-bin-path 2>nul" | Select-Object -Last 1)
$translator = Join-Path $binPath 'msl2hlsl.exe'
if (-not (Test-Path $translator)) { throw "msl2hlsl.exe not found at $translator" }

$fixtures = Join-Path $package 'Tests\ShaderTranslatorTests\Fixtures'
$hlsl = Join-Path $here 'build\hlsl'
if (Test-Path $hlsl) { Remove-Item -Recurse -Force $hlsl }
& $translator (Join-Path $fixtures 'shaderSource.metal') --out (Join-Path $hlsl 'corpus') | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'translating shaderSource.metal failed' }
& $translator (Join-Path $fixtures 'runtime\probes.metal') --out (Join-Path $hlsl 'probes') | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'translating probes.metal failed' }
& $translator --scenekit --geometry (Join-Path $fixtures 'modifiers\recessed-depth.geometry.metal') `
    --fragment (Join-Path $fixtures 'modifiers\translucent.fragment.metal') --out (Join-Path $hlsl 'scenekit') | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'splicing and translating the SceneKit modifiers failed' }

& (Join-Path $here 'build.ps1')
$arguments = @($hlsl)
if ($Warp) { $arguments += '--warp' }
& (Join-Path $here 'build\d3dcheck.exe') @arguments
exit $LASTEXITCODE
