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
  foreach ($f in @("albedo", "metal", "rough", "emission", "emissionStrength", "transmission", "ior", "absorption", "scatter", "subsurface", "leafTransmission","clearcoat","clearcoatRoughness","wetness", "pattern", "textureScale", "textureMaps")) {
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
  foreach ($key in @("leafTransmission","clearcoat","clearcoatRoughness","wetness")) {
    if ($null -eq $resolved[$key]) { $resolved[$key] = if ($key -eq 'clearcoatRoughness') { 0.12 } else { 0.0 } }
  }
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
  $patternTypeMap = @{ "none" = 0; "wood" = 1; "sand" = 2; "stone" = 3; "tile" = 4 }
  $pat = if ($resolved.ContainsKey("pattern") -and $null -ne $resolved["pattern"]) { [string]$resolved["pattern"] } else { "none" }
  if (-not $patternTypeMap.ContainsKey($pat)) { throw "material '$name': unknown pattern '$pat'" }
  $resolved["pattern"] = $patternTypeMap[$pat]
  return $resolved
}

$objectTypeMap = @{ "sphere" = 0; "box" = 1; "plane" = 2; "ocean" = 3 }
$lightTypeMap = @{ "sun" = 0; "point" = 1; "ambient" = 2 }

$materialNames = @($root.materials.PSObject.Properties.Name)
# Wind amplitudes are horizontal displacements in meters. Each material
# uses a height ramp, or V=1 at the fixed base of a glTF cutout card.
$wind = $root.wind
$windOn = $null -ne $wind -and $wind.enabled -ne $false
$windBounds = [double[]]::new($materialNames.Count)
$windRows = for ($j=0; $j -lt $materialNames.Count; ++$j) {
  $m = $root.materials.PSObject.Properties[$materialNames[$j]].Value
  $amplitude = if ($windOn) { [double]$m.windAmplitude } else { 0.0 }
  $height = if ($null -ne $m.windHeight) { [double]$m.windHeight } else { 1.0 }
  if ($amplitude -lt 0 -or $height -le 0) { throw "Invalid wind amplitude or height for $($materialNames[$j])" }
  if ($amplitude -gt 0 -and $m.emissionStrength -gt 0) { throw "Wind requires non-emissive geometry" }
  $windBounds[$j] = $amplitude
  "float4($(Num $amplitude),$(Num $m.windBase),$(Num (1.0/$height)),$([int][bool]$m.windUseUV))"
}
$windOn = $windOn -and ($windBounds -gt 0).Count -gt 0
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
      if ($windBounds[$mi] -gt 0 -and $root.materials.PSObject.Properties[$o.material].Value.windUseUV -and !$t.hasUV) {
        throw "Wind card '$asset' requires TEXCOORD_0"
      }
      if ($root.materials.PSObject.Properties[$o.material].Value.emissionMap -and !$t.hasUV) {
        throw "mesh '$asset' needs TEXCOORD_0 for emissionMap"
      }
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
    if ($root.displacedSwells -and ($waveScale -le 0 -or $chop -le 0)) { throw "Displaced swells require positive waveScale and choppiness" }
    # Ocean size.xy hold phase warp and the opt-out flag for the artistic rim.
    $warp = if ($null -ne $o.waveWarp) { Num $o.waveWarp } else { "0" }
    $noRim = if ($o.rimLight -eq $false) { 1 } else { 0 }
    $objectLines.Add("  { 3, $center, float3($warp,$noRim,$(Num $waveScale)), $(Num $chop), float3(0,1,0), $mi }")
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
  if ($windBounds[$t.material] -gt 0) {
    # Bound all shutter times, including a small float rounding margin.
    $pad = $windBounds[$t.material] + 0.0001
    $script:TriMinX[$i] -= $pad; $script:TriMaxX[$i] += $pad
    $script:TriMinZ[$i] -= $pad; $script:TriMaxZ[$i] += $pad
  }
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

$hasTransmissive = $false
$hasSubsurface = $false
$hasLeafTransmission = $false
$hasSphereLights = $false
$hasMeshLights = $false
$hasNormalMaps = $false
$usesAtlas = $false
$lightLuma = @()
$emissionArgs = @()
$materialLines = New-Object System.Collections.Generic.List[string]
foreach ($p in $root.materials.PSObject.Properties) {
  $m = Resolve-SceneMaterial $p.Value $p.Name
  if ([double]$m.leafTransmission -gt 0) { $hasLeafTransmission = $true }
  if ([double]$m.transmission -gt 0) { $hasTransmissive = $true }
  if (@($m.subsurface | Where-Object { [double]$_ -gt 0 }).Count) { $hasSubsurface = $true }
  if ($m.textureMaps -and $m.textureScale -gt 0) { $usesAtlas = $true }
  if ($m.textureMaps -band 2) { $hasNormalMaps = $true }
  $lum = (0.2126*$m.emission[0] + 0.7152*$m.emission[1] + 0.0722*$m.emission[2]) * $m.emissionStrength
  if ($p.Value.emissionMap) {
    $path = [IO.Path]::Combine($sceneDir,$p.Value.emissionMap)
    $emissionArgs += @('--emission', [string]$lightLuma.Count, $path)
    foreach ($channel in $m.emission) {
      $emissionArgs += ([double]$channel * $m.emissionStrength).ToString("R", [Globalization.CultureInfo]::InvariantCulture)
    }
  }
  $lightLuma += $lum.ToString("R", [Globalization.CultureInfo]::InvariantCulture)
  if ($m.emissionStrength -gt 0) {
    foreach ($obj in $root.objects) {
      if ($obj.type -eq 'mesh' -and $obj.material -eq $p.Name) { $hasMeshLights = $true }
      if ($obj.type -eq 'sphere' -and $obj.material -eq $p.Name) { $hasSphereLights = $true }
    }
  }
  $materialLines.Add("  { $(F3 $m.albedo), $(Num $m.metal), $(Num $m.rough), $(F3 $m.emission), $(Num $m.emissionStrength), $(Num $m.transmission), $(Num $m.ior), $(F3 $m.absorption), $(F3 $m.scatter), $(F3 $m.subsurface), $($m.pattern), $(Num $m.textureScale), $($m.textureMaps), float4($(Num $m.leafTransmission), $(Num $m.clearcoat), $(Num $m.clearcoatRoughness), $(Num $m.wetness)) }")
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
if ($windOn) {
  $dir = @($wind.direction)
  if ($dir.Count -ne 2 -or ([Math]::Abs([double]$dir[0])+[Math]::Abs([double]$dir[1])) -lt 1e-5 -or
      $wind.frequency -le 0 -or $wind.wavelength -le 0) { throw 'Wind needs an XZ direction and positive frequency and wavelength' }
  [void]$sb.AppendLine("#define WIND_DEFORMATION")
  if ($wind.motionVectors -ne $false) { [void]$sb.AppendLine("#define WIND_MOTION") }
  [void]$sb.AppendLine("static const float4 windField = float4($(Num $dir[0]),$(Num $dir[1]),$(Num $wind.frequency),$(Num $wind.wavelength));")
  [void]$sb.AppendLine("static const float4 windMaterial[] = { $($windRows -join ',') };")
}
$hasMask = $false
$masks = foreach ($entry in $root.materials.PSObject.Properties) {
  $mat = $entry.Value
  if ($null -eq $mat.alphaCutoff) { "float3(1,-1,0)" }
  else {
    $hasMask = $true
    $factor = if ($null -ne $mat.alphaFactor) { [double]$mat.alphaFactor } else { 1.0 }
    if ($factor -lt 0 -or $factor -gt 1 -or [double]$mat.alphaCutoff -lt 0) { throw 'Invalid alpha mask' }
    $last = if ($null -eq $mat.alphaMaxLod) { 31 } else { [Math]::Max(0,[int]$mat.alphaMaxLod) }
    "float3($(Num $factor),$(Num $mat.alphaCutoff),$last)"
  }
}
if ($hasMask) {
  [void]$sb.AppendLine("#define GLTF_ALPHA_MASK")
  if ($root.alphaCoverageMips -ne $false) {
    $widthScale = if ($null -ne $root.alphaFilterWidth) { [double]$root.alphaFilterWidth } else { 0.5 }
    if ($widthScale -le 0 -or $widthScale -gt 4) { throw 'alphaFilterWidth must be in (0,4]' }
    [void]$sb.AppendLine("#define ALPHA_COVERAGE_MIPS $(Num $widthScale)")
  }
  if ($root.foliageTAA -ne $false) { [void]$sb.AppendLine("#define FOLIAGE_TAA") }
  [void]$sb.AppendLine("static const float3 pbr_alpha[] = { $($masks -join ',') };")
}
if ($root.gltfAtlas) {
  $aniso = if ($null -eq $root.maxAnisotropy) { 8 } else { [int]$root.maxAnisotropy }
  if ($aniso -lt 1 -or $aniso -gt 16 -or ($null -ne $root.maxAnisotropy -and $root.maxAnisotropy -ne $aniso)) {
    throw 'maxAnisotropy must be an integer in 1..16'
  }
  [void]$sb.AppendLine("#define PBR_MAX_ANISO $aniso")
  if ($hasNormalMaps -or $root.textureAtlas) { throw "glTF and legacy atlases cannot share t3" }
  $atlas = $root.gltfAtlas
  [void]$sb.AppendLine("#define GLTF_PBR_MAPS")
  foreach ($table in @("textures", "rects")) {
    $rows = foreach ($row in $atlas.$table) {
      if ($row.Count -ne 4) { throw "Invalid glTF atlas $table" }
      $v = [int[]]$row
      if ($table -eq "rects") {
        if ($v[0] -lt 0 -or $v[1] -lt 0 -or $v[2] -le 0 -or $v[3] -le 0 -or
            $v[0]+$v[2] -gt $atlas.width -or $v[1]+$v[3] -gt $atlas.height) { throw "Invalid atlas rectangle" }
      } elseif ($v[0] -lt 0 -or $v[1] -lt 1 -or $v[0]+$v[1] -gt $atlas.rects.Count) { throw "Invalid mip span" }
      "int4($($v -join ','))"
    }
    [void]$sb.AppendLine("static const int4 pbr_$table[] = { $($rows -join ',') };")
  }
  $gltfNormals = $false
  $bindings = foreach ($entry in $root.materials.PSObject.Properties) {
    $mat = $entry.Value
    $slots = [int[]]@(-1,-1,-1,-1,-1,-1,-1,-1)
    if ($null -ne $mat.gltfMaps) { $slots = [int[]]$mat.gltfMaps }
    if ($slots.Count -ne 8 -or ($slots | Where-Object { $_ -lt -1 -or $_ -ge $atlas.textures.Count }).Count) { throw "Invalid glTF map indices" }
    if ($slots[1] -ge 0 -and $root.specularAA -ne $false) { $gltfNormals = $true }
    $normal = if ($null -ne $mat.normalScale) { Num $mat.normalScale } else { '1.0' }
    $ao = if ($null -ne $mat.occlusionStrength) { Num $mat.occlusionStrength } else { '1.0' }
    "{ int4($($slots[0..3] -join ',')), int4($($slots[4..7] -join ',')), float2($normal,$ao) }"
  }
  if ($gltfNormals) { [void]$sb.AppendLine("#define GLTF_NORMAL_AA") }
  [void]$sb.AppendLine("struct PbrBinding { int4 surface; int4 layers; float2 strength; };")
  [void]$sb.AppendLine("static const PbrBinding pbr_bindings[] = { $($bindings -join ',') };")
}
if ($usesAtlas) { [void]$sb.AppendLine("#define HAS_MATERIAL_ATLAS") }
if ($hasNormalMaps) { [void]$sb.AppendLine("#define HAS_ATLAS_NORMALS") }
if ($root.specularAA -ne $false) {
  if ($hasNormalMaps) { [void]$sb.AppendLine("#define SPECULAR_NORMAL_AA") }
  if ($root.objects.type -contains 'ocean') { [void]$sb.AppendLine("#define SPECULAR_OCEAN_AA") }
}
$ellipticEmission = $emissionArgs.Count -and $root.emissionRayCone -ne $false -and
                    $root.emissionAnisotropy -ne $false -and (!$root.emissionFilter -or $root.emissionFilter -eq 'trilinear')
if (($ellipticEmission -or $root.specularAA -ne $false) -and $root.emissionNormalDerivatives -ne $false) {
  if ($root.objects.type -contains 'ocean') { [void]$sb.AppendLine("#define FOOTPRINT_OCEAN") }
  if ($hasNormalMaps) { [void]$sb.AppendLine("#define FOOTPRINT_NORMAL_MAP") }
}
if ($hasMeshLights -or $env.map -or $emissionArgs.Count) {
  $tableArgs = @($MeshOut, '--luma', ($lightLuma -join ',')) + $emissionArgs
  if ($emissionArgs.Count -and $root.emissionRayCone -ne $false) {
    [void]$sb.AppendLine("#define EMISSION_RAY_CONE")
    if ($ellipticEmission) { [void]$sb.AppendLine("#define EMISSION_ELLIPSE") }
  }
  if ($root.emissionFilter) { $tableArgs += @('--filter', [string]$root.emissionFilter) }
  if ($env.map) { $tableArgs += @('--map', ([IO.Path]::Combine($sceneDir,$env.map))) }
  $defines = & python "$PSScriptRoot/light_tables.py" @tableArgs
  if ($LASTEXITCODE) { throw "Failed to build light tables" }
  foreach ($line in $defines) { [void]$sb.AppendLine($line) }
}
if ($env.importanceSampling -or $env.map) { [void]$sb.AppendLine("#define SAMPLE_ENVIRONMENT") }
if (!$hasTransmissive) { [void]$sb.AppendLine("#define NO_DIELECTRIC_PATHS") }
if ($hasSubsurface) { [void]$sb.AppendLine("#define HAS_SUBSURFACE_PATHS") }
if ($hasLeafTransmission) { [void]$sb.AppendLine("#define HAS_LEAF_TRANSMISSION") }
if ($hasSphereLights) { [void]$sb.AppendLine("#define HAS_SPHERE_LIGHTS") }
if ($root.displacedSwells -eq $true) { [void]$sb.AppendLine("#define DISPLACED_SWELLS") }
if ($root.whitecaps -eq $false) { [void]$sb.AppendLine("#define DISABLE_WHITECAPS") }
if ($null -ne $root.photonMap) {
  $pm = $root.photonMap
  if ($null -ne $pm.center) {
    if ($pm.center.Count -ne 3) { throw "photonMap.center requires three coordinates" }
    [void]$sb.AppendLine("#define PHOTON_CENTER $(F3 $pm.center)")
  }
  if ($pm.halfExtent.Count -ne 3 -or ($pm.halfExtent | Measure-Object -Minimum).Minimum -le 0 -or
      $pm.emissionWidth -le 0 -or $pm.gain -le 0 -or $pm.maxSunFraction -le 0) {
    throw "photonMap requires three positive half extents and positive emissionWidth, gain and maxSunFraction"
  }
  [void]$sb.AppendLine("#define PHOTON_HALF $(F3 $pm.halfExtent)")
  [void]$sb.AppendLine("#define PHOTON_ORIGIN_SIZE $(Num $pm.emissionWidth)")
  [void]$sb.AppendLine("#define CAUSTIC_GAIN $(Num $pm.gain)")
  [void]$sb.AppendLine("#define CAUSTIC_MAX_FRACTION $(Num $pm.maxSunFraction)")
}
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
$moving = @($root.objects | Where-Object { $null -ne $_.velocity })
if ($moving.Count) {
  foreach ($obj in $moving) {
    if ($obj.type -notin 'box','sphere' -or $obj.velocity.Count -ne 3) {
      throw 'Object velocity requires a sphere or box and three components in m/s.'
    }
  }
  $speeds = foreach ($obj in $root.objects) {
    if ($obj.type -eq 'mesh') { continue }
    if ($null -ne $obj.velocity) { F3 $obj.velocity } else { 'float3(0,0,0)' }
  }
  [void]$sb.AppendLine("#define OBJECT_VELOCITY")
  [void]$sb.AppendLine("static const float3 g_objectVelocity[GEN_OBJECT_COUNT] = { $($speeds -join ',') };")
}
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
[void]$sb.AppendLine("// float4/int4 members keep DXIL and SPIR-V layouts identical (160 / 48 bytes).")
[void]$sb.AppendLine("struct GenTriangleData {")
[void]$sb.AppendLine("  float4 p0; float4 p1; float4 p2;")
[void]$sb.AppendLine("  float4 n0; float4 n1; float4 n2;")
[void]$sb.AppendLine("  float4 uv0; float4 uv1; float4 uv2;")
[void]$sb.AppendLine("  int4 material; // x index, yz asfloat: emitter CDF and area PDF")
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
[void]$sb.AppendLine("#define GEN_SURFACE_LAYERS")
[void]$sb.AppendLine("struct GenMaterial { float3 albedo; float metal; float rough; float3 emission; float emissionStrength; float transmission; float ior; float3 absorption; float3 scatter; float3 subsurface; int pattern; float textureScale; int textureMaps; float4 layers; };")
[void]$sb.AppendLine("static GenMaterial g_materials[GEN_MATERIAL_COUNT] = {")
[void]$sb.AppendLine(($materialLines -join ",`n"))
[void]$sb.AppendLine("};")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("#define GEN_LIGHT_COUNT $($root.lights.Count)")
foreach ($kind in @('sun','ambient','point')) {
  $first = -1
  for ($i=0; $i -lt $root.lights.Count; ++$i) {
    if ($root.lights[$i].type -eq $kind) { $first = $i; break }
  }
  [void]$sb.AppendLine("#define GEN_FIRST_$($kind.ToUpperInvariant()) ($first)")
}
$pointIds = @(for ($i=0; $i -lt $root.lights.Count; ++$i) { if ($root.lights[$i].type -eq 'point') { $i } })
$otherIds = @(for ($i=0; $i -lt $root.lights.Count; ++$i) { if ($root.lights[$i].type -ne 'point') { $i } })
[void]$sb.AppendLine("#define GEN_POINT_COUNT $($pointIds.Count)")
[void]$sb.AppendLine("#define GEN_OTHER_COUNT $($otherIds.Count)")
if ($pointIds.Count) { [void]$sb.AppendLine("static const int pointIds[GEN_POINT_COUNT] = { $($pointIds -join ',') };") }
if ($otherIds.Count) { [void]$sb.AppendLine("static const int otherIds[GEN_OTHER_COUNT] = { $($otherIds -join ',') };") }
[void]$sb.AppendLine("struct GenLight {")
[void]$sb.AppendLine("  int type; // 0 sun, 1 point, 2 ambient")
[void]$sb.AppendLine("  float3 direction; // sun")
[void]$sb.AppendLine("  float3 position; // point")
[void]$sb.AppendLine("  float3 color;")
[void]$sb.AppendLine("  float intensity;")
[void]$sb.AppendLine("  float angularRadius; // sun")
[void]$sb.AppendLine("  float radius; // point (area lights not supported yet)")
[void]$sb.AppendLine("};")
if ($lightLines.Count) {
  [void]$sb.AppendLine("static GenLight g_lights[GEN_LIGHT_COUNT] = {")
  [void]$sb.AppendLine(($lightLines -join ",`n"))
  [void]$sb.AppendLine("};")
} else {
  # Mesh and environment proposals need no analytic lights. HLSL forbids zero-sized arrays.
  [void]$sb.AppendLine("static GenLight g_lights[1] = { (GenLight)0 };")
}
[void]$sb.AppendLine("")
[void]$sb.AppendLine("struct GenCamera {")
[void]$sb.AppendLine("  float3 position; float3 target; float3 up;")
[void]$sb.AppendLine("  float focalLengthMm; float sensorHeightMm; float fNumber; float focusDistance;")
[void]$sb.AppendLine("  float exposureEV100; float exposureComp; float shutterAngle;")
[void]$sb.AppendLine("};")
if ($null -ne $cam.velocity) { [void]$sb.AppendLine("#define CAMERA_VELOCITY $(F3 $cam.velocity)") }
if ($null -ne $cam.move) {
  $move = $cam.move
  $axis = @(0,0,0)
  if ($null -ne $move.rotationDeg) { $axis = @($move.rotationDeg) }
  if ($axis.Count -ne 3) { throw 'camera.move.rotationDeg must have three components.' }
  foreach ($value in ($axis + @($move.start,$move.duration))) {
    if (![double]::IsFinite([double]$value)) { throw 'Camera motion must be finite.' }
  }
  if ([double]$move.duration -lt 0.00001) { throw 'camera.move.duration must be positive in seconds.' }
  $lens = foreach ($field in 'focalLengthMm','focusDistance','fNumber') {
    $v = if ($null -eq $move.$field) { $cam.$field } else { $move.$field }
    if (![double]::IsFinite([double]$v) -or [double]$v -lt 0.001) { throw "Invalid camera.move.$field" }
    [double]$v
  }
  [void]$sb.AppendLine("#define CAMERA_MOVE")
  [void]$sb.AppendLine("#define MOVE_RANGE float2($(Num $move.start), $(Num $move.duration))")
  [void]$sb.AppendLine("#define MOVE_ROTATION $(F3 $axis)")
  [void]$sb.AppendLine("#define MOVE_LENS $(F3 $lens)")
}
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
