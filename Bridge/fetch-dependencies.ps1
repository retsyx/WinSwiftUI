# Recreates the bridge's build inputs, which are not in git:
#
#   Bridge\packages    three NuGet packages from nuget.org, unpacked
#   Bridge\generated   C++/WinRT headers for the Windows SDK and the Windows
#                      App SDK, generated together by one cppwinrt.exe
#
#   .\Bridge\fetch-dependencies.ps1                  # into this checkout's Bridge folder
#   .\Bridge\fetch-dependencies.ps1 -Destination D   # somewhere else
#   .\Bridge\fetch-dependencies.ps1 -Force           # replace what is there
#
# See Docs/winui-bridge-spike.md for why these packages and versions.
param(
    [string]$Destination = $PSScriptRoot,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$packages = @(
    @{ Id = 'Microsoft.WindowsAppSDK'; Version = '1.7.260224002' },
    # Only for its metadata, which the Windows App SDK's XAML metadata refers to.
    @{ Id = 'Microsoft.Web.WebView2'; Version = '1.0.4370.26' },
    @{ Id = 'Microsoft.Windows.CppWinRT'; Version = '3.0.260818.1' }
)

$packageRoot = Join-Path $Destination 'packages'
$generated = Join-Path $Destination 'generated'
New-Item -ItemType Directory -Force $packageRoot | Out-Null

# MARK: Packages

foreach ($package in $packages) {
    $id = $package.Id.ToLowerInvariant()
    $folder = Join-Path $packageRoot "$id.$($package.Version)"
    if ((Test-Path $folder) -and -not $Force) {
        "have $id $($package.Version)"
        continue
    }
    if (Test-Path $folder) { Remove-Item -Recurse -Force $folder }
    $url = "https://api.nuget.org/v3-flatcontainer/$id/$($package.Version)/$id.$($package.Version).nupkg"
    $archive = Join-Path ([IO.Path]::GetTempPath()) "$id.$($package.Version).zip"
    "downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing
    Expand-Archive -Path $archive -DestinationPath $folder -Force
    Remove-Item $archive -Force
}

# MARK: C++/WinRT headers

$sdk = Join-Path $packageRoot "microsoft.windowsappsdk.$($packages[0].Version)"
$webview = Join-Path $packageRoot "microsoft.web.webview2.$($packages[1].Version)"
$cppwinrt = Join-Path $packageRoot "microsoft.windows.cppwinrt.$($packages[2].Version)\bin\cppwinrt.exe"
if ((Test-Path (Join-Path $generated 'winrt\base.h')) -and -not $Force) {
    "have $generated"
    return
}
if (Test-Path $generated) { Remove-Item -Recurse -Force $generated }

# The installed Windows SDK's contracts ("sdk"), the Windows App SDK's
# metadata (the uap10.0 files and the uap10.0.17763 copies of the rest) and
# WebView2's. With Windows SDK 10.0.26100.0 this reproduces the spike's
# headers byte for byte.
$inputs = @()
$inputs += Get-ChildItem (Join-Path $sdk 'lib\uap10.0') -Filter '*.winmd' | ForEach-Object FullName
$inputs += Get-ChildItem (Join-Path $sdk 'lib\uap10.0.17763') -Filter '*.winmd' | ForEach-Object FullName
$inputs += Join-Path $webview 'lib\Microsoft.Web.WebView2.Core.winmd'

$arguments = @('-input', 'sdk')
foreach ($winmd in $inputs) { $arguments += @('-input', $winmd) }
$arguments += @('-output', $generated)
"generating C++/WinRT headers from the Windows SDK and $($inputs.Count) other metadata files"
& $cppwinrt @arguments
if ($LASTEXITCODE -ne 0) { throw "cppwinrt failed with exit code $LASTEXITCODE" }
"done: $packageRoot and $generated"
