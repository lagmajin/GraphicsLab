param(
  [string]$AssetDir = "scenes\assets",
  [string]$SceneOut = "scenes\water_showcase.json"
)

# Generates the water test scene: a glass tumbler of water on a dark pier in
# front of a procedural ocean under a low sunset sky. The cup and water volume
# are authored as glTF meshes so the generic path tracer (31) renders them with
# its dielectric refraction path. Re-run to regenerate assets and JSON:
#   .\tools\make_water_scene.ps1

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not [IO.Path]::IsPathRooted($AssetDir)) { $AssetDir = Join-Path $root $AssetDir }
if (-not [IO.Path]::IsPathRooted($SceneOut)) { $SceneOut = Join-Path $root $SceneOut }
New-Item -ItemType Directory -Force -Path $AssetDir | Out-Null

function Write-MeshBin([string]$name, $positions, $normals, $uvs, $indices) {
  $posBytes = New-Object byte[] ($positions.Count * 4)
  [Buffer]::BlockCopy([single[]]$positions.ToArray(), 0, $posBytes, 0, $posBytes.Length)
  $nrmBytes = New-Object byte[] ($normals.Count * 4)
  [Buffer]::BlockCopy([single[]]$normals.ToArray(), 0, $nrmBytes, 0, $nrmBytes.Length)
  $uvBytes = New-Object byte[] ($uvs.Count * 4)
  [Buffer]::BlockCopy([single[]]$uvs.ToArray(), 0, $uvBytes, 0, $uvBytes.Length)
  $idxBytes = New-Object byte[] ($indices.Count * 4)
  [Buffer]::BlockCopy([uint32[]]$indices.ToArray(), 0, $idxBytes, 0, $idxBytes.Length)
  $all = New-Object byte[] ($posBytes.Length + $nrmBytes.Length + $uvBytes.Length + $idxBytes.Length)
  [Buffer]::BlockCopy($posBytes, 0, $all, 0, $posBytes.Length)
  [Buffer]::BlockCopy($nrmBytes, 0, $all, $posBytes.Length, $nrmBytes.Length)
  [Buffer]::BlockCopy($uvBytes, 0, $all, $posBytes.Length + $nrmBytes.Length, $uvBytes.Length)
  [Buffer]::BlockCopy($idxBytes, 0, $all, $posBytes.Length + $nrmBytes.Length + $uvBytes.Length, $idxBytes.Length)
  [IO.File]::WriteAllBytes((Join-Path $AssetDir "$name.bin"), $all)
  return @{
    PosBytes = $posBytes.Length
    NrmBytes = $nrmBytes.Length
    UvBytes = $uvBytes.Length
    IdxBytes = $idxBytes.Length
    Total = $all.Length
    VertCount = [int]($positions.Count / 3)
    IdxCount = $indices.Count
  }
}

function Write-MeshGltf([string]$meshName, [string]$outName, $sizes, [double[]]$translation = @(0, 0, 0), [double]$scale = 1.0) {
  $node = @{ name = $outName; mesh = 0; translation = $translation }
  if ($scale -ne 1.0) { $node.scale = @($scale, $scale, $scale) }
  $gltf = @{
    asset = @{ version = "2.0"; generator = "ShaderLab tools/make_water_scene.ps1" }
    scene = 0
    scenes = @(@{ nodes = @(0) })
    nodes = @($node)
    meshes = @(@{ name = $meshName; primitives = @(@{ attributes = @{ POSITION = 0; NORMAL = 1; TEXCOORD_0 = 2 }; indices = 3; mode = 4 }) })
    buffers = @(@{ uri = "$meshName.bin"; byteLength = $sizes.Total })
    bufferViews = @(
      @{ buffer = 0; byteOffset = 0; byteLength = $sizes.PosBytes; target = 34962 },
      @{ buffer = 0; byteOffset = $sizes.PosBytes; byteLength = $sizes.NrmBytes; target = 34962 },
      @{ buffer = 0; byteOffset = $sizes.PosBytes + $sizes.NrmBytes; byteLength = $sizes.UvBytes; target = 34962 },
      @{ buffer = 0; byteOffset = $sizes.PosBytes + $sizes.NrmBytes + $sizes.UvBytes; byteLength = $sizes.IdxBytes; target = 34963 }
    )
    accessors = @(
      @{ bufferView = 0; componentType = 5126; count = $sizes.VertCount; type = "VEC3" },
      @{ bufferView = 1; componentType = 5126; count = $sizes.VertCount; type = "VEC3" },
      @{ bufferView = 2; componentType = 5126; count = $sizes.VertCount; type = "VEC2" },
      @{ bufferView = 3; componentType = 5125; count = $sizes.IdxCount; type = "SCALAR" }
    )
  }
  $gltf | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $AssetDir "$outName.gltf") -Encoding UTF8
}

function New-Builder {
  return @{
    Pos = New-Object System.Collections.Generic.List[float]
    Nrm = New-Object System.Collections.Generic.List[float]
    Uv = New-Object System.Collections.Generic.List[float]
    Idx = New-Object System.Collections.Generic.List[uint32]
  }
}

function Add-Vertex($b, [double]$x, [double]$y, [double]$z, [double]$nx, [double]$ny, [double]$nz, [double]$u = 0.0, [double]$v = 0.0) {
  $i = [uint32]($b.Pos.Count / 3)
  $b.Pos.Add([single]$x); $b.Pos.Add([single]$y); $b.Pos.Add([single]$z)
  $b.Nrm.Add([single]$nx); $b.Nrm.Add([single]$ny); $b.Nrm.Add([single]$nz)
  $b.Uv.Add([single]$u); $b.Uv.Add([single]$v)
  return $i
}

function Add-Tri($b, [uint32]$a, [uint32]$bIdx, [uint32]$c) {
  $b.Idx.Add($a); $b.Idx.Add($bIdx); $b.Idx.Add($c)
}

# Truncated-cone wall between two rings. Normals follow the profile slope.
function Add-Wall($b, [int]$segs, [double]$y0, [double]$y1, [double]$r0, [double]$r1, [bool]$inward) {
  $dr = ($r1 - $r0) / ($y1 - $y0)
  $len = [Math]::Sqrt(1.0 + $dr * $dr)
  $bottom = @(); $top = @()
  for ($s = 0; $s -le $segs; $s++) {
    $a = 2.0 * [Math]::PI * $s / $segs
    $cx = [Math]::Cos($a); $sz = [Math]::Sin($a)
    if ($inward) { $nx = -$cx / $len; $ny = $dr / $len; $nz = -$sz / $len }
    else { $nx = $cx / $len; $ny = -$dr / $len; $nz = $sz / $len }
    $bottom += Add-Vertex $b ($r0 * $cx) $y0 ($r0 * $sz) $nx $ny $nz
    $top += Add-Vertex $b ($r1 * $cx) $y1 ($r1 * $sz) $nx $ny $nz
  }
  for ($s = 0; $s -lt $segs; $s++) {
    $b0 = [uint32]$bottom[$s]; $t0 = [uint32]$top[$s]
    $b1 = [uint32]$bottom[$s + 1]; $t1 = [uint32]$top[$s + 1]
    Add-Tri $b $b0 $t0 $b1
    Add-Tri $b $b1 $t0 $t1
  }
}

# Flat disc facing +Y (ny=1) or -Y (ny=-1).
function Add-Disc($b, [int]$segs, [double]$y, [double]$radius, [double]$ny) {
  $c = Add-Vertex $b 0.0 $y 0.0 0.0 $ny 0.0
  $ring = @()
  for ($s = 0; $s -le $segs; $s++) {
    $a = 2.0 * [Math]::PI * $s / $segs
    $ring += Add-Vertex $b ($radius * [Math]::Cos($a)) $y ($radius * [Math]::Sin($a)) 0.0 $ny 0.0
  }
  for ($s = 0; $s -lt $segs; $s++) {
    Add-Tri $b $c ([uint32]$ring[$s + 1]) ([uint32]$ring[$s])
  }
}

# Meniscus: lathe a profile ring from (r0, y0) to (r1, y1) facing up/inward.
# `profile` is a list of @(radius, height) pairs from the flat surface to the wall.
function Add-Meniscus($b, [int]$segs, $profile) {
  $rings = @()
  for ($k = 0; $k -lt $profile.Count; $k++) {
    $r = $profile[$k][0]; $y = $profile[$k][1]
    $dr = if ($k -lt $profile.Count - 1) { $profile[$k + 1][0] - $r } else { $r - $profile[$k - 1][0] }
    $dy = if ($k -lt $profile.Count - 1) { $profile[$k + 1][1] - $y } else { $y - $profile[$k - 1][1] }
    $len = [Math]::Sqrt($dr * $dr + $dy * $dy)
    $nr = -$dy / $len; $ny = $dr / $len
    $ring = @()
    for ($s = 0; $s -le $segs; $s++) {
      $a = 2.0 * [Math]::PI * $s / $segs
      $cx = [Math]::Cos($a); $sz = [Math]::Sin($a)
      $ring += Add-Vertex $b ($r * $cx) $y ($r * $sz) ($nr * $cx) $ny ($nr * $sz)
    }
    $rings += ,$ring
  }
  for ($k = 0; $k -lt $rings.Count - 1; $k++) {
    for ($s = 0; $s -lt $segs; $s++) {
      $a0 = [uint32]$rings[$k][$s]; $a1 = [uint32]$rings[$k][$s + 1]
      $b0 = [uint32]$rings[$k + 1][$s]; $b1 = [uint32]$rings[$k + 1][$s + 1]
      Add-Tri $b $a0 $b0 $a1
      Add-Tri $b $a1 $b0 $b1
    }
  }
}

# UV sphere with smooth normals (used for air bubbles in the water).
function Add-Sphere($b, [int]$segs, [int]$rings, [double]$r) {
  $grid = @()
  for ($i = 0; $i -le $rings; $i++) {
    $theta = [Math]::PI * $i / $rings
    $y = [Math]::Cos($theta); $rr = [Math]::Sin($theta)
    $row = @()
    for ($s = 0; $s -le $segs; $s++) {
      $phi = 2.0 * [Math]::PI * $s / $segs
      $x = $rr * [Math]::Cos($phi); $z = $rr * [Math]::Sin($phi)
      $row += Add-Vertex $b ($r * $x) ($r * $y) ($r * $z) $x $y $z
    }
    $grid += ,$row
  }
  for ($i = 0; $i -lt $rings; $i++) {
    for ($s = 0; $s -lt $segs; $s++) {
      $a0 = [uint32]$grid[$i][$s]; $a1 = [uint32]$grid[$i][$s + 1]
      $b0 = [uint32]$grid[$i + 1][$s]; $b1 = [uint32]$grid[$i + 1][$s + 1]
      Add-Tri $b $a0 $b0 $a1
      Add-Tri $b $a1 $b0 $b1
    }
  }
}

# Axis-aligned box with per-face UVs in meters, so a tiling texture keeps a
# uniform density on every face regardless of its size.
function Add-BoxMesh($b, [double[]]$center, [double[]]$half) {
  $faces = @(
    @(@(0, 0, 1), @(1, 0, 0), @(0, 1, 0)),
    @(@(0, 0, -1), @(-1, 0, 0), @(0, 1, 0)),
    @(@(1, 0, 0), @(0, 0, -1), @(0, 1, 0)),
    @(@(-1, 0, 0), @(0, 0, 1), @(0, 1, 0)),
    @(@(0, 1, 0), @(1, 0, 0), @(0, 0, -1)),
    @(@(0, -1, 0), @(1, 0, 0), @(0, 0, 1))
  )
  foreach ($f in $faces) {
    $n = $f[0]; $ua = $f[1]; $va = $f[2]
    $hn = [Math]::Abs($n[0]) * $half[0] + [Math]::Abs($n[1]) * $half[1] + [Math]::Abs($n[2]) * $half[2]
    $hu = [Math]::Abs($ua[0]) * $half[0] + [Math]::Abs($ua[1]) * $half[1] + [Math]::Abs($ua[2]) * $half[2]
    $hv = [Math]::Abs($va[0]) * $half[0] + [Math]::Abs($va[1]) * $half[1] + [Math]::Abs($va[2]) * $half[2]
    $quad = @()
    foreach ($s in @(@(-1, -1), @(1, -1), @(1, 1), @(-1, 1))) {
      $x = $center[0] + $n[0] * $hn + $ua[0] * ($s[0] * $hu) + $va[0] * ($s[1] * $hv)
      $y = $center[1] + $n[1] * $hn + $ua[1] * ($s[0] * $hu) + $va[1] * ($s[1] * $hv)
      $z = $center[2] + $n[2] * $hn + $ua[2] * ($s[0] * $hu) + $va[2] * ($s[1] * $hv)
      $u = ($s[0] * 0.5 + 0.5) * (2.0 * $hu)
      $v = ($s[1] * 0.5 + 0.5) * (2.0 * $hv)
      $quad += Add-Vertex $b $x $y $z $n[0] $n[1] $n[2] $u $v
    }
    Add-Tri $b $quad[0] $quad[1] $quad[2]
    Add-Tri $b $quad[0] $quad[2] $quad[3]
  }
}

# General axisymmetric profile surface: `$radiusAt` and `$heightAt` are script
# blocks of (x, theta); normals come from finite differences of the surface.
function Add-ProfileSurface($b, [int]$segs, [int]$rings, $radiusAt, $heightAt, [int]$orient = 0) {
  $grid = @()
  $eps = 1.0e-3
  for ($k = 0; $k -le $rings; $k++) {
    $x = $k / [double]$rings
    $row = @()
    for ($s = 0; $s -le $segs; $s++) {
      $th = 2.0 * [Math]::PI * $s / $segs
      $x2 = [Math]::Min($x + $eps, 1.0)
      $th2 = $th + $eps
      $r = & $radiusAt $x
      $y = & $heightAt $x $th
      $r2 = & $radiusAt $x2
      $y2 = & $heightAt $x2 $th
      $y3 = & $heightAt $x $th2
      $px = $r * [Math]::Cos($th); $pz = $r * [Math]::Sin($th)
      $ax = $r2 * [Math]::Cos($th) - $px; $ay = $y2 - $y; $az = $r2 * [Math]::Sin($th) - $pz
      $bx = $r * ([Math]::Cos($th2) - [Math]::Cos($th)); $by = $y3 - $y; $bz = $r * ([Math]::Sin($th2) - [Math]::Sin($th))
      $nx = $ay * $bz - $az * $by; $ny = $az * $bx - $ax * $bz; $nz = $ax * $by - $ay * $bx
      $nl = [Math]::Sqrt($nx * $nx + $ny * $ny + $nz * $nz)
      if ($nl -lt 1e-12) { $nx = 0; $ny = 1; $nz = 0; $nl = 1 }
      $nr = $nx * [Math]::Cos($th) + $nz * [Math]::Sin($th)
      $flip = if ($orient -eq 1) { $nr -gt 0 } elseif ($orient -eq 2) { $nr -lt 0 } else { $ny -lt 0 }
      if ($flip) { $nx = -$nx; $ny = -$ny; $nz = -$nz }
      $row += Add-Vertex $b $px $y $pz ($nx / $nl) ($ny / $nl) ($nz / $nl)
    }
    $grid += ,$row
  }
  for ($k = 0; $k -lt $rings; $k++) {
    for ($s = 0; $s -lt $segs; $s++) {
      $a0 = [uint32]$grid[$k][$s]; $a1 = [uint32]$grid[$k][$s + 1]
      $b0 = [uint32]$grid[$k + 1][$s]; $b1 = [uint32]$grid[$k + 1][$s + 1]
      Add-Tri $b $a0 $b0 $a1
      Add-Tri $b $a1 $b0 $b1
    }
  }
}

# Domed disc (punt) around the Y axis. ny = -1 faces down (outer bottom),
# ny = +1 faces up. The centre is lifted by `sag`, which turns the base into
# a lens and focuses transmitted light into a ring.
function Add-Dome($b, [int]$segs, [int]$rings, [double]$radius, [double]$yEdge, [double]$sag, [double]$ny) {
  $rows = @()
  for ($k = 0; $k -le $rings; $k++) {
    $rr = $radius * $k / $rings
    $y = $yEdge + $sag * (1.0 - ($rr / $radius) * ($rr / $radius))
    $dydr = -2.0 * $sag * $rr / ($radius * $radius)
    $nl = [Math]::Sqrt($dydr * $dydr + 1.0)
    $row = @()
    for ($s = 0; $s -le $segs; $s++) {
      $a = 2.0 * [Math]::PI * $s / $segs
      $cx = [Math]::Cos($a); $sz = [Math]::Sin($a)
      $row += Add-Vertex $b ($rr * $cx) $y ($rr * $sz) (($dydr / $nl) * $cx) ($ny / $nl) (($dydr / $nl) * $sz)
    }
    $rows += ,$row
  }
  for ($k = 0; $k -lt $rings; $k++) {
    for ($s = 0; $s -lt $segs; $s++) {
      $a0 = [uint32]$rows[$k][$s]; $a1 = [uint32]$rows[$k][$s + 1]
      $b0 = [uint32]$rows[$k + 1][$s]; $b1 = [uint32]$rows[$k + 1][$s + 1]
      Add-Tri $b $a0 $b0 $a1
      Add-Tri $b $a1 $b0 $b1
    }
  }
}

# Flat annulus between inner and outer radius, facing +Y.
function Add-Annulus($b, [int]$segs, [double]$y, [double]$inner, [double]$outer) {
  $inRing = @(); $outRing = @()
  for ($s = 0; $s -le $segs; $s++) {
    $a = 2.0 * [Math]::PI * $s / $segs
    $cx = [Math]::Cos($a); $sz = [Math]::Sin($a)
    $inRing += Add-Vertex $b ($inner * $cx) $y ($inner * $sz) 0.0 1.0 0.0
    $outRing += Add-Vertex $b ($outer * $cx) $y ($outer * $sz) 0.0 1.0 0.0
  }
  for ($s = 0; $s -lt $segs; $s++) {
    $i0 = [uint32]$inRing[$s]; $i1 = [uint32]$inRing[$s + 1]
    $o0 = [uint32]$outRing[$s]; $o1 = [uint32]$outRing[$s + 1]
    Add-Tri $b $i0 $o0 $i1
    Add-Tri $b $i1 $o0 $o1
  }
}

# Glass tumbler dimensions (meters, local y from base bottom).
$segs = 192
$rOutBot = 0.0375; $rOutTop = 0.0420
$rInBot = 0.0360; $rInTop = 0.0405
$height = 0.118; $baseThick = 0.013

$glass = New-Builder
Add-Wall $glass $segs 0.0 $height $rOutBot $rOutTop $false
Add-Dome $glass $segs 12 $rOutBot 0.0 0.0035 -1.0
Add-Annulus $glass $segs $height $rInTop $rOutTop
# Fillet between the inner bottom and the sidewall: a quarter ellipse made of
# short truncated-cone segments, then the regular tapered wall above it.
$rInLow = $rInBot - 0.0030
$filletH = 0.012
$filletSegs = 6
for ($fs = 0; $fs -lt $filletSegs; $fs++) {
  $p0 = 0.5 * [Math]::PI * $fs / $filletSegs
  $p1 = 0.5 * [Math]::PI * ($fs + 1) / $filletSegs
  $rr0 = $rInBot - ($rInBot - $rInLow) * [Math]::Cos($p0)
  $rr1 = $rInBot - ($rInBot - $rInLow) * [Math]::Cos($p1)
  $yy0 = $baseThick + $filletH * [Math]::Sin($p0)
  $yy1 = $baseThick + $filletH * [Math]::Sin($p1)
  Add-Wall $glass $segs $yy0 $yy1 $rr0 $rr1 $true
}
Add-Wall $glass $segs ($baseThick + $filletH) $height $rInBot $rInTop $true
$glassSizes = Write-MeshBin "glass_cup" $glass.Pos $glass.Nrm $glass.Uv $glass.Idx

# Inner bottom: a ring-shaped thickness profile (thickest at mid radius) so
# the base behaves like a lens instead of a flat plate. The outer bottom is the
# punt dome, the inner surface follows it plus a thickness term.
# Off-centre ring lens with a wedge tilt and a chamfered rim: the thickness
# peaks on a ring that is pushed toward one side and beveled at the wall.
$innerRings = 16
$ringSag = 0.0055
$wedgeAmp = 0.0035
$radiusAt = { param($x) $rInLow * $x }
$heightAt = {
  param($x, $th)
  $ring = $ringSag * [Math]::Sin([Math]::PI * [Math]::Min(1.0, $x * 1.18))
  $wedge = $wedgeAmp * $x * (1.0 - $x * $x) * [Math]::Cos($th)
  return 0.0035 * (1.0 - $x * $x) + $baseThick + $ring + $wedge
}
$innerMaxY = 0.0
for ($k = 0; $k -le $innerRings; $k++) {
  $x = $k / [double]$innerRings
  for ($s = 0; $s -lt 16; $s++) {
    $yy = & $heightAt $x (2.0 * [Math]::PI * $s / 16.0)
    if ($yy -gt $innerMaxY) { $innerMaxY = $yy }
  }
}
Add-ProfileSurface $glass $segs $innerRings $radiusAt $heightAt

# Water volume inside the glass: closed cylinder with a small air gap from the
# glass walls so rays cross glass -> air -> water in a well-defined order.
$gap = 0.0018
$waterBottom = $innerMaxY + 0.0016
$waterTop = $baseThick + 0.70 * ($height - $baseThick)
$rInAt = { param([double]$y) return $rInBot + ($rInTop - $rInBot) * ($y - $baseThick) / ($height - $baseThick) }
$rWaterBot = (& $rInAt $waterBottom) - $gap
$rWaterTop = (& $rInAt $waterTop) - $gap

# Meniscus where the water surface climbs the glass wall (a few mm).
$meniscusH = 0.0026
$rMeniscus = $rWaterTop - 0.010
$rWallTop = (& $rInAt ($waterTop + $meniscusH)) - $gap
$profile = @()
$steps = 10
for ($k = 0; $k -le $steps; $k++) {
  $u = $k / [double]$steps
  $r = $rMeniscus + ($rWallTop - $rMeniscus) * $u
  $y = $waterTop + $meniscusH * $u * $u
  $profile += ,@($r, $y)
}

$water = New-Builder
Add-Wall $water $segs $waterBottom $waterTop $rWaterBot $rWaterTop $false
Add-Wall $water $segs $waterTop ($waterTop + $meniscusH) $rWaterTop $rWallTop $false
Add-Disc $water $segs $waterBottom $rWaterBot -1.0
Add-Disc $water $segs $waterTop $rMeniscus 1.0
Add-Meniscus $water $segs $profile
$waterSizes = Write-MeshBin "water_in_glass" $water.Pos $water.Nrm $water.Uv $water.Idx

# World placement: glass sits near the back edge of the pier.
$tableTop = 0.55
$glassPos = @(-0.02, $tableTop, -0.02)
Write-MeshGltf "glass_cup" "glass_cup" $glassSizes $glassPos
Write-MeshGltf "water_in_glass" "water_in_glass" $waterSizes $glassPos

# Pedestal: a plinth and a wider ledge as textured box meshes (UVs in meters).
$plinth = New-Builder
Add-BoxMesh $plinth @(-0.02, 0.50, -0.02) @(0.15, 0.05, 0.15)
$plinthSizes = Write-MeshBin "plinth" $plinth.Pos $plinth.Nrm $plinth.Uv $plinth.Idx
Write-MeshGltf "plinth" "plinth" $plinthSizes @(0, 0, 0)
$ledge = New-Builder
Add-BoxMesh $ledge @(-0.05, 0.435, -0.05) @(0.26, 0.015, 0.24)
$ledgeSizes = Write-MeshBin "ledge" $ledge.Pos $ledge.Nrm $ledge.Uv $ledge.Idx
Write-MeshGltf "ledge" "ledge" $ledgeSizes @(0, 0, 0)

# Air bubbles suspended in the water: one small icosphere-style sphere mesh,
# reused by several glTF nodes with different translation/scale.
$bubble = New-Builder
Add-Sphere $bubble 14 10 0.0016
$bubbleSizes = Write-MeshBin "bubble" $bubble.Pos $bubble.Nrm $bubble.Uv $bubble.Idx
$bubbleSpots = @(
  @(-0.012, 0.010, 0.95), @(0.006, 0.022, 0.80), @(0.016, -0.004, 0.65),
  @(-0.004, 0.030, 0.55), @(-0.018, -0.010, 0.45), @(0.010, 0.012, 0.35),
  @(0.000, -0.018, 0.70), @(0.020, 0.024, 0.50)
)
$bubbleNames = @()
$bi = 0
foreach ($spot in $bubbleSpots) {
  $bx = $glassPos[0] + $spot[0]
  $by = $waterBottom + 0.002 + ($waterTop - $waterBottom - 0.004) * $spot[2]
  $bz = $glassPos[2] + $spot[1]
  $s = 0.7 + 0.12 * ($bi % 4)
  Write-MeshGltf "bubble" ("bubble_{0}" -f $bi) $bubbleSizes @($bx, $by, $bz) $s
  $bubbleNames += ("bubble_{0}" -f $bi)
  $bi++
}

$sunDir = @(0.30, 0.12, 1.0)
$scene = [ordered]@{
  version = 1
  units = "meter"
  textureAtlas = @("textures/wood095_color.jpg", "textures/wood095_normal.jpg", "textures/wood095_rough.jpg")
  displacedSwells = $true
  whitecaps = $false
  photonMap = [ordered]@{ halfExtent = @(0.21, 0.15, 0.21); emissionWidth = 0.42; gain = 0.01; maxSunFraction = 16.0 }
  up = @(0, 1, 0)
  camera = [ordered]@{
    position = @(0.0, 0.62, -0.42)
    target = @(0.0, 0.575, 1.20)
    up = @(0, 1, 0)
    focalLengthMm = 35.0
    sensorHeightMm = 24.0
    fNumber = 16.0
    focusDistance = 0.44
    exposureEV100 = 2.4
    exposureComp = 0.0
    shutterAngle = 180.0
  }
  environment = [ordered]@{
    type = "atmosphere"
    rayleighScattering = @(5.8e-6, 13.5e-6, 33.1e-6)
    mieScattering = 4.2e-6
    mieExtinction = 4.6e-6
    mieAnisotropy = 0.76
    sunDirection = $sunDir
    sunIntensity = 55.0
    steps = 32
  }
  materials = [ordered]@{
    sea = [ordered]@{ albedo = @(0.02, 0.05, 0.06); metal = 0.0; rough = 0.09; emission = @(0, 0, 0); emissionStrength = 0.0; transmission = 1.0; ior = 1.333; absorption = @(0.42, 0.075, 0.035); scatter = @(0.06, 0.022, 0.010) }
    water_cup = [ordered]@{ albedo = @(0.02, 0.06, 0.07); metal = 0.0; rough = 0.008; emission = @(0, 0, 0); emissionStrength = 0.0; transmission = 1.0; ior = 1.333; absorption = @(0.35, 0.06, 0.025); scatter = @(0.005, 0.005, 0.005) }
    bubble = [ordered]@{ albedo = @(0.05, 0.06, 0.06); metal = 0.0; rough = 0.0; emission = @(0, 0, 0); emissionStrength = 0.0; transmission = 1.0; ior = 1.2; absorption = @(0.0, 0.0, 0.0) }
    glass = [ordered]@{ albedo = @(0.04, 0.06, 0.05); metal = 0.0; rough = 0.004; emission = @(0, 0, 0); emissionStrength = 0.0; transmission = 1.0; ior = 1.52; absorption = @(0.06, 0.025, 0.035) }
    wood = [ordered]@{ albedo = @(1.0, 1.0, 1.0); metal = 0.0; rough = 0.42; emission = @(0, 0, 0); emissionStrength = 0.0; textureScale = 1.2; textureMaps = "color,normal,rough" }
    sand = [ordered]@{ albedo = @(0.52, 0.45, 0.32); metal = 0.0; rough = 0.90; emission = @(0, 0, 0); emissionStrength = 0.0; pattern = "sand" }
  }
  objects = @(
    [ordered]@{ name = "ocean"; type = "ocean"; waveScale = 0.24; choppiness = 0.46; waveWarp = 0.48; rimLight = $false; center = @(0, 0, 0); material = "sea" }
    [ordered]@{ name = "seafloor"; type = "plane"; center = @(0, -4.0, 0); normal = @(0, 1, 0); size = @(400.0, 400.0); material = "sand" }
    [ordered]@{ name = "plinth"; type = "mesh"; asset = "assets/plinth.gltf"; material = "wood" }
    [ordered]@{ name = "ledge"; type = "mesh"; asset = "assets/ledge.gltf"; material = "wood" }
    [ordered]@{ name = "glass_cup"; type = "mesh"; asset = "assets/glass_cup.gltf"; material = "glass" }
    [ordered]@{ name = "water_in_glass"; type = "mesh"; asset = "assets/water_in_glass.gltf"; material = "water_cup" }
  ) + @(foreach ($bn in $bubbleNames) { [ordered]@{ name = $bn; type = "mesh"; asset = "assets/$bn.gltf"; material = "bubble" } })
  lights = @(
    [ordered]@{ type = "sun"; direction = $sunDir; color = @(1.0, 0.93, 0.82); intensity = 55.0; angularRadius = 0.010 }
    [ordered]@{ type = "ambient"; color = @(0.03, 0.045, 0.09); intensity = 1.0 }
  )
  volume = [ordered]@{
    type = "height_fog"
    density = 0.009
    extinctionScale = 1.25
    heightScale = 4.0
    anisotropy = 0.60
    color = @(1.0, 1.0, 1.0)
  }
  animation = [ordered]@{ fps = 24; duration = 0.0; time = 0.0 }
}
$scene | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $SceneOut -Encoding UTF8

Write-Host "wrote $SceneOut (glass $($glass.Idx.Count / 3) tris, water $($water.Idx.Count / 3) tris)"
