param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/focus_lens.py "$root" | Out-Null
if ($LASTEXITCODE) { throw 'Calibration failed' }
foreach($mode in 'focus','frozen','fast'){
  $source = if ($mode -eq 'frozen') {'frozen'} else {'focus'}
  ./tools/render_sequence.ps1 -Scene "$root/$source.json" -Width 512 -Height 288 -Samples 64 -Frames 12 -Exr -CameraShutter -NoDenoise -FramesOnly -GpuTiming -LensEffects 'aberrations,chromatic' -PupilQmc -FastChromatic:($mode -eq 'fast') -OutDir "$root/$mode"
}
python tools/focus_study.py "$root" "$root/report"
if ($LASTEXITCODE) { throw 'Viewer failed' }
