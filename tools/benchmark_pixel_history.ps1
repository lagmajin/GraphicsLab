param(
  [string[]]$Scenes = @('budget_parallax', 'environment_lights'),
  [int]$Samples = 8, [int]$Reference = 64, [int]$Frames = 12,
  [int]$Width = 256, [int]$Height = 144, [uint32]$Seed = 17,
  [switch]$Vulkan, [switch]$RebuildScene,
  [string]$OutDir = "captures/history_$(Get-Date -Format yyyyMMdd_HHmmss_fff)"
)
$ErrorActionPreference = 'Stop'
if ($Reference -le $Samples -or $Frames -lt 2) { throw 'Need a higher-spp reference and at least two frames.' }
foreach ($scene in $Scenes) {
  $root = Join-Path $OutDir ([IO.Path]::GetFileNameWithoutExtension($scene))
  $params = @{Scene=$scene; Width=$Width; Height=$Height; Frames=$Frames; Exr=$true;
              FramesOnly=$true; Vulkan=$Vulkan; Seed=$Seed; Samples=$Samples}
  if (!$RebuildScene) { $params.SceneSnapshot = @{} }
  & "$PSScriptRoot/render_sequence.ps1" @params -AdaptivePixels -OutDir "$root/spatial"
  & "$PSScriptRoot/render_sequence.ps1" @params -TemporalPixels -OutDir "$root/temporal"
  $params.Seed = $Seed -bxor 73
  $params.Samples = $Reference
  & "$PSScriptRoot/render_sequence.ps1" @params -NoDenoise -OutDir "$root/reference"
  & python "$PSScriptRoot/compare_pixel_budget.py" --temporal "$root/spatial" "$root/temporal" "$root/reference"
  if ($LASTEXITCODE) { throw "Comparison failed for $scene" }
}
