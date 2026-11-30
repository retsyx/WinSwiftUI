# Runs a built app for a few seconds, saves a picture of each of its windows,
# and stops it.
#
#   .\Scripts\snapshot-app.ps1 -Exe <path to exe> -Out <folder> [-Seconds 8] [-Profile <folder>]
#
# The picture is taken with PrintWindow, which asks the window to draw itself
# into a bitmap: it shows the app's own window and nothing else that is on the
# screen, and works when the window is covered. The app runs with an empty
# folder as its profile (USERPROFILE, APPDATA, LOCALAPPDATA, TEMP), so that it
# reads and writes nothing of the user's.
#
# It takes the machine-wide lock of the bridge's tests, because it shows a
# window. Prints each window's title, size and file, then the app's output.
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Seconds = 8,
    [string]$Profile,
    [hashtable]$Environment = @{}
)
$ErrorActionPreference = 'Stop'
# The app needs the Swift runtime's DLLs, which are found through PATH.
. (Join-Path $PSScriptRoot 'env.ps1')
if (-not (Test-Path $Exe)) { throw "$Exe is not built" }
New-Item -ItemType Directory -Force $Out | Out-Null
$box = if ($Profile) { $Profile } else { Join-Path $Out 'profile' }
foreach ($d in @('', 't', 'AppData\Roaming', 'AppData\Local')) {
    New-Item -ItemType Directory -Force (Join-Path $box $d) | Out-Null
}

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;

public static class WSUSnapshot {
    delegate bool EnumProc(IntPtr hwnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int count);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out RECT value, int size);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

    public static List<IntPtr> Windows(uint pid) {
        var found = new List<IntPtr>();
        EnumWindows((hwnd, l) => {
            uint owner;
            GetWindowThreadProcessId(hwnd, out owner);
            RECT r;
            if (owner == pid && IsWindowVisible(hwnd) && GetWindowRect(hwnd, out r)
                && r.Right - r.Left > 1 && r.Bottom - r.Top > 1) found.Add(hwnd);
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static string Title(IntPtr hwnd) {
        var text = new StringBuilder(512);
        GetWindowText(hwnd, text, text.Capacity);
        return text.ToString();
    }

    // Saves the window's own picture, in pixels, and returns "width x height".
    public static string Save(IntPtr hwnd, string path) {
        // Per-monitor aware, so that the rectangle is in real pixels.
        SetThreadDpiAwarenessContext(new IntPtr(-4));
        RECT r;
        GetWindowRect(hwnd, out r);
        int width = r.Right - r.Left, height = r.Bottom - r.Top;
        using (var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb)) {
            using (var graphics = Graphics.FromImage(bitmap)) {
                IntPtr hdc = graphics.GetHdc();
                // 2 is PW_RENDERFULLCONTENT: composition content is included.
                PrintWindow(hwnd, hdc, 2);
                graphics.ReleaseHdc(hdc);
            }
            // A window's rectangle includes an invisible border for resizing
            // at its sides and bottom, which comes out black. 9 is
            // DWMWA_EXTENDED_FRAME_BOUNDS: the part of the window one sees.
            RECT visible;
            if (DwmGetWindowAttribute(hwnd, 9, out visible, Marshal.SizeOf(typeof(RECT))) == 0
                && visible.Right > visible.Left && visible.Bottom > visible.Top) {
                var crop = Rectangle.Intersect(new Rectangle(0, 0, width, height),
                    new Rectangle(visible.Left - r.Left, visible.Top - r.Top,
                                  visible.Right - visible.Left, visible.Bottom - visible.Top));
                using (var cropped = bitmap.Clone(crop, bitmap.PixelFormat)) {
                    cropped.Save(path, ImageFormat.Png);
                    return crop.Width + " x " + crop.Height;
                }
            }
            bitmap.Save(path, ImageFormat.Png);
        }
        return width + " x " + height;
    }
}
'@

$info = New-Object Diagnostics.ProcessStartInfo $Exe
$info.UseShellExecute = $false
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$info.WorkingDirectory = Split-Path $Exe
$variables = @{
    TEMP = (Join-Path $box 't'); TMP = (Join-Path $box 't'); TMPDIR = (Join-Path $box 't')
    USERPROFILE = $box; HOME = $box; CFFIXED_USER_HOME = $box
    APPDATA = (Join-Path $box 'AppData\Roaming'); LOCALAPPDATA = (Join-Path $box 'AppData\Local')
}
foreach ($name in $variables.Keys) { $info.EnvironmentVariables[$name] = $variables[$name] }
foreach ($name in $Environment.Keys) { $info.EnvironmentVariables[$name] = $Environment[$name] }

$lock = New-Object Threading.Mutex($false, 'Global\WSUBridgeTests')
$held = $false
try {
    try { $held = $lock.WaitOne(900000) } catch [Threading.AbandonedMutexException] { $held = $true }
    if (-not $held) { throw 'Another run has held the machine-wide lock for 15 minutes' }

    $process = [Diagnostics.Process]::Start($info)
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    $exited = $process.WaitForExit($Seconds * 1000)
    if ($exited) {
        "the app exited by itself with code $($process.ExitCode) before the picture"
    } else {
        $index = 0
        foreach ($window in [WSUSnapshot]::Windows([uint32]$process.Id)) {
            $file = Join-Path $Out ("window-{0}.png" -f $index)
            $size = [WSUSnapshot]::Save($window, $file)
            "window $index`: `"$([WSUSnapshot]::Title($window))`" $size pixels -> $file"
            $index += 1
        }
        if ($index -eq 0) { 'the app is running and shows no window' }
        & taskkill /PID $process.Id /T /F | Out-Null
        $process.WaitForExit(5000) | Out-Null
    }
    $out = $stdout.Result
    $err = $stderr.Result
    if ($out) { '--- stdout'; ($out -split "`r?`n") | Select-Object -First 40 }
    if ($err) { '--- stderr'; ($err -split "`r?`n") | Select-Object -First 40 | ForEach-Object { if ($_.Length -gt 300) { $_.Substring(0, 300) } else { $_ } } }
} finally {
    if ($held) { $lock.ReleaseMutex() }
    $lock.Dispose()
}
