# Checks the run-time check itself: breaks the translated HLSL in nine known
# ways, one at a time, and confirms that d3dcheck fails each time. A check
# that cannot fail proves nothing.
#
# Run Harness\run.ps1 first; this works on the HLSL it leaves in build\hlsl.
# Exit code 0 means every mutant was caught.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$hlsl = Join-Path $here 'build\hlsl'
$exe = Join-Path $here 'build\d3dcheck.exe'
$mutants = Join-Path $here 'build\hlsl-mutant'
if (-not (Test-Path $exe) -or -not (Test-Path $hlsl)) { throw 'run Harness\run.ps1 first' }

$mutations = @(
    @{ name = 'M * v written as mul(M, v)'; file = 'probes\matrix_probe.hlsl'; find = 'return mul(u.v, u.m);'; replace = 'return mul(u.m, u.v);' },
    @{ name = 'constant-buffer matrix read column_major'; file = 'probes\matrix_probe.hlsl'; find = 'row_major float4x4 mtl_b0_m'; replace = 'column_major float4x4 mtl_b0_m' },
    @{ name = 'cad_mask_clip with mul reversed'; file = 'corpus\cad_mask_vertex.hlsl'; find = 'mul(float4(position, 1.0), u.modelViewProjection)'; replace = 'mul(u.modelViewProjection, float4(position, 1.0))' },
    @{ name = 'packed_float3 moved off its Metal offset'; file = 'probes\layout_probe.hlsl'; find = ': packoffset(c2.y)'; replace = ': packoffset(c0.y)' },
    @{ name = 'float3x3 one row late'; file = 'probes\layout_probe.hlsl'; find = ': packoffset(c8)'; replace = ': packoffset(c9)' },
    @{ name = 'fragment position.w left as w'; file = 'probes\plumbing_fragment.hlsl'; find = '1.0 / mtl_in.position.w'; replace = 'mtl_in.position.w' },
    @{ name = 'contour neighbour read without its clamp'; file = 'corpus\cad_contour.hlsl'; find = 'max(p - int2(1, 0), (int2)0)'; replace = 'p - int2(1, 0)' },
    @{ name = 'composite layer transmittance halved'; file = 'corpus\cad_translucent_composite.hlsl'; find = 'transmittance *= 1.0 - alpha;'; replace = 'transmittance *= 1.0 - alpha * 0.5;' },
    @{ name = 'horizontal kernel one column short'; file = 'corpus\cad_highlight_horizontal.hlsl'; find = 'dx <= last'; replace = 'dx < last' },
    @{ name = 'modifier argument read from the wrong offset'; file = 'scenekit\scn_fragment.hlsl'; find = 'float mtl_b2_cadOpacity : packoffset(c0.y);'; replace = 'float mtl_b2_cadOpacity : packoffset(c0.z);' }
)

$escaped = 0
foreach ($mutation in $mutations) {
    if (Test-Path $mutants) { Remove-Item -Recurse -Force $mutants }
    Copy-Item -Recurse $hlsl $mutants
    $path = Join-Path $mutants $mutation.file
    $text = [System.IO.File]::ReadAllText($path)
    if (-not $text.Contains($mutation.find)) {
        "NOT APPLIED  $($mutation.name): '$($mutation.find)' is not in $($mutation.file)"
        $escaped++
        continue
    }
    [System.IO.File]::WriteAllText($path, $text.Replace($mutation.find, $mutation.replace))
    $output = & $exe $mutants 2>&1 | Out-String -Width 400
    $failing = @($output -split "`n" | Where-Object { $_ -match '^(FAIL|FATAL)' })
    if ($failing.Count -gt 0) {
        "CAUGHT   $($mutation.name): $($failing.Count) check(s) fail, first: $($failing[0].Trim())"
    } else {
        "ESCAPED  $($mutation.name)"
        $escaped++
    }
}
Remove-Item -Recurse -Force $mutants
"$($mutations.Count - $escaped) of $($mutations.Count) mutants caught"
exit $escaped
