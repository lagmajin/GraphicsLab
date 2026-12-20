param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
foreach ($mode in 'adaptive','fixed') {
  $explore=if ($mode -eq 'fixed') {4} else {1}
  ./tools/render_sequence.ps1 -Scene scenes/ghost_six.json -Width 3840 -Height 2160 -Samples 2 -Frames 5 -Exr -ExrNoPresent -NoDenoise -FramesOnly -GpuTiming -LensEffects all -PupilQmc -ForwardGhostRays 1 -GhostTemporal 12 -GhostPairMotion -GhostFilterRadius 2 -ForwardGhostOnly -GhostSeparateSources -GhostHalfHistory -GhostHistoryMiB 72 -GhostSparseTiles -GhostVariableTiles -GhostStratified -GhostExplore $explore -OutDir "$Root/$mode"
  if ($LASTEXITCODE) { throw $mode }
}

python tools/ghost_variable_study.py "$Root/fixed" "$Root/adaptive" "$Root/report" --sampling
if ($LASTEXITCODE) { throw 'Ghost sampling validation failed' }
