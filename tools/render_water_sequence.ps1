param(
  [string]$Scene = 'water_showcase',
  [uint32]$Seed = 0,
  [string[]]$Atlas = @(),
  [ValidateRange(1,100000)][int]$Frames = 48,
  [ValidateRange(0,999999)][int]$StartFrame = 0,
  [ValidateRange(1,240)][double]$Fps = 24,
  [ValidateRange(1,128)][int]$Samples = 16,
  [ValidateRange(2,8192)][int]$Width = 640,
  [ValidateRange(2,8192)][int]$Height = 360,
  [string]$OutDir = '',
  [switch]$Vulkan,
  [switch]$Exr,
  [switch]$OidnGuides,
  [ValidateSet('auto','cpu','cuda')][string]$OidnDevice = 'auto',
  [switch]$AdaptivePixels,
  [switch]$TemporalPixels,
  [ValidateSet('Fresnel','Uniform','Stratified','Adaptive','Temporal')][string]$DielectricSampling,
  [switch]$SplitDielectric,
  [ValidateSet('auto','cpu','cuda')][string]$GlassFlow = 'auto',
  [switch]$CombinedOnly,
  [switch]$SpecularMotion,
  [switch]$PrimaryMotion,
  [ValidateSet('auto','cpu','cuda','cuda-float')][string]$TemporalDevice = 'auto',
  [switch]$NoVarianceHistory,
  [switch]$NoDenoise,
  [switch]$FramesOnly
)
# Keep the original default shot and forward named parameters with their types.
$PSBoundParameters['Scene'] = $Scene
& "$PSScriptRoot/render_sequence.ps1" @PSBoundParameters
