param()
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CapW3 { [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int c); [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags); [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint data,UIntPtr extra); }' -ErrorAction SilentlyContinue
[CapW3]::SetCursorPos(40, 40) | Out-Null
[CapW3]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
$p = Start-Process .\build\Release\shaderlab.exe -ArgumentList "--sand --pour --vulkan J:\dev\ShaderLab\shaders\examples\03_sand.hlsl" -WorkingDirectory "J:\dev\ShaderLab" -PassThru
Start-Sleep 1
$p.Refresh(); $hwnd = $p.MainWindowHandle; $TOP = [IntPtr](-1)
for ($i = 0; $i -lt 3; $i++) {
  [CapW3]::ShowWindow($hwnd, 5) | Out-Null
  [CapW3]::SetWindowPos($hwnd, $TOP, 80, 25, 1450, 830, 0x0040) | Out-Null
  [CapW3]::SetForegroundWindow($hwnd) | Out-Null
  Start-Sleep 1
}
Add-Type -AssemblyName System.Drawing
function Grab([string]$path) {
  $bmp = New-Object System.Drawing.Bitmap 1920, 1080
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen((New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Size 1920,1080))
  $bmp.Save((Join-Path $PSScriptRoot $path))
  $g.Dispose(); $bmp.Dispose()
}
Start-Sleep 60
Grab "captures\flowvk_A.png"
Start-Sleep -Milliseconds 700
Grab "captures\flowvk_B.png"
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Write-Host "captured vulkan flow pair"



