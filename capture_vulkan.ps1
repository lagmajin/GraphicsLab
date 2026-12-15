param([string]$Out = "captures\sand_dx12.png", [int]$WaitSec = 75)
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CapW { [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int c); [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags); [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint data,UIntPtr extra); }' -ErrorAction SilentlyContinue
[CapW]::SetCursorPos(40, 40) | Out-Null
[CapW]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero) # ensure button up
$p = Start-Process .\build\Release\shaderlab.exe -ArgumentList "--sand --pause --vulkan J:\dev\ShaderLab\shaders\examples\03_sand.hlsl" -WorkingDirectory "J:\dev\ShaderLab" -PassThru
Start-Sleep $WaitSec
$p.Refresh(); $hwnd = $p.MainWindowHandle; $TOP = [IntPtr](-1)
for ($i = 0; $i -lt 3; $i++) {
  [CapW]::ShowWindow($hwnd, 5) | Out-Null
  [CapW]::SetWindowPos($hwnd, $TOP, 80, 25, 1450, 830, 0x0040) | Out-Null
  [CapW]::SetForegroundWindow($hwnd) | Out-Null
  Start-Sleep 1
}
Add-Type -AssemblyName System.Drawing
$bmp = New-Object System.Drawing.Bitmap 1920, 1080
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen((New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Size 1920,1080))
$bmp.Save((Join-Path $PSScriptRoot $Out))
$zoom = New-Object System.Drawing.Bitmap 960, 640
$gz = [System.Drawing.Graphics]::FromImage($zoom)
$gz.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$src = New-Object System.Drawing.Rectangle 1240, 760, 240, 160
$dst = New-Object System.Drawing.Rectangle 0, 0, 960, 640
$gz.DrawImage($bmp, $dst, $src, [System.Drawing.GraphicsUnit]::Pixel)
$zoom.Save((Join-Path $PSScriptRoot "captures\sand_zoom.png"))
$czoom = New-Object System.Drawing.Bitmap 960, 640
$cg = [System.Drawing.Graphics]::FromImage($czoom)
$cg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$csrc = New-Object System.Drawing.Rectangle 880, 480, 480, 320
$cdst = New-Object System.Drawing.Rectangle 0, 0, 960, 640
$cg.DrawImage($bmp, $cdst, $csrc, [System.Drawing.GraphicsUnit]::Pixel)
$czoom.Save((Join-Path $PSScriptRoot "captures\sand_crest_zoom.png"))
$cg.Dispose(); $czoom.Dispose()
$g.Dispose(); $bmp.Dispose(); $gz.Dispose(); $zoom.Dispose()
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Write-Host "captured $Out"





