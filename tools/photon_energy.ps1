param(
  [Parameter(Mandatory = $true)][string]$Path,
  [int]$FineCells = 3538944,
  [double]$PhotonScale = 600.0,
  [double]$SunIntensity = 55.0,
  [double]$OriginSize = 1.2,
  [int]$Width = 0,
  [int]$Height = 0,
  [int]$PhotonsPerPixel = 32
)

# Energy-conservation check for the caustic photon grid dumped by
#   --dumpphotons=captures\photons.bin
# Sums the fixed-point uint4 deposits of the fine and coarse grids and
# compares them with the analytic sun irradiance x photon origin area.

$ErrorActionPreference = "Stop"
$full = (Resolve-Path -LiteralPath $Path).Path
$bytes = [IO.File]::ReadAllBytes($full)
if (($bytes.Length % 16) -ne 0) { throw "not a uint4 grid dump: $($bytes.Length) bytes" }
$cells = $bytes.Length / 16
if ($FineCells -le 0 -or $FineCells -ge $cells) { throw "FineCells $FineCells out of range for $cells cells" }

Add-Type -TypeDefinition @"
public static class PhotonSum {
  public static double[] Section(byte[] b, int firstCell, int count, out long nonzero) {
    double[] s = new double[3];
    nonzero = 0;
    for (int c = firstCell; c < firstCell + count; ++c) {
      int o = c * 16;
      uint x = (uint)(b[o] | (b[o+1] << 8) | (b[o+2] << 16) | (b[o+3] << 24));
      uint y = (uint)(b[o+4] | (b[o+5] << 8) | (b[o+6] << 16) | (b[o+7] << 24));
      uint z = (uint)(b[o+8] | (b[o+9] << 8) | (b[o+10] << 16) | (b[o+11] << 24));
      if (x != 0 || y != 0 || z != 0) ++nonzero;
      s[0] += x; s[1] += y; s[2] += z;
    }
    return s;
  }
}
"@

$nFine = 0; $nCoarse = 0
$fine = [PhotonSum]::Section($bytes, 0, $FineCells, [ref]$nFine)
$coarse = [PhotonSum]::Section($bytes, $FineCells, $cells - $FineCells, [ref]$nCoarse)
$fineTotal = ($fine[0] + $fine[1] + $fine[2]) / $PhotonScale
$coarseTotal = ($coarse[0] + $coarse[1] + $coarse[2]) / $PhotonScale
$analytic = $SunIntensity * $OriginSize * $OriginSize

"grid cells: $cells (fine $FineCells, coarse $($cells - $FineCells))"
"fine   deposited power (x albedo) = {0:N3}  nonzero cells = {1}" -f $fineTotal, $nFine
"coarse deposited power (x albedo) = {0:N3}  nonzero cells = {1}" -f $coarseTotal, $nCoarse
"total  = {0:N3}" -f ($fineTotal + $coarseTotal)
"analytic E_sun x A_origin      = {0:N3}  (sun {1} x origin {2}^2)" -f $analytic, $SunIntensity, $OriginSize
if ($Width -gt 0 -and $Height -gt 0) {
  # Each photon carries E_sun * A_origin / N in physical units, where N is the
  # per-frame photon count (photons per pixel x actual render extent).
  $n = [double]$PhotonsPerPixel * $Width * $Height
  $physical = ($fineTotal + $coarseTotal) * $analytic / $n
  "photons per frame N            = {0:N0}" -f $n
  "deposited physical power      = {0:N3}" -f $physical
  "captured fraction             = {0:P1}  (Fresnel + grid coverage + albedo + water absorption)" -f ($physical / $analytic)
}
