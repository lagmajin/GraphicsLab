param(
  [Parameter(Mandatory = $true)][string]$In,
  [string]$Out = ""
)

# Packs a JPG/PNG image into raw RGBA8 bytes for the harness atlas slot
# (Texture2D t3). The C++ side only understands raw pixels, so the tools do
# the decoding: .\tools\pack_texture.ps1 -In scenes\textures\wood095_color.jpg
# prints the output path and writes a "<name>.json" with width/height.

$ErrorActionPreference = "Stop"
$inPath = (Resolve-Path -LiteralPath $In).Path
if ([string]::IsNullOrWhiteSpace($Out)) {
  $Out = Join-Path ([IO.Path]::GetDirectoryName($inPath)) ([IO.Path]::GetFileNameWithoutExtension($inPath) + ".rgba")
} elseif (-not [IO.Path]::IsPathRooted($Out)) {
  $Out = Join-Path (Get-Location) $Out
}

Add-Type -AssemblyName System.Drawing
# GDI+ hands us BGRA on little-endian; the harness atlas expects RGBA.
Add-Type -TypeDefinition @"
public static class RgbaSwap {
  public static void BgraToRgba(byte[] p) {
    for (int i = 0; i + 3 < p.Length; i += 4) {
      byte t = p[i]; p[i] = p[i + 2]; p[i + 2] = t;
    }
  }
}
"@
$img = [System.Drawing.Image]::FromFile($inPath)
try {
  $w = $img.Width; $h = $img.Height
  $bmp = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.DrawImage($img, 0, 0, $w, $h)
  $g.Dispose()
  try {
    $rect = New-Object System.Drawing.Rectangle 0, 0, $w, $h
    $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
      $bytes = New-Object byte[] ($w * $h * 4)
      [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
      [RgbaSwap]::BgraToRgba($bytes)
      [IO.File]::WriteAllBytes($Out, $bytes)
    } finally {
      $bmp.UnlockBits($data)
    }
  } finally {
    $bmp.Dispose()
  }
} finally {
  $img.Dispose()
}

$meta = [ordered]@{ path = $Out; width = $w; height = $h; bytes = $w * $h * 4 }
$jsonPath = [IO.Path]::ChangeExtension($Out, ".json")
($meta | ConvertTo-Json) | Set-Content -LiteralPath $jsonPath -Encoding UTF8
Write-Host "packed $inPath -> $Out ($w x $h RGBA8)"
$meta | ConvertTo-Json
