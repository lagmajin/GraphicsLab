# Build ShaderLab once (C++ harness). After this you only edit shaders/*.hlsl
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
cmake -S . -B build
if ($LASTEXITCODE -ne 0) { throw "cmake configure failed" }
cmake --build build --config Release
if ($LASTEXITCODE -ne 0) { throw "build failed" }
Write-Host "Built: build\Release\shaderlab.exe"
