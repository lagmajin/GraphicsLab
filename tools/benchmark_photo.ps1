param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/photo_scene.py $root
if ($LASTEXITCODE) { throw 'Scene generation failed' }
foreach ($scene in 'chart','night') {
  foreach ($mode in 'gauss','sonnar') {
    ./tools/render_sequence.ps1 -Scene "$root/${scene}_$mode.json" -Width 512 -Height 288 -Samples 128 -Frames 12 -Exr -CameraShutter -NoDenoise -FramesOnly -GpuTiming -LensEffects 'aberrations,chromatic' -PupilQmc -OutDir "$root/$scene/$mode"
    if ($LASTEXITCODE) { throw 'Photo lens render failed' }
  }
}
python tools/photo_study.py $root "$root/report"
if ($LASTEXITCODE) { throw 'Comparison failed' }
