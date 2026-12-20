param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/ghost_source_scene.py $root
if ($LASTEXITCODE) {throw 'Source generation failed'}
foreach ($case in 'mesh','environment','both','moving','blocked','sphere') {
  foreach ($history in 0,16) {
    if ($history -eq 0 -and $case -in 'blocked','sphere') {continue}
    $options=@{Scene="$root/$case.json";Width=256;Height=144;Samples=2;Frames=32
      Exr=$true;NoDenoise=$true;FramesOnly=$true;GpuTiming=$true;LensEffects='all'
      PupilQmc=$true;ForwardGhostRays=12;ForwardGhostOnly=$true;GhostFilterRadius=2
      GhostTemporal=$history;OutDir="$root/${case}_$history"}
    if ($case -eq 'moving') {$options.CameraShutter=$true}
    if ($case -in 'blocked','sphere') {$options.Frames=4}
    ./tools/render_sequence.ps1 @options
    if ($LASTEXITCODE){throw $case}
  }
}
python tools/ghost_source_study.py $root "$root/report"
if($LASTEXITCODE){throw 'Report failed'}
