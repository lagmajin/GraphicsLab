$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Visual Studio C++ tools required' }
$dev = Join-Path $vs 'Common7\Tools\VsDevCmd.bat'
$nvcc = (Get-Command nvcc.exe).Source
$dir = New-Item -ItemType Directory -Force (Join-Path $root 'build/temporal')
Push-Location $dir
try {
  & cmd.exe /d /c "call `"$dev`" -no_logo -arch=x64 && `"$nvcc`" -O3 --fmad=false --shared -arch=compute_75 -code=compute_75 `"$PSScriptRoot\temporal_cuda.cu`" -o temporal_cuda.dll"
  if ($LASTEXITCODE) { throw 'CUDA temporal filter build failed' }
} finally { Pop-Location }
