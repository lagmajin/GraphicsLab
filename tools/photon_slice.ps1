param(
  [Parameter(Mandatory = $true)][string]$Path,
  [string]$Out = "",
  [int]$FineX = 256,
  [int]$FineY = 96,
  [int]$FineZ = 256,
  [int]$YFrom = 34,
  [int]$YTo = 62,
  [int]$Window = 0,
  [int]$HighPass = 0
)

# Analyses the raw photon deposit (dumped with --dumpphotons): projects the fine
# grid onto XZ over a Y band (near the plinth) and reports the shape moments.
#   .\tools\photon_slice.ps1 -Path captures\photons.bin -Out captures\photon_slice.png
# Output image: 1 pixel per XZ cell, brighter = more deposited power.

$ErrorActionPreference = "Stop"
$full = (Resolve-Path -LiteralPath $Path).Path
if ([string]::IsNullOrWhiteSpace($Out)) { $Out = [IO.Path]::ChangeExtension($full, "_slice.png") }
$bytes = [IO.File]::ReadAllBytes($full)
if (($bytes.Length % 16) -ne 0) { throw "not a uint4 grid dump: $($bytes.Length) bytes" }
$cells = $bytes.Length / 16
if (($FineX * $FineY * $FineZ) -gt $cells) { throw "fine grid larger than the dump" }

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class PhotonSlice {
  public static double[] Run(byte[] b, int w, int h, int d, int y0, int y1, string outPath, int window, int highPass) {
    double[] img = new double[w * d];
    double total = 0;
    for (int y = y0; y < y1 && y < h; ++y) {
      for (int z = 0; z < d; ++z) {
        for (int x = 0; x < w; ++x) {
          int cell = (x * h + y) * d + z; // matches the shader: x*Y*Z + y*Z + z
          int o = cell * 16;
          double v = (double)b[o] + b[o + 1] + b[o + 2] + b[o + 3] +
                     (double)b[o + 4] + b[o + 5] + b[o + 6] + b[o + 7] +
                     (double)b[o + 8] + b[o + 9] + b[o + 10] + b[o + 11];
          img[z * w + x] += v;
          total += v;
        }
      }
    }
    if (highPass > 0) {
      // Remove the smooth illumination background so the caustic ridge is
      // measured on its own (a caustic is the deviation from uniform light).
      double[] hp = new double[img.Length];
      int rad = highPass;
      for (int z = 0; z < d; ++z) for (int x = 0; x < w; ++x) {
        double s = 0; int n = 0;
        for (int dz = -rad; dz <= rad; ++dz) for (int dx = -rad; dx <= rad; ++dx) {
          int xx = x + dx, zz = z + dz;
          if (xx < 0 || zz < 0 || xx >= w || zz >= d) continue;
          s += img[zz * w + xx]; ++n;
        }
        hp[z * w + x] = Math.Max(img[z * w + x] - s / n, 0);
      }
      img = hp;
    }
    // Shape moments over cells above 2% of the peak.
    double peak = 0;
    for (int i = 0; i < img.Length; ++i) if (img[i] > peak) peak = img[i];
    double sum = 0, mx = 0, mz = 0;
    // First pass: centroid of the whole above-threshold region, so the
    // window follows the caustic instead of the grid centre.
    for (int z = 0; z < d; ++z) for (int x = 0; x < w; ++x) {
      double v = img[z * w + x];
      if (v < 0.02 * peak) continue;
      sum += v; mx += v * x; mz += v * z;
    }
    if (sum > 1e-9) { mx /= sum; mz /= sum; }
    int cx = (int)Math.Round(mx), cz = (int)Math.Round(mz);
    sum = 0; mx = 0; mz = 0;
    for (int z = 0; z < d; ++z) for (int x = 0; x < w; ++x) {
      if (window > 0 && (Math.Abs(x - cx) > window || Math.Abs(z - cz) > window)) continue;
      double v = img[z * w + x];
      if (v < 0.02 * peak) continue;
      sum += v; mx += v * x; mz += v * z;
    }
    mx /= sum; mz /= sum;
    double cxx = 0, czz = 0, cxz = 0;
    int nWin = 0;
    for (int z = 0; z < d; ++z) for (int x = 0; x < w; ++x) {
      if (window > 0 && (Math.Abs(x - cx) > window || Math.Abs(z - cz) > window)) continue;
      double v = img[z * w + x];
      if (v < 0.02 * peak) continue;
      ++nWin;
      double dx = x - mx, dz = z - mz;
      cxx += v * dx * dx; czz += v * dz * dz; cxz += v * dx * dz;
    }
    cxx /= sum; czz /= sum; cxz /= sum;
    double tr = cxx + czz, det = cxx * czz - cxz * cxz;
    double disc = Math.Sqrt(Math.Max(tr * tr / 4 - det, 0));
    double l1 = tr / 2 + disc, l2 = Math.Max(tr / 2 - disc, 1e-9);
    // Write a PNG (2x nearest upscale).
    Bitmap bmp = new Bitmap(w * 2, d * 2, PixelFormat.Format32bppArgb);
    BitmapData bd = bmp.LockBits(new Rectangle(0, 0, bmp.Width, bmp.Height), ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
    byte[] px = new byte[bd.Stride * bmp.Height];
    for (int z = 0; z < d; ++z) for (int x = 0; x < w; ++x) {
      double v = Math.Sqrt(img[z * w + x] / Math.Max(peak, 1e-9));
      byte g = (byte)Math.Min(255.0, v * 255.0);
      for (int sy = 0; sy < 2; ++sy) for (int sx = 0; sx < 2; ++sx) {
        int i = (z * 2 + sy) * bd.Stride + (x * 2 + sx) * 4;
        px[i] = g; px[i + 1] = g; px[i + 2] = g; px[i + 3] = 255;
      }
    }
    Marshal.Copy(px, 0, bd.Scan0, px.Length);
    bmp.UnlockBits(bd);
    bmp.Save(outPath, ImageFormat.Png);
    bmp.Dispose();
    // centroid in cell units, sqrt eigenvalues, elongation
    double contrast = peak * nWin / Math.Max(sum, 1e-9); // peak / mean over the masked region
    return new double[] { mx, mz, Math.Sqrt(l1), Math.Sqrt(l2), Math.Sqrt(l1 / l2), total, sum, contrast };
  }
}
"@

$r = [PhotonSlice]::Run($bytes, $FineX, $FineY, $FineZ, $YFrom, $YTo, $Out, $Window, $HighPass)
"slice y=[$YFrom,$YTo) written to $Out"
"centroid cell = ({0:N1}, {1:N1})  major/minor = {2:N2} / {3:N2}  elongation = {4:N2}" -f $r[0], $r[1], $r[2], $r[3], $r[4]
"deposited power = {0:N0}  (in above-threshold region {1:N0})" -f $r[5], $r[6]
"peak/mean contrast = {0:N2}" -f $r[7]
