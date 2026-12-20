param(
  [string[]]$Scenes = @('cc0_gallery','cc0_bust','budget_parallax','environment_lights'),
  [ValidateRange(4,127)][int]$Samples = 8,
  [ValidateRange(5,128)][int]$Reference = 128,
  [ValidateRange(2,100000)][int]$Frames = 10,
  [int]$Width = 384, [int]$Height = 216,
  [uint32]$Seed = 43,
  [switch]$PrimaryMotion, [switch]$Vulkan, [switch]$Export,
  [string]$OutDir = "captures/surface_$(Get-Date -Format yyyyMMdd_HHmmss_fff)"
)
$ErrorActionPreference = 'Stop'
if ($Reference -le $Samples) { throw 'Reference spp must exceed input spp.' }
foreach ($scene in $Scenes) {
  $root = Join-Path $OutDir ([IO.Path]::GetFileNameWithoutExtension($scene))
  $params = @{Scene=$scene; Width=$Width; Height=$Height; Frames=$Frames; Exr=$true;
              FramesOnly=$true; Vulkan=$Vulkan; SceneSnapshot=@{}; NoVarianceHistory=$true}
  & "$PSScriptRoot/render_sequence.ps1" @params -Seed $Seed -Samples $Samples -TemporalPixels -OidnGuides -PrimaryMotion:$PrimaryMotion -OutDir "$root/input"
  & "$PSScriptRoot/render_sequence.ps1" @params -Seed ($Seed -bxor 112) -Samples $Reference -NoDenoise -OutDir "$root/refA"
  & "$PSScriptRoot/render_sequence.ps1" @params -Seed ($Seed -bxor 162) -Samples $Reference -NoDenoise -OutDir "$root/refB"
  $opt = @()
  if ($Export) { $opt += '--export' }
  & python "$PSScriptRoot/compare_surface_guides.py" "$root/input" "$root/refA" "$root/refB" "$root/analysis" @opt
  if ($LASTEXITCODE) { throw "Guide comparison failed for $scene" }
}
