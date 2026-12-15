param(
  [string]$Out = "captures\headless.png",
  [int]$Frames = 3,
  [switch]$Vulkan,
  [switch]$Pour,
  [switch]$NoPause,
  [switch]$NoSplat,
  [string]$Shader = "shaders\examples\04_underwater.hlsl"
)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
if (Test-Path $Out) { Remove-Item $Out -Force }
$argsList = @("--sand")
if ($Pour) { $argsList += "--pour" } elseif (-not $NoPause) { $argsList += "--pause" }
if ($Vulkan) { $argsList += "--vulkan" }
if ($NoSplat) { $argsList += "--nosplat" }
$argsList += "--headless"
$argsList += "--frames=$Frames"
$argsList += "--out=$Out"
$argsList += (Join-Path $PSScriptRoot $Shader)
Write-Host "running: shaderlab $($argsList -join ' ')"
$p = Start-Process .\build\Release\shaderlab.exe -ArgumentList ($argsList -join ' ') -WorkingDirectory $PSScriptRoot -PassThru -Wait
Write-Host "exit=$($p.ExitCode) exists=$(Test-Path $Out) out=$Out"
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