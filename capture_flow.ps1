param([string]$Out = "captures\flow_pour.png")
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
$p = Start-Process .\build\Release\shaderlab.exe -ArgumentList "--sand J:\dev\ShaderLab\shaders\examples\03_sand.hlsl" -WorkingDirectory "J:\dev\ShaderLab" -PassThru
Start-Sleep 1
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class FlowW2 { [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int c); [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags); [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint data,UIntPtr extra); }' -ErrorAction SilentlyContinue
$p.Refresh(); $hwnd = $p.MainWindowHandle; $TOP = [IntPtr](-1)
for ($i = 0; $i -lt 3; $i++) {
  [FlowW2]::ShowWindow($hwnd, 5) | Out-Null
  [FlowW2]::SetWindowPos($hwnd, $TOP, 80, 25, 1810, 1040, 0x0040) | Out-Null
  [FlowW2]::SetForegroundWindow($hwnd) | Out-Null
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
$x0 = 690; $y0 = 380
[FlowW2]::SetCursorPos($x0, $y0) | Out-Null
Start-Sleep -Milliseconds 300
[FlowW2]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero) # LEFTDOWN (pour)
for ($i = 0; $i -lt 45; $i++) {
  [FlowW2]::SetCursorPos($x0 + (($i % 5) - 2), $y0 + (($i % 3) - 1)) | Out-Null
  Start-Sleep -Milliseconds 20
}
Grab "captures\flow_A.png"
for ($i = 0; $i -lt 25; $i++) {
  [FlowW2]::SetCursorPos($x0 + (($i % 5) - 2), $y0 + (($i % 3) - 1)) | Out-Null
  Start-Sleep -Milliseconds 20
}
Grab "captures\flow_B.png"
Grab $Out
[FlowW2]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero) # LEFTUP
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Write-Host "captured flow pair"