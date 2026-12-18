param(
  [ValidateSet('dx12','vulkan','path','probe')][string]$Mode='dx12',
  [ValidateRange(1,240)][int]$Frames=90,
  [ValidateRange(1,64)][int]$Samples=2,
  [ValidateRange(0,4)][int]$Lighting=4,
  [ValidateSet('default','straight','single','legacy','multi','unlit','sparse','oneGI','oldPT','earlyGI','fullPT')][string]$Transport='default',
  [ValidateSet('ortho','thin','triplet')][string]$Camera='ortho',
  [ValidateRange(0.3,1000)][double]$Focus=2.5,
  [double]$FocusEnd=0,
  [ValidateRange(2,32)][double]$FStop=8,
  [ValidateRange(3,16)][int]$Blades=7,
  [double]$Rotation=0,
  [ValidateRange(0.3,40)][double]$Distance=2.6,
  [ValidateRange(1,36)][double]$SensorWidth=36,
  [double[]]$Aim=@(-1.6,-1.5,0.65),
  [switch]$Fast,
  [switch]$Reuse,
  [switch]$Backwash,
  [switch]$FoamRelief,
  [switch]$RockWater,
  [switch]$FineFilm,
  [switch]$CliffPBR,
  [switch]$FineContact,
  [switch]$LocalFlip,
  [switch]$Chop,
  [ValidateRange(0,2)][int]$TideLayers=1,
  [switch]$Capture
)
$ErrorActionPreference='Stop'
function Assert-HeadlandStage([string]$stage){
  if($LASTEXITCODE){throw "$stage failed ($LASTEXITCODE)"}
}
$oldContact=$env:HEADLAND_CONTACT
$oldCliff=$env:HEADLAND_CLIFF
$oldPatch=$env:HEADLAND_LOCAL_FLIP
$oldRunoff=$env:HEADLAND_RUNOFF
Push-Location $PSScriptRoot
try {
  if($FineContact){$CliffPBR=$true;$LocalFlip=$true;$env:HEADLAND_CONTACT='1'}
  if($CliffPBR){$FineFilm=$true;$Backwash=$true;$env:HEADLAND_CLIFF='2'}
  if($LocalFlip){$Chop=$true;$env:HEADLAND_LOCAL_FLIP='1'}
  if($FineFilm){$RockWater=$true}
  $isPath=($Mode -eq 'path')
  $lensArgs=@()
  if($Camera -ne 'ortho'){
    if(!$isPath){throw 'Lens cameras require path tracing'}
    if($Aim.Count -ne 3){throw 'Aim requires three coordinates'}
    if(!$FocusEnd){$FocusEnd=$Focus}
    if($FocusEnd -lt .3){throw 'FocusEnd must be at least 0.3 m'}
    $width=if($Camera -eq 'thin'){-$SensorWidth}else{$SensorWidth}
    $lensArgs=@($Focus,$FStop,$Blades,$Rotation)+$Aim+@($Distance,$width,$FocusEnd)
    $lensArgs=@($lensArgs | ForEach-Object { $_.ToString([Globalization.CultureInfo]::InvariantCulture) })
  }
  if($Transport -ne 'default' -and ($isPath -ne ($Transport -in 'oneGI','oldPT','earlyGI','fullPT'))){
    throw 'Transport mode does not match the renderer'
  }
  if($Mode -in 'dx12','vulkan' -and $Transport -ne 'default'){throw 'Transport requires path or probe'}
  if(($Backwash -or $FoamRelief -or $RockWater -or $Chop) -and !$isPath){throw 'Select -Mode path for the secondary surface'}
  if($Mode -in 'path','probe'){
    $dir='build/dxr27'
    $flags=@()
    if($Fast){
      $flags+='-DHEADLAND_FAST=1'
      if(!$PSBoundParameters.ContainsKey('Samples')){$Samples=1}
    }
    if($Reuse){
      if(!(Test-Path "$dir/volume.bin") -or (Get-Item "$dir/sea.bin").Length -lt 7372800L*$Frames){throw 'Need a complete path cache for the requested frames'}
    }
    if(!(Test-Path build/coast-rt/CMakeCache.txt)){
      cmake -S . -B build/coast-rt -DHEADLAND_CUDA=ON
      Assert-HeadlandStage 'CUDA configuration'
    }
    cmake --build build/coast-rt --config Release --target headland_flip headland_dxr headland_runoff
    Assert-HeadlandStage 'DXR build'
    New-Item -ItemType Directory -Force $dir | Out-Null
    if($Mode -eq 'probe'){
      foreach($entry in 'reset','solar','probe','view'){
        $out=if($entry -eq 'view'){'probeview'}else{$entry}
        $defines=@('-DHEADLAND_PROBES=1')
        if(!$Fast){$defines+='-DHEADLAND_PROBE_QUALITY=1'}
        dxc @defines -T cs_6_5 -E $entry shaders/headland/dxr.hlsl -Fo "$dir/$out.dxil"
        Assert-HeadlandStage $entry
      }
    }else{
    foreach($entry in 'path','resolve'){
      dxc @flags -T cs_6_5 -E $entry shaders/headland/path.hlsl -Fo "$dir/$entry.dxil"
      Assert-HeadlandStage $entry
    }
    }
    if($lensArgs.Count){
      dxc @flags -DHEADLAND_LENS=1 -T cs_6_5 -E path shaders/headland/path.hlsl -Fo "build/dxr27/lens.dxil"
      Assert-HeadlandStage 'lens'
    }
    if(!$Reuse){
      ./build/coast-rt/Release/headland_flip.exe "$dir/sea.bin" $Frames 1.2 $TideLayers - "$dir/wall.bin" "$dir/volume.bin" --cohesive
      Assert-HeadlandStage 'FLIP'
    }
    $prefix=if($Fast){"$dir/preview"}else{"$dir/path"}
    $variant=$Samples
    $stage=0
    if($Mode -eq 'probe'){$variant='probe';$stage=$Lighting;$prefix="$dir/probe"}
    $oldEbb=$env:HEADLAND_EBB
    $oldMode=$env:HEADLAND_EBB_MODE
    try {
      if($Backwash -or $FoamRelief -or $RockWater -or $Chop){
        $aux=Join-Path $dir ("ebb-"+[guid]::NewGuid()+".bin")
        $waveArgs=@()
        if($LocalFlip){$waveArgs+='--local'}elseif($Chop){$waveArgs+='--chop'}
        python -B tools/headland_ebb.py $dir $aux $Frames @waveArgs
        Assert-HeadlandStage 'Secondary fields'
        if($CliffPBR){
          $liveCoat="$dir/volume.bin.coat"
        if($LocalFlip -and (Test-Path -LiteralPath "$liveCoat.flux")){
          $env:HEADLAND_RUNOFF=$liveCoat
        }else{
          $optional=@()
            if($LocalFlip){$optional+="$dir/volume.bin.local"}
            ./build/coast-rt/Release/headland_runoff.exe "$dir/sea.bin" $aux "$aux.coat" $Frames @optional
            Assert-HeadlandStage 'Rock runoff'
            $env:HEADLAND_RUNOFF="$aux.coat"
        }
        }
        $env:HEADLAND_EBB=$aux
        $bits=0
        if($Backwash){$bits+=3}
        if($FineFilm){$bits+=80}elseif($RockWater){$bits+=16}
        if($FoamRelief){$bits+=8}
        if($Chop){$bits=$bits -bor 41}
        $env:HEADLAND_EBB_MODE=[string]$bits
      }
      ./build/coast-rt/Release/headland_dxr.exe "$dir/sea.bin" "$dir/volume.bin" $prefix 0 $Frames $variant $stage $Transport @lensArgs
      Assert-HeadlandStage 'Path tracing'
    } finally {
      if($Backwash -or $FoamRelief -or $RockWater -or $Chop){
        $env:HEADLAND_EBB=$oldEbb
        $env:HEADLAND_EBB_MODE=$oldMode
        if($CliffPBR -and $aux){
          foreach($suffix in '.foam','.spritz'){
            $sidecar="$aux.coat$suffix"
            if(Test-Path -LiteralPath $sidecar){Remove-Item -LiteralPath $sidecar}
          }
        }
        if($CliffPBR -and $aux -and (Test-Path -LiteralPath "$aux.coat.flux")){Remove-Item -LiteralPath "$aux.coat.flux"}
        if($CliffPBR -and $aux -and (Test-Path -LiteralPath "$aux.coat")){Remove-Item -LiteralPath "$aux.coat"}
        if($aux -and (Test-Path -LiteralPath $aux)){Remove-Item -LiteralPath $aux}
      }
    }
    Write-Output "${prefix}_000000.bmp"
  }else{
    if($Fast -or $Reuse){throw "Fast and Reuse require -Mode path or probe"}
    cmake -S . -B build
    Assert-HeadlandStage 'Configuration'
    cmake --build build --config Release --target shaderlab headland_cache
    Assert-HeadlandStage 'Viewer build'
    New-Item -ItemType Directory -Force build/headland | Out-Null
    ./build/Release/headland_cache.exe build/headland/sea.bin $Frames
    Assert-HeadlandStage 'CPU simulation'
    $options="--$Mode shaders/examples/27_headland.hlsl"
    if($Capture){
      $proc=Start-Process -WindowStyle Hidden -Wait -PassThru -FilePath build/Release/shaderlab.exe -ArgumentList "--headless --frames=1 --out=build/headland/$Mode.png $options"
      if($proc.ExitCode){throw 'Capture failed'}
      Write-Output "build/headland/$Mode.bmp"
    }else{
      Start-Process -FilePath build/Release/shaderlab.exe -ArgumentList $options -WorkingDirectory $PSScriptRoot
    }
  }
} finally {
  $env:HEADLAND_CONTACT=$oldContact
  $env:HEADLAND_CLIFF=$oldCliff
  $env:HEADLAND_LOCAL_FLIP=$oldPatch
  $env:HEADLAND_RUNOFF=$oldRunoff
  Pop-Location
}
