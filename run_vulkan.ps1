param([string]$Shader = "shaders\main.hlsl")
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$exe = "build\Release\shaderlab.exe"
if (-not (Test-Path $exe)) { & .\build.ps1 }
& $exe --vulkan $Shader
