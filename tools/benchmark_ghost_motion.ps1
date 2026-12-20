param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/flare_scene.py $root
if ($LASTEXITCODE) { throw 'Source generation failed' }
foreach ($lens in 'gauss','sonnar') {
  $scene=Get-Content "$root/${lens}_ghost.json" -Raw | ConvertFrom-Json
  $light=$scene.objects[1]
  $light.radius=.095
  $light | Add-Member -NotePropertyName velocity -NotePropertyValue @(-1.5,0,0)
  $scene.materials.white.emissionStrength=7200
  $scene.materials.dark.emissionStrength=0
  $scene.objects=@($light,@{type='box';name='screen';material='dark';center=@(-.48,.195,3);size=@(.42,1,.04);velocity=@(1.25,0,0)})
  $scene | ConvertTo-Json -Depth 16 | Set-Content "$root/$lens.json" -Encoding utf8
  foreach ($mode in 'sensor','pair','raw','reference') {
    $options=@{Scene="$root/$lens.json";Width=192;Height=108;Samples=2;Frames=25
      Exr=$true;NoDenoise=$true;FramesOnly=$true;GpuTiming=$true;LensEffects='all'
      PupilQmc=$true;ForwardGhostRays=24;ForwardGhostOnly=$true;GhostFilterRadius=2
      OutDir="$root/${lens}_$mode"}
    if ($mode -in 'sensor','pair') {$options.GhostTemporal=12}
    if ($mode -eq 'pair') {$options.GhostPairMotion=$true}
    if ($mode -eq 'reference') {$options.ForwardGhostRays=128;$options.Seed=715}
    ./tools/render_sequence.ps1 @options
    if ($LASTEXITCODE){throw $mode}
  }
}
python tools/ghost_motion_study.py $root "$root/report"
if ($LASTEXITCODE){throw 'Report failed'}
