param(
  [string]$Scene = 'sphere_lights',
  [Parameter(Mandatory)][string]$OutDir,
  [ValidateRange(1,128)][int]$Samples = 8,
  [ValidateRange(1,128)][int]$ReferenceSamples = 96,
  [uint32[]]$Seeds = @(17, 43),
  [uint32]$ReferenceSeed = 91,
  [int]$Frames = 4, [int]$Width = 320, [int]$Height = 180,
  [switch]$Vulkan
)
$ErrorActionPreference = 'Stop'
if (!$Seeds.Count -or $Seeds -contains $ReferenceSeed -or
    @($Seeds | Sort-Object -Unique).Count -ne $Seeds.Count) { throw 'Use distinct seeds.' }
if (Test-Path -LiteralPath $OutDir) { throw "Choose a new folder: $OutDir" }
$root = (New-Item -ItemType Directory -Path $OutDir).FullName
$options = @{
  Scene=$Scene; Width=$Width; Height=$Height; Frames=$Frames; Vulkan=$Vulkan
  Exr=$true; FramesOnly=$true; NoDenoise=$true
}
$render = "$PSScriptRoot/render_sequence.ps1"
& $render @options -Integrator mis -Samples $ReferenceSamples -Seed $ReferenceSeed -OutDir "$root/reference"
foreach ($seed in $Seeds) {
  foreach ($method in 'bsdf','mis') {
    & $render @options -Integrator $method -Samples $Samples -Seed $seed -OutDir "$root/$method-$seed"
  }
}
& python "$PSScriptRoot/compare_integrators.py" $root
if ($LASTEXITCODE) { throw 'Comparison failed. Raw sequences retained.' }
