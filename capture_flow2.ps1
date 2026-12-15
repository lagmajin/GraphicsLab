param()
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class CapW2 { [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int c); [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int cx,int cy,uint flags); [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint dx,uint dy,uint data,UIntPtr extra); }' -ErrorAction SilentlyContinue
[CapW2]::SetCursorPos(40, 40) | Out-Null
[CapW2]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
$p = Start-Process .\build\Release\shaderlab.exe -ArgumentList "--sand --pour J:\dev\ShaderLab\shaders\examples\03_sand.hlsl" -WorkingDirectory "J:\dev\ShaderLab" -PassThru
Start-Sleep 1
$p.Refresh(); $hwnd = $p.MainWindowHandle; $TOP = [IntPtr](-1)
for ($i = 0; $i -lt 3; $i++) {
  [CapW2]::ShowWindow($hwnd, 5) | Out-Null
  [CapW2]::SetWindowPos($hwnd, $TOP, 80, 25, 1450, 830, 0x0040) | Out-Null
  [CapW2]::SetForegroundWindow($hwnd) | Out-Null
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
# let the stream establish, then take two frames 700ms apart (still pouring)
Start-Sleep 60
Grab "captures\flow_A.png"
Start-Sleep -Milliseconds 700
Grab "captures\flow_B.png"
# zoom of the stream region from frame B (crop from a fresh full grab)
$bmp = New-Object System.Drawing.Bitmap 1920, 1080
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen((New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Size 1920,1080))
$zoom = New-Object System.Drawing.Bitmap 960, 800
$gz = [System.Drawing.Graphics]::FromImage($zoom)
$gz.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$src = New-Object System.Drawing.Rectangle 800, 240, 240, 200
$dst = New-Object System.Drawing.Rectangle 0, 0, 960, 800
$gz.DrawImage($bmp, $dst, $src, [System.Drawing.GraphicsUnit]::Pixel)
$zoom.Save((Join-Path $PSScriptRoot "captures\flow_stream_zoom.png"))
$g.Dispose(); $bmp.Dispose(); $gz.Dispose(); $zoom.Dispose()
Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
Write-Host "captured flow pair (pour)"



