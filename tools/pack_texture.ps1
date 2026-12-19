param(
  [Parameter(Mandatory = $true)][string[]]$In,
  [string]$Out = ""
)

# Packs one or more JPG/PNG images into a single raw RGBA8 atlas for the
# harness texture slot (Texture2D t3). Multiple images are stacked vertically
# (each square layer occupies 1/N of the V range) so the shader can address a
# layer by offsetting V. The C++ side only understands raw pixels, so the
# tools do the decoding:
#   .\tools\pack_texture.ps1 -In color.jpg,normal.jpg,rough.jpg -Out captures\atlas.rgba
# prints the metadata and writes a "<name>.json" next to the output.

$ErrorActionPreference = "Stop"
$inPaths = @($In | ForEach-Object { (Resolve-Path -LiteralPath $_).Path })
if ([string]::IsNullOrWhiteSpace($Out)) {
  $Out = Join-Path ([IO.Path]::GetDirectoryName($inPaths[0])) ([IO.Path]::GetFileNameWithoutExtension($inPaths[0]) + ".rgba")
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

$first = [System.Drawing.Image]::FromFile($inPaths[0])
$w = $first.Width; $h = $first.Height
$first.Dispose()
$layers = $inPaths.Count
$canvas = New-Object System.Drawing.Bitmap $w, ($h * $layers), ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($canvas)
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
for ($i = 0; $i -lt $layers; $i++) {
  $img = [System.Drawing.Image]::FromFile($inPaths[$i])
  $g.DrawImage($img, 0, ($i * $h), $w, $h)
  $img.Dispose()
}
$g.Dispose()
try {
  $rect = New-Object System.Drawing.Rectangle 0, 0, $w, ($h * $layers)
  $data = $canvas.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  try {
    $bytes = New-Object byte[] ($w * $h * $layers * 4)
    [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    [RgbaSwap]::BgraToRgba($bytes)
    [IO.File]::WriteAllBytes($Out, $bytes)
  } finally {
    $canvas.UnlockBits($data)
  }
} finally {
  $canvas.Dispose()
}

$meta = [ordered]@{ path = $Out; width = $w; height = ($h * $layers); layerHeight = $h; layers = $layers; bytes = $w * $h * $layers * 4 }
$jsonPath = [IO.Path]::ChangeExtension($Out, ".json")
($meta | ConvertTo-Json) | Set-Content -LiteralPath $jsonPath -Encoding UTF8
Write-Host "packed $($inPaths -join ', ') -> $Out ($w x $($h * $layers) RGBA8, $layers layer(s))"
$meta | ConvertTo-Json
