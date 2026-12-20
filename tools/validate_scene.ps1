param(
  [string]$Path = "scenes\still_life.json"
)

$errors = New-Object System.Collections.ArrayList
$warnings = New-Object System.Collections.ArrayList

function Add-Error($msg) { [void]$errors.Add($msg) }
function Add-Warning($msg) { [void]$warnings.Add($msg) }

function Assert-Vec3($value, $label) {
  if ($null -eq $value) { Add-Error "${label}: missing"; return $false }
  $arr = @($value)
  if ($arr.Count -ne 3) { Add-Error "${label}: expected 3 numbers, got $($arr.Count)"; return $false }
  foreach ($v in $arr) {
    if ($null -eq $v -or $v -is [string]) { Add-Error "${label}: expected numbers"; return $false }
    $d = 0.0
    if (-not [double]::TryParse([string]$v, [ref]$d)) { Add-Error "${label}: expected numbers"; return $false }
  }
  return $true
}

if (-not (Test-Path -LiteralPath $Path)) {
  Write-Error "scene not found: $Path"
  exit 2
}

try {
  $scene = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
} catch {
  Write-Error "invalid JSON: $($_.Exception.Message)"
  exit 2
}

if ($null -eq $scene.version) { Add-Error "missing version" } elseif ($scene.version -ne 1) { Add-Error "unsupported version: $($scene.version)" }
if ($null -eq $scene.units) { Add-Error "missing units" } else { Write-Host "units: $($scene.units)" }
if (-not (Assert-Vec3 $scene.up "up")) { }

if ($null -ne $scene.maxAnisotropy -and ($scene.maxAnisotropy -lt 1 -or $scene.maxAnisotropy -gt 16 -or
    [int]$scene.maxAnisotropy -ne $scene.maxAnisotropy)) { Add-Error 'maxAnisotropy must be an integer in 1..16' }
if ($null -ne $scene.alphaFilterWidth -and ($scene.alphaFilterWidth -le 0 -or $scene.alphaFilterWidth -gt 4)) {
  Add-Error 'alphaFilterWidth must be in (0,4]'
}
$windOn = $null -ne $scene.wind -and $scene.wind.enabled -ne $false
if ($windOn) {
  $dir = @($scene.wind.direction)
  if ($dir.Count -ne 2 -or [Math]::Abs([double]$dir[0])+[Math]::Abs([double]$dir[1]) -lt 1e-5) {
    Add-Error 'wind.direction requires a nonzero XZ vector'
  }
  if ($scene.wind.frequency -le 0 -or $scene.wind.wavelength -le 0) { Add-Error 'wind frequency and wavelength must be positive' }
}
$cam = $scene.camera
if ($null -eq $cam) { Add-Error "missing camera" } else {
  foreach ($f in @("position","target","up")) { if (-not (Assert-Vec3 $cam.$f "camera.$f")) { } }
  foreach ($f in @("focalLengthMm","sensorHeightMm","fNumber","focusDistance","exposureEV100","exposureComp","shutterAngle")) {
    if ($null -eq $cam.$f) { Add-Error "camera.${f}: missing" }
  }
  if ($null -ne $cam.velocity) { [void](Assert-Vec3 $cam.velocity "camera.velocity") }
  if ($null -ne $cam.fNumber -and [double]$cam.fNumber -le 0) { Add-Error "camera.fNumber must be > 0" }
}

# Optional previous-frame camera for motion vectors; fields fall back to camera.
$pcam = $scene.previousCamera
if ($null -ne $pcam) {
  foreach ($f in @("position","target","up")) { if ($null -ne $pcam.$f) { if (-not (Assert-Vec3 $pcam.$f "previousCamera.$f")) { } } }
  if ($null -ne $pcam.fNumber -and [double]$pcam.fNumber -le 0) { Add-Error "previousCamera.fNumber must be > 0" }
}

$env = $scene.environment
if ($null -eq $env) { Add-Error "missing environment" } else {
  if ($env.type -ne "atmosphere") { Add-Warning "environment.type is '$($env.type)'; the first renderer supports atmosphere" }
  foreach ($f in @("rayleighScattering","mieScattering","mieExtinction","mieAnisotropy","sunDirection","sunIntensity","steps")) {
    if ($null -eq $env.$f) { Add-Error "environment.${f}: missing" }
  }
  if (-not (Assert-Vec3 $env.sunDirection "environment.sunDirection")) { }
}

if ($null -ne $scene.specularAA -and $scene.specularAA -isnot [bool]) {
  Add-Error "specularAA must be a boolean"
}
if ($null -ne $scene.emissionNormalDerivatives -and $scene.emissionNormalDerivatives -isnot [bool]) {
  Add-Error "emissionNormalDerivatives must be a boolean"
}
if ($null -ne $scene.emissionAnisotropy -and $scene.emissionAnisotropy -isnot [bool]) {
  Add-Error "emissionAnisotropy must be a boolean"
}
if ($null -ne $scene.emissionRayCone -and $scene.emissionRayCone -isnot [bool]) {
  Add-Error "emissionRayCone must be a boolean"
}
if ($null -ne $scene.emissionFilter -and $scene.emissionFilter -cnotin @("nearest","bilinear","trilinear")) {
  Add-Error "emissionFilter must be nearest, bilinear or trilinear"
}
$sceneDir = Split-Path -Parent (Resolve-Path -LiteralPath $Path).Path
if ($null -ne $env.map) {
  if ($env.map -isnot [string] -or $env.map -notmatch '\.(hdr|exr)$') {
    Add-Error "environment.map expects an HDR or EXR path"
  } elseif (!(Test-Path -LiteralPath (Join-Path $sceneDir $env.map) -PathType Leaf)) {
    Add-Error "environment.map not found: $($env.map)"
  }
}
if ($null -ne $env.importanceSampling -and $env.importanceSampling -isnot [bool]) {
  Add-Error "environment.importanceSampling expects a boolean"
}
$mtlxTool = Join-Path $PSScriptRoot "mtlx_material.ps1"
$gltfTool = Join-Path $PSScriptRoot "gltf_mesh.ps1"

function Resolve-ValidatedMaterial($m, [string]$label) {
  $fields = @{}
  if ($null -ne $m.materialx) {
    $rel = [string]$m.materialx
    $mxPath = Join-Path $sceneDir $rel
    if (-not (Test-Path -LiteralPath $mxPath)) {
      Add-Error "${label}.materialx: file not found: $rel"
    } else {
      try {
        $mx = & $mtlxTool -Path $mxPath -Object
        foreach ($w in @($mx.warnings)) { if ($w) { Add-Warning "${label}.materialx ($rel): $w" } }
        foreach ($f in @("albedo","metal","rough","emission","emissionStrength","transmission","ior","absorption")) { if ($null -ne $mx.PSObject.Properties[$f]) { $fields[$f] = $mx.$f } }
      } catch {
        Add-Error "${label}.materialx: $($_.Exception.Message)"
      }
    }
  }
  foreach ($f in @("albedo","metal","rough","emission","emissionStrength","transmission","ior","absorption","scatter","subsurface","leafTransmission","clearcoat","clearcoatRoughness","wetness","alphaCutoff","alphaFactor","pattern","textureScale","textureMaps")) {
    $prop = $m.PSObject.Properties[$f]
    if ($null -ne $prop -and $null -ne $prop.Value) { $fields[$f] = $prop.Value }
  }
  return $fields
}

if ($null -eq $scene.materials) { Add-Error "missing materials" } else {
  foreach ($prop in $scene.materials.PSObject.Properties) {
    $m = $prop.Value
    $label = "material.$($prop.Name)"
    if ($null -ne $m.emissionMap -and ($m.emissionMap -isnot [string] -or
        $m.emissionMap -notmatch '\.(hdr|exr|png|jpe?g)$' -or
        !(Test-Path -LiteralPath (Join-Path $sceneDir $m.emissionMap) -PathType Leaf))) {
      Add-Error "${label}.emissionMap needs an existing HDR, EXR, PNG or JPEG"
    }
    if ($m.windAmplitude -lt 0 -and $null -ne $m.windAmplitude) { Add-Error "$label.windAmplitude must be nonnegative" }
    if ($null -ne $m.windHeight -and $m.windHeight -le 0) { Add-Error "$label.windHeight must be positive" }
    $fields = Resolve-ValidatedMaterial $m $label
    if ($windOn -and $m.windAmplitude -gt 0 -and $fields.emissionStrength -gt 0) { Add-Error "$label cannot deform emissive geometry" }
    foreach ($f in @("albedo","metal","rough","emission","emissionStrength")) {
      if (-not $fields.ContainsKey($f) -or $null -eq $fields[$f]) { Add-Error "${label}.${f}: missing" }
    }
    if ($null -ne $fields.albedo) { if (-not (Assert-Vec3 $fields.albedo "$label.albedo")) { } }
    if ($null -ne $fields.emission) { if (-not (Assert-Vec3 $fields.emission "$label.emission")) { } }
    if ($null -ne $fields.metal -and ([double]$fields.metal -lt 0 -or [double]$fields.metal -gt 1)) { Add-Error "$label.metal must be 0..1" }
    if ($null -ne $fields.alphaCutoff -and [double]$fields.alphaCutoff -lt 0) { Add-Error "$label.alphaCutoff must be nonnegative" }
    foreach ($key in @("leafTransmission","clearcoat","clearcoatRoughness","wetness","alphaFactor")) {
      if ($null -ne $fields[$key] -and ([double]$fields[$key] -lt 0 -or [double]$fields[$key] -gt 1)) { Add-Error "$label.$key must be 0..1" }
    }
    if ($null -ne $fields.rough -and ([double]$fields.rough -lt 0 -or [double]$fields.rough -gt 1)) { Add-Error "$label.rough must be 0..1" }
    if ($null -ne $fields.transmission -and ([double]$fields.transmission -lt 0 -or [double]$fields.transmission -gt 1)) { Add-Error "$label.transmission must be 0..1" }
    if ($null -ne $fields.ior -and [double]$fields.ior -lt 1.0) { Add-Error "$label.ior must be >= 1.0" }
    if ($null -ne $fields.absorption) {
      $a = @($fields.absorption)
      if ($a.Count -ne 3) { Add-Error "$label.absorption: expected 3" } else { foreach ($v in $a) { if ([double]$v -lt 0) { Add-Error "$label.absorption values must be >= 0" } } }
    }
    if ($null -ne $fields.scatter) {
      $a = @($fields.scatter)
      if ($a.Count -ne 3) { Add-Error "$label.scatter: expected 3" } else { foreach ($vv in $a) { if ([double]$vv -lt 0) { Add-Error "$label.scatter values must be >= 0" } } }
    }
    if ($null -ne $fields.subsurface) {
      $a = @($fields.subsurface)
      if ($a.Count -ne 3) { Add-Error "$label.subsurface: expected 3" } else { foreach ($vv in $a) { if ([double]$vv -lt 0) { Add-Error "$label.subsurface values must be >= 0" } } }
    }
    if ($null -ne $fields.textureScale -and [double]$fields.textureScale -lt 0) { Add-Error "$label.textureScale must be >= 0" }
    if ($null -ne $fields.textureMaps) {
      $known = @("color", "normal", "rough")
      foreach ($tok in ([string]$fields.textureMaps).Split(",")) {
        $t = $tok.Trim(); if ($t -eq "") { continue }
        if ($known -notcontains $t) { Add-Error "$label.textureMaps: unknown map '$t' (expected color/normal/rough)" }
      }
    }
    if ($null -ne $fields.pattern) {
      $known = @("none","wood","sand","stone","tile")
      if ($known -notcontains [string]$fields.pattern) { Add-Error "$label.pattern: expected one of none, wood, sand, stone, tile" }
    }
  }
}

if ($null -eq $scene.objects) { Add-Error "missing objects" } else {
  $i = 0
  foreach ($o in @($scene.objects)) {
    $label = "objects[$i]"
    if ($null -eq $o.name) { Add-Error "$label.name: missing" } else { $label = "$($o.name)" }
    if ($null -eq $o.type) { Add-Error "$label.type: missing" }
    switch ($o.type) {
      "sphere" {
        if ($null -eq $o.center) { Add-Error "$label.center: missing" } else { $null = Assert-Vec3 $o.center "$label.center" }
        if ($null -eq $o.radius) { Add-Error "$label.radius: missing" } elseif ([double]$o.radius -le 0) { Add-Error "$label.radius must be > 0" }
      }
      "box" {
        if ($null -eq $o.center) { Add-Error "$label.center: missing" } else { $null = Assert-Vec3 $o.center "$label.center" }
        if ($null -eq $o.size) { Add-Error "$label.size: missing" } else {
          $s = @($o.size)
          if ($s.Count -ne 3) { Add-Error "$label.size: expected 3" } else { foreach ($v in $s) { if ($null -ne $v -and [double]$v -le 0) { Add-Error "$label.size values must be > 0" } } }
        }
      }
      "plane" {
        if ($null -eq $o.center) { Add-Error "$label.center: missing" } else { $null = Assert-Vec3 $o.center "$label.center" }
        if ($null -eq $o.normal) { Add-Error "$label.normal: missing" } else { $null = Assert-Vec3 $o.normal "$label.normal" }
        if ($null -eq $o.size) { Add-Error "$label.size: missing" } else { $s = @($o.size); if ($s.Count -ne 2) { Add-Error "$label.size: expected 2" } }
      }
      "ocean" {
        if ($null -eq $o.center) { Add-Error "$label.center: missing" } else { $null = Assert-Vec3 $o.center "$label.center" }
      }
      "mesh" {
        if ([string]::IsNullOrWhiteSpace([string]$o.asset)) {
          Add-Error "${label}.asset: missing (mesh objects need a glTF asset path)"
        } else {
          $assetPath = Join-Path $sceneDir ([string]$o.asset)
          if (-not (Test-Path -LiteralPath $assetPath)) {
            Add-Error "${label}.asset: glTF file not found: $($o.asset)"
          } else {
            try {
              $tris = @(& $gltfTool -Path $assetPath)
              $wm = $scene.materials.PSObject.Properties[$o.material].Value
              if ($windOn -and $wm.windAmplitude -gt 0 -and $wm.windUseUV -and $tris.hasUV -contains $false) {
                Add-Error "$label windUseUV requires TEXCOORD_0"
              }
              if ($tris.Count -eq 0) { Add-Error "${label}.asset: no triangles in $($o.asset)" }
            } catch {
              Add-Error "${label}.asset: $($_.Exception.Message)"
            }
          }
        }
        Add-Warning "${label}: mesh is loaded as world-space triangles by the generator (UVs yes; textures via the atlas slot, no skinning yet)"
      }
      default { Add-Error "$label.type: unsupported '$($o.type)' (sphere/box/plane/ocean/mesh)" }
    }
    if ($type -eq "ocean") {
      if ($null -ne $o.waveScale -and [double]$o.waveScale -lt 0) { Add-Error "$label.waveScale must be >= 0" }
      if ($null -ne $o.choppiness -and [double]$o.choppiness -lt 0) { Add-Error "$label.choppiness must be >= 0" }
    }
    if ($null -eq $o.material) { Add-Error "$label.material: missing" }
    elseif (-not (@($scene.materials.PSObject.Properties.Name) -contains $o.material)) {
      Add-Error "$label.material: '$($o.material)' is not defined"
    }
    $i++
  }
}

if ($null -eq $scene.lights) { Add-Error "missing lights" } else {
  $i = 0
  foreach ($l in @($scene.lights)) {
    $label = "lights[$i]"
    if ($null -eq $l.type) { Add-Error "$label.type: missing" }
    switch ($l.type) {
      "sun" {
        if (-not (Assert-Vec3 $l.direction "$label.direction")) { }
        if ($null -eq $l.intensity) { Add-Error "$label.intensity: missing" }
        if ($null -ne $l.angularRadius -and [double]$l.angularRadius -lt 0) { Add-Error "$label.angularRadius must be >= 0" }
      }
      "point" {
        if (-not (Assert-Vec3 $l.position "$label.position")) { }
        if ($null -eq $l.intensity) { Add-Error "$label.intensity: missing" }
        if ($null -ne $l.radius -and [double]$l.radius -lt 0) { Add-Error "$label.radius must be >= 0" }
      }
      "ambient" {
        if (-not (Assert-Vec3 $l.color "$label.color")) { }
        if ($null -eq $l.intensity) { Add-Error "$label.intensity: missing" }
      }
      "area" { Add-Warning "${label}: area lights are planned; the first renderer may not support them" }
      default { Add-Error "$label.type: unsupported '$($l.type)' (sun/point/ambient/area)" }
    }
    $i++
  }
}

if ($null -eq $scene.volume) { Add-Error "missing volume" } else {
  if ($null -eq $scene.volume.type) { Add-Error "volume.type: missing" }
  switch ($scene.volume.type) {
    "height_fog" {
      foreach ($f in @("density","extinctionScale","heightScale","anisotropy","color")) {
        if ($null -eq $scene.volume.$f) { Add-Error "volume.${f}: missing" }
      }
      if ($null -ne $scene.volume.density -and [double]$scene.volume.density -lt 0) { Add-Error "volume.density must be >= 0" }
      if (-not (Assert-Vec3 $scene.volume.color "volume.color")) { }
    }
    "uniform" { Add-Warning "volume.type=uniform is planned; the first renderer supports height_fog" }
    "texture" { Add-Warning "volume.type=texture is planned; the first renderer supports height_fog" }
    default { Add-Error "volume.type: unsupported '$($scene.volume.type)' (height_fog/uniform/texture)" }
  }
}

if ($null -ne $scene.animation) {
  foreach ($f in @("fps","duration","time")) { if ($null -eq $scene.animation.$f) { Add-Error "animation.${f}: missing" } }
} else { Add-Warning "missing animation; a static scene is assumed" }

foreach ($w in $warnings) { Write-Host "WARN  $w" }
foreach ($e in $errors) { Write-Host "ERROR $e" }

if ($errors.Count -gt 0) {
  Write-Host "`n$($errors.Count) error(s), $($warnings.Count) warning(s)."
  exit 1
}
Write-Host "`nOK: $($scene.objects.Count) object(s), $($scene.lights.Count) light(s), volume '$($scene.volume.type)'. $($warnings.Count) warning(s)."
exit 0