# Packages an app built on WinSwiftUI: a folder that holds everything the app
# needs, which runs on a Windows machine that has neither the Swift toolchain,
# nor this repository, nor the Windows App Runtime installed.
#
#   .\Scripts\package-app.ps1 -App <name> -Out <folder> [-Upstream <dir>] [-ScratchPath <dir>]
#
# It lowers the app's sources, builds the native bridge and the app's adapter
# (Apps\<App>) in release configuration, and assembles <Out>:
#
#   <Product>.exe   the app, a windowed program (no console), with its
#                   application manifest and its icon embedded
#   WSUBridge.dll   the native bridge
#   the Swift runtime, Foundation and the Visual C++ runtime: exactly the DLLs
#                   the executable, the bridge and the Windows App Runtime
#                   import, transitively, found by reading their import tables
#   the Windows App Runtime, carried by the app (the Windows App SDK's
#                   self-contained deployment): its DLLs, resources and
#                   language folders as the SDK's own build lays them out, with
#                   every class they provide declared in the executable's
#                   manifest, so that Windows activates them with no
#                   registration and no installed runtime. The bridge sees
#                   Microsoft.WindowsAppRuntime.dll beside the executable and
#                   uses it instead of the bootstrapper.
#   Info.plist      the app's own, when it has one (InfoPlist below), which
#                   Foundation reads beside the executable for Bundle.main
#   <Package>_<Target>.resources   the app's SwiftPM resource bundles, beside
#                   the executable, where Bundle.module looks first
#   the adapter's own files (its Content script)
#   install.ps1, uninstall.ps1, Package.psd1   installing for the current user
#                   (see the scripts' headers)
#   CONTENTS.txt, Licenses\   what is in the folder, and the licences that
#                   come with it
#
# Every PE file in the folder is then checked: each DLL it imports is in the
# folder or is part of Windows. The script prints the folder's size.
#
# What an adapter declares, in Apps\<App>\Packaging\package.psd1 (each key is
# optional; an adapter without the file is packaged with the defaults):
#
#   Product            the executable product of the adapter's Package.swift (<App>)
#   DisplayName        the name of the Start menu shortcut and of the folder
#                      command (<App>)
#   Lower              a script that lowers the app's sources into Generated\
#                      (default: Scripts\build-app.ps1 -LowerOnly)
#   Icon               an .ico file, or a script that writes one, for the
#                      executable (default: none, Windows' generic icon)
#   Content            a script that adds the app's own files to the folder and
#                      returns a notice for each (see below)
#   FolderExtensions   extensions of folders that are the app's documents
#                      (a LAD design is a folder named *.lad): install.ps1 then
#                      adds "Open in <DisplayName>" to such folders' context
#                      menu. Windows associates files, not folders, with apps.
#   InfoPlist          the app's Info.plist, unedited, beside the executable:
#                      a path in the app's source checkout (-Upstream below),
#                      or in Apps\<App> for an app without one (default:
#                      Apps\<App>\Info.plist when there is one; see
#                      Scripts\app-info-plist.ps1)
#
# The scripts are in Apps\<App>\Packaging. Each is given -Upstream, the app's
# source checkout (-Upstream here, else Apps\<App>\Upstream when it is not
# empty; a git worktree, which has no submodule, passes the main checkout's).
# Icon is also given -Out <path of the .ico to write>; Content is given
# -Package <the folder> and returns hashtables that CONTENTS.txt lists:
# @{ Path = <path in the folder>; Description = ... } for what it added, and
# @{ Component = ...; Files = ...; Licence = ...; Texts = @(<paths in the folder>) }
# for each licence that comes with it.
#
# The build goes to -ScratchPath (default Apps\<App>\.build-package), apart
# from the debug builds of build-lad.ps1 and build-app.ps1. The packaged
# output must not be committed: the folder may not be inside the repository.
param(
    [Parameter(Mandatory = $true)][string]$App,
    [Parameter(Mandatory = $true)][string]$Out,
    [string]$Upstream,
    [string]$ScratchPath
)
$ErrorActionPreference = 'Stop'
$started = Get-Date
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'env.ps1')

# MARK: The adapter's declarations

$adapter = Join-Path $root "Apps\$App"
if (-not (Test-Path (Join-Path $adapter 'Package.swift'))) { throw "no adapter at $adapter" }
$packaging = Join-Path $adapter 'Packaging'
$declarationFile = Join-Path $packaging 'package.psd1'
$declared = @{}
if (Test-Path $declarationFile) { $declared = Import-PowerShellDataFile $declarationFile }
function Get-Declared([string]$key, $default) {
    if ($declared.ContainsKey($key)) { return $declared[$key] }
    return $default
}
$product = Get-Declared 'Product' $App
$displayName = Get-Declared 'DisplayName' $App
$folderExtensions = @(Get-Declared 'FolderExtensions' @() | ForEach-Object { $_.TrimStart('.') })

if (-not $Upstream) {
    $candidate = Join-Path $adapter 'Upstream'
    if ((Test-Path $candidate) -and (Get-ChildItem -Force $candidate | Select-Object -First 1)) { $Upstream = $candidate }
}
if ($Upstream) { $Upstream = (Resolve-Path $Upstream).Path }

function Invoke-Hook([string]$key, [hashtable]$arguments) {
    $script = Join-Path $packaging $declared[$key]
    if (-not (Test-Path $script)) { throw "$declarationFile names $key = $($declared[$key]), which is not in $packaging" }
    $arguments['Upstream'] = $Upstream
    & $script @arguments
}

# MARK: The output folder

$Out = [IO.Path]::GetFullPath($Out).TrimEnd('\')
$rootPrefix = $root.TrimEnd('\') + '\'
if (($Out + '\').StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "$Out is inside the repository; packages are not committed, so put it elsewhere"
}
$marker = Join-Path $Out 'Package.psd1'
if ((Test-Path $Out) -and (Get-ChildItem -Force $Out | Select-Object -First 1) -and -not (Test-Path $marker)) {
    throw "$Out is not empty and is not a folder this script made; give a new or empty folder"
}

$scratch = if ($ScratchPath) { [IO.Path]::GetFullPath($ScratchPath) } else { Join-Path $adapter '.build-package' }
$work = Join-Path $scratch 'package'
New-Item -ItemType Directory -Force $work | Out-Null

# MARK: Lowering and the bridge

'lowering'
if ($declared.ContainsKey('Lower')) {
    Invoke-Hook 'Lower' @{} | Select-Object -Last 1
} else {
    $lowerArguments = @{ App = $App; LowerOnly = $true }
    if ($Upstream) { $lowerArguments['Sources'] = $Upstream }
    & (Join-Path $PSScriptRoot 'build-app.ps1') @lowerArguments | Select-Object -Last 1
}

'building the bridge'
& (Join-Path $root 'Bridge\build.ps1') -NoTests | Select-Object -Last 1
# The bridge's build takes over PATH with the compiler's environment.
. (Join-Path $PSScriptRoot 'env.ps1')
$bridgeOut = Join-Path $root 'Bridge\build\Release'

# MARK: The Windows App Runtime

# The Windows App SDK package the bridge was built against, found as
# Bridge\build.ps1 finds it: this checkout's, else the main checkout's.
function Find-WindowsAppSdk {
    $candidates = @(Join-Path $root 'Bridge')
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $common = & git -C $root rev-parse --path-format=absolute --git-common-dir 2>$null
    $ErrorActionPreference = $saved
    if ($common) { $candidates += Join-Path (Split-Path $common -Parent) 'Bridge' }
    foreach ($bridge in $candidates) {
        $sdk = Get-ChildItem (Join-Path $bridge 'packages') -Directory -Filter 'microsoft.windowsappsdk.*' -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($sdk) { return $sdk.FullName }
    }
    throw 'The Windows App SDK package was not found; run Bridge\fetch-dependencies.ps1'
}
$sdk = Find-WindowsAppSdk
$msix = Get-ChildItem (Join-Path $sdk 'tools\MSIX\win10-x64') -File |
    Where-Object { $_.Name -match '^Microsoft\.WindowsAppRuntime\.\d+\.\d+(-[^.]+)?\.msix$' } | Select-Object -First 1
if (-not $msix) { throw "no Windows App Runtime package in $sdk\tools\MSIX\win10-x64" }

# The runtime package's contents, unpacked once per package file.
$runtimeContent = Join-Path $work 'WindowsAppRuntime'
$stamp = Join-Path $work 'WindowsAppRuntime.stamp'
$identity = "$($msix.FullName)|$($msix.Length)|$($msix.LastWriteTimeUtc.Ticks)"
if (-not (Test-Path $stamp) -or (Get-Content -Raw $stamp) -ne $identity -or -not (Test-Path $runtimeContent)) {
    if (Test-Path $runtimeContent) { Remove-Item -Recurse -Force $runtimeContent }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($msix.FullName, $runtimeContent)
    [IO.File]::WriteAllText($stamp, $identity)
}

# What the SDK's self-contained build copies beside an app
# (build\Microsoft.WindowsAppSDK.SelfContained.targets,
# AddMicrosoftWindowsAppSDKPayloadFiles): every DLL, language resource, image,
# metadata, XAML and binary XAML file and workload list, RestartAgent.exe,
# map.html, and each component's resource index. One difference: the SDK
# leaves out the runtime package's merged index, resources.pri, because its
# build merges the same component indexes into the app's own index. An app
# built here has no resources of its own for MRT, so the runtime's merged
# index is kept as the app's resources.pri, the first file MRT reads for an
# unpackaged app. Without it WinUI cannot find its themes
# (ms-appx:///Microsoft.UI.Xaml/Themes/themeresources.xaml) and stops.
$runtimeFiles = @(Get-ChildItem $runtimeContent -Recurse -File | Where-Object {
    $_.Name -match '\.(dll|mui|png|winmd|xaml|xbf|pri)$' -or $_.Name -match '^workloads.*\.json$' -or
    $_.Name -eq 'RestartAgent.exe' -or $_.Name -eq 'map.html'
} | ForEach-Object { $_.FullName.Substring($runtimeContent.Length + 1) })

# The classes those DLLs provide, declared for registration-free activation
# as the SDK's GenerateAppManifestFromAppx task declares them, from the
# runtime package's own manifest: its in-process servers' activatable classes
# and its proxy stubs, but for the two the SDK leaves out of self-contained
# apps. One <file> element per DLL.
[xml]$appx = Get-Content -Raw (Join-Path $runtimeContent 'AppxManifest.xml')
$ns = New-Object Xml.XmlNamespaceManager $appx.NameTable
$ns.AddNamespace('m', 'http://schemas.microsoft.com/appx/manifest/foundation/windows10')
$registrations = [ordered]@{}
function Add-Registration([string]$dll, [string]$element) {
    if (-not $registrations.Contains($dll)) { $registrations[$dll] = New-Object Collections.Generic.List[string] }
    $registrations[$dll].Add($element)
}
function Escape([string]$text) { [Security.SecurityElement]::Escape($text) }
foreach ($server in $appx.SelectNodes('/m:Package/m:Extensions/m:Extension/m:InProcessServer', $ns)) {
    $dll = $server.SelectSingleNode('m:Path', $ns).InnerText
    foreach ($class in $server.SelectNodes('m:ActivatableClass', $ns)) {
        Add-Registration $dll "<winrtv1:activatableClass name=`"$(Escape $class.GetAttribute('ActivatableClassId'))`" threadingModel=`"both`"/>"
    }
}
foreach ($stub in $appx.SelectNodes('/m:Package/m:Extensions/m:Extension/m:ProxyStub', $ns)) {
    $dll = $stub.SelectSingleNode('m:Path', $ns).InnerText
    if ($dll -in 'PushNotificationsLongRunningTask.ProxyStub.dll', 'Microsoft.Windows.Widgets.dll') { continue }
    Add-Registration $dll "<asmv3:comClass clsid=`"{$(Escape $stub.GetAttribute('ClassId'))}`"/>"
    foreach ($interface in $stub.SelectNodes('m:Interface', $ns)) {
        Add-Registration $dll ("<asmv3:comInterfaceProxyStub name=`"$(Escape $interface.GetAttribute('Name'))`" " +
                               "iid=`"{$(Escape $interface.GetAttribute('InterfaceId'))}`"/>")
    }
}

# MARK: The application manifest and resources

# The shim's application manifest (per-monitor DPI awareness, Windows 10
# compatibility, long paths), the request to run as the invoker, and the
# runtime's classes.
[xml]$base = Get-Content -Raw (Join-Path $root 'Bridge\tests\app.manifest')
$manifest = New-Object Text.StringBuilder
[void]$manifest.AppendLine('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
[void]$manifest.AppendLine('<assembly manifestVersion="1.0" xmlns="urn:schemas-microsoft-com:asm.v1" ' +
    'xmlns:asmv3="urn:schemas-microsoft-com:asm.v3" xmlns:winrtv1="urn:schemas-microsoft-com:winrt.v1">')
foreach ($node in $base.DocumentElement.ChildNodes) {
    if ($node.NodeType -eq [Xml.XmlNodeType]::Element) { [void]$manifest.AppendLine('  ' + $node.OuterXml) }
}
[void]$manifest.AppendLine('  <asmv3:trustInfo><asmv3:security><asmv3:requestedPrivileges>' +
    '<asmv3:requestedExecutionLevel level="asInvoker" uiAccess="false"/>' +
    '</asmv3:requestedPrivileges></asmv3:security></asmv3:trustInfo>')
foreach ($dll in $registrations.Keys) {
    [void]$manifest.AppendLine("  <asmv3:file name=`"$(Escape $dll)`">")
    foreach ($element in $registrations[$dll]) { [void]$manifest.AppendLine("    $element") }
    [void]$manifest.AppendLine('  </asmv3:file>')
}
[void]$manifest.AppendLine('</assembly>')
$manifestText = $manifest.ToString()
[void]([xml]$manifestText)  # well formed, or stop here
$utf8 = New-Object Text.UTF8Encoding($false)
[IO.File]::WriteAllText((Join-Path $work 'app.manifest'), $manifestText, $utf8)

$icon = $null
if ($declared.ContainsKey('Icon')) {
    'making the icon'
    $declaredIcon = Join-Path $packaging $declared['Icon']
    if ($declaredIcon -match '\.ps1$') {
        $icon = Join-Path $work 'app.ico'
        Invoke-Hook 'Icon' @{ Out = $icon } | Select-Object -Last 1
    } else {
        $icon = $declaredIcon
    }
    if (-not (Test-Path $icon)) { throw "the icon $icon was not made" }
    if ($icon -ne (Join-Path $work 'app.ico')) { Copy-Item $icon (Join-Path $work 'app.ico') -Force }
}

# Resource script: the manifest (type 24, RT_MANIFEST, as resource 1, the
# one Windows reads for a process) and the icon.
$rc = "1 24 `"app.manifest`"`n"
if ($icon) { $rc = "1 ICON `"app.ico`"`n" + $rc }
[IO.File]::WriteAllText((Join-Path $work 'app.rc'), $rc, $utf8)
$res = Join-Path $work 'app.res'
$compiler = Get-Command llvm-rc -ErrorAction SilentlyContinue
if (-not $compiler) { $compiler = Get-Command rc.exe -ErrorAction SilentlyContinue }
if (-not $compiler) { throw 'neither llvm-rc (Swift toolchain) nor rc.exe (Windows SDK) was found' }
Push-Location $work
try {
    & $compiler.Source /nologo /fo app.res app.rc
    if ($LASTEXITCODE -ne 0) { throw "$($compiler.Name) failed with exit code $LASTEXITCODE" }
} finally { Pop-Location }

# MARK: The release build

'building in release configuration'
$common = @('--package-path', $adapter, '-c', 'release', '--build-system', 'native', '--scratch-path', $scratch)
$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$bin = (swift build @common --show-bin-path 2>$null | Select-Object -Last 1)
$ErrorActionPreference = $saved
$exeBuilt = Join-Path $bin "$product.exe"
# The resources are not an input SwiftPM knows of: link every time.
if (Test-Path $exeBuilt) { Remove-Item -Force $exeBuilt }
# The native backend caches its build plan and misses new lowered files
# (see build-lad.ps1).
Get-ChildItem $scratch -Recurse -Filter description.json -ErrorAction SilentlyContinue | Remove-Item -Force
$buildArgs = @('build') + $common + @('--product', $product,
    # A windowed program: Windows gives it no console. Swift's entry point is
    # main, which the C runtime's console start-up calls in either subsystem.
    '-Xlinker', '/SUBSYSTEM:WINDOWS', '-Xlinker', '/ENTRY:mainCRTStartup',
    '-Xlinker', $res)
$quoted = $buildArgs | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
$log = Join-Path $work 'build.log'
cmd /c "swift $($quoted -join ' ') > `"$log`" 2>&1"
$status = $LASTEXITCODE
$diagnostics = @(Select-String -Path $log -Pattern '(error|warning):' | ForEach-Object { $_.Line } | Sort-Object -Unique)
if ($diagnostics) { 'diagnostics of the release build:'; $diagnostics | Select-Object -First 40 | ForEach-Object { "  $_" } }
if ($status -ne 0 -or -not (Test-Path $exeBuilt)) { throw "the release build failed (exit code $status); the log is $log" }
$readobj = (Get-Command llvm-readobj).Source
$headers = & $readobj --file-headers --coff-resources $exeBuilt
if (-not ($headers -match 'IMAGE_SUBSYSTEM_WINDOWS_GUI')) { throw "$exeBuilt was not linked as a windowed program" }
if (-not ($headers -match 'Type: MANIFEST')) { throw "$exeBuilt has no embedded manifest" }

# MARK: Assembling

'assembling'
if (Test-Path $Out) { Get-ChildItem -Force $Out | Remove-Item -Recurse -Force }
New-Item -ItemType Directory -Force $Out | Out-Null
Copy-Item $exeBuilt $Out
$plist = & (Join-Path $PSScriptRoot 'app-info-plist.ps1') -App $App -Upstream $Upstream
if ($plist) { Copy-Item $plist (Join-Path $Out 'Info.plist') }
$resourceBundles = @(Get-ChildItem $bin -Directory | Where-Object { $_.Name -match '\.(resources|bundle)$' })
foreach ($bundle in $resourceBundles) { Copy-Item -Recurse $bundle.FullName (Join-Path $Out $bundle.Name) }
Copy-Item (Join-Path $bridgeOut 'WSUBridge.dll') $Out
foreach ($relative in $runtimeFiles) {
    $target = Join-Path $Out $relative
    $folder = Split-Path $target
    if (-not (Test-Path $folder)) { New-Item -ItemType Directory -Force $folder | Out-Null }
    Copy-Item -LiteralPath (Join-Path $runtimeContent $relative) $target
}
$runtimeNames = @{}
foreach ($relative in $runtimeFiles) { $runtimeNames[$relative.ToLowerInvariant()] = $true }

# MARK: The DLLs the executable needs

# The DLLs a PE file imports, delay-loaded ones included.
function Get-Imports([string]$path) {
    $lines = & $readobj --coff-imports $path 2>$null
    @($lines | ForEach-Object { if ($_ -match '^\s*Name:\s*(\S.*?)\s*$') { $Matches[1] } } | Sort-Object -Unique)
}

# Whether Windows itself provides a DLL: an API set, or a file of the
# operating system's in System32, the .NET Framework 4.8's among them (part
# of Windows 10 and 11; the Windows App Runtime imports its RoMetadata.dll).
# Redistributables Windows does not own, such as the Visual C++ runtime that
# installers put in System32, are not.
$windowsCache = @{}
function Test-WindowsLibrary([string]$name) {
    $key = $name.ToLowerInvariant()
    if ($windowsCache.ContainsKey($key)) { return $windowsCache[$key] }
    $result = $false
    if ($key -match '^(api|ext)-ms-') { $result = $true }
    else {
        $path = Join-Path $env:SystemRoot "System32\$name"
        if (Test-Path -LiteralPath $path) {
            $productName = (Get-Item -LiteralPath $path).VersionInfo.ProductName
            $result = $productName -match 'Windows|Internet Explorer|\.NET Framework' -and $productName -notmatch 'Visual Studio|Visual C\+\+'
        }
    }
    $windowsCache[$key] = $result
    return $result
}

# Where a DLL the app carries comes from: the Swift runtime's folders on PATH
# (env.ps1) and Visual Studio's Visual C++ redistributable folder. The newest
# file wins where both have one.
$sources = @($env:Path -split ';' | Where-Object { $_ -and (Test-Path (Join-Path $_ 'swiftCore.dll')) } | Select-Object -Unique)
if (-not $sources) { throw 'the Swift runtime (swiftCore.dll) is not on PATH; see Scripts\env.ps1' }
$swiftSources = $sources
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswhere) {
    $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($vs) {
        $crt = Get-ChildItem (Join-Path $vs 'VC\Redist\MSVC') -Directory -ErrorAction SilentlyContinue |
            Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
            ForEach-Object { Get-ChildItem (Join-Path $_.FullName 'x64') -Directory -Filter 'Microsoft.VC14*.CRT' -ErrorAction SilentlyContinue } |
            Select-Object -First 1
        if ($crt) { $sources += $crt.FullName }
    }
}
function Get-FileVersion([string]$path) {
    $info = (Get-Item -LiteralPath $path).VersionInfo
    New-Object Version $info.FileMajorPart, $info.FileMinorPart, $info.FileBuildPart, $info.FilePrivatePart
}
function Find-Carried([string]$name) {
    $best = $null
    foreach ($folder in $sources) {
        # The file as the folder spells it, not as the import table does.
        $file = Get-ChildItem -LiteralPath $folder -File -Filter $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($file) {
            $version = Get-FileVersion $file.FullName
            if (-not $best -or $version -gt $best.Version) { $best = @{ Path = $file.FullName; Version = $version } }
        }
    }
    if ($best) { return $best.Path }
    return $null
}

$carried = [ordered]@{}  # file name -> where it came from
$queue = New-Object Collections.Queue
$queue.Enqueue((Join-Path $Out "$product.exe"))
$queue.Enqueue((Join-Path $Out 'WSUBridge.dll'))
foreach ($relative in $runtimeFiles) { if ($relative -match '\.dll$') { $queue.Enqueue((Join-Path $Out $relative)) } }
$looked = @{}
while ($queue.Count -gt 0) {
    $file = $queue.Dequeue()
    foreach ($import in Get-Imports $file) {
        $key = $import.ToLowerInvariant()
        if ($looked.ContainsKey($key)) { continue }
        $looked[$key] = $true
        if (Test-Path -LiteralPath (Join-Path $Out $import)) { continue }
        if (Test-WindowsLibrary $import) { continue }
        $source = Find-Carried $import
        if (-not $source) { continue }  # reported by the check below
        $name = Split-Path -Leaf $source
        Copy-Item -LiteralPath $source (Join-Path $Out $name)
        $carried[$name] = $source
        $queue.Enqueue((Join-Path $Out $name))
    }
}

# MARK: The adapter's files

$notices = New-Object Collections.Generic.List[object]
$entries = New-Object Collections.Generic.List[object]
if ($declared.ContainsKey('Content')) {
    'adding the app''s own files'
    foreach ($item in @(Invoke-Hook 'Content' @{ Package = $Out })) {
        if ($item -is [hashtable] -and $item.ContainsKey('Component')) { $notices.Add($item) }
        elseif ($item -is [hashtable] -and $item.ContainsKey('Path')) { $entries.Add($item) }
        elseif ($null -ne $item) { "  $item" }
    }
}

# MARK: The check

# Every PE file: each import is in the folder, beside the executable, where
# the loader looks first, or is Windows'. A file of the Windows App Runtime
# that imports something else is reported but does not fail the package: the
# runtime is Microsoft's, carried whole, and such a file is one the app never
# loads (the SDK's AI and workload components).
'checking every PE file''s imports'
$failures = New-Object Collections.Generic.List[string]
$runtimeWarnings = New-Object Collections.Generic.List[string]
$checked = 0
foreach ($file in Get-ChildItem $Out -Recurse -File | Where-Object { $_.Name -match '\.(dll|exe)$' }) {
    $checked += 1
    $relative = $file.FullName.Substring($Out.Length + 1)
    foreach ($import in Get-Imports $file.FullName) {
        if (Test-Path -LiteralPath (Join-Path $Out $import)) { continue }
        if (Test-WindowsLibrary $import) { continue }
        $line = "$relative imports $import, which is neither in the folder nor part of Windows"
        if ($runtimeNames.ContainsKey($relative.ToLowerInvariant())) { $runtimeWarnings.Add($line) } else { $failures.Add($line) }
    }
}
foreach ($line in $runtimeWarnings) { "  note: $line (a Windows App Runtime component the app does not load)" }
if ($failures.Count -gt 0) {
    $failures | ForEach-Object { "  $_" }
    throw "$($failures.Count) import(s) cannot be satisfied on another machine"
}
"  $checked PE files: every import of the app's own files is in the folder or Windows'"

# MARK: Installing

Copy-Item (Join-Path $PSScriptRoot 'package\install.ps1') $Out
Copy-Item (Join-Path $PSScriptRoot 'package\uninstall.ps1') $Out
function Quote([string]$text) { "'" + $text.Replace("'", "''") + "'" }
$extensionList = ($folderExtensions | ForEach-Object { Quote $_ }) -join ', '
$data = @"
# Written by Scripts\package-app.ps1; read by install.ps1 and uninstall.ps1.
@{
    App = $(Quote $App)
    DisplayName = $(Quote $displayName)
    Executable = $(Quote "$product.exe")
    FolderExtensions = @($extensionList)
}
"@
[IO.File]::WriteAllText($marker, $data.Replace("`r`n", "`n"), $utf8)

# MARK: Notices

$licenses = Join-Path $Out 'Licenses'
New-Item -ItemType Directory -Force $licenses | Out-Null
$noticeSource = Join-Path $PSScriptRoot 'package\notices'
function Get-LicenceName([string]$path) {
    $text = [IO.File]::ReadAllText($path)
    if ($text -match 'Runtime Library Exception') { return 'Apache License 2.0 with the Runtime Library Exception' }
    if ($text -match 'Apache License' -and $text -match 'Version 2\.0') { return 'Apache License 2.0' }
    if ($text -match 'GNU AFFERO GENERAL PUBLIC LICENSE') { return 'GNU Affero General Public License 3.0' }
    if ($text -match 'Permission is hereby granted, free of charge') { return 'MIT License' }
    if ($text -match "provided 'as-is', without any express or implied") { return 'zlib License' }
    return 'see the text'
}
# Copies licence texts into Licenses\<component> and returns their paths in the folder.
function Add-Texts([string]$component, [string[]]$paths) {
    $folder = Join-Path $licenses ($component -replace '[\\/:*?"<>|]', '-')
    New-Item -ItemType Directory -Force $folder | Out-Null
    foreach ($path in $paths) {
        $target = Join-Path $folder (Split-Path -Leaf $path)
        Copy-Item -LiteralPath $path $target -Force
        $target.Substring($Out.Length + 1)
    }
}
$general = New-Object Collections.Generic.List[object]

$vcNames = @($carried.Keys | Where-Object { $_ -match '^(msvcp|vcruntime|concrt|vccorlib)' } | Sort-Object)
$swiftNames = @($carried.Keys | Where-Object { $_ -notin $vcNames } | Sort-Object)
if ($swiftNames) {
    $general.Add(@{ Component = 'Swift runtime and Foundation'; Files = $swiftNames -join ', '
        Licence = 'Apache License 2.0 with the Runtime Library Exception (the Swift project)'
        Texts = @(Add-Texts 'Swift' (Join-Path $noticeSource 'Swift.txt')) })
}
if ($swiftNames -contains '_FoundationICU.dll') {
    $general.Add(@{ Component = 'ICU, in _FoundationICU.dll'; Files = '_FoundationICU.dll'
        Licence = 'Unicode License V3, with the third-party notices of ICU'
        Texts = @(Add-Texts 'ICU' (Join-Path $noticeSource 'ICU.txt')) })
}
if ($swiftNames -contains 'FoundationNetworking.dll') {
    $general.Add(@{ Component = 'libcurl, in FoundationNetworking.dll'; Files = 'FoundationNetworking.dll'
        Licence = 'curl licence (MIT-style)'; Texts = @(Add-Texts 'curl' (Join-Path $noticeSource 'curl.txt')) })
}
if ($swiftNames -contains 'FoundationXML.dll') {
    $general.Add(@{ Component = 'libxml2, in FoundationXML.dll'; Files = 'FoundationXML.dll'
        Licence = 'MIT License'; Texts = @(Add-Texts 'libxml2' (Join-Path $noticeSource 'libxml2.txt')) })
}
if ($vcNames) {
    $general.Add(@{ Component = 'Microsoft Visual C++ runtime'; Files = $vcNames -join ', '
        Licence = 'Microsoft Visual Studio licence terms, Distributable Code'
        Texts = @(Add-Texts 'Visual C++ runtime' (Join-Path $noticeSource 'VisualCpp.txt')) })
}
$sdkTexts = @(Get-ChildItem $sdk -File | Where-Object { $_.Name -match '^(license|notice)\.txt$' } | ForEach-Object FullName)
$general.Add(@{ Component = "Windows App Runtime $($msix.BaseName -replace '^Microsoft\.WindowsAppRuntime\.', '') (Windows App SDK $((Split-Path -Leaf $sdk) -replace '^microsoft\.windowsappsdk\.', ''))"
    Files = "$(@($runtimeFiles).Count) files: Microsoft.*.dll and the runtime's other DLLs, *.pri, *.winmd, Microsoft.UI.Xaml\, NpuDetect\ and the language folders"
    Licence = 'Microsoft Software License Terms for the Windows App SDK (redistributable), with its third-party notices'
    Texts = @(Add-Texts 'Windows App SDK' $sdkTexts) })

# Swift packages linked into the executable: the targets in its link list,
# matched to the package checkouts and to this repository's own targets.
$linkList = Join-Path $bin "$product.product\Objects.LinkFileList"
$linkedTargets = @{}
if (Test-Path $linkList) {
    foreach ($line in Get-Content $linkList) {
        if ($line -match '\\([^\\]+)\.build\\') { $linkedTargets[$Matches[1]] = $true }
    }
}
foreach ($checkout in Get-ChildItem (Join-Path $scratch 'checkouts') -Directory -ErrorAction SilentlyContinue) {
    $targets = @(Get-ChildItem (Join-Path $checkout.FullName 'Sources') -Directory -ErrorAction SilentlyContinue |
        Where-Object { $linkedTargets.ContainsKey($_.Name) } | ForEach-Object Name)
    if (-not $targets) { continue }
    $texts = @(Get-ChildItem $checkout.FullName -File | Where-Object { $_.Name -match '^(LICEN[CS]E|NOTICE|COPYING)' } | ForEach-Object FullName)
    $licence = if ($texts) { Get-LicenceName $texts[0] } else { 'no licence file in the package' }
    $general.Add(@{ Component = "$($checkout.Name) (Swift package, linked into $product.exe)"; Files = "$product.exe: $($targets -join ', ')"
        Licence = $licence; Texts = @(Add-Texts $checkout.Name $texts) })
}
foreach ($target in Get-ChildItem (Join-Path $root 'Sources') -Directory) {
    if (-not $linkedTargets.ContainsKey($target.Name)) { continue }
    $texts = @(Get-ChildItem $target.FullName -File | Where-Object { $_.Name -match '^(LICEN[CS]E|COPYING)' } | ForEach-Object FullName)
    if (-not $texts) { continue }
    $general.Add(@{ Component = "$($target.Name), vendored in WinSwiftUI (linked into $product.exe)"; Files = "$product.exe"
        Licence = Get-LicenceName $texts[0]; Texts = @(Add-Texts $target.Name $texts) })
}
$general.Add(@{ Component = 'WinSwiftUI'; Files = "WSUBridge.dll, and the shim modules linked into $product.exe"
    Licence = 'no licence is stated in its repository yet'; Texts = @() })

# MARK: CONTENTS.txt

$commit = ''
$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$commit = (& git -C $root rev-parse --short HEAD 2>$null)
$ErrorActionPreference = $saved
$bytes = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum
$lines = New-Object Collections.Generic.List[string]
$lines.Add("$displayName for Windows x64")
$lines.Add("Packaged by WinSwiftUI's Scripts\package-app.ps1 on $(Get-Date -Format 'yyyy-MM-dd') from commit $commit.")
$lines.Add('')
$folderCommand = ''
if ($folderExtensions) {
    $folderCommand = " and an `"Open in $displayName`" command for folders named *." + ($folderExtensions -join ', *.')
}
$lines.Add("Run $product.exe from this folder; it needs nothing installed. install.ps1 copies the folder to")
$lines.Add("%LOCALAPPDATA%\Programs\$App and adds a Start menu shortcut$folderCommand.")
$lines.Add('uninstall.ps1 removes them. Neither needs administrator rights.')
$lines.Add('')
$lines.Add('WHAT IS HERE')
$lines.Add('')
$lines.Add("  $product.exe")
$lines.Add('      The app, built in release configuration on WinSwiftUI, with its manifest and icon embedded.')
if ($plist) {
    $lines.Add('  Info.plist')
    $lines.Add('      The app''s Info.plist, which Foundation reads beside the executable: its identifier and the types it declares.')
}
$lines.Add('  WSUBridge.dll')
$lines.Add("      WinSwiftUI's native bridge to WinUI 3, Direct3D 11 and Windows' services.")
if ($swiftNames) { $lines.Add("  $($swiftNames -join ', ')"); $lines.Add('      The Swift runtime and Foundation: the DLLs the executable imports, and theirs.') }
if ($vcNames) { $lines.Add("  $($vcNames -join ', ')"); $lines.Add('      The Visual C++ runtime, which the bridge and the Swift runtime import.') }
$lines.Add('  Microsoft.*.dll, CoreMessagingXP.dll, dcompi.dll, dwmcorei.dll, DwmSceneI.dll, DWriteCore.dll, marshal.dll, MRM.dll, WinUIEdit.dll, wuceffectsi.dll and the')
$lines.Add('  other files of the Windows App Runtime (*.pri, *.winmd, RestartAgent.exe, workloads*.json, Microsoft.UI.Xaml\, NpuDetect\, the language folders)')
$lines.Add('      The Windows App Runtime (WinUI 3), carried by the app: the classes it provides are declared in')
$lines.Add("      $product.exe's manifest, so nothing is installed or registered.")
foreach ($bundle in $resourceBundles) { $lines.Add("  $($bundle.Name)\"); $lines.Add('      The app''s resource bundle (Bundle.module).') }
foreach ($entry in $entries) { $lines.Add("  $($entry.Path)"); $lines.Add("      $($entry.Description).") }
$lines.Add('  install.ps1, uninstall.ps1, Package.psd1')
$lines.Add('      Installing for the current user, and removing it again (see the scripts'' headers).')
$lines.Add('  CONTENTS.txt, Licenses\')
$lines.Add('      This file, and the licence texts it names.')
$lines.Add('')
$lines.Add('LICENCES')
$lines.Add('')
foreach ($notice in $notices.ToArray() + $general.ToArray()) {
    $lines.Add("  $($notice.Component)")
    $lines.Add("      Files: $($notice.Files)")
    $lines.Add("      Licence: $($notice.Licence)")
    foreach ($text in @($notice.Texts)) { if ($text) { $lines.Add("      Text: $text") } }
}
$lines.Add('')
$lines.Add("EVERY FILE ($([math]::Round($bytes / 1MB)) MB)")
$lines.Add('')
foreach ($file in Get-ChildItem $Out -Recurse -File | Sort-Object FullName) {
    $lines.Add(('  {0,12:N0}  {1}' -f $file.Length, $file.FullName.Substring($Out.Length + 1)))
}
$lines.Add(('  {0,12}  CONTENTS.txt' -f ''))
[IO.File]::WriteAllText((Join-Path $Out 'CONTENTS.txt'), (($lines -join "`r`n") + "`r`n"), $utf8)

$bytes = (Get-ChildItem $Out -Recurse -File | Measure-Object Length -Sum).Sum
$count = (Get-ChildItem $Out -Recurse -File).Count
'packaged {0} in {1:N1} min: {2} files, {3:N0} MB' -f $Out, ((Get-Date) - $started).TotalMinutes, $count, ($bytes / 1MB)
