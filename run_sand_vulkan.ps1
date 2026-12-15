param([string]$Shader = "shaders\examples\03_sand.hlsl", [switch]$Pour, [switch]$Showcase, [switch]$CloseUp, [switch]$FixedLight, [switch]$Studio)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$exe = Join-Path $PSScriptRoot "build\Release\shaderlab.exe"
if (-not (Test-Path $exe)) { & .\build.ps1 }
$pourArgs = @()
if ($Studio) { $pourArgs += '--studio' }
if ($Showcase -or ($Studio -and !$Pour)) { $pourArgs += '--showcase' }
elseif ($Pour) { $pourArgs += '--pour' }
if ($Showcase -and $FixedLight) { $pourArgs += '--fixedlight' }
if ($CloseUp) { $pourArgs += '--closeup' }
& $exe --sand @pourArgs --vulkan $Shader
