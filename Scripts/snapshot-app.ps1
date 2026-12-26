# Runs a built app for a few seconds, saves a picture of each of its windows,
# and stops it. Between two pictures it can operate the app as a user would.
#
#   .\Scripts\snapshot-app.ps1 -Exe <path to exe> -Out <folder> [-Seconds 8] [-Profile <folder>]
#                              [-Arguments <argument>, ...] [-Actions 'invoke:Greet', 'wait:500', 'shot:after']
#
# -Arguments are given to the app on its command line, each as one argument:
# a document's path opens it, as a file opened from Explorer does.
#
# -Environment sets variables for the app on top of this script's own
# environment; a variable given as $null is removed from it.
#
# Actions, in order, after the first picture:
#   invoke:<name>         press the control with that accessible name
#   toggle:<name>         flip the check box or switch with that name
#   select:<name>         select the list item or segment with that name
#   expand:<name>         open the menu, combo box or other expandable control with that name
#   set:<name>=<text>     set the value of the field with that name
# Each finds the first control with the name that takes the action (a label
# named as the field beside it, as a file dialog has, does not). A name may
# end in #<identifier>, the control's automation identifier, when several
# controls that take the action have the name (a file dialog's confirm button
# is Open#1, and its combo boxes' drop-down buttons are named Open too).
#   list                  print the names and kinds of the window's controls
#   modules               print every module the app has loaded, each marked as
#                         from the app's folder, from Windows' folder, from the
#                         Microsoft Edge WebView2 Runtime (which Windows 11
#                         comes with, in a folder of its own) or from
#                         elsewhere, and save the list as modules.txt
#   wait:<milliseconds>
#   until:<name>[,<milliseconds>]   wait until a control with that name is in the app's windows (30000 at most)
#   gone:<name>[,<milliseconds>]    wait until none is
#   shot:<label>          save window-<n>-<label>.png for each window
# An action may also be a script block, for a caller's own steps and checks
# between two actions: it is called with the app's process, and what it
# returns is printed. Invoke-Action $process '<action>' performs an action
# from inside one. The rules below bind it as they bind this script.
# A menu or other popup comes out black in a picture: WinUI composes it outside
# what PrintWindow captures. List it instead.
# Controls are found through UI Automation **inside the windows of the process
# this script started, and nowhere else**: never the focused element, never the
# window in front. No pointer or key input is synthesized, so nothing the user
# is doing is disturbed, and the app need not be in front.
#
# Through the app's automation channel (Docs/automation.md), which the script
# opens by giving the app WSU_AUTOMATION, a random pipe name of this run's:
#   press:<point>[+button][+modifier...][+<count>]   a click (a count of 2 is a double click)
#   drag:<point>><point>[,<steps>][+button][+modifier...]   press, <steps> moves (10), release
#   drop:<point>>text:<text>   another app's drag of text, dropped on the point
#   drop:<point>>files:<path>[|<path>...]   another app's drag of files (as Explorer's), dropped there
#   wheel:<point>,<dy>[+modifier...]   a wheel turned over the point: <dy> in points,
#                         48 a notch away from you (3 lines of 16), negative towards you
#   key:<name>[+modifier...]   a key pressed: a letter, digit or character, or
#                         return, escape, tab, space, backspace, delete, left, up, right,
#                         down, home, end, pageup, pagedown, f1 to f24
#   type:<text>           text typed into the focused field
#   at:<point>            print the element there: kind, accessibility label, frame
#   idle[:<milliseconds>] wait until the app's loop has drained and stays quiet (10000 at most)
#   windows               print the app's windows as the channel sees them
# A <point> is x,y in the window's content, in points (top left 0,0), or
# @<name>, the centre of the control with that accessible name, or
# @<name>|fx,fy, a point of its rectangle in fractions (0,0 its top left,
# 1,1 its bottom right). Buttons: primary (the default), secondary, middle.
# Modifiers: shift, control, alt, windows. These act inside the app, through
# the bridge's own handling of its windows: the real pointer and keyboard are
# not used, and a custom-drawn view or a gesture gets them as it would the
# user's. The script checks that the pipe it talks to is served by the
# process it started.
#
# The picture is taken with PrintWindow, which asks the window to draw itself
# into a bitmap: it shows the app's own window and nothing else that is on the
# screen, and works when the window is covered. The app runs with an empty
# folder as its profile (USERPROFILE, APPDATA, LOCALAPPDATA, TEMP) and as its
# home (HOME, and CFFIXED_USER_HOME, which the shim's home lookups answer
# with, as a Mac's do), so that it reads and writes nothing of the user's;
# and with a PATH of the Swift runtime and the system's own folders alone, so
# that it finds none of the user's programs (an agent the app would start).
#
# It takes the machine-wide lock of the bridge's tests, because it shows a
# window. Prints each window's title, size and file, then the app's output.
#
# The app runs in the bridge's background mode (WSU_BACKGROUND=1): it takes
# the foreground from no one, while it behaves as an app in front would
# (Bridge\INTERFACE-NOTES.md, 160). -Foreground runs it as a user would.
#
# The app inherits the other variables of the shell that ran this script,
# and passes them on to what it starts. -CleanEnvironment gives it only
# those every program of a signed-in user has, the ones above and
# -Environment's: for an app that starts another program which must not be
# told about that shell (an agent session's variables reaching an agent the
# app starts).
param(
    [Parameter(Mandatory = $true)][string]$Exe,
    [Parameter(Mandatory = $true)][string]$Out,
    [int]$Seconds = 8,
    [string]$Profile,
    [hashtable]$Environment = @{},
    [string[]]$Arguments = @(),
    [object[]]$Actions = @(),
    [switch]$Foreground,
    [switch]$CleanEnvironment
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

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

# The control with an accessible name (and when given, with a pattern
# available, and the automation identifier), among the descendants of the
# windows of the process this script started; one of `preferred`'s control
# type first, when there is one. Nothing outside those windows is looked at.
function Find-OwnControl([Diagnostics.Process]$process, [string]$name, [Windows.Automation.AutomationProperty]$available,
                         [string]$identifier, [Windows.Automation.ControlType]$preferred) {
    $element = [Windows.Automation.AutomationElement]
    $conditions = @(New-Object Windows.Automation.PropertyCondition($element::NameProperty, $name))
    if ($available) { $conditions += New-Object Windows.Automation.PropertyCondition($available, $true) }
    if ($identifier) { $conditions += New-Object Windows.Automation.PropertyCondition($element::AutomationIdProperty, $identifier) }
    $tries = @()
    if ($preferred) { $tries += , ($conditions + (New-Object Windows.Automation.PropertyCondition($element::ControlTypeProperty, $preferred))) }
    $tries += , $conditions
    foreach ($window in [WSUSnapshot]::Windows([uint32]$process.Id)) {
        $root = $element::FromHandle($window)
        if ($root.Current.ProcessId -ne $process.Id) { continue }
        foreach ($try in $tries) {
            $condition = if ($try.Count -gt 1) {
                New-Object Windows.Automation.AndCondition -ArgumentList (, [Windows.Automation.Condition[]]$try)
            } else { $try[0] }
            $found = $root.FindFirst([Windows.Automation.TreeScope]::Descendants, $condition)
            if ($found -and $found.Current.ProcessId -eq $process.Id) {
                $script:foundInWindow = $window
                return $found
            }
        }
    }
    return $null
}

# The system's own dialogs (a file dialog, a message box) are seen whole only
# by UI Automation's own client: .NET's puts proxies of its own in the process
# for Win32 controls, which show their controls as panes with no patterns, and
# refuses to act on them. An action .NET's client cannot do is done through
# UI Automation's, with those proxies taken out again, on the windows of the
# process this script started, as above.
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class WSUNativeAutomation {
    [DllImport("UIAutomationCore.dll")] static extern void UiaRegisterProviderCallback(IntPtr callback);

    [ComImport, Guid("352ffba8-0973-437c-a61f-f64cafd81df9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ICondition { }

    // Only the methods called are typed; the others hold their places.
    [ComImport, Guid("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAutomation {
        void CompareElements(); void CompareRuntimeIds(); void GetRootElement();
        [PreserveSig] int ElementFromHandle(IntPtr hwnd, out IElement element);
        void ElementFromPoint(); void GetFocusedElement(); void GetRootElementBuildCache(); void ElementFromHandleBuildCache();
        void ElementFromPointBuildCache(); void GetFocusedElementBuildCache(); void CreateTreeWalker(); void ControlViewWalker();
        void ContentViewWalker(); void RawViewWalker(); void RawViewCondition(); void ControlViewCondition();
        void ContentViewCondition(); void CreateCacheRequest(); void CreateTrueCondition(); void CreateFalseCondition();
        [PreserveSig] int CreatePropertyCondition(int property, [MarshalAs(UnmanagedType.Struct)] object value, out ICondition condition);
        void CreatePropertyConditionEx();
        [PreserveSig] int CreateAndCondition(ICondition first, ICondition second, out ICondition condition);
    }

    [ComImport, Guid("d22108aa-8ac5-49a5-837b-37bbb3d7591e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IElement {
        void SetFocus(); void GetRuntimeId();
        [PreserveSig] int FindFirst(int scope, ICondition condition, out IElement found);
        void FindAll(); void FindFirstBuildCache(); void FindAllBuildCache(); void BuildUpdatedCache();
        void GetCurrentPropertyValue(); void GetCurrentPropertyValueEx(); void GetCachedPropertyValue();
        void GetCachedPropertyValueEx(); void GetCurrentPatternAs(); void GetCachedPatternAs();
        [PreserveSig] int GetCurrentPattern(int pattern, [MarshalAs(UnmanagedType.IUnknown)] out object found);
        void GetCachedPattern(); void GetCachedParent(); void GetCachedChildren();
        [PreserveSig] int CurrentProcessId(out int id);
    }

    [ComImport, Guid("fb377fbe-8ea6-46d5-9c73-6499642d3059"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IInvoke { [PreserveSig] int Invoke(); }
    [ComImport, Guid("a94cd8b1-0844-4cd6-9d2d-640537ab39e9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IValue { [PreserveSig] int SetValue([MarshalAs(UnmanagedType.BStr)] string value); }
    [ComImport, Guid("619be086-1f4e-4ee4-bafa-210128738730"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IExpandCollapse { [PreserveSig] int Expand(); }
    [ComImport, Guid("a8efa66a-0fda-421a-9194-38021f3578ea"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISelectionItem { [PreserveSig] int Select(); }
    [ComImport, Guid("94cf8058-9b8d-4ab9-8bfd-4cd0a33c8c70"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IToggle { [PreserveSig] int Toggle(); }

    const int NameProperty = 30005, AutomationIdProperty = 30011, ControlTypeProperty = 30003, EditControl = 50004;
    const int Descendants = 4;

    // Does the action on the first control with the name (and the identifier,
    // when given) that takes it, in the windows given, when it belongs to
    // process pid; for set, an edit field first. Null when none does.
    public static string Act(uint pid, List<IntPtr> windows, string name, string identifier, string verb, string value) {
        int pattern, available;
        if (verb == "invoke") { pattern = 10000; available = 30031; }
        else if (verb == "set") { pattern = 10002; available = 30043; }
        else if (verb == "expand") { pattern = 10005; available = 30028; }
        else if (verb == "select") { pattern = 10010; available = 30036; }
        else if (verb == "toggle") { pattern = 10015; available = 30041; }
        else return null;
        UiaRegisterProviderCallback(IntPtr.Zero);
        var automation = (IAutomation)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("ff48dba4-60ef-4201-aa87-54103eef594e")));
        ICondition byName, byPattern, both, byIdentifier, byType, edit = null;
        if (automation.CreatePropertyCondition(NameProperty, name, out byName) != 0 ||
            automation.CreatePropertyCondition(available, true, out byPattern) != 0 ||
            automation.CreateAndCondition(byName, byPattern, out both) != 0) return null;
        if (!string.IsNullOrEmpty(identifier) &&
            (automation.CreatePropertyCondition(AutomationIdProperty, identifier, out byIdentifier) != 0 ||
             automation.CreateAndCondition(both, byIdentifier, out both) != 0)) return null;
        if (verb == "set" && (automation.CreatePropertyCondition(ControlTypeProperty, EditControl, out byType) != 0 ||
                              automation.CreateAndCondition(both, byType, out edit) != 0)) return null;
        foreach (IntPtr window in windows) {
            IElement root, found = null;
            int process;
            if (automation.ElementFromHandle(window, out root) != 0 || root == null) continue;
            if (root.CurrentProcessId(out process) != 0 || (uint)process != pid) continue;
            if (edit != null) root.FindFirst(Descendants, edit, out found);
            if (found == null && (root.FindFirst(Descendants, both, out found) != 0 || found == null)) continue;
            if (found.CurrentProcessId(out process) != 0 || (uint)process != pid) continue;
            object control;
            if (found.GetCurrentPattern(pattern, out control) != 0 || control == null) continue;
            int result;
            if (verb == "invoke") result = ((IInvoke)control).Invoke();
            else if (verb == "set") result = ((IValue)control).SetValue(value);
            else if (verb == "expand") result = ((IExpandCollapse)control).Expand();
            else if (verb == "select") result = ((ISelectionItem)control).Select();
            else result = ((IToggle)control).Toggle();
            return result == 0 ? "done" : "failed: 0x" + result.ToString("x8");
        }
        return null;
    }
}
"@

Add-Type -ReferencedAssemblies System.Core -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class WSUChannelSupport {
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe, out uint id);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);

    public static uint ServerProcessId(SafePipeHandle pipe) {
        uint id;
        return GetNamedPipeServerProcessId(pipe, out id) ? id : 0;
    }

    // Per-monitor aware, so that UI Automation's rectangles are in real pixels.
    public static void PerMonitorAware() { SetThreadDpiAwarenessContext(new IntPtr(-4)); }
}
'@

# The app's automation channel: a pipe named by this run's WSU_AUTOMATION,
# opened by the first action that needs it, after checking that the process
# serving it is the one this script started.
$script:channel = $null
function Invoke-Channel([Diagnostics.Process]$process, [hashtable]$request) {
    if (-not $script:channel) {
        $pipe = New-Object IO.Pipes.NamedPipeClientStream('.', $automationName, [IO.Pipes.PipeDirection]::InOut)
        $pipe.Connect(5000)
        $server = [WSUChannelSupport]::ServerProcessId($pipe.SafePipeHandle)
        if ($server -ne $process.Id) {
            $pipe.Dispose()
            throw "the automation pipe is served by process $server, not by the app ($($process.Id))"
        }
        $encoding = New-Object Text.UTF8Encoding($false)
        $writer = New-Object IO.StreamWriter($pipe, $encoding)
        $writer.AutoFlush = $true
        $writer.NewLine = "`n"
        $script:channel = @{ Pipe = $pipe; Writer = $writer; Reader = (New-Object IO.StreamReader($pipe, $encoding)) }
    }
    $script:channel.Writer.WriteLine(($request | ConvertTo-Json -Compress -Depth 6))
    $line = $script:channel.Reader.ReadLine()
    if ($null -eq $line) { throw 'the app closed its automation channel' }
    $reply = $line | ConvertFrom-Json
    if (-not $reply.ok) { throw $reply.error }
    return $reply
}

# A point of an action: x,y in content points, @<name> (the centre of the
# control with that accessible name) or @<name>|fx,fy. Returns the window's
# identifier (or $null for the app's main window) and the point.
function Resolve-Point([Diagnostics.Process]$process, [string]$spec) {
    if ($spec -notmatch '^@') {
        $x, $y = $spec -split ',', 2
        return @{ Window = $null; X = [double]$x; Y = [double]$y }
    }
    $name, $fractions = $spec.Substring(1) -split '\|', 2
    $fx = 0.5; $fy = 0.5
    if ($fractions) { $fx, $fy = $fractions -split ',', 2 | ForEach-Object { [double]$_ } }
    [WSUChannelSupport]::PerMonitorAware()
    $control = Find-OwnControl $process $name
    if (-not $control) { throw "no control named `"$name`" in the app's windows" }
    $r = $control.Current.BoundingRectangle
    if ($r.IsEmpty -or [double]::IsInfinity($r.Width)) { throw "the control named `"$name`" is nowhere on screen" }
    $px = $r.X + $r.Width * $fx
    $py = $r.Y + $r.Height * $fy
    # The channel's window that holds the point, by its frame in pixels; of
    # windows over one another, the one the control was found in, by title.
    $windows = (Invoke-Channel $process @{ cmd = 'windows' }).windows
    $holding = @($windows | Where-Object {
        $f = $_.frame; $s = $_.scale
        $px -ge $f[0] * $s -and $py -ge $f[1] * $s -and $px -lt ($f[0] + $f[2]) * $s -and $py -lt ($f[1] + $f[3]) * $s
    })
    $title = [WSUSnapshot]::Title($script:foundInWindow)
    $window = @($holding | Where-Object { $_.title -eq $title }) + $holding | Select-Object -First 1
    if (-not $window) { throw "the control named `"$name`" is in none of the app's windows" }
    return @{ Window = $window.window; X = ($px - $window.contentOrigin[0]) / $window.scale
              Y = ($py - $window.contentOrigin[1]) / $window.scale }
}

# The request fields of the +button, +modifier and +count words after an action.
function Read-Options([string[]]$words) {
    $options = @{ modifiers = @() }
    foreach ($word in $words) {
        switch -regex ($word) {
            '^(primary|left|secondary|right|middle)$' { $options.button = $word }
            '^(shift|control|ctrl|alt|option|windows|win)$' { $options.modifiers += $word }
            '^\d+$' { $options.count = [int]$word }
            default { throw "`"$word`" is no button, modifier or count" }
        }
    }
    return $options
}

function Format-Element($element) {
    if (-not $element) { return 'nothing that takes presses' }
    $kind = if ($element.control) { "$($element.kind) $($element.control)" } else { $element.kind }
    $text = $kind
    if ($element.label) { $text += " `"$($element.label)`"" }
    if ($element.title) { $text += " titled `"$($element.title)`"" }
    if ($element.identifier) { $text += " ($($element.identifier))" }
    $f = $element.frame
    return "$text at ($($f[0]), $($f[1])) $($f[2]) x $($f[3]) pt"
}

# The actions that go through the channel; $null when `verb` is not one.
function Invoke-ChannelAction([Diagnostics.Process]$process, [string]$verb, [string]$rest) {
    switch ($verb) {
        'windows' {
            $list = foreach ($w in (Invoke-Channel $process @{ cmd = 'windows' }).windows) {
                $f = $w.frame
                "  window $($w.window) `"$($w.title)`": frame ($($f[0]), $($f[1])) $($f[2]) x $($f[3]) pt, content " +
                    "$($w.content[0]) x $($w.content[1]) pt, scale $($w.scale)" + $(if ($w.visible) { '' } else { ', hidden' })
            }
            return @('done') + @($list)
        }
        'idle' {
            $timeout = if ($rest) { [int]$rest } else { 10000 }
            $reply = Invoke-Channel $process @{ cmd = 'idle'; timeout = $timeout }
            if ($reply.idle) { return "idle after $($reply.waited) ms" }
            return "not idle after $($reply.waited) ms"
        }
        'type' {
            $reply = Invoke-Channel $process @{ cmd = 'type'; text = $rest }
            return "typed into $(Format-Element $reply.focused)"
        }
        'key' {
            $name, $words = $rest -split '\+'
            $options = Read-Options $words
            $reply = Invoke-Channel $process @{ cmd = 'key'; key = $name; modifiers = $options.modifiers }
            return "to $(Format-Element $reply.focused)"
        }
        'at' {
            $point = Resolve-Point $process $rest
            $request = @{ cmd = 'at'; x = $point.X; y = $point.Y }
            if ($point.Window) { $request.window = $point.Window }
            return "($($point.X), $($point.Y)): $(Format-Element (Invoke-Channel $process $request).element)"
        }
        'press' {
            $spec, $words = $rest -split '\+'
            $options = Read-Options $words
            $point = Resolve-Point $process $spec
            $request = @{ cmd = 'click'; x = $point.X; y = $point.Y; modifiers = $options.modifiers }
            if ($point.Window) { $request.window = $point.Window }
            if ($options.button) { $request.button = $options.button }
            if ($options.count) { $request.count = $options.count }
            return "at ($($point.X), $($point.Y)) on $(Format-Element (Invoke-Channel $process $request).target)"
        }
        'drag' {
            $spec, $words = $rest -split '\+'
            $options = Read-Options $words
            $from, $to = $spec -split '>', 2
            $steps = 10
            # The end point, then the number of steps if one is given.
            if ($to -match '^(@[^|]*\|[^,]+,[^,]+),(\d+)$' -or $to -match '^(@[^|]*),(\d+)$' -or
                $to -match '^([^@,][^,]*,[^,]+),(\d+)$') {
                $to = $Matches[1]; $steps = [int]$Matches[2]
            }
            $start = Resolve-Point $process $from
            $end = Resolve-Point $process $to
            $request = @{ cmd = 'drag'; from = @($start.X, $start.Y); to = @($end.X, $end.Y); steps = $steps
                          modifiers = $options.modifiers }
            if ($start.Window) { $request.window = $start.Window }
            if ($options.button) { $request.button = $options.button }
            $reply = Invoke-Channel $process $request
            return "from ($($start.X), $($start.Y)) on $(Format-Element $reply.target) to ($($end.X), $($end.Y)) in $steps steps"
        }
        'drop' {
            $spec, $payload = $rest -split '>', 2
            $point = Resolve-Point $process $spec
            $request = @{ cmd = 'drop'; x = $point.X; y = $point.Y }
            if ($point.Window) { $request.window = $point.Window }
            if ($payload -match '(?s)^text:(.*)$') { $request.text = $Matches[1] }
            elseif ($payload -match '^files:(.+)$') { $request.files = @($Matches[1] -split '\|') }
            else { throw 'drop:<point>>text:<text> or drop:<point>>files:<path>[|<path>...]' }
            $reply = Invoke-Channel $process $request
            $operation = if ($reply.operation) { $reply.operation -join ', ' } else { 'none' }
            return "at ($($point.X), $($point.Y)) on $(Format-Element $reply.target), the drag offering $operation"
        }
        'wheel' {
            $spec, $words = $rest -split '\+'
            $options = Read-Options $words
            if ($spec -notmatch '^(.*),(-?[\d.]+)$') { throw 'wheel:<point>,<dy>' }
            $point = Resolve-Point $process $Matches[1]
            $dy = [double]$Matches[2]
            $request = @{ cmd = 'scroll'; x = $point.X; y = $point.Y; dy = $dy; modifiers = $options.modifiers }
            if ($point.Window) { $request.window = $point.Window }
            return "$dy over $(Format-Element (Invoke-Channel $process $request).target)"
        }
    }
    return $null
}

function Save-Windows([Diagnostics.Process]$process, [string]$label) {
    $index = 0
    foreach ($window in [WSUSnapshot]::Windows([uint32]$process.Id)) {
        $suffix = if ($label) { "-$label" } else { '' }
        $file = Join-Path $Out ("window-{0}{1}.png" -f $index, $suffix)
        $size = [WSUSnapshot]::Save($window, $file)
        "window $index`: `"$([WSUSnapshot]::Title($window))`" $size pixels -> $file"
        $index += 1
    }
    if ($index -eq 0) { 'the app is running and shows no window' }
}

function Invoke-Action([Diagnostics.Process]$process, $action) {
    if ($action -is [scriptblock]) { & $action $process; return }
    $verb, $rest = $action -split ':', 2
    switch ($verb) {
        'wait' { Start-Sleep -Milliseconds ([int]$rest); return }
        'shot' { Save-Windows $process $rest; return }
        { $_ -in 'until', 'gone' } {
            $name = $rest; $limit = 30000
            if ($rest -match '^(.*),(\d+)$') { $name = $Matches[1]; $limit = [int]$Matches[2] }
            $watch = [Diagnostics.Stopwatch]::StartNew()
            while ($true) {
                if ([bool](Find-OwnControl $process $name) -eq ($verb -eq 'until')) {
                    "action $action`: after $($watch.ElapsedMilliseconds) ms"; return
                }
                if ($watch.ElapsedMilliseconds -ge $limit -or $process.HasExited) {
                    "action $action`: failed: not within $limit ms"; return
                }
                Start-Sleep -Milliseconds 200
            }
        }
        'modules' {
            $process.Refresh()
            $folder = (Split-Path -Parent (Resolve-Path $Exe).Path).TrimEnd('\') + '\'
            $system = $env:SystemRoot.TrimEnd('\') + '\'
            # Where the WebView2 Runtime is installed, for the machine or for the user: a
            # web view loads the runtime's client DLL from there into the app.
            $webView = @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients', 'HKCU:\Software\Microsoft\EdgeUpdate\Clients' | ForEach-Object {
                $location = (Get-ItemProperty "$_\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}" -ErrorAction SilentlyContinue).location
                if ($location) { $location.TrimEnd('\') + '\' }
            })
            $outside = 0
            $lines = foreach ($module in $process.Modules) {
                $path = $module.FileName
                if ($path.StartsWith($folder, [StringComparison]::OrdinalIgnoreCase)) { $where = 'app' }
                elseif ($path.StartsWith($system, [StringComparison]::OrdinalIgnoreCase)) { $where = 'windows' }
                elseif ($webView | Where-Object { $path.StartsWith($_, [StringComparison]::OrdinalIgnoreCase) }) { $where = 'webview2' }
                else { $where = 'ELSEWHERE'; $outside += 1 }
                '  {0,-9} {1}' -f $where, $path
            }
            $lines = @($lines | Sort-Object)
            [IO.File]::WriteAllLines((Join-Path $Out 'modules.txt'), [string[]]$lines)
            "action modules: $($lines.Count) loaded, $outside from neither the app's folder ($folder) nor Windows' ($system) nor the WebView2 Runtime"
            $lines
            return
        }
        'list' {
            foreach ($window in [WSUSnapshot]::Windows([uint32]$process.Id)) {
                $root = [Windows.Automation.AutomationElement]::FromHandle($window)
                if ($root.Current.ProcessId -ne $process.Id) { continue }
                $all = $root.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)
                foreach ($element in $all) {
                    $kind = $element.Current.ControlType.ProgrammaticName -replace '^ControlType\.', ''
                    if ($element.Current.Name -or $kind -notin 'Pane', 'Group', 'Custom') {
                        $r = $element.Current.BoundingRectangle
                        $where = if ([double]::IsInfinity($r.Width) -or [double]::IsInfinity($r.X) -or $r.IsEmpty) { 'nowhere on screen' }
                                 else { "at ($([int]$r.X), $([int]$r.Y)) $([int]$r.Width) x $([int]$r.Height) px" }
                        "  $kind `"$($element.Current.Name)`" $where"
                    }
                }
            }
            return
        }
    }
    $lines = Invoke-ChannelAction $process $verb $rest
    if ($null -ne $lines) {
        $lines = @($lines)
        "action $action`: $($lines[0])"
        if ($lines.Count -gt 1) { $lines[1..($lines.Count - 1)] }
        return
    }
    $name, $value = $rest -split '=', 2
    $identifier = $null
    if ($name -match '^(.+)#([^#]+)$') { $name, $identifier = $Matches[1], $Matches[2] }
    $element = [Windows.Automation.AutomationElement]
    $available = switch ($verb) {
        'invoke' { $element::IsInvokePatternAvailableProperty }
        'expand' { $element::IsExpandCollapsePatternAvailableProperty }
        'toggle' { $element::IsTogglePatternAvailableProperty }
        'select' { $element::IsSelectionItemPatternAvailableProperty }
        'set' { $element::IsValuePatternAvailableProperty }
        default { "action $action`: unknown"; return }
    }
    # A value is set in an edit field when one has the name: a file dialog's
    # combo box holds one named as it is.
    $preferred = if ($verb -eq 'set') { [Windows.Automation.ControlType]::Edit } else { $null }
    $control = Find-OwnControl $process $name $available $identifier $preferred
    $failure = $null
    if ($control) {
        try {
            switch ($verb) {
                'invoke' { $control.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke() }
                'expand' { $control.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand() }
                'toggle' { $control.GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern).Toggle() }
                'select' { $control.GetCurrentPattern([Windows.Automation.SelectionItemPattern]::Pattern).Select() }
                'set' { $control.GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($value) }
            }
            "action $action`: done"
            return
        } catch { $failure = $_.Exception.Message }
    }
    $done = [WSUNativeAutomation]::Act([uint32]$process.Id, [WSUSnapshot]::Windows([uint32]$process.Id), $name, $identifier, $verb, $value)
    if ($done) { "action $action`: $done" }
    elseif ($failure) { "action $action`: failed: $failure" }
    else { "action $action`: no control named `"$name`" in the app's windows" }
}

$info = New-Object Diagnostics.ProcessStartInfo $Exe
# Each argument quoted so that the app's CommandLineToArgvW reads it back whole.
$info.Arguments = ($Arguments | ForEach-Object {
    if ($_ -and $_ -notmatch '[\s"]') { $_ } else { '"' + (($_ -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"' }
}) -join ' '
$info.UseShellExecute = $false
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$info.WorkingDirectory = Split-Path $Exe
# The Swift runtime's folders, which env.ps1 put on PATH, and the system's.
$system = [Environment]::GetFolderPath('System')
$minimalPath = (@($env:Path -split ';' | Where-Object { $_ -match '\\Swift\\' }) +
    @($system, [Environment]::GetFolderPath('Windows'), (Join-Path $system 'Wbem'),
      (Join-Path $system 'WindowsPowerShell\v1.0')) | Select-Object -Unique) -join ';'
$variables = @{
    TEMP = (Join-Path $box 't'); TMP = (Join-Path $box 't'); TMPDIR = (Join-Path $box 't')
    USERPROFILE = $box; HOME = $box; CFFIXED_USER_HOME = $box
    APPDATA = (Join-Path $box 'AppData\Roaming'); LOCALAPPDATA = (Join-Path $box 'AppData\Local')
    Path = $minimalPath
}
if ($CleanEnvironment) {
    # What every program of a signed-in user has, and nothing of the shell's
    # that ran this script.
    $kept = @{}
    foreach ($name in 'SystemRoot', 'windir', 'SystemDrive', 'ComSpec', 'PATHEXT', 'OS', 'USERNAME', 'USERDOMAIN',
                      'USERDOMAIN_ROAMINGPROFILE', 'COMPUTERNAME', 'LOGONSERVER', 'SESSIONNAME', 'HOMEDRIVE', 'HOMEPATH',
                      'ALLUSERSPROFILE', 'ProgramData', 'PUBLIC', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432',
                      'CommonProgramFiles', 'CommonProgramFiles(x86)', 'CommonProgramW6432', 'DriverData', 'PSModulePath',
                      'NUMBER_OF_PROCESSORS', 'PROCESSOR_ARCHITECTURE', 'PROCESSOR_IDENTIFIER', 'PROCESSOR_LEVEL',
                      'PROCESSOR_REVISION') {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($null -ne $value) { $kept[$name] = $value }
    }
    $info.EnvironmentVariables.Clear()
    foreach ($name in $kept.Keys) { $info.EnvironmentVariables[$name] = $kept[$name] }
}
foreach ($name in $variables.Keys) { $info.EnvironmentVariables[$name] = $variables[$name] }
foreach ($name in $Environment.Keys) {
    if ($null -eq $Environment[$name]) { $info.EnvironmentVariables.Remove($name) }
    else { $info.EnvironmentVariables[$name] = $Environment[$name] }
}
# The app's automation channel, on a pipe name of this run's own.
$automationName = 'wsu-snapshot-' + [Guid]::NewGuid().ToString('N').Substring(0, 16)
$info.EnvironmentVariables['WSU_AUTOMATION'] = $automationName
# The bridge's background mode, unless -Foreground.
if (-not $Foreground) { $info.EnvironmentVariables['WSU_BACKGROUND'] = '1' }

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
        Save-Windows $process ''
        foreach ($action in $Actions) {
            if ($process.HasExited) { "the app exited with code $($process.ExitCode) before action $action"; break }
            try { Invoke-Action $process $action } catch { "action $action`: failed: $($_.Exception.Message)" }
        }
        if ($script:channel) { $script:channel.Pipe.Dispose() }
        # Through cmd, with its complaints dropped: a child that had ended
        # already is none, and where the caller redirects this script's
        # output PowerShell would make an error of the complaint.
        cmd /c "taskkill /PID $($process.Id) /T /F >nul 2>&1"
        # taskkill gives up on the whole tree when one process of it cannot
        # be ended (a sandboxed child that is ending already): the app itself
        # is ended then, and takes its sandboxed children's jobs with it.
        if (-not $process.WaitForExit(5000)) {
            try { $process.Kill() } catch { }
            $process.WaitForExit(5000) | Out-Null
        }
    }
    $appOut = $stdout.Result
    $appErr = $stderr.Result
    # All of it is kept beside the pictures; the first lines are shown.
    [IO.File]::WriteAllText((Join-Path $Out 'app-stdout.txt'), $appOut)
    [IO.File]::WriteAllText((Join-Path $Out 'app-stderr.txt'), $appErr)
    if ($appOut) { '--- stdout'; ($appOut -split "`r?`n") | Select-Object -First 40 }
    if ($appErr) { '--- stderr'; ($appErr -split "`r?`n") | Select-Object -First 40 | ForEach-Object { if ($_.Length -gt 300) { $_.Substring(0, 300) } else { $_ } } }
} finally {
    if ($held) { $lock.ReleaseMutex() }
    $lock.Dispose()
}
