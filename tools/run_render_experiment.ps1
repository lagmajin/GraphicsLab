# Run a paired low/high-sample experiment with independent random streams.
param(
  [Parameter(Mandatory)][string]$Scene,
  [Parameter(Mandatory)][string]$OutDir,
  [ValidateRange(1,127)][int]$Samples = 8,
  [ValidateRange(2,128)][int]$ReferenceSamples = 64,
  [uint32]$Seed = 17,
  [uint32]$ReferenceSeed = 91,
  [int]$Width = 320, [int]$Height = 180,
  [int]$Frames = 4, [int]$StartFrame = 0, [double]$Fps = 24,
  [string[]]$Atlas = @(),
  [switch]$Vulkan,
  [switch]$NoOidn
)
$ErrorActionPreference = 'Stop'
if ($ReferenceSamples -le $Samples) { throw 'ReferenceSamples must exceed Samples.' }
if ($Seed -eq $ReferenceSeed) { throw 'Use different random streams for the reference and input.' }
if (Test-Path -LiteralPath $OutDir) { throw "Choose a new experiment folder: $OutDir" }
$root = (New-Item -ItemType Directory -Path $OutDir).FullName
$common = @{
  Scene=$Scene; Width=$Width; Height=$Height; Frames=$Frames; Fps=$Fps; StartFrame=$StartFrame
  Vulkan=$Vulkan; Atlas=$Atlas; Exr=$true; NoDenoise=$true; FramesOnly=$true
}
& "$PSScriptRoot/render_sequence.ps1" @common -Seed $Seed -Samples $Samples -OutDir "$root/input"
& "$PSScriptRoot/render_sequence.ps1" @common -Seed $ReferenceSeed -Samples $ReferenceSamples -OutDir "$root/reference"
$compare = @("$root/input/raw","$root/reference/raw","$root/report")
if ($NoOidn -or !(Test-Path "$PSScriptRoot/oidn/bin/OpenImageDenoise.dll")) { $compare += '--no-oidn' }
& python "$PSScriptRoot/compare_sequences.py" @compare
if ($LASTEXITCODE) { throw 'Comparison failed. Rendered EXRs retained.' }
