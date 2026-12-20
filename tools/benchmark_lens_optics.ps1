param([Parameter(Mandatory)][string]$Root)
$ErrorActionPreference='Stop'
New-Item -ItemType Directory -Path $Root | Out-Null
foreach($case in 'off','all','light','iris','barrel','breathing','aberrations','chromatic','random') {
  $flags=@{Scene='lens_bokeh';Width=512;Height=288;Samples=128;Frames=12;CameraShutter=$true;Exr=$true;FramesOnly=$true;NoDenoise=$true;GpuTiming=$true;LensEffects=$case;OutDir="$Root/$case"}
  if ($case -eq 'random'){$flags.LensEffects='all'}else{$flags.PupilQmc=$true}
  if ($case -eq 'light') {$flags.LensEffects='iris,barrel,breathing,aberrations'}
  ./tools/render_sequence.ps1 @flags *> "$Root/$case.log"
  if($LASTEXITCODE){Get-Content "$Root/$case.log" -Tail 5;throw $case}
}
