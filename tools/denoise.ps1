param(
  [Parameter(Mandatory = $true)][string]$In,
  [Parameter(Mandatory = $true)][string]$Out,
  [int]$Radius = 3,
  [double]$SigmaColor = 0.10
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing

$exe = Join-Path $PSScriptRoot "denoise.exe"
if (-not (Test-Path -LiteralPath $exe)) {
  Write-Error "denoise.exe not found. Build it with: cl /std:c++17 /EHsc tools\denoise.cpp /Fe:tools\denoise.exe"
  exit 1
}
if (-not (Test-Path -LiteralPath $In)) { Write-Error "input not found: $In"; exit 1 }

$inBmp = $In
$outBmp = Join-Path $env:TEMP ("sl_denoise_" + [guid]::NewGuid().ToString("N") + ".bmp")
if ($In -like "*.png") {
  $inBmp = Join-Path $env:TEMP ("sl_denoise_in_" + [guid]::NewGuid().ToString("N") + ".bmp")
  $img = [System.Drawing.Image]::FromFile((Resolve-Path -LiteralPath $In).Path)
  $img.Save($inBmp, [System.Drawing.Imaging.ImageFormat]::Bmp)
  $img.Dispose()
}

& $exe $inBmp $outBmp $Radius $SigmaColor
if ($LASTEXITCODE -ne 0) { Write-Error "denoise.exe failed"; exit 1 }

if ($Out -like "*.png") {
  $outFull = if ([IO.Path]::IsPathRooted($Out)) { $Out } else { Join-Path (Get-Location).Path $Out }
  $img = [System.Drawing.Image]::FromFile($outBmp)
  $img.Save($outFull, [System.Drawing.Imaging.ImageFormat]::Png)
  $img.Dispose()
} else {
  Copy-Item -LiteralPath $outBmp -Destination $Out -Force
}
Remove-Item -LiteralPath $outBmp -Force -ErrorAction SilentlyContinue
if ($inBmp -ne $In) { Remove-Item -LiteralPath $inBmp -Force -ErrorAction SilentlyContinue }
Write-Host "wrote $Out"