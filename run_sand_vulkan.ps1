param([string]$Shader = "shaders\examples\03_sand.hlsl", [switch]$Pour, [switch]$Showcase, [switch]$CloseUp, [switch]$FixedLight, [switch]$Studio, [switch]$Mpm, [ValidatePattern('^[a-z0-9_-]{1,48}$')][string]$Clip)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$exe = Join-Path $PSScriptRoot "build\Release\shaderlab.exe"
if (-not (Test-Path $exe)) { & .\build.ps1 }
$pourArgs = @()
if ($Mpm -or $Clip) {
    if ($Clip) { $pourArgs += "--clip=$Clip" }
    if ($Pour) { throw "MPM playback uses the baked pour." }
    $Studio = $true
    $pourArgs += '--mpm'
}
if ($Studio) { $pourArgs += '--studio' }
if ($Showcase -or ($Studio -and !$Pour)) { $pourArgs += '--showcase' }
elseif ($Pour) { $pourArgs += '--pour' }
if ($Showcase -and $FixedLight) { $pourArgs += '--fixedlight' }
if ($CloseUp) { $pourArgs += '--closeup' }
& $exe --sand @pourArgs --vulkan $Shader
