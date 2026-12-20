# Run from the ShaderLab root with a fresh output directory.
param(
  [Parameter(Mandatory)][string]$Root,
  [string]$Scene='budget_parallax',
  [int]$UhdStart=0,
  [switch]$Uhd
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
$Root = (Resolve-Path -LiteralPath $Root).Path

function Invoke-MotionStudy($tag,$w,$h,$count,$refSpp,$variants) {
  foreach ($case in $variants) {
    $n = if ($case -like 'ref*') { $refSpp } else { 4 }
    $opts = @{
      Width=$w; Height=$h; Frames=$count; Samples=$n; Scene=$Scene
      Seed=317; Exr=$true; NoDenoise=$true; FramesOnly=$true; GpuTiming=$true
      GpuWarmupMs=150; ExrNoPresent=$true; OutDir="$Root/$tag/$case"
    }
    if ($tag -eq 'uhd') { $opts.StartFrame=$UhdStart }
    if ($case -ne 'center') { $opts.CameraShutter = $true }
    if ($case -like 'ref*') { $opts.Seed = if ($case -eq 'refA') { 631 } else { 1297 } }
    if ($case -like 'tz*') { $opts.TemporalZ = $true }
    if ($case -eq 'tzpt') { $opts.RestirPT = $true }
    if ($case -eq 'tzpt0') { $opts.RestirPT = $true; $opts.PtNeighbors = 0 }
    if ($case -eq 'shutter8') { $opts.Samples = 8 }
    if ($case -eq 'tzexpected') { $opts.PtExpected = $true }
    Write-Host "$tag $case"
    ./tools/render_sequence.ps1 @opts *> "$Root/$tag-$case.log"
    if ($LASTEXITCODE) { throw "Failed. See $Root/$tag-$case.log" }
  }
  python tools/motion_study.py "$Root/$tag" "$Root/report/$tag"
  if ($LASTEXITCODE) { throw "Motion comparison failed for $tag" }
}

Invoke-MotionStudy preview 384 216 12 128 @('shutter','center','tz','tzpt','tzexpected','tzpt0','shutter8','refA','refB')
if ($Uhd) { Invoke-MotionStudy uhd 3840 2160 5 32 @('shutter','center','tz','tzpt','refA','refB','shutter8','tzpt0') }
