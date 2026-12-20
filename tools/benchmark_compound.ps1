param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
python tools/compound_lens.py $Root
if ($LASTEXITCODE) { throw 'Lens calibration failed.' }
foreach ($scene in 'compound','pull') {
  $runs = "$Root/$scene"
  foreach ($mode in 'full','fast','budget','independent') {
    $options = @{
      Scene="$Root/compound.json"; Width=512; Height=288; Samples=32; Frames=8
      Exr=$true; NoDenoise=$true; FramesOnly=$true; GpuTiming=$true
      LensEffects='aberrations,chromatic'; PupilQmc=$true; OutDir="$runs/$mode"
      FastChromatic=($mode -in 'fast','budget')
    }
    if ($scene -eq 'pull') {
      $options.Scene='lens_bokeh'
      $options.Frames=12
      $options.CameraShutter=$true
      $options.LensEffects='all'
    }
    if ($mode -eq 'budget') { $options.Samples=48 }
    if ($mode -eq 'independent') { $options.Samples=128; $options.Seed=57 }
    ./tools/render_sequence.ps1 @options
    if ($LASTEXITCODE) { throw "Render failed for $scene $mode" }
  }
  python tools/chromatic_study.py $runs "$Root/report/$scene"
  if ($LASTEXITCODE) { throw 'Comparison failed.' }
}
