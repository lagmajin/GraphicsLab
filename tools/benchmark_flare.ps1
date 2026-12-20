param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/flare_scene.py $root
if ($LASTEXITCODE) { throw 'Scene generation failed' }
foreach ($name in 'gauss','sonnar') {
  foreach ($mode in 'bare','direct','film','coated','ghost') {
    $key="${name}_$mode"
    ./tools/render_sequence.ps1 -Scene "$root/$key.json" -Width 384 -Height 216 -Samples 128 -Frames 16 -Exr -NoDenoise -FramesOnly -GpuTiming -LensEffects all -PupilQmc -OutDir "$root/$key"
    if($LASTEXITCODE){throw $key}
  }
}
python tools/flare_study.py $root "$root/report"
if ($LASTEXITCODE) { throw 'Comparison failed' }
