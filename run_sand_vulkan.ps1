param([string]$Shader = "shaders\examples\03_sand.hlsl")
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$exe = "build\Release\shaderlab.exe"
if (-not (Test-Path $exe)) { & .\build.ps1 }
& $exe --sand --vulkan $Shader
