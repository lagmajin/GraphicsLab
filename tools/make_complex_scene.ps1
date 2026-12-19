param(
  [string]$AssetDir = "scenes\assets",
  [string]$SceneOut = "scenes\complex_showcase.json"
)

# Generates the procedural glTF meshes and the complex showcase scene used as a
# renderer stress test (thousands of triangles, multiple materials, DOF, fog).
# Re-run to regenerate assets: .\tools\make_complex_scene.ps1

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not [IO.Path]::IsPathRooted($AssetDir)) { $AssetDir = Join-Path $root $AssetDir }
if (-not [IO.Path]::IsPathRooted($SceneOut)) { $SceneOut = Join-Path $root $SceneOut }
New-Item -ItemType Directory -Force -Path $AssetDir | Out-Null

function Write-MeshBin([string]$name, $positions, $normals, $indices) {
  $posBytes = New-Object byte[] ($positions.Count * 4)
  [Buffer]::BlockCopy([single[]]$positions.ToArray(), 0, $posBytes, 0, $posBytes.Length)
  $nrmBytes = New-Object byte[] ($normals.Count * 4)
  [Buffer]::BlockCopy([single[]]$normals.ToArray(), 0, $nrmBytes, 0, $nrmBytes.Length)
  $idxBytes = New-Object byte[] ($indices.Count * 4)
  [Buffer]::BlockCopy([uint32[]]$indices.ToArray(), 0, $idxBytes, 0, $idxBytes.Length)
  $all = New-Object byte[] ($posBytes.Length + $nrmBytes.Length + $idxBytes.Length)
  [Buffer]::BlockCopy($posBytes, 0, $all, 0, $posBytes.Length)
  [Buffer]::BlockCopy($nrmBytes, 0, $all, $posBytes.Length, $nrmBytes.Length)
  [Buffer]::BlockCopy($idxBytes, 0, $all, $posBytes.Length + $nrmBytes.Length, $idxBytes.Length)
  [IO.File]::WriteAllBytes((Join-Path $AssetDir "$name.bin"), $all)
  return @{
    PosBytes = $posBytes.Length
    NrmBytes = $nrmBytes.Length
    IdxBytes = $idxBytes.Length
    Total = $all.Length
    VertCount = [int]($positions.Count / 3)
    IdxCount = $indices.Count
  }
}

function Write-MeshGltf([string]$meshName, [string]$outName, $sizes,
                        [double[]]$translation = @(0, 0, 0),
                        [double[]]$rotation = @(0, 0, 0, 1),
                        [double[]]$scale = @(1, 1, 1)) {
  $gltf = @{
    asset = @{ version = "2.0"; generator = "ShaderLab tools/make_complex_scene.ps1" }
    scene = 0
    scenes = @(@{ nodes = @(0) })
    nodes = @(@{ name = $outName; mesh = 0; translation = $translation; rotation = $rotation; scale = $scale })
    meshes = @(@{ name = $meshName; primitives = @(@{ attributes = @{ POSITION = 0; NORMAL = 1 }; indices = 2; mode = 4 }) })
    buffers = @(@{ uri = "$meshName.bin"; byteLength = $sizes.Total })
    bufferViews = @(
      @{ buffer = 0; byteOffset = 0; byteLength = $sizes.PosBytes; target = 34962 },
      @{ buffer = 0; byteOffset = $sizes.PosBytes; byteLength = $sizes.NrmBytes; target = 34962 },
      @{ buffer = 0; byteOffset = $sizes.PosBytes + $sizes.NrmBytes; byteLength = $sizes.IdxBytes; target = 34963 }
    )
    accessors = @(
      @{ bufferView = 0; componentType = 5126; count = $sizes.VertCount; type = "VEC3" },
      @{ bufferView = 1; componentType = 5126; count = $sizes.VertCount; type = "VEC3" },
      @{ bufferView = 2; componentType = 5125; count = $sizes.IdxCount; type = "SCALAR" }
    )
  }
  $gltf | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $AssetDir "$outName.gltf") -Encoding UTF8
  return $sizes.VertCount / 6
}

function New-Torus([int]$major, [int]$minor, [double]$majorRadius = 1.0, [double]$tubeRadius = 0.32) {
  $pos = New-Object System.Collections.Generic.List[float]
  $nrm = New-Object System.Collections.Generic.List[float]
  $idx = New-Object System.Collections.Generic.List[uint32]
  for ($i = 0; $i -lt $major; $i++) {
    $u = 2.0 * [Math]::PI * $i / $major
    $cu = [Math]::Cos($u); $su = [Math]::Sin($u)
    for ($j = 0; $j -lt $minor; $j++) {
      $v = 2.0 * [Math]::PI * $j / $minor
      $cv = [Math]::Cos($v); $sv = [Math]::Sin($v)
      $pos.Add([single](($majorRadius + $tubeRadius * $cv) * $cu)); $pos.Add([single]($tubeRadius * $sv)); $pos.Add([single](($majorRadius + $tubeRadius * $cv) * $su))
      $nrm.Add([single]($cv * $cu)); $nrm.Add([single]$sv); $nrm.Add([single]($cv * $su))
    }
  }
  for ($i = 0; $i -lt $major; $i++) {
    $in = ($i + 1) % $major
    for ($j = 0; $j -lt $minor; $j++) {
      $jn = ($j + 1) % $minor
      $a = [uint32]($i * $minor + $j); $b = [uint32]($i * $minor + $jn)
      $c = [uint32]($in * $minor + $j); $d = [uint32]($in * $minor + $jn)
      $idx.Add($a); $idx.Add($b); $idx.Add($c)
      $idx.Add($b); $idx.Add($d); $idx.Add($c)
    }
  }
  return @{ Pos = $pos; Nrm = $nrm; Idx = $idx }
}

function New-UVSphere([int]$rings, [int]$segs, [double]$radius = 1.0) {
  $cols = $segs + 1
  $pos = New-Object System.Collections.Generic.List[float]
  $nrm = New-Object System.Collections.Generic.List[float]
  $idx = New-Object System.Collections.Generic.List[uint32]
  for ($r = 0; $r -le $rings; $r++) {
    $lat = -[Math]::PI / 2.0 + [Math]::PI * $r / $rings
    $cl = [Math]::Cos($lat); $sl = [Math]::Sin($lat)
    for ($s = 0; $s -le $segs; $s++) {
      $lon = 2.0 * [Math]::PI * $s / $segs
      $x = $cl * [Math]::Sin($lon); $y = $sl; $z = $cl * [Math]::Cos($lon)
      $pos.Add([single]($x * $radius)); $pos.Add([single]($y * $radius)); $pos.Add([single]($z * $radius))
      $nrm.Add([single]$x); $nrm.Add([single]$y); $nrm.Add([single]$z)
    }
  }
  for ($r = 0; $r -lt $rings; $r++) {
    for ($s = 0; $s -lt $segs; $s++) {
      $a = [uint32]($r * $cols + $s); $b = [uint32]($a + 1)
      $c = [uint32]($a + $cols); $d = [uint32]($c + 1)
      $idx.Add($a); $idx.Add($b); $idx.Add($c)
      $idx.Add($b); $idx.Add($d); $idx.Add($c)
    }
  }
  return @{ Pos = $pos; Nrm = $nrm; Idx = $idx }
}

function New-Cylinder([int]$segs, [double]$radius = 1.0, [double]$halfHeight = 1.0) {
  $pos = New-Object System.Collections.Generic.List[float]
  $nrm = New-Object System.Collections.Generic.List[float]
  $idx = New-Object System.Collections.Generic.List[uint32]
  # Side: two rings per segment, smooth radial normals.
  for ($s = 0; $s -le $segs; $s++) {
    $a = 2.0 * [Math]::PI * $s / $segs
    $cx = [Math]::Cos($a); $sz = [Math]::Sin($a)
    for ($k = 0; $k -lt 2; $k++) {
      $y = if ($k -eq 0) { -$halfHeight } else { $halfHeight }
      $pos.Add([single]($radius * $cx)); $pos.Add([single]$y); $pos.Add([single]($radius * $sz))
      $nrm.Add([single]$cx); $nrm.Add([single]0); $nrm.Add([single]$sz)
    }
  }
  for ($s = 0; $s -lt $segs; $s++) {
    $b0 = [uint32](2 * $s); $t0 = [uint32](2 * $s + 1)
    $b1 = [uint32](2 * ($s + 1)); $t1 = [uint32](2 * ($s + 1) + 1)
    $idx.Add($b0); $idx.Add($t0); $idx.Add($b1)
    $idx.Add($b1); $idx.Add($t0); $idx.Add($t1)
  }
  # Top cap (+Y).
  $topCenter = [uint32]($pos.Count / 3)
  $pos.Add(0); $pos.Add([single]$halfHeight); $pos.Add(0)
  $nrm.Add(0); $nrm.Add(1); $nrm.Add(0)
  $topStart = [uint32]($pos.Count / 3)
  for ($s = 0; $s -le $segs; $s++) {
    $a = 2.0 * [Math]::PI * $s / $segs
    $pos.Add([single]($radius * [Math]::Cos($a))); $pos.Add([single]$halfHeight); $pos.Add([single]($radius * [Math]::Sin($a)))
    $nrm.Add(0); $nrm.Add(1); $nrm.Add(0)
  }
  for ($s = 0; $s -lt $segs; $s++) {
    $idx.Add($topCenter); $idx.Add([uint32]($topStart + $s + 1)); $idx.Add([uint32]($topStart + $s))
  }
  # Bottom cap (-Y).
  $botCenter = [uint32]($pos.Count / 3)
  $pos.Add(0); $pos.Add([single](-$halfHeight)); $pos.Add(0)
  $nrm.Add(0); $nrm.Add(-1); $nrm.Add(0)
  $botStart = [uint32]($pos.Count / 3)
  for ($s = 0; $s -le $segs; $s++) {
    $a = 2.0 * [Math]::PI * $s / $segs
    $pos.Add([single]($radius * [Math]::Cos($a))); $pos.Add([single](-$halfHeight)); $pos.Add([single]($radius * [Math]::Sin($a)))
    $nrm.Add(0); $nrm.Add(-1); $nrm.Add(0)
  }
  for ($s = 0; $s -lt $segs; $s++) {
    $idx.Add($botCenter); $idx.Add([uint32]($botStart + $s)); $idx.Add([uint32]($botStart + $s + 1))
  }
  return @{ Pos = $pos; Nrm = $nrm; Idx = $idx }
}

function New-TrefoilKnot([int]$segments, [int]$sides, [double]$tube = 0.22, [double]$scale = 0.38) {
  $pos = New-Object System.Collections.Generic.List[float]
  $nrm = New-Object System.Collections.Generic.List[float]
  $idx = New-Object System.Collections.Generic.List[uint32]
  $c = New-Object 'double[][]' $segments
  for ($i = 0; $i -lt $segments; $i++) {
    $t = 2.0 * [Math]::PI * $i / $segments
    $r = 2.0 + [Math]::Cos(3.0 * $t)
    $c[$i] = @(([Math]::Cos(2.0 * $t) * $r * $scale), ([Math]::Sin(2.0 * $t) * $r * $scale), ([Math]::Sin(3.0 * $t) * $scale))
  }
  function Norm3($v) {
    $l = [Math]::Sqrt($v[0] * $v[0] + $v[1] * $v[1] + $v[2] * $v[2])
    if ($l -lt 1e-12) { return @(0.0, 1.0, 0.0) }
    return @(($v[0] / $l), ($v[1] / $l), ($v[2] / $l))
  }
  $prevN = @(0.0, 1.0, 0.0)
  for ($i = 0; $i -lt $segments; $i++) {
    $im = ($i - 1 + $segments) % $segments
    $ip = ($i + 1) % $segments
    $p = $c[$i]; $pm = $c[$im]; $pp = $c[$ip]
    $T = Norm3 @(($pp[0] - $pm[0]), ($pp[1] - $pm[1]), ($pp[2] - $pm[2]))
    # Parallel-transport-ish frame from previous normal.
    $dot = $prevN[0] * $T[0] + $prevN[1] * $T[1] + $prevN[2] * $T[2]
    $N0 = @(($prevN[0] - $T[0] * $dot), ($prevN[1] - $T[1] * $dot), ($prevN[2] - $T[2] * $dot))
    $Nn = Norm3 $N0
    $B = Norm3 @(
      ($T[1] * $Nn[2] - $T[2] * $Nn[1]),
      ($T[2] * $Nn[0] - $T[0] * $Nn[2]),
      ($T[0] * $Nn[1] - $T[1] * $Nn[0])
    )
    $prevN = $Nn
    for ($j = 0; $j -lt $sides; $j++) {
      $v = 2.0 * [Math]::PI * $j / $sides
      $cv = [Math]::Cos($v); $sv = [Math]::Sin($v)
      $nx = $cv * $Nn[0] + $sv * $B[0]
      $ny = $cv * $Nn[1] + $sv * $B[1]
      $nz = $cv * $Nn[2] + $sv * $B[2]
      $pos.Add([single]($p[0] + $tube * $nx)); $pos.Add([single]($p[1] + $tube * $ny)); $pos.Add([single]($p[2] + $tube * $nz))
      $nrm.Add([single]$nx); $nrm.Add([single]$ny); $nrm.Add([single]$nz)
    }
  }
  for ($i = 0; $i -lt $segments; $i++) {
    $in = ($i + 1) % $segments
    for ($j = 0; $j -lt $sides; $j++) {
      $jn = ($j + 1) % $sides
      $a = [uint32]($i * $sides + $j); $b = [uint32]($i * $sides + $jn)
      $c2 = [uint32]($in * $sides + $j); $d = [uint32]($in * $sides + $jn)
      $idx.Add($a); $idx.Add($c2); $idx.Add($b)
      $idx.Add($b); $idx.Add($c2); $idx.Add($d)
    }
  }
  return @{ Pos = $pos; Nrm = $nrm; Idx = $idx }
}

# Axis-angle rotation helper (returns glTF quaternion x,y,z,w).
function Quat([double]$ax, [double]$ay, [double]$az, [double]$angle) {
  $l = [Math]::Sqrt($ax * $ax + $ay * $ay + $az * $az)
  if ($l -lt 1e-12) { return @(0.0, 0.0, 0.0, 1.0) }
  $s = [Math]::Sin($angle * 0.5) / $l
  return @(($ax * $s), ($ay * $s), ($az * $s), ([Math]::Cos($angle * 0.5)))
}
function MulQuat($a, $b) {
  return @(
    ($a[3] * $b[0] + $a[0] * $b[3] + $a[1] * $b[2] - $a[2] * $b[1]),
    ($a[3] * $b[1] - $a[0] * $b[2] + $a[1] * $b[3] + $a[2] * $b[0]),
    ($a[3] * $b[2] + $a[0] * $b[1] - $a[1] * $b[0] + $a[2] * $b[3]),
    ($a[3] * $b[3] - $a[0] * $b[0] - $a[1] * $b[1] - $a[2] * $b[2])
  )
}

Write-Host "generating procedural glTF meshes..."

$torus = New-Torus 48 24 1.0 0.32
$torusSizes = Write-MeshBin "torus" $torus.Pos $torus.Nrm $torus.Idx

$sphere = New-UVSphere 32 64 1.0
$sphereSizes = Write-MeshBin "uvsphere" $sphere.Pos $sphere.Nrm $sphere.Idx

$knot = New-TrefoilKnot 128 16 0.22 0.38
$knotSizes = Write-MeshBin "trefoil" $knot.Pos $knot.Nrm $knot.Idx

$cyl = New-Cylinder 48 1.0 1.0
$cylSizes = Write-MeshBin "cylinder" $cyl.Pos $cyl.Nrm $cyl.Idx

# Scene instances (glTF files referencing the shared mesh binaries).
$null = Write-MeshGltf "trefoil" "knot_gold" $knotSizes @(-1.05, 1.18, 0.55) (MulQuat (Quat 0 1 0 0.35) (Quat 1 0 0 0.18)) @(0.46, 0.46, 0.46)
$null = Write-MeshGltf "uvsphere" "sphere_gem" $sphereSizes @(0.18, 1.02, 0.78) @(0, 0, 0, 1) @(0.50, 0.50, 0.50)
$null = Write-MeshGltf "torus" "torus_copper" $torusSizes @(1.12, 1.26, 0.42) (MulQuat (Quat 1 0 0 1.15) (Quat 0 1 0 0.45)) @(0.56, 0.56, 0.56)
$null = Write-MeshGltf "uvsphere" "sphere_stone" $sphereSizes @(-0.38, 0.27, 1.22) @(0, 0, 0, 1) @(0.25, 0.25, 0.25)
$null = Write-MeshGltf "cylinder" "column_left" $cylSizes @(-2.35, 1.35, 1.35) @(0, 0, 0, 1) @(0.24, 1.35, 0.24)
$null = Write-MeshGltf "cylinder" "column_right" $cylSizes @(2.45, 0.95, 1.70) @(0, 0, 0, 1) @(0.20, 0.95, 0.20)
$null = Write-MeshGltf "uvsphere" "lamp_cyan" $sphereSizes @(-1.75, 2.35, 0.15) @(0, 0, 0, 1) @(0.09, 0.09, 0.09)
$null = Write-MeshGltf "uvsphere" "lamp_amber" $sphereSizes @(1.85, 1.95, 0.05) @(0, 0, 0, 1) @(0.08, 0.08, 0.08)
$null = Write-MeshGltf "uvsphere" "orb_emissive" $sphereSizes @(0.62, 0.27, 1.15) @(0, 0, 0, 1) @(0.16, 0.16, 0.16)

$scene = Get-Content -LiteralPath (Join-Path $root "scenes\gltf_still_life.json") -Raw | ConvertFrom-Json
$scene.camera = [pscustomobject]@{
  position = @(0.0, 1.55, -6.3)
  target = @(0.0, 1.25, 0.75)
  up = @(0, 1, 0)
  focalLengthMm = 42.0
  sensorHeightMm = 24.0
  fNumber = 2.4
  focusDistance = 6.9
  exposureEV100 = 3.3
  exposureComp = 0.0
  shutterAngle = 180.0
}
$scene.environment = [pscustomobject]@{
  type = "atmosphere"
  rayleighScattering = @(5.8e-6, 13.5e-6, 33.1e-6)
  mieScattering = 3.2e-6
  mieExtinction = 3.6e-6
  mieAnisotropy = 0.76
  sunDirection = @(0.42, 0.30, -0.82)
  sunIntensity = 65.0
  steps = 24
}
$scene.materials = [pscustomobject]@{
  gold = [pscustomobject]@{ albedo = @(1.0, 0.72, 0.28); metal = 0.82; rough = 0.24; emission = @(0, 0, 0); emissionStrength = 0.0 }
  copper = [pscustomobject]@{ albedo = @(0.95, 0.42, 0.17); metal = 0.60; rough = 0.26; emission = @(0, 0, 0); emissionStrength = 0.0 }
  gem = [pscustomobject]@{ materialx = "materials/gem.mtlx" }
  stone = [pscustomobject]@{ materialx = "materials/stone.mtlx" }
  ceramic = [pscustomobject]@{ albedo = @(0.72, 0.70, 0.66); metal = 0.0; rough = 0.28; emission = @(0, 0, 0); emissionStrength = 0.0 }
  backdrop = [pscustomobject]@{ albedo = @(0.20, 0.23, 0.28); metal = 0.0; rough = 0.65; emission = @(0, 0, 0); emissionStrength = 0.0 }
  ground = [pscustomobject]@{ materialx = "materials/ground.mtlx" }
  emissive_cyan = [pscustomobject]@{ albedo = @(0.0, 0.0, 0.0); metal = 0.0; rough = 1.0; emission = @(0.25, 0.85, 1.0); emissionStrength = 14.0 }
  emissive_amber = [pscustomobject]@{ albedo = @(0.0, 0.0, 0.0); metal = 0.0; rough = 1.0; emission = @(1.0, 0.45, 0.12); emissionStrength = 12.0 }
}
$scene.objects = @(
  [pscustomobject]@{ name = "knot_gold"; type = "mesh"; asset = "assets/knot_gold.gltf"; material = "gold" },
  [pscustomobject]@{ name = "torus_copper"; type = "mesh"; asset = "assets/torus_copper.gltf"; material = "copper" },
  [pscustomobject]@{ name = "sphere_gem"; type = "mesh"; asset = "assets/sphere_gem.gltf"; material = "gem" },
  [pscustomobject]@{ name = "sphere_stone"; type = "mesh"; asset = "assets/sphere_stone.gltf"; material = "stone" },
  [pscustomobject]@{ name = "column_left"; type = "mesh"; asset = "assets/column_left.gltf"; material = "ceramic" },
  [pscustomobject]@{ name = "column_right"; type = "mesh"; asset = "assets/column_right.gltf"; material = "ceramic" },
  [pscustomobject]@{ name = "lamp_cyan"; type = "mesh"; asset = "assets/lamp_cyan.gltf"; material = "emissive_cyan" },
  [pscustomobject]@{ name = "lamp_amber"; type = "mesh"; asset = "assets/lamp_amber.gltf"; material = "emissive_amber" },
  [pscustomobject]@{ name = "orb_emissive"; type = "mesh"; asset = "assets/orb_emissive.gltf"; material = "emissive_cyan" },
  [pscustomobject]@{ name = "pedestal"; type = "box"; center = @(0.0, 0.25, 0.55); size = @(3.9, 0.50, 2.10); material = "stone" },
  [pscustomobject]@{ name = "bench_left"; type = "box"; center = @(-3.35, 0.35, 1.95); size = @(1.15, 0.70, 1.05); material = "backdrop" },
  [pscustomobject]@{ name = "plinth_right"; type = "box"; center = @(3.20, 0.60, 2.15); size = @(0.85, 1.20, 0.85); material = "backdrop" },
  [pscustomobject]@{ name = "key_sphere"; type = "sphere"; center = @(-0.35, 0.84, 0.02); radius = 0.34; material = "copper" },
  [pscustomobject]@{ name = "floor"; type = "plane"; center = @(0, 0, 0); normal = @(0, 1, 0); size = @(100.0, 100.0); material = "ground" },
  [pscustomobject]@{ name = "backdrop"; type = "plane"; center = @(0, 5.0, 3.6); normal = @(0, 0, -1); size = @(30.0, 12.0); material = "backdrop" }
)
$scene.lights = @(
  [pscustomobject]@{ type = "sun"; direction = @(0.42, 0.30, -0.82); color = @(1.0, 0.96, 0.90); intensity = 55.0; angularRadius = 0.006 },
  [pscustomobject]@{ type = "point"; position = @(-1.75, 2.35, 0.15); color = @(0.30, 0.70, 1.0); intensity = 28.0; radius = 0.0 },
  [pscustomobject]@{ type = "point"; position = @(1.85, 1.95, 0.05); color = @(1.0, 0.52, 0.22); intensity = 22.0; radius = 0.0 },
  [pscustomobject]@{ type = "ambient"; color = @(0.05, 0.07, 0.12); intensity = 1.0 }
)
$scene.volume = [pscustomobject]@{
  type = "height_fog"
  density = 0.010
  extinctionScale = 1.30
  heightScale = 2.4
  anisotropy = 0.58
  color = @(1.0, 1.0, 1.0)
}
$scene | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $SceneOut -Encoding UTF8

$tris = ($torus.Idx.Count + $sphere.Idx.Count * 3 + $knot.Idx.Count + $cyl.Idx.Count * 2) / 3
Write-Host "wrote $SceneOut ($($scene.objects.Count) objects, ~$tris mesh triangles)"
