param([Parameter(Mandatory)][string]$Root,[switch]$Test4K)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/flare_scene.py $root
if ($LASTEXITCODE) { throw 'Source generation failed' }
$scene=Get-Content "$root/gauss_ghost.json" -Raw | ConvertFrom-Json
$scene.materials.white.emissionStrength=7200
$scene.materials.white.emission=@(1,0,0)
$scene.materials.dark.emissionStrength=14200
$scene.materials.dark.emission=@(0,0,1)
$scene.objects=@(
  @{type='sphere';name='near';material='white';radius=.096;center=@(1.05,.39,6);velocity=@(-1.5,0,0)}
  @{type='sphere';name='far';material='dark';radius=.09;center=@(-.525,.455,7);velocity=@(1.75,0,0)}
)
$scene | ConvertTo-Json -Depth 16 | Set-Content "$root/cross.json" -Encoding utf8
$modes=@('split','half','shared','reference')
if ($Test4K) { $modes+=@('full4k','half4k') }
foreach ($mode in $modes) {
  $options=@{Scene="$root/cross.json";Width=192;Height=108;Samples=2;Frames=25
    Exr=$true;NoDenoise=$true;FramesOnly=$true;GpuTiming=$true;LensEffects='all'
    PupilQmc=$true;ForwardGhostRays=24;ForwardGhostOnly=$true;GhostFilterRadius=2
    OutDir="$root/$mode"}
  if ($mode -eq 'reference') { $options.ForwardGhostRays=128;$options.Seed=715 }
  else {
    $options.GhostTemporal=12
    $options.GhostPairMotion=$true
    $options.GhostSeparateSources=$mode -ne 'shared'
    $options.GhostHalfHistory=$mode -like 'half*'
  }
  if ($mode -like '*4k') {
    $options.Width=3840;$options.Height=2160;$options.Frames=3;$options.ForwardGhostRays=1
    if ($mode -eq 'half4k') { $options.GhostHistoryMiB=96 }
  }
  ./tools/render_sequence.ps1 @options
  if ($LASTEXITCODE){ throw $mode }
}
python tools/ghost_overlap_study.py $root "$root/report"
if ($LASTEXITCODE) { throw 'Ghost overlap validation failed' }
