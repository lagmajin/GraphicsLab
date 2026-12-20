param([Parameter(Mandatory)][string]$Root,[ValidateRange(2,100000)][int]$Count=12,
      [ValidateRange(2,1000)][int]$ProbeFrames=24)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$Root=(Resolve-Path -LiteralPath $Root).Path
$common=@{Scene='scenes/ghost_six.json';Width=3840;Height=2160
  Samples=2;Exr=$true;NoDenoise=$true;FramesOnly=$true;GpuTiming=$true;LensEffects='all'
  PupilQmc=$true;ForwardGhostRays=1;GhostTemporal=12;GhostPairMotion=$true;GhostFilterRadius=2
  ForwardGhostOnly=$true;GhostSeparateSources=$true;GhostHalfHistory=$true;GhostHistoryMiB=72
  GhostSparseTiles=$true;GhostVariableTiles=$true;GhostStratified=$true;GhostExplore=1}
foreach ($gap in 0,700) {
  ./tools/render_sequence.ps1 @common -Frames $ProbeFrames -GhostTimingOnly -ProbeGapMs $gap -OutDir "$Root/probe$gap"
  if ($LASTEXITCODE) { throw 'GPU probe failed' }
}
foreach ($mode in 'Disk','Memory','Batch') {
  $batch=if ($mode -eq 'Batch') {12} else {1}
  ./tools/render_sequence.ps1 @common -Frames $Count -SyncMapped:($mode -ne 'Disk') -SyncBatch $batch -OutDir "$Root/bench$mode"
  if ($LASTEXITCODE) { throw $mode }
}
python tools/sync_exr_study.py "$Root/benchDisk" "$Root/benchMemory" --compare $Count --out "$Root/summary.json"
if ($LASTEXITCODE) { throw 'Synchronous EXR comparison failed' }
python tools/sync_exr_study.py "$Root/benchDisk" "$Root/benchBatch" --compare $Count --out "$Root/batch.json"
if ($LASTEXITCODE) { throw 'Batch comparison failed' }
