# Matched raw DX12 captures. Alternate the trial order across rounds so
# thermal/clock drift is visible, and use a separate seed for each round.
param(
  [string[]]$Scenes = @('mixed_lights','environment_lights'),
  [ValidateSet('inline','share','shadows','paths','paths-share','fifo','fifo-share','auto','auto-share')]
  [string[]]$Variants = @('inline','share','shadows','paths','paths-share'),
  [ValidateRange(1,16)][int]$Rounds = 1,
  [ValidateRange(2,512)][int]$Frames = 20,
  [ValidateRange(1,128)][int]$Samples = 4,
  [ValidateRange(4,8192)][int]$Width = 384,
  [ValidateRange(4,8192)][int]$Height = 216,
  [ValidateRange(0,128)][int]$ReferenceSamples = 0,
  [ValidateRange(0,5000)][int]$GpuWarmupMs = 600,
  [ValidateRange(2,16)][int]$Candidates = 4,
  [ValidateRange(0,8192)][int]$WaveBatchRows = 0,
  [ValidateRange(0,8388608)][int]$WaveCapacity = 0,
  [uint32]$Seed = 317,
  [switch]$Dxr,
  [switch]$GpuReplay,
  [switch]$WaveRefresh,
  [ValidateRange(0,1024)][int]$WaveMemoryMiB = 320,
  [string]$OutDir = "captures/wavefront_$(Get-Date -Format yyyyMMdd_HHmmss_fff)"
)
$ErrorActionPreference = 'Stop'
if ($ReferenceSamples -and $ReferenceSamples -le $Samples) { throw 'ReferenceSamples must exceed Samples.' }
if ($Variants -notcontains 'inline' -or $Variants.Count -lt 2 -or
    ($Variants | Sort-Object -Unique).Count -ne $Variants.Count) {
  throw 'Choose distinct variants including inline and at least one trial.'
}
if (Test-Path -LiteralPath $OutDir) { throw "Choose a fresh output directory. Already exists at $OutDir" }
$root = (New-Item -ItemType Directory -Path $OutDir).FullName
$manifest = @()
foreach ($scene in $Scenes) {
  if (Test-Path -LiteralPath $scene -PathType Leaf) { $scene = (Resolve-Path -LiteralPath $scene).Path }
  $name = [IO.Path]::GetFileNameWithoutExtension($scene)
  $params = @{ Scene=$scene; Width=$Width; Height=$Height; Exr=$true; FramesOnly=$true;
               NoDenoise=$true; Dxr=$Dxr; SceneSnapshot=@{}; ProductCandidates=$Candidates;
               ProductTile=16; BsdfMode='walkcoat'; CoatSampling=$true }
  $reference = @()
  if ($ReferenceSamples) {
    $ref = Join-Path $root "$name/reference"
    & "$PSScriptRoot/render_sequence.ps1" @params -Frames 1 -Samples $ReferenceSamples -Seed ($Seed -bxor 13579) -OutDir $ref
    $reference = @('--reference',$ref)
  }
  for ($round=0; $round -lt $Rounds; $round++) {
    $folder = Join-Path $root "$name/round-$round"
    $order = [string[]]$Variants.Clone()
    if ($round % 2) { [array]::Reverse($order) }
    foreach ($variant in $order) {
      $options = @{ WaveProposals=($variant -in @('share','paths-share','fifo-share','auto-share')) }
      if ($variant -in @('auto','auto-share')) {
        $options.WavefrontMode = 'auto'
        $options.WaveMemoryMiB = $WaveMemoryMiB
        $options.WaveRefresh = $WaveRefresh -and $round -eq 0
      }
      if ($variant -in @('shadows','paths','paths-share','fifo','fifo-share')) {
        $options.WaveFifo = $variant -in @('fifo','fifo-share')
        $options.WavefrontMode = if ($variant -eq 'shadows') { 'shadows' } else { 'paths' }
        $options.WaveCapacity = $WaveCapacity
        $options.WaveBatchRows = $WaveBatchRows
      }
      $renderTimer = [Diagnostics.Stopwatch]::StartNew()
      & "$PSScriptRoot/render_sequence.ps1" @params @options -Seed ($Seed+$round) -Samples $Samples -Frames $Frames `
        -GpuTiming -GpuReplay:$GpuReplay -GpuWarmupMs $GpuWarmupMs -OutDir (Join-Path $folder $variant)
      $renderTimer.Stop()
      $renderTimer.Elapsed.TotalMilliseconds.ToString('R',[Globalization.CultureInfo]::InvariantCulture) |
        Set-Content -LiteralPath "$folder/$variant/wall_ms.txt" -Encoding ascii
    }
    $paths = @($Variants | Where-Object { $_ -ne 'inline' } | ForEach-Object { Join-Path $folder $_ })
    & python "$PSScriptRoot/check_wavefront.py" "$folder/inline" @paths @reference --csv "$folder/comparison.csv"
    if ($LASTEXITCODE) { throw "Comparison failed for $name round $round" }
    $manifest += [pscustomobject]@{ scene=$name; round=$round; order=$order }
  }
}
ConvertTo-Json -InputObject $manifest -Depth 4 | Set-Content "$root/trials.json" -Encoding utf8
& python "$PSScriptRoot/wavefront_report.py" $root
if ($LASTEXITCODE) { throw 'Wavefront report generation failed.' }
Write-Host "Benchmark results in $root/comparison.html"
