param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$root=(Resolve-Path $Root).Path
python tools/flare_scene.py $root
if ($LASTEXITCODE) { throw 'Source generation failed' }
foreach($lens in 'gauss','sonnar') {
  $scene=Get-Content "$root/${lens}_ghost.json" -Raw | ConvertFrom-Json
  $scene.objects[1].radius=.018
  $scene.materials.white.emissionStrength=180000
  $scene.camera.lens.straySamples=1
  # Black background leaves the direct emitter as the sole ghost source.
  $scene.materials.dark.emissionStrength=0
  $scene.materials.tick.emissionStrength=0
  $scene.objects=@($scene.objects[0],$scene.objects[1])
  foreach($variant in 'backward','forward','reference','filtered','direct','blocked','occludedLayer','control') {
    $argsRender=@{Scene="$root/${lens}_$variant.json";Width=256;Height=144;Samples=64;Frames=64
      Exr=$true;NoDenoise=$true;FramesOnly=$true;GpuTiming=$true;LensEffects='all';PupilQmc=$true
      OutDir="$root/${lens}_$variant"}
    if($variant -eq 'forward') { $argsRender.ForwardGhostRays=8 }
    if($variant -eq 'reference') { $argsRender.ForwardGhostRays=96; $argsRender.Seed=732; $argsRender.Frames=24 }
    if($variant -eq 'filtered') { $argsRender.ForwardGhostRays=8; $argsRender.GhostFilterRadius=3 }
    if($variant -in 'direct','control') {
      $scene.camera.lens=@{prescription=$lens;coating='bare'}
      $argsRender.Frames=2
    }
    if($variant -eq 'occludedLayer') {
      $argsRender.Frames=2
      $argsRender.ForwardGhostRays=12
      $argsRender.ForwardGhostOnly=$true
    }
    if($variant -eq 'blocked') {
      $argsRender.Frames=2
      $argsRender.ForwardGhostRays=12
      $scene.camera.lens=@{prescription=$lens;coating='bare';ghosts=$true}
      $scene.objects+=@{name='blocker';type='box';center=@(.525,.195,3);size=@(.3,.3,.05);material='dark'}
    }
    $scene | ConvertTo-Json -Depth 30 | Set-Content $argsRender.Scene -Encoding utf8
    ./tools/render_sequence.ps1 @argsRender
    if($LASTEXITCODE){throw $variant}
  }
}
python tools/forward_ghost_study.py $root "$root/report"
if($LASTEXITCODE){throw 'Report failed'}
