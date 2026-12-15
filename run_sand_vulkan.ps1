param([string]$Shader = "shaders\examples\03_sand.hlsl", [switch]$Pour)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$exe = "build\Release\shaderlab.exe"
if (-not (Test-Path $exe)) { & .\build.ps1 }
$pourArgs = @()
if ($Pour) { $pourArgs += '--pour' }
& $exe --sand @pourArgs --vulkan $Shader
