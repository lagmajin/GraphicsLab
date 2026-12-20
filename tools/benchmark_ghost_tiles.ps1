param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/flare_scene.py $root
if ($LASTEXITCODE) { throw 'Source generation failed' }
$scene=Get-Content "$root/gauss_ghost.json" -Raw | ConvertFrom-Json
$scene.materials.white.emissionStrength=7200
$scene.objects=@(foreach ($i in 0..5) {
  $dir=if ($i%2) {1} else {-1}
  @{type='sphere';name="light$i";material='white';radius=.06
    center=@((-.95+.38*$i),(.31*$dir),6);velocity=@((.75*$dir),0,0)}
})
$scene | ConvertTo-Json -Depth 16 | Set-Content "$root/six.json" -Encoding utf8
foreach ($mode in 'tiles','dense','small','smallTiles','overflow') {
  $options=@{Scene="$root/six.json";Width=3840;Height=2160;Samples=2;Frames=5
    Exr=$true;NoDenoise=$true;FramesOnly=$true;GpuTiming=$true;LensEffects='all'
    PupilQmc=$true;ForwardGhostRays=1;ForwardGhostOnly=$true;GhostFilterRadius=2
    GhostTemporal=12;GhostPairMotion=$true;GhostSeparateSources=$true;GhostHalfHistory=$true
    OutDir="$root/$mode"}
  if ($mode -notin 'dense','small') { $options.GhostSparseTiles=$true }
  if ($mode -eq 'tiles') { $options.GhostHistoryMiB=72 }
  if ($mode -notin 'tiles','dense') {
    $options.Width=159;$options.Height=89;$options.ForwardGhostRays=8
  }
  if ($mode -eq 'smallTiles') { $options.GhostHistoryMiB=128 }
  if ($mode -eq 'overflow') { $options.GhostHistoryMiB=1 }
  ./tools/render_sequence.ps1 @options
  if ($LASTEXITCODE) { throw $mode }
}
python tools/ghost_tile_study.py $root
if ($LASTEXITCODE) { throw 'Sparse ghost validation failed' }
