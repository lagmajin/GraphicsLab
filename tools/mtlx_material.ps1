param(
  [Parameter(Mandatory = $true)][string]$Path,
  [switch]$Object
)

$ErrorActionPreference = "Stop"
$inv = [System.Globalization.CultureInfo]::InvariantCulture

function Get-Attr($node, [string]$name) {
  if ($null -eq $node -or $null -eq $node.Attributes) { return $null }
  $a = $node.Attributes[$name]
  if ($null -eq $a) { return $null }
  return [string]$a.Value
}

function Get-ElementChildren($node) {
  $list = @()
  foreach ($c in @($node.ChildNodes)) {
    if ($c.NodeType -eq [System.Xml.XmlNodeType]::Element) { $list += $c }
  }
  return $list
}

function Get-ElementChildrenByName($node, [string]$localName) {
  $list = @()
  foreach ($c in @($node.ChildNodes)) {
    if ($c.NodeType -eq [System.Xml.XmlNodeType]::Element -and $c.LocalName -eq $localName) { $list += $c }
  }
  return $list
}

function New-MxValue([string]$type, [double[]]$values) {
  $t = if ([string]::IsNullOrWhiteSpace($type)) { "float" } else { $type }
  $dim = 1
  switch -Regex ($t) {
    '^(color|vector)[234]$' { $dim = [int]$t.Substring($t.Length - 1) }
    '^(float|integer|boolean)$' { $dim = 1 }
    default { throw "unsupported MaterialX value type '$t'" }
  }
  if (@($values).Count -eq 1 -and $dim -gt 1) {
    $pad = @()
    for ($i = 0; $i -lt $dim; $i++) { $pad += $values[0] }
    $values = $pad
  }
  if (@($values).Count -ne $dim) {
    throw "MaterialX value of type $t expects $dim component(s), got $(@($values).Count)"
  }
  return @{ type = $t; values = [double[]]$values }
}

function ConvertTo-MxValue([string]$type, [string]$text) {
  if ($null -eq $text) { throw "missing value for MaterialX input of type $type" }
  $parts = @($text.Trim() -split '[,\s]+' | Where-Object { $_ -ne '' })
  $vals = @()
  foreach ($p in $parts) {
    $d = 0.0
    if (-not [double]::TryParse($p, [System.Globalization.NumberStyles]::Float, $inv, [ref]$d)) {
      throw "cannot parse MaterialX value '$text' as $type"
    }
    $vals += $d
  }
  return New-MxValue $type ([double[]]$vals)
}

function Get-MxNumberOf($value) {
  return @($value.values)[0]
}

function Coerce-MxValue($value, [string]$type) {
  $dim = 1
  if ($type -match '^(color|vector)[234]$') { $dim = [int]$type.Substring($type.Length - 1) }
  $src = @($value.values)
  if ($src.Count -eq 1 -and $dim -gt 1) {
    $out = @()
    for ($i = 0; $i -lt $dim; $i++) { $out += $src[0] }
    return @{ type = $type; values = [double[]]$out }
  }
  if ($src.Count -eq $dim) { return @{ type = $type; values = [double[]]$src[0..($dim - 1)] } }
  if ($dim -eq 1) { return @{ type = $type; values = [double[]]@($src[0]) } }
  throw "cannot convert MaterialX $($value.type) to $type"
}

function Get-MxBinary($a, $b, [scriptblock]$op, [string]$type) {
  $av = @($a.values); $bv = @($b.values)
  $n = [Math]::Max($av.Count, $bv.Count)
  $out = @()
  for ($i = 0; $i -lt $n; $i++) {
    $x = if ($av.Count -eq 1) { $av[0] } else { $av[$i] }
    $y = if ($bv.Count -eq 1) { $bv[0] } else { $bv[$i] }
    $out += (& $op $x $y)
  }
  return @{ type = $type; values = [double[]]$out }
}

$script:Doc = $null
$script:ByName = @{}
$script:Active = @{}

function Find-MxElement([string]$name) {
  if ([string]::IsNullOrWhiteSpace($name)) { return $null }
  $esc = $name.Replace("'", "\'")
  return $script:Doc.SelectSingleNode("//*[@name='$esc']")
}

function Find-MxOutput($graph, [string]$outputName) {
  $outs = @(Get-ElementChildrenByName $graph "output")
  if ($outs.Count -eq 0) { throw "MaterialX nodegraph '$((Get-Attr $graph 'name'))' has no output" }
  if (-not [string]::IsNullOrWhiteSpace($outputName)) {
    foreach ($o in $outs) { if ((Get-Attr $o "name") -eq $outputName) { return $o } }
    throw "MaterialX nodegraph '$((Get-Attr $graph 'name'))' has no output '$outputName'"
  }
  return $outs[0]
}

function Get-MxNodeInput($node, $graph, [string]$inputName) {
  $ins = @(Get-ElementChildrenByName $node "input")
  $match = $null
  foreach ($i in $ins) { if ((Get-Attr $i "name") -eq $inputName) { $match = $i; break } }
  if ($null -eq $match) { return $null }
  $nodename = Get-Attr $match "nodename"
  if (-not [string]::IsNullOrWhiteSpace($nodename)) {
    $src = $null
    if ($null -ne $graph) {
      foreach ($c in @(Get-ElementChildren $graph)) {
        if ((Get-Attr $c "name") -eq $nodename) { $src = $c; break }
      }
    }
    if ($null -eq $src) { $src = Find-MxElement $nodename }
    if ($null -eq $src) { throw "MaterialX input '$inputName' references unknown node '$nodename'" }
    return Invoke-MxNode $src $graph
  }
  $ngName = Get-Attr $match "nodegraph"
  if (-not [string]::IsNullOrWhiteSpace($ngName)) {
    $ng = Find-MxElement $ngName
    if ($null -eq $ng) { throw "MaterialX input '$inputName' references unknown nodegraph '$ngName'" }
    $outName = Get-Attr $match "output"
    return Invoke-MxGraphOutput $ng $outName
  }
  $val = Get-Attr $match "value"
  if ($null -ne $val) {
    $type = Get-Attr $match "type"
    if ([string]::IsNullOrWhiteSpace($type)) {
      if ($match.ParentNode -and $match.ParentNode.LocalName -eq "output") { $type = Get-Attr $match.ParentNode "type" }
      else { $type = Get-Attr $node "type" }
      # port input type is usually recorded in the type attribute
    }
    return ConvertTo-MxValue $type $val
  }
  return $null
}

function Invoke-MxNode($node, $graph) {
  $key = (Get-Attr $node "name")
  $nodeType = $node.LocalName
  if ($script:Active.ContainsKey($key)) { throw "MaterialX nodegraph has a cycle at '$key'" }
  $script:Active[$key] = $true
  try {
    switch ($nodeType) {
      "constant" {
        $v = Get-MxNodeInput $node $graph "value"
        if ($null -eq $v) { $v = Get-MxNodeInput $node $graph "in" }
        if ($null -eq $v) {
          $raw = Get-Attr $node "value"
          $v = ConvertTo-MxValue (Get-Attr $node "type") $raw
        }
        return $v
      }
      { $_ -in @("input", "output") } {
        $v = Get-MxNodeInput $node $graph "in"
        if ($null -ne $v) { return $v }
        $raw = Get-Attr $node "value"
        if ($null -ne $raw) { return ConvertTo-MxValue (Get-Attr $node "type") $raw }
        throw "MaterialX $nodeType '$key' has no value or connection"
      }
      "multiply" {
        $a = Get-MxNodeInput $node $graph "in1"; if ($null -eq $a) { $a = Get-MxNodeInput $node $graph "a" }
        $b = Get-MxNodeInput $node $graph "in2"; if ($null -eq $b) { $b = Get-MxNodeInput $node $graph "b" }
        if ($null -eq $a -or $null -eq $b) { throw "MaterialX multiply '$key' is missing inputs" }
        return Get-MxBinary $a $b { param($x, $y) $x * $y } (Get-Attr $node "type")
      }
      "add" {
        $a = Get-MxNodeInput $node $graph "in1"; if ($null -eq $a) { $a = Get-MxNodeInput $node $graph "a" }
        $b = Get-MxNodeInput $node $graph "in2"; if ($null -eq $b) { $b = Get-MxNodeInput $node $graph "b" }
        if ($null -eq $a -or $null -eq $b) { throw "MaterialX add '$key' is missing inputs" }
        return Get-MxBinary $a $b { param($x, $y) $x + $y } (Get-Attr $node "type")
      }
      "mix" {
        $bg = Get-MxNodeInput $node $graph "bg"; if ($null -eq $bg) { $bg = Get-MxNodeInput $node $graph "in1" }
        $fg = Get-MxNodeInput $node $graph "fg"; if ($null -eq $fg) { $fg = Get-MxNodeInput $node $graph "in2" }
        $t = Get-MxNodeInput $node $graph "mix"; if ($null -eq $t) { $t = Get-MxNodeInput $node $graph "amount" }
        if ($null -eq $bg -or $null -eq $fg -or $null -eq $t) { throw "MaterialX mix '$key' is missing inputs" }
        $w = Get-MxNumberOf $t
        return Get-MxBinary $bg $fg { param($x, $y) $x * (1.0 - $w) + $y * $w } (Get-Attr $node "type")
      }
      "clamp" {
        $x = Get-MxNodeInput $node $graph "in"
        if ($null -eq $x) { throw "MaterialX clamp '$key' is missing input" }
        $lo = Get-MxNodeInput $node $graph "low"; $hi = Get-MxNodeInput $node $graph "high"
        $lv = if ($null -eq $lo) { 0.0 } else { Get-MxNumberOf $lo }
        $hv = if ($null -eq $hi) { 1.0 } else { Get-MxNumberOf $hi }
        $out = @()
        foreach ($v in @($x.values)) {
          $c = [Math]::Min([Math]::Max($v, $lv), $hv)
          $out += $c
        }
        return @{ type = (Get-Attr $node "type"); values = [double[]]$out }
      }
      "convert" {
        $x = Get-MxNodeInput $node $graph "in"
        if ($null -eq $x) { throw "MaterialX convert '$key' is missing input" }
        return Coerce-MxValue $x (Get-Attr $node "type")
      }
      default {
        throw "unsupported MaterialX node '$nodeType' ('$key') in the constant/nodegraph subset"
      }
    }
  } finally {
    $script:Active.Remove($key)
  }
}

function Invoke-MxGraphOutput($graph, [string]$outputName) {
  $outEl = Find-MxOutput $graph $outputName
  $nodename = Get-Attr $outEl "nodename"
  if ([string]::IsNullOrWhiteSpace($nodename)) {
    $raw = Get-Attr $outEl "value"
    if ($null -ne $raw) { return ConvertTo-MxValue (Get-Attr $outEl "type") $raw }
    throw "MaterialX output '$((Get-Attr $outEl 'name'))' has no source"
  }
  $src = $null
  foreach ($c in @(Get-ElementChildren $graph)) {
    if ((Get-Attr $c "name") -eq $nodename) { $src = $c; break }
  }
  if ($null -eq $src) { throw "MaterialX output references unknown node '$nodename'" }
  return Invoke-MxNode $src $graph
}

function Get-ShaderInput($shader, [string]$name, $default) {
  $v = Get-MxNodeInput $shader $null $name
  if ($null -eq $v) { return $default }
  return $v
}

function Get-ShaderInputRaw($shader, [string]$name) {
  foreach ($i in @(Get-ElementChildrenByName $shader "input")) {
    if ((Get-Attr $i "name") -eq $name) { return $i }
  }
  return $null
}

function To-Rgb($value) {
  if ($null -eq $value) { return @(0.0, 0.0, 0.0) }
  $v = @($value.values)
  if ($v.Count -eq 1) { return @($v[0], $v[0], $v[0]) }
  if ($v.Count -eq 2) { return @($v[0], $v[1], 0.0) }
  if ($v.Count -ge 3) { return @($v[0], $v[1], $v[2]) }
  return @(0.0, 0.0, 0.0)
}

function Scale-Rgb($rgb, [double]$s) {
  return @(($rgb[0] * $s), ($rgb[1] * $s), ($rgb[2] * $s))
}

if (-not (Test-Path -LiteralPath $Path)) { throw "MaterialX file not found: $Path" }
try {
  [xml]$doc = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
} catch {
  throw "invalid MaterialX XML '$Path': $($_.Exception.Message)"
}
$script:Doc = $doc

$shader = $null
$materialEl = $null
foreach ($m in @($doc.SelectNodes("//*[local-name()='surfacematerial' or local-name()='material']"))) {
  $materialEl = $m
  foreach ($i in @(Get-ElementChildrenByName $m "input")) {
    if ((Get-Attr $i "name") -eq "surfaceshader") {
      $ref = Get-Attr $i "nodename"
      if (-not [string]::IsNullOrWhiteSpace($ref)) { $shader = Find-MxElement $ref }
    }
  }
  if ($null -ne $shader) { break }
}
$knownShaders = @("standard_surface", "open_pbr_surface", "gltf_pbr", "pbr_surface")
if ($null -eq $shader) {
  foreach ($s in @($doc.SelectNodes("//*[@type='surfaceshader']"))) {
    if ($s.LocalName -in $knownShaders -or $s.LocalName -match 'standard_surface|open_pbr|gltf|pbr') { $shader = $s; break }
  }
}
if ($null -eq $shader) { throw "no supported MaterialX surfaceshader found in '$Path' (need standard_surface, open_pbr_surface, or gltf_pbr)" }

$kind = $shader.LocalName
$warnings = New-Object System.Collections.Generic.List[string]
$mapped = @{}
$albedo = @(0.0, 0.0, 0.0)
$metal = 0.0
$rough = 0.0
$emission = @(0.0, 0.0, 0.0)
$emissionStrength = 0.0

switch ($kind) {
  "standard_surface" {
    $base = Get-ShaderInput $shader "base" (New-MxValue "float" @(1.0))
    $baseColor = Get-ShaderInput $shader "base_color" (New-MxValue "color3" @(0.8, 0.8, 0.8))
    $mVal = Get-ShaderInput $shader "metalness" (New-MxValue "float" @(0.0))
    $rVal = Get-ShaderInput $shader "specular_roughness" (New-MxValue "float" @(0.2))
    $eWeight = Get-ShaderInput $shader "emission" (New-MxValue "float" @(0.0))
    $eColor = Get-ShaderInput $shader "emission_color" (New-MxValue "color3" @(1.0, 1.0, 1.0))
    $albedo = Scale-Rgb (To-Rgb $baseColor) (Get-MxNumberOf $base)
    $metal = Get-MxNumberOf $mVal
    $rough = Get-MxNumberOf $rVal
    $emission = To-Rgb $eColor
    $emissionStrength = Get-MxNumberOf $eWeight
    $mapped = @("base", "base_color", "metalness", "specular_roughness", "emission", "emission_color")
    $mapped += "surfaceshader"
  }
  "open_pbr_surface" {
    $baseWeight = Get-ShaderInput $shader "base_weight" (New-MxValue "float" @(1.0))
    $baseColor = Get-ShaderInput $shader "base_color" (New-MxValue "color3" @(0.8, 0.8, 0.8))
    $mVal = Get-ShaderInput $shader "base_metalness" (New-MxValue "float" @(0.0))
    $rVal = Get-ShaderInput $shader "specular_roughness" (New-MxValue "float" @(0.3))
    $eColor = Get-ShaderInput $shader "emission_color" (New-MxValue "color3" @(0.0, 0.0, 0.0))
    if ($null -eq (Get-ShaderInputRaw $shader "emission_color") -and $null -ne (Get-ShaderInputRaw $shader "emission_luminance")) {
      $eColor = New-MxValue "color3" @(1.0, 1.0, 1.0)
    }
    $eLum = Get-ShaderInput $shader "emission_luminance" (New-MxValue "float" @(0.0))
    $albedo = Scale-Rgb (To-Rgb $baseColor) (Get-MxNumberOf $baseWeight)
    $metal = Get-MxNumberOf $mVal
    $rough = Get-MxNumberOf $rVal
    $emission = To-Rgb $eColor
    $emissionStrength = Get-MxNumberOf $eLum
    $mapped = @("base_weight", "base_color", "base_metalness", "specular_roughness", "emission_color", "emission_luminance")
    $mapped += "surfaceshader"
  }
  "gltf_pbr" {
    $baseColor = Get-ShaderInput $shader "base_color" (New-MxValue "color3" @(0.8, 0.8, 0.8))
    $mVal = Get-ShaderInput $shader "metallic" (New-MxValue "float" @(0.0))
    $rVal = Get-ShaderInput $shader "roughness" (New-MxValue "float" @(0.5))
    $eVal = Get-ShaderInput $shader "emissive" (New-MxValue "color3" @(0.0, 0.0, 0.0))
    $albedo = To-Rgb $baseColor
    $metal = Get-MxNumberOf $mVal
    $rough = Get-MxNumberOf $rVal
    $emission = To-Rgb $eVal
    $emissionStrength = 1.0
    $mapped = @("base_color", "metallic", "roughness", "emissive", "surfaceshader")
  }
  default { throw "unsupported MaterialX shader '$kind' in '$Path'" }
}

foreach ($i in @(Get-ElementChildrenByName $shader "input")) {
  $n = Get-Attr $i "name"
  if ($n -notin $mapped) {
    $warnings.Add("input '$n' on $kind is not represented by the ShaderLab material schema and was ignored")
  }
}

if ([Math]::Abs($emissionStrength) -lt 1e-12) { $emission = @(0.0, 0.0, 0.0) }
$metal = [Math]::Min([Math]::Max($metal, 0.0), 1.0)
$rough = [Math]::Min([Math]::Max($rough, 0.0), 1.0)

$result = [pscustomobject]@{
  materialx = $Path
  shader = $kind
  albedo = @([double]$albedo[0], [double]$albedo[1], [double]$albedo[2])
  metal = [double]$metal
  rough = [double]$rough
  emission = @([double]$emission[0], [double]$emission[1], [double]$emission[2])
  emissionStrength = [double]$emissionStrength
  warnings = @($warnings.ToArray())
}

if ($Object) {
  return $result
}
return ($result | ConvertTo-Json -Depth 6 -Compress)
