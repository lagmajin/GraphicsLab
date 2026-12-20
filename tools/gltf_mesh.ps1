param(
  [Parameter(Mandatory = $true)][string]$Path
)

# Minimal glTF 2.0 geometry reader for the generic renderer prototype.
# Supports JSON .gltf with external .bin or base64 data URIs, node hierarchy
# transforms, TRIANGLES primitives, POSITION/NORMAL/indices, and returns flat
# world-space triangles. Materials/textures/animations/skinning/.glb are out of scope.

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $Path)) { throw "glTF file not found: $Path" }
$fullPath = (Resolve-Path -LiteralPath $Path).Path
$dir = Split-Path -Parent $fullPath
$doc = Get-Content -LiteralPath $fullPath -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-GltfBuffer([int]$index) {
  $b = $doc.buffers[$index]
  $uri = [string]$b.uri
  if ([string]::IsNullOrWhiteSpace($uri)) { throw "glTF buffer $index has no uri (GLB binary chunks are not supported)" }
  if ($uri.StartsWith("data:")) {
    $comma = $uri.IndexOf(',')
    if ($comma -lt 0) { throw "invalid data URI in glTF buffer $index" }
    return , ([Convert]::FromBase64String($uri.Substring($comma + 1)))
  }
  $p = Join-Path $dir $uri
  if (-not (Test-Path -LiteralPath $p)) { throw "glTF buffer file not found: $uri" }
  return , ([IO.File]::ReadAllBytes($p))
}

$script:Buffers = @{}
function Get-BufferBytes([int]$index) {
  if (-not $script:Buffers.ContainsKey($index)) { $script:Buffers[$index] = Get-GltfBuffer $index }
  return , $script:Buffers[$index]
}

function Read-GltfAccessor([int]$index) {
  $acc = $doc.accessors[$index]
  $count = [int]$acc.count
  $type = [string]$acc.type
  $comps = switch ($type) {
    "SCALAR" { 1 } "VEC2" { 2 } "VEC3" { 3 } "VEC4" { 4 } "MAT4" { 16 }
    default { throw "unsupported glTF accessor type '$type'" }
  }
  $ct = [int]$acc.componentType
  $size = switch ($ct) {
    5120 { 1 } 5121 { 1 } 5122 { 2 } 5123 { 2 } 5125 { 4 } 5126 { 4 }
    default { throw "unsupported glTF componentType $ct" }
  }
  $byteOffset = if ($null -ne $acc.byteOffset) { [int]$acc.byteOffset } else { 0 }
  if ($null -eq $acc.bufferView) { throw "glTF accessor $index has no bufferView (sparse accessors are not supported)" }
  $bv = $doc.bufferViews[[int]$acc.bufferView]
  $bvOffset = if ($null -ne $bv.byteOffset) { [int]$bv.byteOffset } else { 0 }
  $stride = if ($null -ne $bv.byteStride -and [int]$bv.byteStride -gt 0) { [int]$bv.byteStride } else { $comps * $size }
  $bytes = Get-BufferBytes ([int]$bv.buffer)
  $base = $bvOffset + $byteOffset
  $normalized = ($null -ne $acc.normalized -and [bool]$acc.normalized)
  $result = New-Object System.Collections.Generic.List[object]
  for ($i = 0; $i -lt $count; $i++) {
    $compsOut = @()
    for ($c = 0; $c -lt $comps; $c++) {
      $o = $base + $i * $stride + $c * $size
      switch ($ct) {
        5120 { $v = [double][BitConverter]::ToSByte($bytes, $o); if ($normalized) { $v = [Math]::Max($v / 127.0, -1.0) } }
        5121 { $v = [double]$bytes[$o]; if ($normalized) { $v = $v / 255.0 } }
        5122 { $v = [double][BitConverter]::ToInt16($bytes, $o); if ($normalized) { $v = [Math]::Max($v / 32767.0, -1.0) } }
        5123 { $v = [double][BitConverter]::ToUInt16($bytes, $o); if ($normalized) { $v = $v / 65535.0 } }
        5125 { $v = [double][BitConverter]::ToUInt32($bytes, $o) }
        5126 { $v = [double][BitConverter]::ToSingle($bytes, $o) }
      }
      $compsOut += $v
    }
    if ($comps -eq 1) { $result.Add([double]$compsOut[0]) } else { $result.Add([double[]]$compsOut) }
  }
  return , $result.ToArray()
}

function New-Identity4 {
  return @(
    [double[]]@(1, 0, 0, 0),
    [double[]]@(0, 1, 0, 0),
    [double[]]@(0, 0, 1, 0),
    [double[]]@(0, 0, 0, 1)
  )
}

function Multiply4($a, $b) {
  $m = @()
  for ($r = 0; $r -lt 4; $r++) {
    $row = [double[]]@(0, 0, 0, 0)
    for ($c = 0; $c -lt 4; $c++) {
      $s = 0.0
      for ($k = 0; $k -lt 4; $k++) { $s += [double]$a[$r][$k] * [double]$b[$k][$c] }
      $row[$c] = $s
    }
    $m += , $row
  }
  return $m
}

function Get-NodeMatrix($node) {
  if ($null -ne $node.matrix) {
    $v = @($node.matrix | ForEach-Object { [double]$_ })
    $m = @()
    for ($r = 0; $r -lt 4; $r++) {
      $row = [double[]]@(0, 0, 0, 0)
      for ($c = 0; $c -lt 4; $c++) { $row[$c] = $v[$c * 4 + $r] }
      $m += , $row
    }
    return $m
  }
  $t = @(0.0, 0.0, 0.0)
  if ($null -ne $node.translation) { $t = @($node.translation | ForEach-Object { [double]$_ }) }
  $q = @(0.0, 0.0, 0.0, 1.0)
  if ($null -ne $node.rotation) { $q = @($node.rotation | ForEach-Object { [double]$_ }) }
  $s = @(1.0, 1.0, 1.0)
  if ($null -ne $node.scale) { $s = @($node.scale | ForEach-Object { [double]$_ }) }
  $x = $q[0]; $y = $q[1]; $z = $q[2]; $w = $q[3]
  $r00 = (1 - 2 * ($y * $y + $z * $z)) * $s[0]
  $r01 = (2 * ($x * $y - $z * $w)) * $s[0]
  $r02 = (2 * ($x * $z + $y * $w)) * $s[0]
  $r10 = (2 * ($x * $y + $z * $w)) * $s[1]
  $r11 = (1 - 2 * ($x * $x + $z * $z)) * $s[1]
  $r12 = (2 * ($y * $z - $x * $w)) * $s[1]
  $r20 = (2 * ($x * $z - $y * $w)) * $s[2]
  $r21 = (2 * ($y * $z + $x * $w)) * $s[2]
  $r22 = (1 - 2 * ($x * $x + $y * $y)) * $s[2]
  $m = @(
    [double[]]@($r00, $r01, $r02, $t[0]),
    [double[]]@($r10, $r11, $r12, $t[1]),
    [double[]]@($r20, $r21, $r22, $t[2]),
    [double[]]@(0, 0, 0, 1)
  )
  return $m
}

function Transform-Point($m, $p) {
  $x = [double]$p[0]; $y = [double]$p[1]; $z = [double]$p[2]
  return @(
    ($m[0][0] * $x + $m[0][1] * $y + $m[0][2] * $z + $m[0][3]),
    ($m[1][0] * $x + $m[1][1] * $y + $m[1][2] * $z + $m[1][3]),
    ($m[2][0] * $x + $m[2][1] * $y + $m[2][2] * $z + $m[2][3])
  )
}

function Invert3($m) {
  $a = [double]$m[0][0]; $b = [double]$m[0][1]; $c = [double]$m[0][2]
  $d = [double]$m[1][0]; $e = [double]$m[1][1]; $f = [double]$m[1][2]
  $g = [double]$m[2][0]; $h = [double]$m[2][1]; $i = [double]$m[2][2]
  $det = $a * ($e * $i - $f * $h) - $b * ($d * $i - $f * $g) + $c * ($d * $h - $e * $g)
  if ([Math]::Abs($det) -lt 1e-12) { throw "singular glTF node transform" }
  $inv = 1.0 / $det
  $i00 = ($e * $i - $f * $h) * $inv
  $i01 = ($c * $h - $b * $i) * $inv
  $i02 = ($b * $f - $c * $e) * $inv
  $i10 = ($f * $g - $d * $i) * $inv
  $i11 = ($a * $i - $c * $g) * $inv
  $i12 = ($c * $d - $a * $f) * $inv
  $i20 = ($d * $h - $e * $g) * $inv
  $i21 = ($b * $g - $a * $h) * $inv
  $i22 = ($a * $e - $b * $d) * $inv
  return @(
    [double[]]@($i00, $i01, $i02),
    [double[]]@($i10, $i11, $i12),
    [double[]]@($i20, $i21, $i22)
  )
}

function Transform-Normal($invTranspose, $n) {
  $x = [double]$n[0]; $y = [double]$n[1]; $z = [double]$n[2]
  $ox = $invTranspose[0][0] * $x + $invTranspose[0][1] * $y + $invTranspose[0][2] * $z
  $oy = $invTranspose[1][0] * $x + $invTranspose[1][1] * $y + $invTranspose[1][2] * $z
  $oz = $invTranspose[2][0] * $x + $invTranspose[2][1] * $y + $invTranspose[2][2] * $z
  $len = [Math]::Sqrt($ox * $ox + $oy * $oy + $oz * $oz)
  if ($len -lt 1e-12) { return @(0.0, 1.0, 0.0) }
  return @(($ox / $len), ($oy / $len), ($oz / $len))
}

function Sub3($a, $b) { return @(($a[0] - $b[0]), ($a[1] - $b[1]), ($a[2] - $b[2])) }
function Cross3($a, $b) {
  return @(
    ($a[1] * $b[2] - $a[2] * $b[1]),
    ($a[2] * $b[0] - $a[0] * $b[2]),
    ($a[0] * $b[1] - $a[1] * $b[0])
  )
}
function Normalize3($v) {
  $len = [Math]::Sqrt($v[0] * $v[0] + $v[1] * $v[1] + $v[2] * $v[2])
  if ($len -lt 1e-12) { return @(0.0, 1.0, 0.0) }
  return @(($v[0] / $len), ($v[1] / $len), ($v[2] / $len))
}

$script:Out = New-Object System.Collections.Generic.List[object]

function Add-MeshPrimitive($prim, $matrix) {
  if ($null -ne $prim.mode -and [int]$prim.mode -ne 4) { throw "unsupported glTF primitive mode $($prim.mode); only TRIANGLES (4) is supported" }
  $attrs = $prim.attributes
  if ($null -eq $attrs.POSITION) { throw "glTF mesh primitive has no POSITION attribute" }
  $positions = Read-GltfAccessor ([int]$attrs.POSITION)
  $normals = $null
  if ($null -ne $attrs.NORMAL) { $normals = Read-GltfAccessor ([int]$attrs.NORMAL) }
  $uvs = $null
  if ($null -ne $attrs.TEXCOORD_0) { $uvs = Read-GltfAccessor ([int]$attrs.TEXCOORD_0) }
  $indices = $null
  if ($null -ne $prim.indices) { $indices = Read-GltfAccessor ([int]$prim.indices) }
  if ($null -eq $indices) {
    $indices = @()
    for ($i = 0; $i -lt $positions.Count; $i++) { $indices += [double]$i }
  }
  if (($indices.Count % 3) -ne 0) { throw "glTF triangle index count is not a multiple of 3" }
  $invT = Invert3 $matrix
  $worldPos = @()
  $worldNrm = @()
  for ($i = 0; $i -lt $positions.Count; $i++) {
    $worldPos += , (Transform-Point $matrix $positions[$i])
    if ($null -ne $normals) {
      $worldNrm += , (Transform-Normal $invT $normals[$i])
    } else {
      $worldNrm += , @(0.0, 0.0, 0.0)
    }
  }
  for ($t = 0; $t -lt $indices.Count; $t += 3) {
    $i0 = [int]$indices[$t]; $i1 = [int]$indices[$t + 1]; $i2 = [int]$indices[$t + 2]
    $p0 = $worldPos[$i0]; $p1 = $worldPos[$i1]; $p2 = $worldPos[$i2]
    $n0 = $worldNrm[$i0]; $n1 = $worldNrm[$i1]; $n2 = $worldNrm[$i2]
    if ($null -eq $normals) {
      $fn = Normalize3 (Cross3 (Sub3 $p1 $p0) (Sub3 $p2 $p0))
      $n0 = $fn; $n1 = $fn; $n2 = $fn
    }
    $u0 = @(0.0, 0.0); $u1 = @(0.0, 0.0); $u2 = @(0.0, 0.0)
    if ($null -ne $uvs) { $u0 = @($uvs[$i0]); $u1 = @($uvs[$i1]); $u2 = @($uvs[$i2]) }
    $script:Out.Add([pscustomobject]@{ p0 = $p0; p1 = $p1; p2 = $p2; n0 = $n0; n1 = $n1; n2 = $n2; hasUV = ($null -ne $uvs); u0 = $u0; u1 = $u1; u2 = $u2 })
  }
}

function Visit-Node([int]$nodeIndex, $parentMatrix) {
  $node = $doc.nodes[$nodeIndex]
  $local = Get-NodeMatrix $node
  $world = Multiply4 $parentMatrix $local
  if ($null -ne $node.mesh) {
    $mesh = $doc.meshes[[int]$node.mesh]
    foreach ($prim in @($mesh.primitives)) { Add-MeshPrimitive $prim $world }
  }
  if ($null -ne $node.children) {
    foreach ($c in @($node.children)) { Visit-Node ([int]$c) $world }
  }
}

$identity = New-Identity4
$visitedRoots = $false
if ($null -ne $doc.scenes -and @($doc.scenes).Count -gt 0) {
  $sceneIndex = 0
  if ($null -ne $doc.scene) { $sceneIndex = [int]$doc.scene }
  foreach ($r in @($doc.scenes[$sceneIndex].nodes)) { Visit-Node ([int]$r) $identity; $visitedRoots = $true }
} elseif ($null -ne $doc.nodes -and @($doc.nodes).Count -gt 0) {
  $children = @{}
  foreach ($n in @($doc.nodes)) {
    if ($null -ne $n.children) { foreach ($c in @($n.children)) { $children[[int]$c] = $true } }
  }
  for ($i = 0; $i -lt @($doc.nodes).Count; $i++) {
    if (-not $children.ContainsKey($i)) { Visit-Node $i $identity; $visitedRoots = $true }
  }
}
if (-not $visitedRoots -and $null -ne $doc.meshes) {
  $meshIndex = 0
  foreach ($mesh in @($doc.meshes)) {
    foreach ($prim in @($mesh.primitives)) { Add-MeshPrimitive $prim $identity }
    $meshIndex++
  }
}
if ($script:Out.Count -eq 0) { throw "no triangle geometry found in glTF '$Path'" }
return $script:Out.ToArray()
