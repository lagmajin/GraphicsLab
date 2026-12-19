param(
  [string]$Scene = "scenes\still_life.json",
  [string]$Out = "shaders\examples\scene_generated.hlsl",
  [string]$MeshOut = ""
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
  foreach ($f in @("albedo", "metal", "rough", "emission", "emissionStrength", "transmission", "ior", "absorption", "scatter", "subsurface", "pattern", "textureScale", "textureMaps")) {
    $v = Get-MaterialValue $m $f
    if ($null -ne $v) { $resolved[$f] = $v }
  }
  foreach ($f in @("albedo", "metal", "rough", "emission", "emissionStrength")) {
    if (-not $resolved.ContainsKey($f) -or $null -eq $resolved[$f]) {
      throw "material '$name': missing '$f' (set it inline or provide a materialx surfaceshader)"
    }
  }
  if (-not $resolved.ContainsKey("transmission") -or $null -eq $resolved["transmission"]) { $resolved["transmission"] = 0.0 }
  if (-not $resolved.ContainsKey("ior") -or $null -eq $resolved["ior"]) { $resolved["ior"] = 1.5 }
  if (-not $resolved.ContainsKey("absorption") -or $null -eq $resolved["absorption"]) { $resolved["absorption"] = @(0.0, 0.0, 0.0) }
  if (-not $resolved.ContainsKey("scatter") -or $null -eq $resolved["scatter"]) { $resolved["scatter"] = @(0.0, 0.0, 0.0) }
  if (-not $resolved.ContainsKey("subsurface") -or $null -eq $resolved["subsurface"]) { $resolved["subsurface"] = @(0.0, 0.0, 0.0) }
  if (-not $resolved.ContainsKey("textureScale") -or $null -eq $resolved["textureScale"]) { $resolved["textureScale"] = 0.0 }
  $mapBits = @{ "color" = 1; "normal" = 2; "rough" = 4 }
  $mapMask = 0
  if ($resolved.ContainsKey("textureMaps") -and $null -ne $resolved["textureMaps"]) {
    foreach ($tok in ([string]$resolved["textureMaps"]).Split(",")) {
      $t = $tok.Trim()
      if ($t -eq "") { continue }
      if (-not $mapBits.ContainsKey($t)) { throw "material '$name': unknown texture map '$t'" }
      $mapMask = $mapMask -bor $mapBits[$t]
    }
  }
  $resolved["textureMaps"] = $mapMask
  $patternTypeMap = @{ "none" = 0; "wood" = 1; "sand" = 2; "stone" = 3 }
  $pat = if ($resolved.ContainsKey("pattern") -and $null -ne $resolved["pattern"]) { [string]$resolved["pattern"] } else { "none" }
  if (-not $patternTypeMap.ContainsKey($pat)) { throw "material '$name': unknown pattern '$pat'" }
  $resolved["pattern"] = $patternTypeMap[$pat]
  return $resolved
}

$objectTypeMap = @{ "sphere" = 0; "box" = 1; "plane" = 2; "ocean" = 3 }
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
  for ($k = 0; $k -lt $count; ++$k) {
    $ti = $indices[$k]
    $tminX = $script:TriMinX[$ti]; $tminY = $script:TriMinY[$ti]; $tminZ = $script:TriMinZ[$ti]
    $tmaxX = $script:TriMaxX[$ti]; $tmaxY = $script:TriMaxY[$ti]; $tmaxZ = $script:TriMaxZ[$ti]
    if ($tminX -lt $minX) { $minX = $tminX }; if ($tmaxX -gt $maxX) { $maxX = $tmaxX }
    if ($tminY -lt $minY) { $minY = $tminY }; if ($tmaxY -gt $maxY) { $maxY = $tmaxY }
    if ($tminZ -lt $minZ) { $minZ = $tminZ }; if ($tmaxZ -gt $maxZ) { $maxZ = $tmaxZ }
    $cx = $script:CenX[$ti]; $cy = $script:CenY[$ti]; $cz = $script:CenZ[$ti]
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
    for ($k = 0; $k -lt $count; ++$k) { $script:OrderedTris.Add($script:AllTris[$indices[$k]]) }
    return $nodeIndex
  }
  $ex = $cmaxX - $cminX; $ey = $cmaxY - $cminY; $ez = $cmaxZ - $cminZ
  $axis = 0
  if ($ey -gt $ex -and $ey -ge $ez) { $axis = 1 } elseif ($ez -gt $ex -and $ez -gt $ey) { $axis = 2 }
  $keys = [double[]]::new($count)
  $order = [int[]]::new($count)
  for ($k = 0; $k -lt $count; ++$k) {
    $ti = $indices[$k]
    $order[$k] = $ti
    $keys[$k] = if ($axis -eq 0) { $script:CenX[$ti] } elseif ($axis -eq 1) { $script:CenY[$ti] } else { $script:CenZ[$ti] }
  }
  [Array]::Sort($keys, $order)
  $mid = [int]($count / 2)
  $leftIdx = [int[]]::new($mid)
  [Array]::Copy($order, 0, $leftIdx, 0, $mid)
  $rightIdx = [int[]]::new($count - $mid)
  [Array]::Copy($order, $mid, $rightIdx, 0, $count - $mid)
  $left = Build-BvhNode $leftIdx
  $right = Build-BvhNode $rightIdx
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
      $script:AllTris.Add([pscustomobject]@{ p0 = $t.p0; p1 = $t.p1; p2 = $t.p2; n0 = $t.n0; n1 = $t.n1; n2 = $t.n2; u0 = $t.u0; u1 = $t.u1; u2 = $t.u2; material = $mi })
    }
    continue
  }
  if (-not $objectTypeMap.ContainsKey($type)) { throw "unsupported object type '$type' in object $($o.name); supported: sphere/box/plane/ocean/mesh" }
  $center = F3 $o.center
  if ($type -eq "sphere") {
    $objectLines.Add("  { $($objectTypeMap[$type]), $center, float3(0,0,0), $(Num $o.radius), float3(0,1,0), $mi }")
  } elseif ($type -eq "box") {
    $objectLines.Add("  { $($objectTypeMap[$type]), $center, $(F3 $o.size), 0, float3(0,1,0), $mi }")
  } elseif ($type -eq "ocean") {
    # Ocean carries waveScale in size.z and choppiness in radius (both default 1).
    $waveScale = if ($null -ne $o.waveScale) { [double]$o.waveScale } else { 1.0 }
    $chop = if ($null -ne $o.choppiness) { [double]$o.choppiness } else { 1.0 }
    $objectLines.Add("  { 3, $center, float3(0,0,$(Num $waveScale)), $(Num $chop), float3(0,1,0), $mi }")
  } else {
    $objectLines.Add("  { $($objectTypeMap[$type]), $center, $(F3 $o.size), 0, $(F3 $o.normal), $mi }")
  }
}

$triTotal = $script:AllTris.Count
$script:TriMinX = [double[]]::new($triTotal); $script:TriMinY = [double[]]::new($triTotal); $script:TriMinZ = [double[]]::new($triTotal)
$script:TriMaxX = [double[]]::new($triTotal); $script:TriMaxY = [double[]]::new($triTotal); $script:TriMaxZ = [double[]]::new($triTotal)
$script:CenX = [double[]]::new($triTotal); $script:CenY = [double[]]::new($triTotal); $script:CenZ = [double[]]::new($triTotal)
for ($i = 0; $i -lt $triTotal; ++$i) {
  $t = $script:AllTris[$i]
  $x0 = [double]$t.p0[0]; $y0 = [double]$t.p0[1]; $z0 = [double]$t.p0[2]
  $x1 = [double]$t.p1[0]; $y1 = [double]$t.p1[1]; $z1 = [double]$t.p1[2]
  $x2 = [double]$t.p2[0]; $y2 = [double]$t.p2[1]; $z2 = [double]$t.p2[2]
  $script:TriMinX[$i] = [Math]::Min($x0, [Math]::Min($x1, $x2)); $script:TriMaxX[$i] = [Math]::Max($x0, [Math]::Max($x1, $x2))
  $script:TriMinY[$i] = [Math]::Min($y0, [Math]::Min($y1, $y2)); $script:TriMaxY[$i] = [Math]::Max($y0, [Math]::Max($y1, $y2))
  $script:TriMinZ[$i] = [Math]::Min($z0, [Math]::Min($z1, $z2)); $script:TriMaxZ[$i] = [Math]::Max($z0, [Math]::Max($z1, $z2))
  $script:CenX[$i] = ($x0 + $x1 + $x2) / 3.0
  $script:CenY[$i] = ($y0 + $y1 + $y2) / 3.0
  $script:CenZ[$i] = ($z0 + $z1 + $z2) / 3.0
}
if ($triTotal -gt 0) {
  $allIdx = [int[]]@(0..($triTotal - 1))
  $null = Build-BvhNode $allIdx
}
$triangleCount = $script:OrderedTris.Count
$bvhNodeCount = $script:BvhNodes.Count

# GPU geometry binary (StructuredBuffers t5/t6). Layout matches GenTriangleData
# (9 x float4 + int4 = 160 bytes) and GenBvhNodeData (2 x float4 + int4 = 48 bytes).
if ([string]::IsNullOrWhiteSpace($MeshOut)) { $MeshOut = [IO.Path]::ChangeExtension($Out, ".bin") }
$meshFs = [IO.File]::Open($MeshOut, [IO.FileMode]::Create)
$bw = New-Object IO.BinaryWriter($meshFs)
try {
  $bw.Write([byte[]](0x53, 0x4C, 0x4D, 0x31)) # "SLM1"
  $bw.Write([uint32]1)
  $bw.Write([uint32]$triangleCount)
  $bw.Write([uint32]$bvhNodeCount)
  foreach ($t in $script:OrderedTris) {
    foreach ($p in @($t.p0, $t.p1, $t.p2, $t.n0, $t.n1, $t.n2)) {
      $a = @($p)
      $bw.Write([single]$a[0]); $bw.Write([single]$a[1]); $bw.Write([single]$a[2]); $bw.Write([single]0)
    }
    foreach ($uv in @($t.u0, $t.u1, $t.u2)) {
      $a = @($uv)
      $bw.Write([single]$a[0]); $bw.Write([single]$a[1]); $bw.Write([single]0); $bw.Write([single]0)
    }
    $bw.Write([int32]$t.material); $bw.Write([int32]0); $bw.Write([int32]0); $bw.Write([int32]0)
  }
  foreach ($n in $script:BvhNodes) {
    foreach ($p in @($n.bmin, $n.bmax)) {
      $a = @($p)
      $bw.Write([single]$a[0]); $bw.Write([single]$a[1]); $bw.Write([single]$a[2]); $bw.Write([single]0)
    }
    $bw.Write([int32]$n.left); $bw.Write([int32]$n.right); $bw.Write([int32]$n.first); $bw.Write([int32]$n.count)
  }
} finally {
  $bw.Dispose()
}

$materialLines = New-Object System.Collections.Generic.List[string]
foreach ($p in $root.materials.PSObject.Properties) {
  $m = Resolve-SceneMaterial $p.Value $p.Name
  $materialLines.Add("  { $(F3 $m.albedo), $(Num $m.metal), $(Num $m.rough), $(F3 $m.emission), $(Num $m.emissionStrength), $(Num $m.transmission), $(Num $m.ior), $(F3 $m.absorption), $(F3 $m.scatter), $(F3 $m.subsurface), $($m.pattern), $(Num $m.textureScale), $($m.textureMaps) }")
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
[void]$sb.AppendLine("  int type; // 0 sphere, 1 box (full size; shader halves), 2 plane (full size; shader halves), 3 ocean")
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
[void]$sb.AppendLine("#define GEN_TRIANGLE_COUNT $triangleCount")
[void]$sb.AppendLine("struct GenTriangle {")
[void]$sb.AppendLine("  float3 p0; float3 p1; float3 p2;")
[void]$sb.AppendLine("  float3 n0; float3 n1; float3 n2;")
[void]$sb.AppendLine("  float2 uv0; float2 uv1; float2 uv2;")
[void]$sb.AppendLine("  int material;")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("#define GEN_BVH_NODE_COUNT $bvhNodeCount")
[void]$sb.AppendLine("struct GenBvhNode {")
[void]$sb.AppendLine("  float3 bmin; float3 bmax;")
[void]$sb.AppendLine("  int left; int right; int first; int count; // count > 0: leaf")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("// Geometry lives in StructuredBuffers (scene_generated.bin, loaded by the harness).")
[void]$sb.AppendLine("// float4/int4 members keep DXIL and SPIR-V layouts identical (112 / 48 bytes).")
[void]$sb.AppendLine("struct GenTriangleData {")
[void]$sb.AppendLine("  float4 p0; float4 p1; float4 p2;")
[void]$sb.AppendLine("  float4 n0; float4 n1; float4 n2;")
[void]$sb.AppendLine("  float4 uv0; float4 uv1; float4 uv2;")
[void]$sb.AppendLine("  int4 material; // x = material index")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("struct GenBvhNodeData {")
[void]$sb.AppendLine("  float4 bmin; float4 bmax;")
[void]$sb.AppendLine("  int4 links; // left, right, first, count")
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("StructuredBuffer<GenTriangleData> g_sceneTriangles : register(t5);")
[void]$sb.AppendLine("StructuredBuffer<GenBvhNodeData> g_sceneBvh : register(t6);")
[void]$sb.AppendLine("GenTriangle loadGenTriangle(int i) {")
[void]$sb.AppendLine("  GenTriangleData d = g_sceneTriangles[i];")
[void]$sb.AppendLine("  GenTriangle t;")
[void]$sb.AppendLine("  t.p0 = d.p0.xyz; t.p1 = d.p1.xyz; t.p2 = d.p2.xyz;")
[void]$sb.AppendLine("  t.n0 = d.n0.xyz; t.n1 = d.n1.xyz; t.n2 = d.n2.xyz;")
[void]$sb.AppendLine("  t.uv0 = d.uv0.xy; t.uv1 = d.uv1.xy; t.uv2 = d.uv2.xy;")
[void]$sb.AppendLine("  t.material = d.material.x;")
[void]$sb.AppendLine("  return t;")
[void]$sb.AppendLine("}")
[void]$sb.AppendLine("GenBvhNode loadGenBvhNode(int i) {")
[void]$sb.AppendLine("  GenBvhNodeData d = g_sceneBvh[i];")
[void]$sb.AppendLine("  GenBvhNode n;")
[void]$sb.AppendLine("  n.bmin = d.bmin.xyz; n.bmax = d.bmax.xyz;")
[void]$sb.AppendLine("  n.left = d.links.x; n.right = d.links.y; n.first = d.links.z; n.count = d.links.w;")
[void]$sb.AppendLine("  return n;")
[void]$sb.AppendLine("}")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_MATERIAL_COUNT $(@($root.materials.PSObject.Properties).Count)")
[void]$sb.AppendLine("struct GenMaterial { float3 albedo; float metal; float rough; float3 emission; float emissionStrength; float transmission; float ior; float3 absorption; float3 scatter; float3 subsurface; int pattern; float textureScale; int textureMaps; };")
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
# Previous-frame camera for motion vectors: an optional previousCamera in the
# scene JSON overrides individual fields; with no override it equals the camera
# (zero motion).
$prevCam = $cam
if ($null -ne $root.previousCamera) {
  $prevCam = $cam | Select-Object *
  foreach ($pr in $root.previousCamera.PSObject.Properties) {
    $prevCam | Add-Member -Force -NotePropertyName $pr.Name -NotePropertyValue $pr.Value
  }
}
[void]$sb.AppendLine("static GenCamera g_prevCamera = {")
[void]$sb.AppendLine("  $(F3 $prevCam.position), $(F3 $prevCam.target), $(F3 $prevCam.up),")
[void]$sb.AppendLine("  $(Num $prevCam.focalLengthMm), $(Num $prevCam.sensorHeightMm), $(Num $prevCam.fNumber), $(Num $prevCam.focusDistance),")
[void]$sb.AppendLine("  $(Num $prevCam.exposureEV100), $(Num $prevCam.exposureComp), $(Num $prevCam.shutterAngle)")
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
Write-Host "wrote $MeshOut ($triangleCount triangles, $bvhNodeCount BVH nodes)"
