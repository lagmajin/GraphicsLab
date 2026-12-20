param(
  [string]$Out = "captures\headless.png",
  [int]$Frames = 3,
  [switch]$Vulkan,
  [switch]$Pour,
  [switch]$NoPause,
  [switch]$NoSplat,
  [switch]$Path,
  [int]$Width = 0,
  [int]$Height = 0,
  [double]$SS = 0,
  [string]$Shader = "shaders\examples\04_underwater.hlsl",
  [string[]]$Atlas = @(),
  [int]$Aov = 0,
  [int]$Samples = 0,
  [string]$DumpPhotons = ""
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
if (Test-Path $Out) { Remove-Item $Out -Force }
$argsList = @("--sand")
if ($Pour) { $argsList += "--pour" } elseif (-not $NoPause) { $argsList += "--pause" }
if ($Vulkan) { $argsList += "--vulkan" }
if ($NoSplat) { $argsList += "--nosplat" }
if ($Path) { $argsList += "--path" }
if ($Width -gt 0 -and $Height -gt 0) {
  $argsList += "--width=$Width"
  $argsList += "--height=$Height"
}
if ($SS -gt 0) { $argsList += "--ss=$SS" }
if ($Aov -gt 0) { $argsList += "--aov=$Aov" }
if ($Samples -gt 0) { $argsList += "--samples=$Samples" }
if ($DumpPhotons) { $argsList += "--dumpphotons=$DumpPhotons" }
if ($Atlas.Count -gt 0) {
  $raw = Join-Path $PSScriptRoot 'captures\atlas.rgba'
  & (Join-Path $PSScriptRoot 'tools\pack_texture.ps1') -In $Atlas -Out $raw | Out-Null
  $meta = Get-Content ([IO.Path]::ChangeExtension($raw, '.json')) -Raw | ConvertFrom-Json
  if ($Atlas.Count -eq 3 -and (Split-Path $Shader -Leaf) -eq '31_generic_path.hlsl') {
    $generated = Join-Path (Split-Path $Shader) 'scene_generated.hlsl'
    if ((Test-Path $generated) -and (Select-String -LiteralPath $generated -SimpleMatch '#define SPECULAR_NORMAL_AA' -Quiet)) {
      $argsList += '--normal-mips'
    }
  }
  $argsList += "--atlas=$raw"
  $argsList += "--atlasw=$($meta.width)"
  $argsList += "--atlash=$($meta.height)"
}
$argsList += "--headless"
$argsList += "--frames=$Frames"
$argsList += "--out=$Out"
$argsList += (Join-Path $PSScriptRoot $Shader)
Write-Host "running: shaderlab $($argsList -join ' ')"
$p = Start-Process .\build\Release\shaderlab.exe -ArgumentList ($argsList -join ' ') -WorkingDirectory $PSScriptRoot -PassThru -Wait
Write-Host "exit=$($p.ExitCode)"
# Backend writes a .bmp sibling; convert to PNG here.
$bmpPath = $Out -replace '\.png$', '.bmp'
if ((Test-Path $bmpPath) -and ($Out -like "*.png")) {
  Add-Type -AssemblyName System.Drawing
  $img = [System.Drawing.Image]::FromFile((Join-Path $PSScriptRoot $bmpPath))
  $img.Save((Join-Path $PSScriptRoot $Out), [System.Drawing.Imaging.ImageFormat]::Png)
  $img.Dispose()
  Remove-Item $bmpPath -Force
}
if (-not (Test-Path $Out)) { throw "headless capture produced no file" }