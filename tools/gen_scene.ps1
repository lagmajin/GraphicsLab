param(
  [string]$Scene = "scenes\still_life.json",
  [string]$Out = "shaders\examples\scene_generated.hlsl"
)

$ErrorActionPreference = "Stop"

function Num($v) {
  return ([double]$v).ToString("0.000000", [System.Globalization.CultureInfo]::InvariantCulture)
}
function F3($v) {
  $a = @($v)
  while ($a.Count -lt 3) { $a += 0 }
  if ($a.Count -gt 3) { $a = @($a[0..2]) }
  return "float3(" + (($a | ForEach-Object { Num $_ }) -join ", ") + ")"
}
function F2($v) {
  $a = @($v)
  return "float2(" + (($a | ForEach-Object { Num $_ }) -join ", ") + ")"
}
function F1($v) { return (Num $v) }

if (-not (Test-Path -LiteralPath $Scene)) { throw "scene not found: $Scene" }
$root = Get-Content -LiteralPath $Scene -Raw | ConvertFrom-Json
$sceneDir = Split-Path -Parent (Resolve-Path -LiteralPath $Scene).Path
$mtlxTool = Join-Path $PSScriptRoot "mtlx_material.ps1"
$gltfTool = Join-Path $PSScriptRoot "gltf_mesh.ps1"

function Get-MaterialValue($m, [string]$name) {
  $prop = $m.PSObject.Properties[$name]
  if ($null -eq $prop) { return $null }
  return $prop.Value
}

function Resolve-SceneMaterial($m, [string]$name) {
  $resolved = @{}
  if ($null -ne (Get-MaterialValue $m "materialx")) {
    $rel = [string](Get-MaterialValue $m "materialx")
    $mxPath = Join-Path $sceneDir $rel
    if (-not (Test-Path -LiteralPath $mxPath)) { throw "material '$name': materialx file not found: $rel (resolved to $mxPath)" }
    $mx = & $mtlxTool -Path $mxPath -Object
    foreach ($w in @($mx.warnings)) { if ($w) { Write-Host "WARN  material.$name ($rel): $w" } }
    foreach ($f in @("albedo", "metal", "rough", "emission", "emissionStrength")) {
      $resolved[$f] = $mx.$f
    }
  }
  foreach ($f in @("albedo", "metal", "rough", "emission", "emissionStrength")) {
    $v = Get-MaterialValue $m $f
    if ($null -ne $v) { $resolved[$f] = $v }
  }
  foreach ($f in @("albedo", "metal", "rough", "emission", "emissionStrength")) {
    if (-not $resolved.ContainsKey($f) -or $null -eq $resolved[$f]) {
      throw "material '$name': missing '$f' (set it inline or provide a materialx surfaceshader)"
    }
  }
  return $resolved
}

$objectTypeMap = @{ "sphere" = 0; "box" = 1; "plane" = 2 }
$lightTypeMap = @{ "sun" = 0; "point" = 1; "ambient" = 2 }

$materialNames = @($root.materials.PSObject.Properties.Name)
$objectLines = New-Object System.Collections.Generic.List[string]
$script:AllTris = New-Object System.Collections.Generic.List[object]
$script:BvhNodes = New-Object System.Collections.Generic.List[object]
$script:OrderedTris = New-Object System.Collections.Generic.List[object]

function Build-BvhNode([int[]]$indices) {
  $count = $indices.Count
  $minX = [double]::PositiveInfinity; $minY = [double]::PositiveInfinity; $minZ = [double]::PositiveInfinity
  $maxX = [double]::NegativeInfinity; $maxY = [double]::NegativeInfinity; $maxZ = [double]::NegativeInfinity
  $cminX = [double]::PositiveInfinity; $cminY = [double]::PositiveInfinity; $cminZ = [double]::PositiveInfinity
  $cmaxX = [double]::NegativeInfinity; $cmaxY = [double]::NegativeInfinity; $cmaxZ = [double]::NegativeInfinity
  foreach ($ti in $indices) {
    $t = $script:AllTris[$ti]
    foreach ($p in @($t.p0, $t.p1, $t.p2)) {
      if ($p[0] -lt $minX) { $minX = $p[0] }; if ($p[0] -gt $maxX) { $maxX = $p[0] }
      if ($p[1] -lt $minY) { $minY = $p[1] }; if ($p[1] -gt $maxY) { $maxY = $p[1] }
      if ($p[2] -lt $minZ) { $minZ = $p[2] }; if ($p[2] -gt $maxZ) { $maxZ = $p[2] }
    }
    $cx = ($t.p0[0] + $t.p1[0] + $t.p2[0]) / 3.0
    $cy = ($t.p0[1] + $t.p1[1] + $t.p2[1]) / 3.0
    $cz = ($t.p0[2] + $t.p1[2] + $t.p2[2]) / 3.0
    if ($cx -lt $cminX) { $cminX = $cx }; if ($cx -gt $cmaxX) { $cmaxX = $cx }
    if ($cy -lt $cminY) { $cminY = $cy }; if ($cy -gt $cmaxY) { $cmaxY = $cy }
    if ($cz -lt $cminZ) { $cminZ = $cz }; if ($cz -gt $cmaxZ) { $cmaxZ = $cz }
  }
  $node = @{
    bmin = @($minX, $minY, $minZ)
    bmax = @($maxX, $maxY, $maxZ)
    left = -1; right = -1; first = -1; count = 0
  }
  $nodeIndex = $script:BvhNodes.Count
  $script:BvhNodes.Add($node)
  if ($count -le 4) {
    $node.count = $count
    $node.first = $script:OrderedTris.Count
    foreach ($ti in $indices) { $script:OrderedTris.Add($script:AllTris[$ti]) }
    return $nodeIndex
  }
  $ex = $cmaxX - $cminX; $ey = $cmaxY - $cminY; $ez = $cmaxZ - $cminZ
  $axis = 0
  if ($ey -gt $ex -and $ey -ge $ez) { $axis = 1 } elseif ($ez -gt $ex -and $ez -gt $ey) { $axis = 2 }
  $sorted = @($indices | Sort-Object {
      $t = $script:AllTris[$_]
      (($t.p0[$axis] + $t.p1[$axis] + $t.p2[$axis]) / 3.0)
    })
  $mid = [int]($sorted.Count / 2)
  $left = Build-BvhNode ([int[]]@($sorted[0..($mid - 1)]))
  $right = Build-BvhNode ([int[]]@($sorted[$mid..($sorted.Count - 1)]))
  $node.left = $left
  $node.right = $right
  return $nodeIndex
}

foreach ($o in @($root.objects)) {
  $type = [string]$o.type
  if ([string]::IsNullOrWhiteSpace($type)) { throw "object '$($o.name)' has no type" }
  if (-not ($materialNames -contains $o.material)) { throw "object $($o.name) references unknown material '$($o.material)'" }
  $mi = [array]::IndexOf($materialNames, $o.material)
  if ($type -eq "mesh") {
    $asset = [string]$o.asset
    if ([string]::IsNullOrWhiteSpace($asset)) { throw "mesh object '$($o.name)' needs an 'asset' glTF path" }
    $assetPath = Join-Path $sceneDir $asset
    if (-not (Test-Path -LiteralPath $assetPath)) { throw "mesh object '$($o.name)': glTF asset not found: $asset" }
    $tris = @(& $gltfTool -Path $assetPath)
    if ($tris.Count -eq 0) { throw "mesh object '$($o.name)': no triangles in '$asset'" }
    foreach ($t in $tris) {
      $script:AllTris.Add([pscustomobject]@{ p0 = $t.p0; p1 = $t.p1; p2 = $t.p2; n0 = $t.n0; n1 = $t.n1; n2 = $t.n2; material = $mi })
    }
    continue
  }
  if (-not $objectTypeMap.ContainsKey($type)) { throw "unsupported object type '$type' in object $($o.name); supported: sphere/box/plane/mesh" }
  $center = F3 $o.center
  if ($type -eq "sphere") {
    $objectLines.Add("  { $($objectTypeMap[$type]), $center, float3(0,0,0), $(Num $o.radius), float3(0,1,0), $mi }")
  } elseif ($type -eq "box") {
    $objectLines.Add("  { $($objectTypeMap[$type]), $center, $(F3 $o.size), 0, float3(0,1,0), $mi }")
  } else {
    $objectLines.Add("  { $($objectTypeMap[$type]), $center, $(F3 $o.size), 0, $(F3 $o.normal), $mi }")
  }
}

$triangleLines = New-Object System.Collections.Generic.List[string]
if ($script:AllTris.Count -gt 0) {
  $allIdx = [int[]]@(0..($script:AllTris.Count - 1))
  $null = Build-BvhNode $allIdx
  foreach ($t in $script:OrderedTris) {
    $triangleLines.Add("  { $(F3 $t.p0), $(F3 $t.p1), $(F3 $t.p2), $(F3 $t.n0), $(F3 $t.n1), $(F3 $t.n2), $($t.material) }")
  }
}
$staticBytes = $triangleLines.Count * 80 + $script:BvhNodes.Count * 48
if ($staticBytes + 2048 -gt 65536) {
  throw "mesh data is too large for static shader globals (triangles=$($triangleLines.Count), bvhNodes=$($script:BvhNodes.Count), approx $staticBytes bytes; DXIL global constant data is limited to ~64 KB). Reduce triangles to about 480 or move mesh/BVH data to a StructuredBuffer."
}
$bvhLines = New-Object System.Collections.Generic.List[string]
foreach ($n in $script:BvhNodes) {
  $bvhLines.Add("  { $(F3 $n.bmin), $(F3 $n.bmax), $($n.left), $($n.right), $($n.first), $($n.count) }")
}

$materialLines = New-Object System.Collections.Generic.List[string]
foreach ($p in $root.materials.PSObject.Properties) {
  $m = Resolve-SceneMaterial $p.Value $p.Name
  $materialLines.Add("  { $(F3 $m.albedo), $(Num $m.metal), $(Num $m.rough), $(F3 $m.emission), $(Num $m.emissionStrength) }")
}

$lightLines = New-Object System.Collections.Generic.List[string]
foreach ($l in @($root.lights)) {
  if (-not $lightTypeMap.ContainsKey([string]$l.type)) { throw "unsupported light type '$($l.type)' in lights; supported: sun/point/ambient" }
  $dir = "float3(0,0,0)"; $pos = "float3(0,0,0)"; $ar = "0"; $pr = "0"
  if ($l.type -eq "sun") { $dir = F3 $l.direction; $ar = (Num $l.angularRadius) }
  if ($l.type -eq "point") { $pos = F3 $l.position; $pr = (Num $l.radius) }
  $lightLines.Add("  { $($lightTypeMap[$l.type]), $dir, $pos, $(F3 $l.color), $(Num $l.intensity), $ar, $pr }")
}

$cam = $root.camera
$env = $root.environment
$vol = $root.volume
$anim = $root.animation

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("// Generated by tools/gen_scene.ps1 from $Scene. Do not edit.")
[void]$sb.AppendLine("// Re-run the generator when the scene JSON changes.")
[void]$sb.AppendLine("#ifndef GEN_SCENE_INCLUDED")
[void]$sb.AppendLine("#define GEN_SCENE_INCLUDED")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_OBJECT_COUNT $($objectLines.Count)")
[void]$sb.AppendLine("struct GenObject {")
[void]$sb.AppendLine("  int type; // 0 sphere, 1 box (full size; shader halves), 2 plane (full size; shader halves)")
[void]$sb.AppendLine("  float3 center;")
[void]$sb.AppendLine("  float3 size; // box full size, plane full size; z unused for plane")
[void]$sb.AppendLine("  float radius;")
[void]$sb.AppendLine("  float3 normal;")
[void]$sb.AppendLine("  int material;")
[void]$sb.AppendLine("};")
if ($objectLines.Count -gt 0) {
  [void]$sb.AppendLine("static GenObject g_objects[GEN_OBJECT_COUNT] = {")
  [void]$sb.AppendLine(($objectLines -join ",`n"))
  [void]$sb.AppendLine("};")
} else {
  [void]$sb.AppendLine("static GenObject g_objects[1] = { { 0, float3(0,0,0), float3(0,0,0), 0, float3(0,1,0), 0 } };")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_TRIANGLE_COUNT $($triangleLines.Count)")
[void]$sb.AppendLine("struct GenTriangle {")
[void]$sb.AppendLine("  float3 p0; float3 p1; float3 p2;")
[void]$sb.AppendLine("  float3 n0; float3 n1; float3 n2;")
[void]$sb.AppendLine("  int material;")
[void]$sb.AppendLine("};")
if ($triangleLines.Count -gt 0) {
  [void]$sb.AppendLine("static GenTriangle g_triangles[GEN_TRIANGLE_COUNT] = {")
  [void]$sb.AppendLine(($triangleLines -join ",`n"))
  [void]$sb.AppendLine("};")
} else {
  [void]$sb.AppendLine("static GenTriangle g_triangles[1] = { { float3(0,0,0), float3(0,0,0), float3(0,0,0), float3(0,1,0), float3(0,1,0), float3(0,1,0), 0 } };")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_BVH_NODE_COUNT $($script:BvhNodes.Count)")
[void]$sb.AppendLine("struct GenBvhNode {")
[void]$sb.AppendLine("  float3 bmin; float3 bmax;")
[void]$sb.AppendLine("  int left; int right; int first; int count; // count > 0: leaf")
[void]$sb.AppendLine("};")
if ($bvhLines.Count -gt 0) {
  [void]$sb.AppendLine("static GenBvhNode g_bvh[GEN_BVH_NODE_COUNT] = {")
  [void]$sb.AppendLine(($bvhLines -join ",`n"))
  [void]$sb.AppendLine("};")
} else {
  [void]$sb.AppendLine("static GenBvhNode g_bvh[1] = { { float3(0,0,0), float3(0,0,0), -1, -1, -1, 0 } };")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_MATERIAL_COUNT $(@($root.materials.PSObject.Properties).Count)")
[void]$sb.AppendLine("struct GenMaterial { float3 albedo; float metal; float rough; float3 emission; float emissionStrength; };")
[void]$sb.AppendLine("static GenMaterial g_materials[GEN_MATERIAL_COUNT] = {")
[void]$sb.AppendLine(($materialLines -join ",`n"))
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_LIGHT_COUNT $($root.lights.Count)")
[void]$sb.AppendLine("struct GenLight {")
[void]$sb.AppendLine("  int type; // 0 sun, 1 point, 2 ambient")
[void]$sb.AppendLine("  float3 direction; // sun")
[void]$sb.AppendLine("  float3 position; // point")
[void]$sb.AppendLine("  float3 color;")
[void]$sb.AppendLine("  float intensity;")
[void]$sb.AppendLine("  float angularRadius; // sun")
[void]$sb.AppendLine("  float radius; // point (area lights not supported yet)")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("static GenLight g_lights[GEN_LIGHT_COUNT] = {")
[void]$sb.AppendLine(($lightLines -join ",`n"))
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("struct GenCamera {")
[void]$sb.AppendLine("  float3 position; float3 target; float3 up;")
[void]$sb.AppendLine("  float focalLengthMm; float sensorHeightMm; float fNumber; float focusDistance;")
[void]$sb.AppendLine("  float exposureEV100; float exposureComp; float shutterAngle;")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("static GenCamera g_camera = {")
[void]$sb.AppendLine("  $(F3 $cam.position), $(F3 $cam.target), $(F3 $cam.up),")
[void]$sb.AppendLine("  $(Num $cam.focalLengthMm), $(Num $cam.sensorHeightMm), $(Num $cam.fNumber), $(Num $cam.focusDistance),")
[void]$sb.AppendLine("  $(Num $cam.exposureEV100), $(Num $cam.exposureComp), $(Num $cam.shutterAngle)")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("struct GenEnvironment {")
[void]$sb.AppendLine("  float3 rayleighScattering; float mieScattering; float mieExtinction; float mieAnisotropy;")
[void]$sb.AppendLine("  float3 sunDirection; float sunIntensity; int steps;")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("static GenEnvironment g_environment = {")
[void]$sb.AppendLine("  $(F3 $env.rayleighScattering), $(Num $env.mieScattering), $(Num $env.mieExtinction), $(Num $env.mieAnisotropy),")
[void]$sb.AppendLine("  $(F3 $env.sunDirection), $(Num $env.sunIntensity), $([int]$env.steps)")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("struct GenVolume { float density; float extinctionScale; float heightScale; float anisotropy; float3 color; };")
[void]$sb.AppendLine("static GenVolume g_volume = {")
[void]$sb.AppendLine("  $(Num $vol.density), $(Num $vol.extinctionScale), $(Num $vol.heightScale), $(Num $vol.anisotropy), $(F3 $vol.color)")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("static float g_time = $(Num $anim.time);")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#endif")

Set-Content -LiteralPath $Out -Value $sb.ToString() -Encoding UTF8
Write-Host "wrote $Out ($($root.objects.Count) objects, $($root.lights.Count) lights, volume '$($vol.type)')"
