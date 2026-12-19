param(
  [Parameter(Mandatory = $true)][string]$Color,
  [string]$Normal = "",
  [string]$Depth = "",
  [string]$Out = "",
  [int]$Radius = 2,
  [int]$Iterations = 5,
  [ValidateSet("atrous", "bilateral")][string]$Method = "atrous",
  [double]$SigmaColor = 0.2,
  [double]$SigmaNormal = 0.18,
  [double]$SigmaDepth = 0.06
)

# AOV-guided joint bilateral denoiser for the generic path tracer captures.
# The color image is filtered with weights from the color difference and, when
# provided, the normal (--aov=2) and depth (--aov=3) captures. All inputs must
# have the same pixel size. Example:
#   .\tools\denoise.ps1 -Color captures\dn_0.png -Normal captures\dn_2.png `
#     -Depth captures\dn_3.png -Out captures\dn_0_denoised.png

$ErrorActionPreference = "Stop"

function Resolve-PathArg([string]$p) {
  if ([string]::IsNullOrWhiteSpace($p)) { return "" }
  return (Resolve-Path -LiteralPath $p).Path
}
$colorPath = Resolve-PathArg $Color
$normalPath = Resolve-PathArg $Normal
$depthPath = Resolve-PathArg $Depth
if ([string]::IsNullOrWhiteSpace($Out)) { $Out = Join-Path ([IO.Path]::GetDirectoryName($colorPath)) ([IO.Path]::GetFileNameWithoutExtension($colorPath) + "_denoised.png") }

Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;

public static class AovBilateral {
  // A-trous (wavelet) bilateral pyramid: each iteration doubles the tap
  // spacing, so 4 iterations cover a 33-pixel support at O(9 taps) per pixel.
  public static byte[] ATrous(byte[] color, int w, int h, int iterations,
                              byte[] normal, byte[] depth,
                              double sigmaColor, double sigmaNormal, double sigmaDepth) {
    double[] k = { 1.0/16, 2.0/16, 1.0/16, 2.0/16, 4.0/16, 2.0/16, 1.0/16, 2.0/16, 1.0/16 };
    double sc2 = 2.0 * sigmaColor * sigmaColor;
    byte[] cur = (byte[])color.Clone();
    for (int it = 0; it < iterations; ++it) {
      int step = 1 << it;
      byte[] next = new byte[cur.Length];
      for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
          int i = (y * w + x) * 4;
          double r = 0, g = 0, b = 0, ws = 0;
          int ki = 0;
          for (int dy = -1; dy <= 1; ++dy) {
            int yy = y + dy * step; if (yy < 0) yy = 0; if (yy >= h) yy = h - 1;
            for (int dx = -1; dx <= 1; ++dx, ++ki) {
              int xx = x + dx * step; if (xx < 0) xx = 0; if (xx >= w) xx = w - 1;
              int j = (yy * w + xx) * 4;
              double wgt = k[ki];
              double dr = cur[j] - cur[i], dg = cur[j + 1] - cur[i + 1], db = cur[j + 2] - cur[i + 2];
              wgt *= Math.Exp(-(dr * dr + dg * dg + db * db) / (255.0 * 255.0 * sc2));
              if (normal != null) {
                double nx = normal[j] - normal[i], ny = normal[j + 1] - normal[i + 1], nz = normal[j + 2] - normal[i + 2];
                wgt *= W((nx * nx + ny * ny + nz * nz) / (255.0 * 255.0), sigmaNormal);
              }
              if (depth != null) {
                double dd = (depth[j] - depth[i]) / 255.0;
                wgt *= W(dd * dd, sigmaDepth);
              }
              r += cur[j] * wgt; g += cur[j + 1] * wgt; b += cur[j + 2] * wgt; ws += wgt;
            }
          }
          next[i] = (byte)Math.Min(255.0, Math.Max(0.0, r / ws));
          next[i + 1] = (byte)Math.Min(255.0, Math.Max(0.0, g / ws));
          next[i + 2] = (byte)Math.Min(255.0, Math.Max(0.0, b / ws));
          next[i + 3] = cur[i + 3];
        }
      }
      cur = next;
    }
    return cur;
  }
  static double W(double d2, double sigma) { return Math.Exp(-d2 / (2.0 * sigma * sigma)); }

  public static byte[] Run(byte[] color, int w, int h, int radius,
                           byte[] normal, byte[] depth,
                           double sigmaColor, double sigmaNormal, double sigmaDepth) {
    byte[] dst = new byte[color.Length];
    double sc2 = 2.0 * sigmaColor * sigmaColor;
    for (int y = 0; y < h; ++y) {
      for (int x = 0; x < w; ++x) {
        int i = (y * w + x) * 4;
        double r = 0, g = 0, b = 0, ws = 0;
        for (int dy = -radius; dy <= radius; ++dy) {
          int yy = y + dy; if (yy < 0) yy = 0; if (yy >= h) yy = h - 1;
          for (int dx = -radius; dx <= radius; ++dx) {
            int xx = x + dx; if (xx < 0) xx = 0; if (xx >= w) xx = w - 1;
            int j = (yy * w + xx) * 4;
            double dr = color[j] - color[i], dg = color[j + 1] - color[i + 1], db = color[j + 2] - color[i + 2];
            double wgt = Math.Exp(-(dr * dr + dg * dg + db * db) / (255.0 * 255.0 * sc2));
            if (normal != null) {
              double nx = normal[j] - normal[i], ny = normal[j + 1] - normal[i + 1], nz = normal[j + 2] - normal[i + 2];
              wgt *= W((nx * nx + ny * ny + nz * nz) / (255.0 * 255.0), sigmaNormal);
            }
            if (depth != null) {
              double dd = (depth[j] - depth[i]) / 255.0;
              wgt *= W(dd * dd, sigmaDepth);
            }
            r += color[j] * wgt; g += color[j + 1] * wgt; b += color[j + 2] * wgt; ws += wgt;
          }
        }
        dst[i] = (byte)Math.Min(255.0, Math.Max(0.0, r / ws));
        dst[i + 1] = (byte)Math.Min(255.0, Math.Max(0.0, g / ws));
        dst[i + 2] = (byte)Math.Min(255.0, Math.Max(0.0, b / ws));
        dst[i + 3] = color[i + 3];
      }
    }
    return dst;
  }
}
"@

function Read-Rgba([string]$path) {
  $bmp = [System.Drawing.Bitmap]::FromFile($path)
  try {
    $rect = New-Object System.Drawing.Rectangle 0, 0, $bmp.Width, $bmp.Height
    $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    try {
      $bytes = New-Object byte[] ($bmp.Width * $bmp.Height * 4)
      [Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
    } finally { $bmp.UnlockBits($data) }
    return @{ bytes = $bytes; w = $bmp.Width; h = $bmp.Height }
  } finally { $bmp.Dispose() }
}

$c = Read-Rgba $colorPath
$n = if ($normalPath) { Read-Rgba $normalPath } else { $null }
$d = if ($depthPath) { Read-Rgba $depthPath } else { $null }
foreach ($pair in @(@($n, "normal"), @($d, "depth"))) {
  $img = $pair[0]
  if ($null -ne $img -and ($img.w -ne $c.w -or $img.h -ne $c.h)) {
    throw "$($pair[1]) guide is $($img.w)x$($img.h) but the color image is $($c.w)x$($c.h)"
  }
}

$nBytes = $null; if ($null -ne $n) { $nBytes = $n.bytes }
$dBytes = $null; if ($null -ne $d) { $dBytes = $d.bytes }
if ($Method -eq "bilateral") {
  $outBytes = [AovBilateral]::Run($c.bytes, $c.w, $c.h, $Radius,
                                 $nBytes, $dBytes,
                                 $SigmaColor, $SigmaNormal, $SigmaDepth)
} else {
  $outBytes = [AovBilateral]::ATrous($c.bytes, $c.w, $c.h, $Iterations,
                                    $nBytes, $dBytes,
                                    $SigmaColor, $SigmaNormal, $SigmaDepth)
}

$outBmp = New-Object System.Drawing.Bitmap $c.w, $c.h, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
try {
  $rect = New-Object System.Drawing.Rectangle 0, 0, $c.w, $c.h
  $data = $outBmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  try { [Runtime.InteropServices.Marshal]::Copy($outBytes, 0, $data.Scan0, $outBytes.Length) } finally { $outBmp.UnlockBits($data) }
  $outBmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
} finally { $outBmp.Dispose() }
Write-Host "denoised $colorPath -> $Out ($($c.w)x$($c.h), a-trous iterations $Iterations, guides: $(if($n){'normal '})$(if($d){'depth'}))"
