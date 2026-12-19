param(
  [string]$Scene = "scenes\water_showcase.json",
  [string]$Atlas = "scenes\textures\wood095_color.jpg,scenes\textures\wood095_normal.jpg,scenes\textures\wood095_rough.jpg",
  [int]$Width = 640,
  [int]$Height = 400,
  [string]$Prefix = "captures\showcase",
  [switch]$Vulkan,
  [switch]$SkipScene,
  [int]$Samples = 0
)

# One-shot showcase pipeline: regenerate the scene, render the color/normal/
# albedo AOVs, then denoise the color pass with OIDN. Mirrors the manual
# commands in the docs so a full comparison capture is a single call:
#   .\tools\render_showcase.ps1            # DX12
#   .\tools\render_showcase.ps1 -Vulkan    # Vulkan

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

if (-not $SkipScene) {
  & "$PSScriptRoot\make_water_scene.ps1" | Out-Null
  & "$PSScriptRoot\gen_scene.ps1" -Scene $Scene -Out "shaders\examples\scene_generated.hlsl" | Out-Null
}

$atlasList = @($Atlas.Split(","))
$common = @{
  Shader = "shaders\examples\31_generic_path.hlsl"
  Frames = 1; Width = $Width; Height = $Height; SS = 1; Atlas = $atlasList
}
if ($Vulkan) { $common.Vulkan = $true }
if ($Samples -gt 0) { $common.Samples = $Samples }

$color = "${Prefix}_0.png"
& "$root\capture_headless.ps1" @common -Aov 0 -Out $color | Out-Null
& "$root\capture_headless.ps1" @common -Aov 2 -Out "${Prefix}_2.png" | Out-Null
& "$root\capture_headless.ps1" @common -Aov 4 -Out "${Prefix}_4.png" | Out-Null

$denoised = "${Prefix}_0_oidn.png"
& "$PSScriptRoot\denoise.ps1" -Color $color -Normal "${Prefix}_2.png" -Albedo "${Prefix}_4.png" -Method oidn -OidnSrgb -Out $denoised

Add-Type -AssemblyName System.Drawing
foreach ($f in @($color, $denoised)) {
  $b = [System.Drawing.Bitmap]::FromFile((Join-Path $root $f))
  Write-Host ("{0} {1}x{2}" -f $f, $b.Width, $b.Height)
  $b.Dispose()
}
