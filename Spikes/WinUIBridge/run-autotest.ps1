# Runs the spike with its self-test and saves a picture of the spike window's
# rectangle of the screen to the path given.
param([string]$Screenshot, [string]$Exe)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
. (Join-Path $here '..\..\Scripts\env.ps1')

$ErrorActionPreference = 'Continue'
$bin = (swift build --package-path $here --show-bin-path 2>$null | Select-Object -Last 1)
Copy-Item (Join-Path $here 'bridge\build\*.dll') $bin -Force

Add-Type -ReferencedAssemblies System.Drawing @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
public static class SpikeWindow {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    public static string Capture(string title, string path) {
        SetProcessDPIAware(); // so that window and screen coordinates agree
        IntPtr hwnd = FindWindow(null, title);
        if (hwnd == IntPtr.Zero) return "window not found";
        RECT r; GetWindowRect(hwnd, out r);
        int inset = 14;
        int w = r.Right - r.Left - 2 * inset, h = r.Bottom - r.Top - 2 * inset;
        // The self-test keeps the window on top at a fixed place, so this
        // rectangle of the screen holds the window and nothing else.
        using (var bitmap = new Bitmap(w, h))
        using (var graphics = Graphics.FromImage(bitmap)) {
            graphics.CopyFromScreen(r.Left + inset, r.Top + inset, 0, 0, new Size(w, h));
            bitmap.Save(path, System.Drawing.Imaging.ImageFormat.Png);
            return "captured " + w + "x" + h + " at " + r.Left + "," + r.Top;
        }
    }
}
'@

$stdout = Join-Path $bin 'spike-out.txt'
$stderr = Join-Path $bin 'spike-err.txt'
if (-not $Exe) { $Exe = Join-Path $bin 'BridgeSpike.exe' }
$process = Start-Process -FilePath $Exe -ArgumentList '--autotest' `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru -WindowStyle Normal
Start-Sleep -Milliseconds 2600
if ($Screenshot) { [SpikeWindow]::Capture('WinSwiftUI bridge spike', $Screenshot) }
if (-not $process.WaitForExit(20000)) { $process.Kill(); 'TIMED OUT: the spike did not exit' }
Get-Content $stderr
Get-Content $stdout
