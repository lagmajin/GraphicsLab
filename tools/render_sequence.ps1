param(
  [string]$Scene = 'still_life',
  [uint32]$Seed = 0,
  [ValidateSet('mis','bsdf')][string]$Integrator = 'mis',
  [ValidateSet('legacy','pruned','balanced')][string]$LightingMode = 'balanced',
  [string]$NeuralCache,
  [ValidateSet('Position','Normal','Albedo','Suffix')][string]$NrcTraining,
  [switch]$CausticPartition,
  [switch]$SunManifold,
  [switch]$SpectralBands,
  [ValidateRange(10,150)][double]$Abbe = 55,
  [switch]$Glints,
  [ValidateRange(0.00001,0.5)][double]$FlakeScale = 0.003,
  [switch]$TemporalZ,
  [switch]$CameraShutter,
  [string]$LensEffects = 'off',
  [switch]$PupilQmc,
  [switch]$FastChromatic,
  [ValidateRange(0,128)][int]$ForwardGhostRays = 0,
  [ValidateRange(0,5)][int]$GhostFilterRadius = 0,
  [switch]$ForwardGhostOnly,
  [ValidateRange(0,64)][int]$GhostTemporal = 0,
  [switch]$GhostPairMotion,
  [switch]$GhostSeparateSources,
  [switch]$GhostHalfHistory,
  [switch]$GhostSparseTiles,
  [switch]$GhostVariableTiles,
  [switch]$GhostStratified,
  [ValidateRange(1,4)][int]$GhostExplore = 4,
  [ValidateRange(0,1000000)][double]$GhostFinePeak = 0.15,
  [ValidateRange(0,1000000)][double]$GhostFineContrast = 0.075,
  [ValidateRange(1,246)][int]$GhostHistoryMiB = 246,
  [switch]$PtMutation,
  [switch]$PtExpected,
  [switch]$IndirectOnly,
  [ValidateRange(0,1000000)][double]$IndirectClamp = 0,
  [ValidateRange(0,1)][double]$SecondaryRoughness = 0,
  [ValidateRange(0,100)][double]$FireflySigma = 0,
  [string[]]$Atlas = @(),
  [ValidateRange(1,100000)][int]$Frames = 48,
  [ValidateRange(0,999999)][int]$StartFrame = 0,
  [ValidateRange(1,240)][double]$Fps = 24,
  [ValidateRange(1,128)][int]$Samples = 16,
  [ValidateRange(2,8192)][int]$Width = 640,
  [ValidateRange(2,8192)][int]$Height = 360,
  [string]$OutDir = '',
  [switch]$Vulkan,
  [switch]$Dxr,
  [switch]$PathGuiding,
  [switch]$RgbGuiding,
  [switch]$RestirPT,
  [switch]$PtReconnect,
  [switch]$PtConfidence,
  [switch]$PtFilter,
  [switch]$PtRayCounts,
  [ValidateRange(0,4)][int]$PtNeighbors = 1,
  [switch]$RefineGuide,
  [switch]$IndirectBudget,
  [ValidateRange(0.01,100.0)][double]$GuideCellSize = 0.75,
  [ValidateRange(0.0,0.9)][double]$GuideStrength = 0.65,
  [switch]$RestirGI,
  [ValidateRange(0,8)][int]$GiNeighbors = 4,
  [ValidateRange(0,5000)][int]$GpuWarmupMs = 0,
  [switch]$WaveProposals,
  [switch]$WaveProposalCounts,
  [ValidateRange(0,1024)][int]$WaveMemoryMiB = 320,
  [switch]$WaveRefresh,
  [switch]$WaveCacheOnly,
  [ValidateSet('inline','shadows','paths','auto')][string]$WavefrontMode = 'inline',
  [switch]$WaveFifo,
  [switch]$WaveQueueCounts,
  [ValidateRange(0,8192)][int]$WaveBatchRows = 0,
  [ValidateRange(0,8388608)][int]$WaveCapacity = 0,
  [switch]$GpuTiming,
  [switch]$GpuReplay,
  [ValidateSet(0,4,8,16)][int]$ProductTile = 0,
  [switch]$AdaptiveProduct,
  [switch]$ProductCounts,
  [ValidateRange(1,16)][int]$ProductCandidates = 1,
  [switch]$RestirDI,
  [switch]$RestirVisibility,
  [switch]$LightBVH,
  [switch]$StableDI,
  [switch]$DiffuseReference,
  [ValidateSet('legacy','single','multi','layered','roughplastic','walkcoat')][string]$BsdfMode = 'legacy',
  [switch]$CoatScatter,
  [switch]$CoatAzimuth,
  [switch]$CoatSampling,
  [switch]$CoatUniformPhi,
  [switch]$WhiteFurnace,
  [switch]$CoatDirections,
  [switch]$CoatHoldout,
  [switch]$VisibilityCache,
  [switch]$DiRayCounts,
  [ValidateRange(1,32)][int]$RestirCandidates = 8,
  [switch]$Exr,
  [switch]$AsyncExr,
  [switch]$SyncMapped,
  [ValidateRange(1,32)][int]$SyncBatch = 1,
  [switch]$GhostTimingOnly,
  [ValidateRange(0,5000)][int]$ProbeGapMs = 0,
  [switch]$ExrCopyQueue,
  [switch]$ExrPipeline,
  [switch]$ExrNoPresent,
  [switch]$VerifyExrCopy,
  [switch]$ExrHalf,
  [ValidateSet('zip','zips','piz','none','rle')][string]$ExrCompression = 'zip',
  [ValidateRange(1,8)][int]$ExrWorkers = 3,
  [ValidateRange(1,64)][int]$ExrThreads = 8,
  [switch]$OidnGuides,
  [ValidateSet('auto','cpu','cuda')][string]$OidnDevice = 'auto',
  [switch]$AdaptivePixels,
  [switch]$TemporalPixels,
  [switch]$NoDenoise,
  [ValidateSet('Fresnel','Uniform','Stratified','Adaptive','Temporal')][string]$DielectricSampling,
  [switch]$SplitDielectric,
  [ValidateSet('auto','cpu','cuda')][string]$GlassFlow = 'auto',
  [switch]$CombinedOnly,
  [switch]$SpecularMotion,
  [switch]$PrimaryMotion,
  [ValidateSet('auto','cpu','cuda','cuda-float')][string]$TemporalDevice = 'auto',
  [switch]$NoVarianceHistory,
  [hashtable]$SceneSnapshot,
  [switch]$FramesOnly
)
$ErrorActionPreference = 'Stop'
if ($DielectricSampling) {
  if ($DielectricSampling -eq 'Temporal' -and $Width * $Height -gt 8388608) {
    throw 'Temporal sampling supports at most 8388608 pixels.'
  }
  if (!$Exr -or $Width * $Height -gt 13421772) { throw 'DielectricSampling requires -Exr and at most 13421772 pixels.' }
  if ($DielectricSampling -eq 'Adaptive' -and $Samples -lt 5) {
    Write-Warning 'At 4 spp or less only the stratified Fresnel pilot runs.'
  }
  $SplitDielectric = $true
}
if ($SplitDielectric) {
  $SpecularMotion = $true
  if (!$Exr -or $Width * $Height -gt 16777216) { throw 'SplitDielectric requires -Exr and at most 16777216 pixels.' }
}
if ($PrimaryMotion -and (!$Exr -or $SpecularMotion)) {
  throw 'PrimaryMotion uses the path guide plane. Supply -Exr without specular or dielectric path guides.'
}
if (($CombinedOnly -or $GlassFlow -eq 'cuda') -and !$SplitDielectric) {
  throw 'CombinedOnly and CUDA glass flow require SplitDielectric or DielectricSampling.'
}
if ($GlassFlow -eq 'cuda' -and ($NoDenoise -or $TemporalDevice -eq 'cpu' -or $OidnDevice -eq 'cpu')) {
  throw 'CUDA glass flow requires CUDA denoising.'
}
if ($OidnGuides -and !$Exr) { throw 'OidnGuides requires -Exr.' }
if ($TemporalPixels) { $AdaptivePixels = $true }
if ($FireflySigma -gt 0) {
  if (!$Exr -or $NoDenoise -or $SplitDielectric -or $DielectricSampling) { throw 'FireflySigma requires denoised EXR without split branches.' }
  $OidnGuides = $true
}
if ($CoatUniformPhi -and !$CoatSampling) { throw 'CoatUniformPhi requires CoatSampling.' }
if ($CoatSampling) {
  if ($DiffuseReference -or $CoatDirections) { throw 'CoatSampling requires stochastic BSDF sampling.' }
  $CoatAzimuth = $true
}
if ($CoatAzimuth -and $BsdfMode -ne 'walkcoat') { throw 'CoatAzimuth requires -BsdfMode walkcoat.' }
if ($CoatScatter -and $BsdfMode -ne 'roughplastic') { throw 'CoatScatter requires -BsdfMode roughplastic.' }
if ($CoatHoldout -and !$CoatDirections) { throw 'CoatHoldout requires CoatDirections.' }
if ($CoatDirections) {
  if (($Width % 64) -or $BsdfMode -notin @('roughplastic','layered','walkcoat')) { throw 'CoatDirections needs a multiple of 64 columns and a layered, roughplastic or walkcoat BSDF.' }
  $WhiteFurnace = $true
}
if ($WhiteFurnace) {
  if (!$Exr -or !$NoDenoise -or !$FramesOnly -or $Frames -ne 1 -or $Height -ne 80 -or ($Samples % 2) -or
      $RestirDI -or $StableDI -or $RestirGI -or $RestirPT -or $PtReconnect -or $PtConfidence -or $PtFilter -or
      $PathGuiding -or $RefineGuide -or $RgbGuiding -or $IndirectBudget -or $AdaptivePixels -or $SplitDielectric -or
      $PrimaryMotion -or $SpecularMotion -or $OidnGuides -or $DiffuseReference) {
    throw 'WhiteFurnace requires one 80-row raw EXR frame, even samples, FramesOnly and no history or guides.'
  }
}
if ($BsdfMode -ne 'legacy' -and ($DiffuseReference -or $RestirGI)) {
  throw 'Energy BSDF is incompatible with the diffuse override and diffuse-only GI reconnection. Use PtReconnect for full BSDF reuse.'
}
if ($StableDI) { $RestirDI = $true; $LightBVH = $true; $VisibilityCache = $true }
if ($PtFilter) { $PtConfidence = $true }
if ($PtConfidence) { $PtReconnect = $true }
if ($PtReconnect) { $RestirPT = $true }
if ($PtExpected) { $PtMutation = $true }
if ($PtMutation) {
  if ($PtReconnect -or $LightingMode -ne 'balanced') { throw 'PtMutation needs balanced PT replay.' }
  $RestirPT = $true
}
if ($PtRayCounts -and (!$RestirPT -or !$NoDenoise -or !$FramesOnly -or $IndirectBudget)) {
  throw 'PtRayCounts requires RestirPT or PtReconnect, NoDenoise, FramesOnly and fixed samples.'
}
if ($TemporalZ -and ($LightingMode -ne 'balanced' -or $AdaptivePixels -or $IndirectBudget -or ($Samples -band ($Samples-1)))) {
  throw 'TemporalZ requires balanced fixed power-of-two samples.'
}
if ($RestirPT -and ($RestirGI -or $DiRayCounts)) { throw 'RestirPT conflicts with RestirGI and DiRayCounts.' }
if ($RefineGuide -or $IndirectBudget -or $RgbGuiding -or $RestirPT) { $PathGuiding = $true }
if ($IndirectBudget -and ($AdaptivePixels -or $Samples -lt 2 -or $Samples -gt 127 -or $DiRayCounts)) {
  throw 'IndirectBudget needs 2..127 mean spp, without pilot allocation or DI diagnostics.'
}
if ($AdaptivePixels) {
  if (!$Exr -or $Samples -lt 4 -or $Samples -gt 127) {
    throw 'AdaptivePixels requires -Exr and a mean of 4 to 127 samples per pixel.'
  }
}
$planes = if ($DielectricSampling -eq 'Temporal') { 8 } elseif ($DielectricSampling) { 5 } elseif ($SplitDielectric) { 4 } elseif ($SpecularMotion -or $PrimaryMotion) { 2 } else { 1 }
if ($PSBoundParameters.ContainsKey('ExrThreads') -and !$ExrHalf -and !$SyncMapped) { throw 'ExrThreads requires ExrHalf or SyncMapped.' }
if ($ExrNoPresent) { $ExrPipeline = $true }
if ($ExrPipeline -and $ExrHalf -and !$PSBoundParameters.ContainsKey('ExrThreads') -and
    (!$PSBoundParameters.ContainsKey('ExrCompression') -or $ExrCompression -eq 'piz')) {
  if ($Width*$Height -ge 14000000) { $ExrThreads = 16 }
  elseif ($Width*$Height -ge 8000000) { $ExrThreads = 12 }
}
if ($VerifyExrCopy -or $ExrPipeline) { $ExrCopyQueue = $true }
if ($ExrCopyQueue) { $AsyncExr = $true }
if ($ExrHalf) {
  $AsyncExr = $true
  if (!$PSBoundParameters.ContainsKey('ExrCompression')) { $ExrCompression = 'piz' }
  # The native HALF encoder parallelizes the scanline blocks within each file.
  if (!$PSBoundParameters.ContainsKey('ExrWorkers')) { $ExrWorkers = 1 }
}
if (!$Exr -and $PSBoundParameters.ContainsKey('ExrCompression')) { throw 'ExrCompression requires -Exr.' }
$ExrCompression = $ExrCompression.ToLowerInvariant()
if ($SyncBatch -gt 1) { $SyncMapped = $true }
if ($SyncMapped -and (!$Exr -or $AsyncExr -or $Vulkan -or $GpuReplay)) { throw 'SyncMapped requires synchronous DX12 EXR without replay.' }
$useMapping=$AsyncExr -or $SyncMapped
if ($AsyncExr -and (!$Exr -or $Vulkan)) { throw 'AsyncExr requires DX12 and -Exr.' }
if (!$AsyncExr -and $PSBoundParameters.ContainsKey('ExrWorkers')) { throw 'ExrWorkers requires AsyncExr.' }
if ($Dxr -and $Vulkan) { throw 'DXR requires DX12.' }
$autoWave = $WavefrontMode -eq 'auto'
if ($autoWave) {
  if ($WaveRefresh -and $WaveCacheOnly) { throw 'Choose WaveRefresh or WaveCacheOnly.' }
  if ($WaveQueueCounts -or $WaveCapacity -or $WaveBatchRows -or $WaveFifo -or $WaveProposalCounts) {
    throw 'Automatic wave selection controls queue mode and size. Use a fixed mode for diagnostics.'
  }
  if (!$ProductTile) { $ProductTile=16 }
} elseif ($WaveRefresh -or $WaveCacheOnly -or $PSBoundParameters.ContainsKey('WaveMemoryMiB')) {
  throw 'WaveMemoryMiB, WaveCacheOnly and WaveRefresh require -WavefrontMode auto.'
}
if ($GpuReplay -and (!$ProductTile -or $AdaptivePixels -or $PathGuiding -or $RestirDI -or
    $RestirGI -or $SplitDielectric -or $TemporalPixels)) {
  throw 'GpuReplay requires tiled product sampling without unrelated temporal history.'
}
if ($ProbeGapMs -and !$GhostTimingOnly) { throw 'ProbeGapMs requires GhostTimingOnly.' }
if ($GhostTimingOnly) {
  if (!$GhostSparseTiles -or $useMapping -or $GpuReplay -or !$FramesOnly) {
    throw 'GhostTimingOnly needs GhostSparseTiles and FramesOnly without mapping or replay.'
  }
  $GpuTiming = $true
}
if ($GpuWarmupMs -or $GpuReplay) { $GpuTiming = $true }
if ($GpuTiming -and (!$Exr -or $Vulkan)) { throw 'GpuTiming requires DX12 EXR output.' }
if ($ProductTile) { $AdaptiveProduct = $true }
if ($ProductCounts) {
  if (!$NoDenoise -or !$FramesOnly -or $PtRayCounts) { throw 'ProductCounts needs raw FramesOnly output without other diagnostics.' }
  $AdaptiveProduct = $true
}
if ($AdaptiveProduct) {
  if (!$PSBoundParameters.ContainsKey('ProductCandidates')) { $ProductCandidates = 4 }
  if (!$Exr -or $ProductCandidates -lt 2 -or $AdaptivePixels) { throw 'AdaptiveProduct needs EXR, at least two candidates and no split pilot pass.' }
  $planes++
}
$waveQueues = $WavefrontMode -ne 'inline'
if ($WaveProposalCounts) {
  if ($waveQueues -or !$Exr -or !$NoDenoise -or !$FramesOnly -or $ProductCounts -or
      $AdaptivePixels -or $SplitDielectric -or $RestirGI -or $PathGuiding -or $IndirectOnly) {
    throw 'WaveProposalCounts needs inline raw EXR FramesOnly output without other diagnostics or path reuse.'
  }
  $WaveProposals = $true
}
if (($WaveQueueCounts -or $WaveCapacity -or $WaveBatchRows) -and !$waveQueues) { throw 'Specify -WavefrontMode shadows or paths for queue settings.' }
if (($waveQueues -or $WaveProposals) -and !$PSBoundParameters.ContainsKey('ProductCandidates')) {
  $ProductCandidates = 4
}
if ($WaveFifo -and $WavefrontMode -ne 'paths') { throw 'WaveFifo requires -WavefrontMode paths.' }
if ($waveQueues) {
  if ($Vulkan -or !$Exr -or $ProductCandidates -lt 2 -or $ProductCounts -or $AdaptivePixels -or
      $PathGuiding -or $RestirGI -or $IndirectOnly -or $SplitDielectric) {
    throw 'Wavefront queues need DX12 EXR and product MIS without pilot, path reuse, guiding, split layers or indirect-only output.'
  }
  if ($WaveQueueCounts -and (!$FramesOnly -or !$NoDenoise)) { throw 'WaveQueueCounts needs raw FramesOnly output.' }
  $waveQueues = !$autoWave
}
if ($waveQueues) {
  # Reuse bounded queues across horizontal bands. An explicit smaller
  # capacity still allows controlled overflow experiments.
  if (!$WaveBatchRows) {
    $WaveBatchRows = $Height
    if (!$WaveCapacity) {
      $budget = if ($WavefrontMode -eq 'paths') { 1048576 } else { 524288 }
      $lines = [int][math]::Floor($budget / ($Samples*$Width))
      if ($lines -lt $Height) {
        if ($lines -ge 16) { $lines -= $lines % 16 }
        $WaveBatchRows = [math]::Max(1,$lines)
      }
    }
  }
  $WaveBatchRows = [math]::Min($Height,$WaveBatchRows)
  if (!$WaveCapacity) { $WaveCapacity = [int][math]::Min(8388608L,([long]$Samples*$Width*$WaveBatchRows)) }
}
if ($WaveProposals -and ($Vulkan -or $ProductCandidates -lt 2)) {
  throw 'WaveProposals requires DX12 and multiple product candidates.'
}
if ($ProductCandidates -gt 1 -and ($Integrator -eq 'bsdf' -or $RestirDI -or $WhiteFurnace)) {
  throw 'ProductCandidates requires MIS with direct light sampling outside ReSTIR DI and WhiteFurnace.'
}
if ($RestirDI -and (!$Exr -or $LightingMode -eq 'legacy')) { throw 'ReSTIR DI requires balanced or pruned EXR lighting.' }
if (($LightBVH -or $VisibilityCache -or $DiRayCounts) -and !$RestirDI) { throw 'LightBVH, VisibilityCache and DiRayCounts require RestirDI.' }
if ($DiRayCounts -and (!$NoDenoise -or !$FramesOnly -or $AdaptivePixels)) { throw 'DiRayCounts needs NoDenoise, FramesOnly and fixed samples.' }
if ($RestirVisibility -and !$RestirDI) { throw 'RestirVisibility requires RestirDI.' }
if ($RestirGI) {
  if (!$Exr -or $AdaptivePixels -or $LightingMode -eq 'legacy' -or $DiRayCounts) {
    throw 'RestirGI requires fixed-sample EXR, balanced or pruned lighting, and no DI ray diagnostics.'
  }
  $planes += 8
}
if ($RestirDI) { $planes += 4 }
$planes += 2 * [int]$AdaptivePixels.IsPresent + [int]$TemporalPixels.IsPresent + 2 * [int]$OidnGuides.IsPresent
if ($IndirectBudget) { $planes += 3 }
$guideRecords = if ($RefineGuide) { 32768 * 28 } elseif ($PathGuiding) { 32768 * 18 } else { 0 }
if ($RgbGuiding) { $guideRecords += 32768 * 4 }
if ($PtFilter) { $planes += 4 }
if ($PtReconnect) { $planes += 8 }
elseif ($RestirPT) { $planes += 6; $guideRecords += $guideRecords / 2 }
$waveStride = if ($WavefrontMode -eq 'paths') { 4 } else { 3 }
$packedPaths = $WavefrontMode -eq 'paths' -and $WaveCapacity -ge ([long]$Width*$WaveBatchRows*$Samples)
$waveSlots = if ($packedPaths) { $WaveCapacity } else { 2*$WaveCapacity }
if ($waveQueues) { $guideRecords += 1 + $Width*$WaveBatchRows + $waveStride*$waveSlots }
if ($ProductTile) {
  $guideRecords += [math]::Ceiling($Width/$ProductTile)*[math]::Ceiling($Height/$ProductTile)
}
$ghostCells = 0
$ghostScale = 0
$ghostGroups = 1
$ghostPages = 0
if ($GhostExplore -lt 4) { $GhostStratified=$true }
if ($GhostStratified -and !$GhostSparseTiles) { throw 'GhostStratified requires GhostSparseTiles.' }
if ($GhostVariableTiles -and !$GhostSparseTiles) { throw 'GhostVariableTiles requires GhostSparseTiles.' }
if (!$GhostVariableTiles -and ($PSBoundParameters.ContainsKey('GhostFinePeak') -or $PSBoundParameters.ContainsKey('GhostFineContrast'))) {
  throw 'GhostFinePeak and GhostFineContrast require GhostVariableTiles.'
}
if (!$GhostPairMotion -and ($GhostSparseTiles -or $GhostSeparateSources -or $GhostHalfHistory -or $PSBoundParameters.ContainsKey('GhostHistoryMiB'))) {
  throw 'Ghost source separation, packing and memory budgets require GhostPairMotion.'
}
if ($GhostTemporal -and !$GhostPairMotion) { $planes++ }
if ($Exr -and $Width * $Height * $planes + $guideRecords -gt 67108864) { throw 'Requested output and history exceed storage buffer limit.' }
if ($SpecularMotion -and (!$Exr -or $Width * $Height -gt 33554432)) {
  throw 'SpecularMotion requires -Exr and at most 33554432 pixels.'
}
$source = if (Test-Path -LiteralPath $Scene -PathType Leaf) {
  (Resolve-Path -LiteralPath $Scene).Path
} else {
  $fileName = if ($Scene.EndsWith('.json')) { $Scene } else { "$Scene.json" }
  (Resolve-Path -LiteralPath (Join-Path "$PSScriptRoot/../scenes" $fileName)).Path
}
$Scene = [IO.Path]::GetFileNameWithoutExtension($source)
if ($OutDir) { $OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir) }
$directModel = [IO.Path]::GetExtension($source) -in @('.gltf','.glb')
if ($directModel) {
  if ($SceneSnapshot) { throw 'Use import_gltf.py once before benchmarking repeated scene snapshots.' }
  if (!$OutDir) { $OutDir = Join-Path "$PSScriptRoot/../captures" "${Scene}_$(Get-Date -Format yyyyMMdd_HHmmss_fff)" }
  if (Test-Path -LiteralPath $OutDir) { throw "Choose a new output directory: $OutDir" }
  $importDir = Join-Path $OutDir 'import'
  & python "$PSScriptRoot/import_gltf.py" $source $importDir
  if ($LASTEXITCODE) { throw 'glTF import failed' }
  $source = Join-Path $importDir "$Scene.json"
}
$config = Get-Content -LiteralPath $source -Raw | ConvertFrom-Json
if ($Atlas.Count -eq 0) {
  $Atlas = @(foreach ($item in $config.textureAtlas) { Join-Path (Split-Path $source) $item })
}
$maps = @($Atlas | ForEach-Object { (Resolve-Path -LiteralPath $_).Path })
if ($maps.Count -notin @(0,3)) { throw 'Atlas requires color, normal and roughness layers.' }
$pbr = $config.gltfAtlas
if ($pbr) {
  if ($maps.Count) { throw 'A glTF texture atlas cannot be combined with -Atlas' }
  $raw = Get-Item -LiteralPath (Join-Path (Split-Path $source) $pbr.file)
  if ($raw.Length -ne 4L * $pbr.width * $pbr.height) { throw 'Invalid glTF atlas byte count' }
  $maps = @($raw.FullName)
}
Push-Location (Split-Path -Parent $PSScriptRoot)
$work = "shaders/sequence_$([guid]::NewGuid().ToString('N'))"
try {
  if (!$OutDir) { $OutDir = "captures/${Scene}_$(Get-Date -Format yyyyMMdd_HHmmss_fff)" }
  if (!$directModel -and (Test-Path -LiteralPath $OutDir)) { throw "Choose a new output directory: $OutDir" }
  if (!$FramesOnly) { Get-Command ffmpeg -ErrorAction Stop | Out-Null }
  if ($Exr) {
    & python -c "import os; os.environ['OPENCV_IO_ENABLE_OPENEXR']='1'; import numpy, cv2; assert cv2.haveImageWriter('frame.exr')"
    if ($LASTEXITCODE) { throw 'EXR output requires Python, NumPy and OpenCV with OpenEXR.' }
  }
  $dest = if ($directModel) { (Get-Item -LiteralPath $OutDir).FullName }
          else { (New-Item -ItemType Directory -Path $OutDir).FullName }
  New-Item -ItemType Directory -Path $work | Out-Null
  Copy-Item shaders/examples/31_generic_path.hlsl $work
  $prep = [Diagnostics.Stopwatch]::StartNew()
  $reuse = $null -ne $SceneSnapshot -and $SceneSnapshot.ContainsKey('binary')
  $baseShader = Join-Path (Resolve-Path $work).Path 'scene_generated.hlsl'
  $binary = [IO.Path]::ChangeExtension($baseShader, '.bin')
  if ($null -ne $SceneSnapshot) {
    # A snapshot lives only for this comparison. Refuse mixed inputs across runs.
    $dir = Split-Path $source
    $deps = @($source, 'tools/gen_scene.ps1', 'tools/gltf_mesh.ps1',
              'tools/mtlx_material.ps1', 'tools/light_tables.py') + $maps
    foreach ($obj in $config.objects) {
      if ($obj.type -ne 'mesh') { continue }
      $asset = Join-Path $dir $obj.asset
      $deps += $asset
      $model = Get-Content -LiteralPath $asset -Raw -Encoding utf8 | ConvertFrom-Json
      foreach ($buffer in $model.buffers) {
        if ($buffer.uri -notlike 'data:*') { $deps += Join-Path (Split-Path $asset) $buffer.uri }
      }
    }
    if ($config.environment.map) { $deps += [IO.Path]::Combine($dir,$config.environment.map) }
    foreach ($mat in $config.materials.PSObject.Properties) {
      foreach ($file in @($mat.Value.materialx, $mat.Value.emissionMap)) {
        if ($file) { $deps += [IO.Path]::Combine($dir,$file) }
      }
    }
    $key = (Get-FileHash -LiteralPath ($deps | Sort-Object -Unique)).Hash -join ':'
  }
  if ($reuse) {
    if ($SceneSnapshot.source -ne $source -or $SceneSnapshot.key -ne $key) {
      throw 'Scene inputs changed during comparison. Start a new benchmark.'
    }
    [IO.File]::WriteAllBytes($baseShader, $SceneSnapshot.shader)
    [IO.File]::WriteAllBytes($binary, $SceneSnapshot.binary)
  } else {
    & ./tools/gen_scene.ps1 -Scene $source -Out $baseShader
    if ($null -ne $SceneSnapshot) {
      $SceneSnapshot.source = $source
      $SceneSnapshot.key = $key
      $SceneSnapshot.shader = [IO.File]::ReadAllBytes($baseShader)
      $SceneSnapshot.binary = [IO.File]::ReadAllBytes($binary)
    }
  }
  $prep.Stop()
  if ($autoWave) {
    Add-Content $baseShader "`n#define RESEARCH_SEED (uint(iSandGrid.x) | (uint(iSandGrid.y)<<16))" -Encoding utf8
  } else {
    Add-Content $baseShader "`n#define RESEARCH_SEED ${Seed}u" -Encoding utf8
  }
  $pathStride = 4
  if ($autoWave -or $WavefrontMode -eq 'paths') {
    if (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (GLTF_PBR_MAPS|EMISSION_ELLIPSE|SPECULAR_OCEAN_AA|SPECULAR_NORMAL_AA)') {
      $pathStride = 8
    } elseif (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define EMISSION_RAY_CONE') {
      $pathStride = 5
    }
  }
  if ($waveQueues) {
    if ($WavefrontMode -eq 'shadows' -and !(Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (HAS_MESH_LIGHTS|SAMPLE_ENVIRONMENT)')) {
      throw 'Shadow queues need an emissive mesh or a sampled environment.'
    }
    if ($WavefrontMode -eq 'paths') {
      $waveStride = $pathStride
      if ($WaveFifo) { Add-Content $baseShader '#define WAVE_FIFO' -Encoding utf8 }
      if ($packedPaths) { Add-Content $baseShader '#define WAVE_PACKED_PATHS' -Encoding utf8 }
      if ($waveStride -gt 4) {
        $guideRecords += ($waveStride-4)*$waveSlots
        if ($Width*$Height*$planes + $guideRecords -gt 67108864) { throw 'Ray footprint queue exceeds storage. Reduce WaveCapacity.' }
      }
      Add-Content $baseShader '#define WAVE_PATHS' -Encoding utf8
    } else {
      Add-Content $baseShader '#define WAVE_SHADOWS' -Encoding utf8
    }
    Add-Content $baseShader "#define WAVE_CAPACITY $WaveCapacity`n#define WAVE_STRIDE $waveStride`n#define WAVE_ROWS $WaveBatchRows" -Encoding utf8
    if ($WaveQueueCounts) { Add-Content $baseShader '#define WAVE_QUEUE_COUNTS' -Encoding utf8 }
  }
  if ($WaveProposalCounts) {
    if (!(Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (HAS_MESH_LIGHTS|ENV_WIDTH )')) {
      throw 'WaveProposalCounts requires an emissive mesh or environment map.'
    }
    Add-Content $baseShader '#define WAVE_PROPOSAL_COUNTS' -Encoding utf8
  }
  if ($WaveProposals) { Add-Content $baseShader '#define WAVE_PROPOSALS' -Encoding utf8 }
  if ($ProductTile) { Add-Content "$work/scene_generated.hlsl" "#define PRODUCT_TILE $ProductTile" -Encoding utf8 }
  if ($AdaptiveProduct) { Add-Content "$work/scene_generated.hlsl" '#define ADAPTIVE_PRODUCT' -Encoding utf8 }
  if ($ProductCounts) { Add-Content "$work/scene_generated.hlsl" '#define PRODUCT_COUNTS' -Encoding utf8 }
  if ($ProductCandidates -gt 1) { Add-Content "$work/scene_generated.hlsl" "#define PRODUCT_CANDIDATES $ProductCandidates" -Encoding utf8 }
  if ($Integrator -eq 'bsdf') { Add-Content "$work/scene_generated.hlsl" '#define BSDF_ONLY' -Encoding utf8 }
  $opaque = Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define NO_DIELECTRIC_PATHS'
  if ($Dxr -and (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (WIND_DEFORMATION|GEN_TRIANGLE_COUNT 0$)')) { throw 'DXR requires static mesh geometry.' }
  if ($RestirDI) {
    if (!$opaque -or $Integrator -eq 'bsdf' -or !(Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (GEN_POINT_COUNT [1-9]|HAS_MESH_LIGHTS|ENV_WIDTH )') -or
        (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (HAS_SUBSURFACE_PATHS|WIND_DEFORMATION)')) {
      throw 'ReSTIR DI requires MIS and static opaque geometry without subsurface scattering. Include point lights, emissive triangles or an environment map.'
    }
    if ($StableDI) { Add-Content $baseShader '#define STABLE_DI' -Encoding utf8 }
    if ($LightBVH) {
      $tree = & python "$PSScriptRoot/light_bvh.py" $source $binary
      if ($LASTEXITCODE -ne 0) { throw 'Light BVH generation failed.' }
      Add-Content $baseShader $tree -Encoding utf8
    }
    if ($DiRayCounts) { Add-Content $baseShader '#define DI_RAY_COUNTS' -Encoding utf8 }
    if ($VisibilityCache) { Add-Content $baseShader '#define DI_VIS_CACHE' -Encoding utf8 }
    elseif ($RestirVisibility) { Add-Content $baseShader '#define RESTIR_VISIBILITY' -Encoding utf8 }
    Add-Content $baseShader "#define RESTIR_CANDIDATES $RestirCandidates" -Encoding utf8
  }
  if ($NeuralCache -or $NrcTraining) {
    if (!$opaque -or !$Exr -or $PathGuiding -or $RestirGI -or $RestirDI -or $waveQueues -or $AdaptivePixels -or $IndirectOnly -or $SplitDielectric) {
      throw 'Neural cache uses opaque inline EXR paths without other reuse methods.'
    }
    if ($NrcTraining) {
      if ($NeuralCache -or $Samples -ne 1 -or !$NoDenoise -or !$FramesOnly -or $ExrHalf) { throw 'NRC training needs single-sample FLOAT raw captures.' }
      $index = @{Position=1; Normal=2; Albedo=3; Suffix=4}[$NrcTraining]
      Add-Content $baseShader "#define NRC_TRAINING $index" -Encoding utf8
    } else {
      $model = & python tools/neural_cache.py $source $NeuralCache --emit
      if ($LASTEXITCODE) { throw 'Could not validate neural cache.' }
      Add-Content $baseShader $model -Encoding utf8
    }
  }
  if ($CausticPartition) {
    if ($opaque) { throw 'CausticPartition needs dielectric paths.' }
    Add-Content $baseShader '#define CAUSTIC_PARTITION' -Encoding utf8
  }
  if ($SunManifold) {
    if ($opaque -or !($config.lights | Where-Object { $_.type -eq 'sun' })) { throw 'SunManifold needs a transmissive scene with a sun.' }
    Add-Content $baseShader '#define SUN_MANIFOLD' -Encoding utf8
  }
  if ($SpectralBands) {
    if ($opaque -or $PathGuiding -or $RestirDI -or $RestirGI -or $SplitDielectric -or $AdaptiveProduct -or $waveQueues) {
      throw 'SpectralBands needs inline dielectric paths without reuse or split history.'
    }
    Add-Content $baseShader ("#define SPECTRAL_BANDS`n#define SPECTRAL_ABBE " + $Abbe.ToString('F6',[cultureinfo]::InvariantCulture)) -Encoding utf8
  }
  if ($Glints) {
    if ($BsdfMode -ne 'legacy' -or $RestirGI -or $RestirDI -or $waveQueues) { throw 'Glints currently requires legacy BSDF with inline lighting.' }
    Add-Content $baseShader ("#define FLAKE_NDF`n#define FLAKE_SCALE " + $FlakeScale.ToString('F8',[cultureinfo]::InvariantCulture)) -Encoding utf8
  }
  $lensModel = $null
  if ($GhostPairMotion -and (!$GhostTemporal -or !$ForwardGhostRays)) {
    throw 'GhostPairMotion needs GhostTemporal and ForwardGhostRays.'
  }
  if ($GhostTemporal -and (!$ForwardGhostRays -or $GhostTemporal -lt 2)) {
    throw 'GhostTemporal needs ForwardGhostRays and a history limit of 2 to 64.'
  }
  if ($ForwardGhostOnly -and (!$ForwardGhostRays -or !$NoDenoise)) {
    throw 'ForwardGhostOnly requires ForwardGhostRays and NoDenoise for linear ghost output.'
  }
  if ($GhostFilterRadius -and (!$ForwardGhostRays -or (!$GhostPairMotion -and $Width*$Height -gt 16121856))) {
    throw 'GhostFilterRadius needs ForwardGhostRays and at most 16121856 pixels of scratch space.'
  }
  if ($ForwardGhostRays -and (!$Exr -or !$opaque -or $LensEffects -eq 'off' -or
      $AdaptivePixels -or $IndirectOnly -or $Vulkan -or $LightingMode -eq 'legacy')) {
    throw 'ForwardGhostRays requires opaque fixed-sample DX12 EXR and a photographic lens.'
  }
  if ($FastChromatic -and ($LensEffects -eq 'off' -or $AdaptivePixels -or !$Exr -or ($Samples % 2))) {
    throw 'FastChromatic requires EXR, chromatic lens effects and even fixed samples.'
  }
  if ($PupilQmc) { Add-Content $baseShader '#define PUPIL_QMC' -Encoding utf8 }
  if ($LensEffects -ne 'off') {
    $profileJson = & python tools/lens_profile.py $source $LensEffects
    if ($LASTEXITCODE) { throw 'Invalid lens profile.' }
    $lensModel = $profileJson | ConvertFrom-Json
    if (($lensModel.defines -contains '#define LENS_PHOTO') -and
        ($config.camera.sensorHeightMm * [math]::Sqrt(1 + [math]::Pow($Width / $Height,2)) -gt 32)) {
      throw 'Photo prescription requires a sensor diagonal up to 32 mm.'
    }
    if (($lensModel.defines -contains '#define LENS_COMPOUND') -and
        ($config.camera.sensorHeightMm * [math]::Sqrt(1 + [math]::Pow($Width / $Height,2)) -gt (2 * $lensModel.parameters.referenceFieldMm))) {
      throw 'Compound profile exceeds the calibrated sensor diagonal.'
    }
    if ($waveQueues -or $NrcTraining -or $RestirGI -or $PtReconnect) {
      throw 'LensEffects requires inline camera paths without GI reconnection or NRC training.'
    }
    if ($lensModel.effects -contains 'chromatic' -and ($PathGuiding -or $RestirDI -or $SplitDielectric -or $AdaptiveProduct)) {
      throw 'Chromatic camera rays require independent paths without replay or split history.'
    }
    if ($FastChromatic) {
      if ($lensModel.effects -notcontains 'chromatic') { throw 'FastChromatic needs chromatic lens effects.' }
      Add-Content $baseShader '#define FAST_CHROMATIC' -Encoding utf8
    }
    Add-Content $baseShader $lensModel.defines -Encoding utf8
    if ($ForwardGhostRays) {
      $sources = @($config.objects | Where-Object { $_.type -eq 'sphere' -and $config.materials.($_.material).emissionStrength -gt 0 })
      $otherSources=Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (HAS_MESH_LIGHTS|ENV_WIDTH )'
      if ((!$sources.Count -and !$otherSources) -or $lensModel.defines -notcontains '#define PHOTO_GHOST') {
        throw 'ForwardGhostRays needs ghosts=true and an emissive sphere, mesh or HDR environment.'
      }
      if ($sources.Count) { Add-Content $baseShader '#define FG_SPHERES' -Encoding utf8 }
      if ($GhostPairMotion) {
        $pairs=[int](($lensModel.defines | Where-Object { $_ -match '^#define PHOTO_PAIRS ' }) -split ' ')[-1]
        if ($pairs -le 0) { throw 'Reflection pair table missing.' }
        if ($GhostSeparateSources) {
          $meshGroups=Select-String -LiteralPath $baseShader -Pattern '^#define FG_MESH_GROUPS (\d+)'
          $ghostGroups=$sources.Count
          if ($meshGroups) { $ghostGroups+=[int]$meshGroups.Matches[0].Groups[1].Value }
          if (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define ENV_WIDTH ') { $ghostGroups++ }
          Add-Content $baseShader "#define FG_SEPARATE_SOURCES" -Encoding utf8
        }
        $layers=[long]$pairs*$ghostGroups
        if ($layers -lt 1 -or $layers -gt 4096) { throw 'Expected 1 to 4096 ghost layers. Reduce emitter groups or disable GhostSeparateSources.' }
        Add-Content $baseShader "#define FG_LAYERS $layers" -Encoding utf8
        if ($GhostHalfHistory) { Add-Content $baseShader '#define FG_HALF_HISTORY' -Encoding utf8 }
        $ghostScale=1
        do {
          $bank=$layers*[math]::Ceiling($Width/$ghostScale)*[math]::Ceiling($Height/$ghostScale)
          # Align each packed bank separately so reads never alias current-frame writes.
          $ghostCells=[long](2*$bank)
          if ($GhostHalfHistory) { $ghostCells=[long](2*[math]::Ceiling($bank/2)) }
          if (2*$bank -le 16121856 -and ($GhostSparseTiles -or $ghostCells -le $GhostHistoryMiB*65536)) { break }
          $ghostScale+=2
        } while ($true)
        if ($GhostSparseTiles) {
          # Match the finest grid supported by the RGB and flow scratch planes.
          if ($Vulkan -or $AdaptivePixels) { throw 'Sparse ghost passes require DX12 and fixed pixels.' }
          # Default to 3/4 of a dense pool at this spacing. An explicit
          # budget can instead reserve all pages for reproducible studies.
          if (!$PSBoundParameters.ContainsKey('GhostHistoryMiB')) {
            $GhostHistoryMiB=[int][math]::Max(1,[math]::Ceiling(0.75*$ghostCells/65536))
          }
          $resolveCells=[long]($bank/$layers)
          $tileCount=[long]([math]::Ceiling($Width/($ghostScale*8))*[math]::Ceiling($Height/($ghostScale*8)))
          $entries=$tileCount*$layers
          $directory=[long][math]::Ceiling($entries/4)
          $maskWords=$tileCount*[math]::Ceiling($layers/32)
          if ($GhostVariableTiles) {
            $maskWords=1+2*$maskWords
            $resolveCells+=[long]([math]::Ceiling($Width/(2*$ghostScale))*[math]::Ceiling($Height/(2*$ghostScale)))
            $culture=[Globalization.CultureInfo]::InvariantCulture
            Add-Content $baseShader "#define FG_FINE_PEAK $($GhostFinePeak.ToString('E9',$culture))" -Encoding utf8
            Add-Content $baseShader "#define FG_FINE_CONTRAST $($GhostFineContrast.ToString('E9',$culture))" -Encoding utf8
          }
          if (1+$maskWords+4*$directory -gt $bank) { throw 'Ghost grid too small for sparse tile metadata.' }
          if ($GhostStratified) {
            if (1+$maskWords+4*$directory+8*$pairs -gt $bank) { throw 'Ghost scratch too small for pupil masks.' }
            Add-Content $baseShader "#define FG_EXPLORE ${GhostExplore}u" -Encoding utf8
            $resolveCells+=8*$pairs
          }
          $pageSize=if ($GhostHalfHistory) {32} else {64}
          $ghostPages=[long][math]::Min([double]$entries,[math]::Floor(($GhostHistoryMiB*32768-$directory-[math]::Ceiling($resolveCells/2))/$pageSize))
          if ($ghostPages -lt 1) { throw 'Increase GhostHistoryMiB to fit the sparse directory and pages.' }
          $ghostCells=2*($directory+$pageSize*$ghostPages)
          Add-Content $baseShader "#define FG_POOL_CELLS ${ghostCells}u" -Encoding utf8
          $ghostCells+=$resolveCells
          Add-Content $baseShader "#define FG_PAGES ${ghostPages}u" -Encoding utf8
          Add-Content $baseShader "#define FG_DIRECTORY ${directory}u" -Encoding utf8
        }
        if ($Width*$Height*$planes+$guideRecords+$ghostCells -gt 67108864) { throw 'Ghost pair history exceeds GPU storage.' }
        $guideRecords+=$ghostCells
        Add-Content $baseShader "#define FG_PAIR_SCALE $ghostScale" -Encoding utf8
      }
      if ($GhostTemporal) { Add-Content $baseShader "#define FG_HISTORY $GhostTemporal" -Encoding utf8 }
      Add-Content $baseShader "#define FORWARD_GHOST_RAYS $ForwardGhostRays" -Encoding utf8
      if ($ForwardGhostOnly) { Add-Content $baseShader '#define FORWARD_GHOST_ONLY' -Encoding utf8 }
      if ($GhostFilterRadius) { Add-Content $baseShader "#define FG_RADIUS $GhostFilterRadius" -Encoding utf8 }
      if (!$lensModel.parameters.veil) { Add-Content $baseShader '#undef PHOTO_STRAY' -Encoding utf8 }
    }
  }
  if ($CameraShutter) {
    if (!$Exr -or ($null -eq $config.camera.velocity -and $null -eq $config.camera.move)) { throw 'CameraShutter requires EXR and camera.velocity or camera.move.' }
    Add-Content $baseShader '#define CAMERA_SHUTTER' -Encoding utf8
  }
  if ($TemporalZ) { Add-Content $baseShader '#define TEMPORAL_Z' -Encoding utf8 }
  if ($PtExpected) { Add-Content $baseShader '#define PT_EXPECTED' -Encoding utf8 }
  if ($PtMutation) { Add-Content $baseShader '#define PT_MUTATION' -Encoding utf8 }
  if ($LightingMode -eq 'legacy') { Add-Content $baseShader '#define LEGACY_LIGHTING' -Encoding utf8 }
  if ($LightingMode -eq 'balanced') { Add-Content $baseShader '#define BALANCED_LIGHTING' -Encoding utf8 }
  if ($PathGuiding) {
    if (!$Exr -or $AdaptivePixels -or $LightingMode -eq 'legacy' -or !$opaque -or $SplitDielectric -or
        (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (HAS_SUBSURFACE_PATHS|WIND_DEFORMATION|DISPLACED_SWELLS)')) {
      throw 'PathGuiding requires non-pilot EXR, balanced or pruned lighting and static opaque surfaces without subsurface scattering.'
    }
    if ($RgbGuiding) { Add-Content $baseShader '#define RGB_GUIDING' -Encoding utf8 }
    if ($PtRayCounts) { Add-Content $baseShader '#define PT_RAY_COUNTS' -Encoding utf8 }
    if ($PtFilter) { Add-Content $baseShader '#define PT_FILTER' -Encoding utf8 }
    if ($PtConfidence) { Add-Content $baseShader '#define PT_CONFIDENCE' -Encoding utf8 }
    if ($PtReconnect) { Add-Content $baseShader "#define PT_RECONNECT`n#define PT_NEIGHBORS $PtNeighbors" -Encoding utf8 }
    elseif ($RestirPT) { Add-Content $baseShader "#define RESTIR_PT`n#define PT_NEIGHBORS $PtNeighbors" -Encoding utf8 }
    if ($RefineGuide) { Add-Content $baseShader '#define REFINE_GUIDE' -Encoding utf8 }
    if ($IndirectBudget) { Add-Content $baseShader '#define INDIRECT_BUDGET' -Encoding utf8 }
    Add-Content $baseShader "#define PATH_GUIDING`n#define GUIDE_CELL_SIZE $GuideCellSize`n#define GUIDE_STRENGTH $GuideStrength" -Encoding utf8
  }
  if ($RestirGI) {
    if (!$opaque -or $SplitDielectric -or (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define (HAS_SUBSURFACE_PATHS|WIND_DEFORMATION|DISPLACED_SWELLS)')) {
      throw 'RestirGI requires static opaque geometry without subsurface scattering.'
    }
    Add-Content $baseShader "#define RESTIR_GI`n#define GI_NEIGHBORS $GiNeighbors" -Encoding utf8
  }
  if ($CoatHoldout) { Add-Content $baseShader '#define COAT_HOLDOUT' -Encoding utf8 }
  if ($BsdfMode -eq 'walkcoat') { Add-Content $baseShader '#define WALK_COAT' -Encoding utf8 }
  if ($CoatDirections) { Add-Content $baseShader '#define COAT_DIRECTIONS' -Encoding utf8 }
  if ($WhiteFurnace) { Add-Content $baseShader '#define WHITE_FURNACE' -Encoding utf8 }
  if ($BsdfMode -ne 'legacy') { Add-Content $baseShader '#define GGX_ENERGY' -Encoding utf8 }
  if ($CoatUniformPhi) { Add-Content $baseShader '#define COAT_UNIFORM_PHI' -Encoding utf8 }
  if ($CoatSampling) { Add-Content $baseShader '#define COAT_SAMPLING' -Encoding utf8 }
  if ($CoatAzimuth) { Add-Content $baseShader '#define COAT_AZIMUTH' -Encoding utf8 }
  if ($CoatScatter) { Add-Content $baseShader '#define COAT_SCATTER' -Encoding utf8 }
  if ($BsdfMode -eq 'roughplastic') { Add-Content $baseShader '#define ROUGH_PLASTIC' -Encoding utf8 }
  if ($BsdfMode -in @('layered','roughplastic','walkcoat')) { Add-Content $baseShader '#define LAYERED_BSDF' -Encoding utf8 }
  if ($BsdfMode -in @('multi','layered','roughplastic','walkcoat')) { Add-Content $baseShader '#define GGX_MULTI' -Encoding utf8 }
  if ($DiffuseReference) { Add-Content $baseShader '#define DIFFUSE_REFERENCE' -Encoding utf8 }
  if ($IndirectClamp -gt 0) { Add-Content $baseShader "#define INDIRECT_CLAMP $IndirectClamp" -Encoding utf8 }
  if ($SecondaryRoughness -gt 0) { Add-Content $baseShader "#define SECONDARY_ROUGHNESS $SecondaryRoughness" -Encoding utf8 }
  if ($IndirectOnly) {
    if (!$opaque -or $SplitDielectric -or (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define HAS_SUBSURFACE_PATHS')) {
      throw 'IndirectOnly measures opaque surface bounces without subsurface or dielectric paths.'
    }
    Add-Content $baseShader '#define INDIRECT_ONLY' -Encoding utf8
  }
  $windMotion = Select-String -Quiet -LiteralPath "$work/scene_generated.hlsl" -Pattern '^#define WIND_MOTION'
  $foliage = Select-String -Quiet -LiteralPath "$work/scene_generated.hlsl" -Pattern '^#define FOLIAGE_TAA'
  if (($foliage -or $windMotion) -and $Exr -and !$NoDenoise -and !$SpecularMotion -and
      !$PSBoundParameters.ContainsKey('PrimaryMotion') -and $Width*$Height*($planes+1)+$guideRecords -le 67108864) {
    $PrimaryMotion = $true
  }
  $guided = $Exr -and !$NoVarianceHistory -and (Select-String -Quiet -LiteralPath "$work/scene_generated.hlsl" -Pattern '^#define (SPECULAR_(NORMAL|OCEAN)|GLTF_NORMAL)_AA')
  if ($guided) { Add-Content "$work/scene_generated.hlsl" '#define HISTORY_VARIANCE' -Encoding utf8 }
  $canResolve = ($PrimaryMotion -or $SpecularMotion -or $guided) -and !$NoDenoise -and $OidnDevice -ne 'cpu'
  if ($TemporalDevice -like 'cuda*' -and !$canResolve) {
    throw 'CUDA history requires CUDA OIDN and motion or variance guides.'
  }
  if ($canResolve -and $TemporalDevice -ne 'cpu') {
    $dll = 'build/temporal/temporal_cuda.dll'
    if (!(Test-Path $dll) -or (Get-Item $dll).LastWriteTimeUtc -lt (Get-Item tools/temporal_cuda.cu).LastWriteTimeUtc) {
      try {
        & ./tools/build_temporal_cuda.ps1
      } catch {
        if ($TemporalDevice -ne 'auto') { throw }
        Write-Warning "CUDA temporal build unavailable, using CPU history. $_"
        $TemporalDevice = 'cpu'
      }
    }
  }
  $rate = $Fps.ToString([Globalization.CultureInfo]::InvariantCulture)
  # A generic scene never reads the sand simulation. Preserve the built-in
  # procedural atlas for legacy materials without explicit texture files.
  $sandAtlas = !$maps.Count -and (Select-String -Quiet -LiteralPath $baseShader -Pattern '^#define HAS_MATERIAL_ATLAS')
  $flags = @('--headless','--nosplat','--pause','--ss=1',"--width=$Width","--height=$Height",
    "--samples=$Samples","--sequence=$Frames","--fps=$rate","--start-frame=$StartFrame","--out=$dest/frame")
  if (!$ProductTile -or $Vulkan -or $sandAtlas) { $flags += '--sand' }
  $format = 'bmp'
  if ($Exr) { $flags += '--linear-output'; $format = 'rgba32f' }
  if ($PrimaryMotion) {
    Add-Content "$work/scene_generated.hlsl" '#define PRIMARY_MOTION' -Encoding utf8
    $flags += '--specular-guide'
  }
  if ($SpecularMotion) {
    Add-Content "$work/scene_generated.hlsl" '#define PATH_GUIDE' -Encoding utf8
    $flags += '--specular-guide'
    if ($SplitDielectric) {
      Add-Content "$work/scene_generated.hlsl" '#define SPLIT_DIELECTRIC' -Encoding utf8
      $flags += '--split-dielectric'
      if ($DielectricSampling) {
        $flags += '--branch-stats'
        $defs = @('#define BRANCH_STATS')
        if ($DielectricSampling -ne 'Fresnel') { $defs += '#define STRATIFIED_BRANCHES' }
        if ($DielectricSampling -eq 'Uniform') { $defs += '#define UNIFORM_BRANCHES' }
        if ($DielectricSampling -in @('Adaptive','Temporal')) { $defs += '#define ADAPTIVE_BRANCHES' }
        if ($DielectricSampling -eq 'Temporal') {
          $defs += '#define BRANCH_HISTORY'
          $flags += '--branch-history'
        }
        Add-Content "$work/scene_generated.hlsl" $defs -Encoding utf8
      }
    }
  }
  if ($AdaptivePixels) {
    Add-Content "$work/scene_generated.hlsl" '#define ADAPTIVE_PIXELS' -Encoding utf8
    $flags += '--adaptive-pixels'
    if ($TemporalPixels) {
      Add-Content "$work/scene_generated.hlsl" '#define TEMPORAL_PIXELS' -Encoding utf8
      $flags += '--temporal-pixels'
    }
  }
  if ($OidnGuides) {
    Add-Content "$work/scene_generated.hlsl" '#define OIDN_GUIDES' -Encoding utf8
    $flags += '--oidn-guides'
  }
  if ($RgbGuiding) { $flags += '--rgb-guiding' }
  # The reconnection path shares the eight-plane GI storage layout.
  if ($PtFilter) { $flags += '--pt-filter' }
  if ($PtReconnect) { $flags += '--restir-gi' }
  elseif ($RestirPT) { $flags += '--restir-pt' }
  if ($RefineGuide) { $flags += '--refine-guide' }
  $skipPhotonClear = !$GhostPairMotion -and !$GhostFilterRadius -and $Exr -and !$Vulkan -and ($opaque -or $SunManifold) -and $LightingMode -ne 'legacy'
  if ($GhostPairMotion) { $flags += "--ghost-history-cells=$ghostCells" }
  elseif ($GhostTemporal) { $flags += '--ghost-temporal' }
  if ($GhostVariableTiles) { $flags += "--ghost-variable" }
  if ($GhostSparseTiles) { $flags += "--ghost-grid-scale=$ghostScale" }
  if ($skipPhotonClear) { $flags += '--skip-photon-clear' }
  if ($GhostTimingOnly) { $flags += @('--gpu-probe',"--probe-gap-ms=$ProbeGapMs") }
  if ($GpuReplay) { $flags += '--gpu-replay' }
  if ($GpuTiming) { $flags += @('--gpu-timing',"--gpu-warmup-ms=$GpuWarmupMs") }
  if ($WaveProposals) { $flags += '--wave-proposals' }
  if ($ProductTile) { $flags += "--product-tile=$ProductTile" }
  if ($AdaptiveProduct) { $flags += '--adaptive-product' }
  if ($IndirectBudget) { $flags += '--indirect-budget' }
  if ($PathGuiding) { $flags += '--path-guiding' }
  if ($RestirGI) { $flags += '--restir-gi' }
  if ($RestirDI) { $flags += '--restir-di' }
  if ($Dxr) { $flags += '--dxr' }
  if ($Vulkan) { $flags += '--vulkan' }
  if ($pbr) {
    $flags += @("--atlas=$($maps[0])","--atlasw=$($pbr.width)","--atlash=$($pbr.height)")
  } elseif ($maps.Count) {
    if (Select-String -LiteralPath "$work/scene_generated.hlsl" -SimpleMatch '#define SPECULAR_NORMAL_AA' -Quiet) {
      $flags += '--normal-mips'
    }
    & ./tools/pack_texture.ps1 -In $maps -Out "$work/atlas.rgba"
    $meta = Get-Content "$work/atlas.json" -Raw | ConvertFrom-Json
    $flags += @("--atlas=$work/atlas.rgba","--atlasw=$($meta.width)","--atlash=$($meta.height)")
  }
  if ($autoWave) {
    $waveWatch = [Diagnostics.Stopwatch]::StartNew()
    $flags += "--wave-seed=$Seed"
    $limit = [long][math]::Min(1MB*[double]$WaveMemoryMiB,16.0*(67108864-$Width*$Height*$planes-$guideRecords))
    $job = @{
      work=$work; width=$Width; height=$Height; samples=$Samples; start=$StartFrame
      stride=$pathStride; budget=$limit; flags=$flags
      cacheOnly=[bool]$WaveCacheOnly
      cache=(Join-Path $env:LOCALAPPDATA 'ShaderLab/wave-cache'); refresh=[bool]$WaveRefresh
      report="$dest/wave_selection.json"
    }
    $job | ConvertTo-Json -Depth 6 | Set-Content "$work/probe.json" -Encoding utf8
    & python "$PSScriptRoot/wave_autotune.py" "$work/probe.json"
    if ($LASTEXITCODE) { throw 'Wavefront calibration failed.' }
    $decision = Get-Content "$dest/wave_selection.json" -Raw | ConvertFrom-Json
    if ($decision.prepared) { $flags += '--wave-prepared' }
    if ($decision.reason -eq 'missing baseline') { Write-Warning 'Calibration failed. Using inline. See wave_selection.json.' }
    $chosen = $decision.plan
    $WavefrontMode = $chosen.mode
    $WaveFifo = [bool]$chosen.fifo
    $WaveBatchRows = $chosen.rows
    $WaveCapacity = $chosen.capacity
    $waveStride = $chosen.stride
    $waveQueues = $WavefrontMode -ne 'inline'
    $packedPaths = $WavefrontMode -eq 'paths'
    $waveSlots = if ($packedPaths) { $WaveCapacity } else { 2*$WaveCapacity }
    $waveWatch.Stop()
    Write-Host "Wave selection = $WavefrontMode, FIFO $WaveFifo, rows $WaveBatchRows, cache $($decision.cacheHit), $($decision.reason)"
  }
  if ($waveQueues) { $flags += @("--wave-capacity=$WaveCapacity","--wave-stride=$waveStride","--wave-rows=$WaveBatchRows") }
  if ($Exr) {
    $params = @($dest,$Width,$Height,$source,"--fps",$rate,"--samples",$Samples)
    $params += @('--compression',$ExrCompression)
    $params += @('--temporal-device',$TemporalDevice.ToLowerInvariant())
    $params += @('--oidn-device',$OidnDevice.ToLowerInvariant())
    if ($FireflySigma -gt 0) { $params += @('--firefly-sigma',"$FireflySigma") }
    if ($OidnGuides) { $params += '--oidn-guides' }
    if ($AdaptivePixels) { $params += '--adaptive-pixels' }
    if ($IndirectBudget) { $params += '--indirect-budget' }
    if ($DielectricSampling) { $params += @('--branch-stats',$DielectricSampling.ToLowerInvariant()) }
    if ($SplitDielectric) {
      $params += @('--split-dielectric','--glass-flow',$GlassFlow.ToLowerInvariant())
      if ($CombinedOnly) { $params += '--combined-only' }
    }
    if ($PrimaryMotion) {
      $params += '--primary-motion'
      if ($foliage) { $params += '--foliage-taa' }
    }
    if ($SpecularMotion) { $params += '--path-guide' }
    if ($guided) { $params += '--variance-guide' }
    if ($NoDenoise) { $params += '--raw-only' }
    if (!$FramesOnly) { $params += '--preview' }
  }
  if ($useMapping) {
    if ($SyncMapped) { $flags += '--sync-mapped' }
    if ($ExrHalf) {
      $flags += '--exr-half'
      if ($guided) { $flags += '--exr-variance' }
    }
    if ($ExrCopyQueue) { $flags += '--exr-copy-queue' }
    if ($VerifyExrCopy) { $flags += '--verify-exr-copy' }
    if ($ExrNoPresent) { $flags += '--exr-no-present' }
    if ($ExrPipeline) { $flags += '--exr-pipeline' }
    $jobPath = "$work/stream.json"
    [ordered]@{ command = @('./build/Release/shaderlab.exe',"$work/31_generic_path.hlsl") + $flags
                frames = $Frames; start = $StartFrame; syncMapped = [bool]$SyncMapped; syncBatch = $SyncBatch; workers = $(if ($SyncMapped) {0} else {$ExrWorkers}); half = [bool]$ExrHalf
                threads = $ExrThreads
                gpuCheck = [bool]($ExrHalf -and $ExrCopyQueue) } |
      ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $jobPath -Encoding utf8
  }
  $timer = [Diagnostics.Stopwatch]::StartNew()
  if ($useMapping) {
    & python ./tools/hdr_sequence.py @params --stream-job $jobPath
  } else {
    & ./build/Release/shaderlab.exe "$work/31_generic_path.hlsl" @flags | Out-Host
  }
  $renderExit = $LASTEXITCODE
  if ($renderExit -ne 0) { throw "Sequence failed (exit $renderExit). See $dest and .shaderlab_trace.txt." }
  $gpuMedian = $null
  if ($GpuTiming) {
    $rows = @(Import-Csv -LiteralPath "$dest/frame_gpu.csv")
    if ($rows.Count -ne $Frames) { throw 'Incomplete GPU timing.' }
    if ($GhostSparseTiles -and $rows[0].PSObject.Properties['ghost_active_pages']) {
      $peak=[long](($rows | ForEach-Object { [long]$_.ghost_active_pages } | Measure-Object -Maximum).Maximum)
      if ($peak -gt $ghostPages) {
        Write-Warning "Ghost history needs up to $peak pages, capacity $ghostPages. Some tiles lost temporal reuse. Increase GhostHistoryMiB."
      }
    }
    $times = @($rows | ForEach-Object { [double]$_.total_ms } | Sort-Object)
    $gpuMedian = ($times[[int][math]::Floor(($Frames-1)/2)] + $times[[int][math]::Floor($Frames/2)]) / 2
  }
  if ($GhostTimingOnly) {
    [ordered]@{frames=$Frames;gapMs=$ProbeGapMs;width=$Width;height=$Height;gpuMedianMs=$gpuMedian;command=$flags} |
      ConvertTo-Json -Depth 3 | Set-Content "$dest/probe.json" -Encoding utf8
    Write-Output $dest
    return
  }
  $outputs = if ($useMapping) { @(Get-ChildItem -LiteralPath "$dest/raw" -Filter 'frame_*.exr') }
             else { @(Get-ChildItem -LiteralPath $dest -Filter "frame_*.$format") }
  if (@($outputs).Count -ne $Frames) {
    throw 'Incomplete sequence. Check .shader_errors.txt and .shaderlab_trace.txt.'
  }
  $renderMs = $timer.ElapsedMilliseconds
  if ($useMapping) {
    $mappedInfo = Get-Content -Raw -LiteralPath "$dest/sequence.json" | ConvertFrom-Json
    $renderMs = $mappedInfo.producerJoinMs
  } elseif ($Exr) {
    & python ./tools/hdr_sequence.py @params
    if ($LASTEXITCODE) { throw "HDR conversion failed. See $dest" }
  }
  $timer.Stop()
  # Approximate steady-state wall interval between completed raw outputs.
  # Includes readback and disk IO. No initialization, shader build, or EXR conversion.
  $intervalMs = $null
  if (!$useMapping -and @($outputs).Count -gt 1) {
    $ordered = @($outputs | Sort-Object LastWriteTimeUtc)
    $elapsedMs = ($ordered[-1].LastWriteTimeUtc - $ordered[0].LastWriteTimeUtc).TotalMilliseconds
    if ($elapsedMs -gt 0) { $intervalMs = $elapsedMs / ($outputs.Count - 1) }
  }
  $inputs = @($source, "$work/scene_generated.bin", "shaders/examples/31_generic_path.hlsl",
              "shaders/common.hlsl", "shaders/lib/sphere_mis.hlsli", "shaders/lib/light_mis.hlsli", "shaders/lib/light_storage.hlsli", "shaders/lib/ray_footprint.hlsli", "shaders/lib/wind.hlsli", "shaders/lib/specular_aa.hlsli", "tools/light_tables.py", "shaders/lib/physical_camera.hlsli", "shaders/lib/atmosphere.hlsli",
              "shaders/lib/post.hlsli", "tools/gen_scene.ps1", "build/Release/shaderlab.exe") + $maps
  if ($CoatSampling) { $inputs += 'shaders/lib/coat_sampling.hlsli' }
  if ($CoatAzimuth) { $inputs += 'shaders/lib/coat_phase.hlsli' }
  if ($BsdfMode -eq 'walkcoat') { $inputs += 'shaders/lib/coat_walk_table.hlsli' }
  if ($BsdfMode -eq 'roughplastic') { $inputs += 'shaders/lib/coat_energy_table.hlsli' }
  if ($BsdfMode -in @('layered','roughplastic','walkcoat')) { $inputs += 'shaders/lib/layered_bsdf.hlsli' }
  if ($WhiteFurnace) { $inputs += 'shaders/lib/white_furnace.hlsli' }
  if ($BsdfMode -ne 'legacy') { $inputs += @('shaders/lib/ggx_energy.hlsli','shaders/lib/ggx_energy_table.hlsli') }
  if ($LightBVH) { $inputs += @('tools/light_bvh.py','shaders/lib/light_bvh.hlsli') }
  if ($PathGuiding) { $inputs += 'shaders/lib/path_guiding.hlsli' }
  if ($NeuralCache) { $inputs += @($NeuralCache,'tools/neural_cache.py') }
  if ($Glints) { $inputs += 'shaders/lib/flake_ndf.hlsli' }
  if ($SunManifold) { $inputs += 'shaders/lib/sun_manifold.hlsli' }
  if ($TemporalZ) { $inputs += 'shaders/lib/quality_sampling.hlsli' }
  if ($lensModel) { $inputs += @('shaders/lib/lens_optics.hlsli','tools/lens_profile.py','tools/photo_lens.py','shaders/lib/photo_lens.hlsli','shaders/lib/lens_flare.hlsli') }
  if ($ForwardGhostRays) { $inputs += @('shaders/lib/forward_ghost.hlsli','shaders/lib/ghost_motion.hlsli','shaders/lib/lens_flare.hlsli') }
  if ($RestirPT -and !$PtReconnect) { $inputs += 'shaders/lib/restir_pt.hlsli' }
  if ($RestirGI -or $PtReconnect) { $inputs += 'shaders/lib/restir_gi.hlsli' }
  if ($RestirDI) { $inputs += 'shaders/lib/restir_di.hlsli' }
  if ($autoWave) { $inputs += 'tools/wave_autotune.py' }
  if ($waveQueues) { $inputs += 'shaders/lib/wave_queues.hlsli' }
  if ($AdaptiveProduct) { $inputs += 'shaders/lib/product_budget.hlsli' }
  if ($IndirectBudget) { $inputs += 'shaders/lib/indirect_budget.hlsli' }
  if ($AdaptivePixels) { $inputs += 'shaders/lib/pixel_budget.hlsli' }
  if ($DielectricSampling -eq 'Temporal') { $inputs += 'shaders/lib/branch_history.hlsli' }
  if ($DielectricSampling) { $inputs += 'shaders/lib/dielectric_sampling.hlsli' }
  if ($PrimaryMotion) { $inputs += 'tools/primary_motion.py' }
  if ($SpecularMotion) { $inputs += @('shaders/lib/specular_motion.hlsli','tools/specular_motion.py') }
  $inputs += @('tools/render_sequence.ps1','tools/hdr_sequence.py')
  if ($useMapping) { $inputs += 'tools/exr_stream.py' }
  if ($ExrHalf) { $inputs += 'src/exr_pack.h' }
  if ($ExrPipeline) { $inputs += 'src/exr_publisher.h' }
  if ($pbr) { $inputs += @('shaders/lib/gltf_pbr.hlsli','src/normal_mips.h') }
  elseif ($maps.Count) { $inputs += @('tools/pack_texture.ps1','src/normal_mips.h') }
  if ($config.environment.map) { $inputs += [IO.Path]::Combine((Split-Path $source),$config.environment.map) }
  foreach ($mat in $config.materials.PSObject.Properties) {
    if ($mat.Value.emissionMap) { $inputs += [IO.Path]::Combine((Split-Path $source),$mat.Value.emissionMap) }
  }
  $hashes = foreach ($inputPath in $inputs) {
    [ordered]@{ file = Split-Path $inputPath -Leaf; sha256 = (Get-FileHash -LiteralPath $inputPath).Hash }
  }
  [ordered]@{
    scene = $Scene; integrator = $Integrator; seed = $Seed; samples = $Samples; frames = $Frames; start = $StartFrame
    width = $Width; height = $Height; fps = $Fps; linear = [bool]$Exr
    neuralCache = [bool]$NeuralCache
    nrcTraining = $NrcTraining
    causticPartition = [bool]($CausticPartition -or $SunManifold -or $SpectralBands)
    sunManifold = [bool]$SunManifold
    spectralBands = [bool]$SpectralBands
    abbe = $Abbe
    glints = [bool]$Glints
    flakeScale = $FlakeScale
    temporalZ = [bool]$TemporalZ
    cameraShutter = [bool]$CameraShutter
    lensModel = $lensModel
    pupilQmc = [bool]$PupilQmc
    fastChromatic = [bool]$FastChromatic
    forwardGhostRays = $ForwardGhostRays
    ghostFilterRadius = $GhostFilterRadius
    ghostTemporal = $GhostTemporal
    ghostPairMotion = [bool]$GhostPairMotion
    ghostPairScale = $ghostScale
    ghostSeparateSources = [bool]$GhostSeparateSources
    ghostSourceGroups = $ghostGroups
    ghostHalfHistory = [bool]$GhostHalfHistory
    ghostStratified = [bool]$GhostStratified
    ghostExplore = $GhostExplore
    ghostSparseTiles = [bool]$GhostSparseTiles
    ghostVariableTiles = [bool]$GhostVariableTiles
    ghostFinePeak = $GhostFinePeak
    ghostFineContrast = $GhostFineContrast
    ghostPageCapacity = $ghostPages
    ghostHistoryBudgetMiB = $GhostHistoryMiB
    ghostHistoryBytes = 16*$ghostCells
    ghostHistoryCells = $ghostCells
    forwardGhostOnly = [bool]$ForwardGhostOnly
    ptMutation = [bool]$PtMutation
    ptExpected = [bool]$PtExpected
    lightingMode = $LightingMode
    rgbGuiding = [bool]$RgbGuiding
    ptRayCounts = [bool]$PtRayCounts
    ptFilter = [bool]$PtFilter
    ptConfidence = [bool]$PtConfidence
    ptReconnect = [bool]$PtReconnect
    restirPT = [bool]$RestirPT
    ptNeighbors = $(if ($RestirPT) { $PtNeighbors } else { 0 })
    refineGuide = [bool]$RefineGuide
    indirectBudget = [bool]$IndirectBudget
    pathGuiding = [bool]$PathGuiding
    guideCellSize = $GuideCellSize
    guideStrength = $(if ($PathGuiding) { $GuideStrength } else { 0 })
    restirGI = [bool]$RestirGI
    giNeighbors = $(if ($RestirGI) { $GiNeighbors } else { 0 })
    indirectClamp = $IndirectClamp
    secondaryRoughness = $SecondaryRoughness
    fireflySigma = $FireflySigma
    indirectOnly = [bool]$IndirectOnly
    skipPhotonClear = [bool]$skipPhotonClear
    skipCausticPhotons = [bool]($SunManifold -or ($opaque -and $LightingMode -ne 'legacy'))
    dxr = [bool]$Dxr
    coatUniformPhi = [bool]$CoatUniformPhi
    coatSampling = [bool]$CoatSampling
    coatAzimuth = [bool]$CoatAzimuth
    coatScatter = [bool]$CoatScatter
    bsdfMode = $BsdfMode
    coatHoldout = [bool]$CoatHoldout
    coatDirections = [bool]$CoatDirections
    whiteFurnace = [bool]$WhiteFurnace
    diffuseReference = [bool]$DiffuseReference
    stableDI = [bool]$StableDI
    lightBVH = [bool]$LightBVH
    visibilityCache = [bool]$VisibilityCache
    diRayCounts = [bool]$DiRayCounts
    restirVisibility = [bool]($RestirVisibility -or $VisibilityCache)
    productTile = $ProductTile
    waveAuto = [bool]$autoWave
    waveMemoryMiB = $(if ($autoWave) { $WaveMemoryMiB } else { $null })
    waveSelectionReason = $(if ($autoWave) { $decision.reason } else { $null })
    waveProgramHit = [bool]($autoWave -and $decision.programHit)
    waveCacheHit = [bool]($autoWave -and $decision.cacheHit)
    waveSelectionMs = $(if ($autoWave) { $waveWatch.Elapsed.TotalMilliseconds } else { 0 })
    wavefrontMode = $WavefrontMode
    waveFifo = [bool]$WaveFifo
    waveScratchBytes = $(if ($waveQueues) { 16L*(1+$Width*$WaveBatchRows+$waveSlots*$waveStride) } else { 0 })
    waveBatchRows = $WaveBatchRows
    wavePackedPaths = [bool]$packedPaths
    waveCapacity = $WaveCapacity
    waveQueueCounts = [bool]$WaveQueueCounts
    waveProposals = [bool]$WaveProposals
    waveProposalCounts = [bool]$WaveProposalCounts
    gpuReplay = [bool]$GpuReplay
    gpuWarmupMs = $GpuWarmupMs
    gpuMedianMs = $gpuMedian
    adaptiveProduct = [bool]$AdaptiveProduct
    productCounts = [bool]$ProductCounts
    productCandidates = $ProductCandidates
    restirCandidates = $(if ($RestirDI) { $RestirCandidates } else { 0 })
    backend = $(if ($Vulkan) { 'Vulkan' } else { 'DX12' })
    scenePreparationMs = $prep.Elapsed.TotalMilliseconds
    reusedScene = $reuse
    renderProcessMs = $renderMs
    syncMapped = [bool]$SyncMapped
    syncBatch = $SyncBatch
    syncBatchBytes = $(if ($SyncMapped) { [long]$mappedInfo.readbackBytesPerFrame*[math]::Min([int]$Frames,[int]$SyncBatch) } else {0})
    asyncExr = [bool]$AsyncExr
    exrCopyQueue = [bool]$ExrCopyQueue
    exrNoPresent = [bool]$ExrNoPresent
    exrPipeline = [bool]$ExrPipeline
    exrReadbackSlots = $(if ($ExrPipeline) { 3 } elseif ($AsyncExr) { 2 } elseif ($SyncMapped) { 1 } else { 0 })
    exrCopyVerifiedFrames = $(if ($VerifyExrCopy) { $Frames } else { 0 })
    exrTransferTiming = [bool]($ExrCopyQueue -and (Test-Path -LiteralPath "$dest/frame_transfer_gpu.csv"))
    exrHalf = [bool]$ExrHalf
    exrCompression = $(if ($Exr) { $ExrCompression } else { $null })
    exrWorkers = $(if ($AsyncExr) { $ExrWorkers } else { 0 })
    sequenceProcessMs = $timer.ElapsedMilliseconds
    rawOutputIntervalMs = $intervalMs
    oidnGuides = [bool]$OidnGuides
    adaptivePixels = [bool]$AdaptivePixels
    temporalPixels = [bool]$TemporalPixels
    dielectricSampling = $DielectricSampling
    splitDielectric = [bool]$SplitDielectric
    primaryMotion = [bool]$PrimaryMotion
    windMotion = [bool]($windMotion -and $PrimaryMotion)
    foliageTAA = [bool]($foliage -and $PrimaryMotion)
    specularMotion = [bool]$SpecularMotion
    varianceHistoryGuide = [bool]$guided
    normalMips = ($flags -contains '--normal-mips')
    inputs = @($hashes)
  } | ConvertTo-Json -Depth 5 | Set-Content "$dest/run.json" -Encoding utf8
  Copy-Item -LiteralPath $source -Destination "$dest/scene.json"
  if (!$FramesOnly) {
    $ext = 'bmp'
    if ($Exr) { $ext = 'png' }
    elseif (!$NoDenoise -and (Test-Path "$PSScriptRoot/oidn/bin/OpenImageDenoise.dll")) {
      foreach ($file in Get-ChildItem -LiteralPath $dest -Filter 'frame_*.bmp') {
        & ./tools/denoise.ps1 -Color $file.FullName -Out "$dest/$($file.BaseName).png" -Method oidn -OidnSrgb 6>$null
      }
      $ext = 'png'
    }
    $filters = 'pad=ceil(iw/2)*2:ceil(ih/2)*2'
    if (!$Exr -and !$NoDenoise) { $filters = "hqdn3d=1:1:2:1.5,$filters" }
    & ffmpeg -loglevel error -n -framerate $rate -start_number $StartFrame -i "$dest/frame_%06d.$ext" -vf $filters -c:v libx264 -pix_fmt yuv420p -crf 15 -movflags +faststart "$dest/$Scene.mp4"
    if ($LASTEXITCODE -ne 0) { throw 'Preview encoding failed. Raw frames retained.' }
  }
  Write-Host $dest
} finally {
  $bundle = Join-Path $work '31_generic_path.hlsl.compiled'
  if (Test-Path -LiteralPath $bundle) {
    Get-ChildItem -LiteralPath $bundle -File | ForEach-Object { Remove-Item -LiteralPath $_.FullName }
    [IO.Directory]::Delete((Resolve-Path -LiteralPath $bundle).Path)
  }
  foreach ($file in @('stream.json','probe.json','probe_gpu.csv','31_generic_path.hlsl','scene_generated.hlsl','scene_generated.bin','atlas.rgba','atlas.json')) {
    Remove-Item -LiteralPath "$work/$file" -ErrorAction SilentlyContinue
  }
  if (Test-Path -LiteralPath $work) { [IO.Directory]::Delete((Resolve-Path $work).Path) }
  Pop-Location
}
