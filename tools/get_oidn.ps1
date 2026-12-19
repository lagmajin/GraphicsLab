param(
  [string]$Dest = "tools\oidn",
  [string]$Version = "2.5.1"
)

# Fetches the prebuilt Intel Open Image Denoise binaries (Apache-2.0) used by
# tools\denoise.ps1 -Method oidn. The ~56 MB archive is not committed; this
# script recreates tools\oidn on demand:
#   .\tools\get_oidn.ps1

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not [IO.Path]::IsPathRooted($Dest)) { $Dest = Join-Path $root $Dest }

$dll = Get-ChildItem -Path $Dest -Recurse -Filter OpenImageDenoise.dll -ErrorAction SilentlyContinue | Select-Object -First 1
if ($null -ne $dll) {
  Write-Host "OIDN already present: $($dll.FullName)"
  exit 0
}

$url = "https://github.com/RenderKit/oidn/releases/download/v$Version/oidn-$Version.x64.windows.zip"
$zip = Join-Path ([IO.Path]::GetTempPath()) "oidn-$Version.zip"
Write-Host "downloading $url"
Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing -TimeoutSec 600

$tmp = Join-Path ([IO.Path]::GetTempPath()) "oidn-$Version-extract"
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
Expand-Archive -Path $zip -DestinationPath $tmp -Force
New-Item -ItemType Directory -Force -Path $Dest | Out-Null
$inner = Get-ChildItem $tmp | Select-Object -First 1
Copy-Item -Path (Join-Path $inner.FullName '*') -Destination $Dest -Recurse -Force
Remove-Item $tmp -Recurse -Force
Remove-Item $zip -Force
$found = Get-ChildItem -Path $Dest -Recurse -Filter OpenImageDenoise.dll | Select-Object -First 1
Write-Host "installed OIDN $Version -> $($found.FullName)"
