# Says what app a build, test or packaging script is given. Dot-source it and
# call Resolve-App:
#
#   . (Join-Path $PSScriptRoot 'app.ps1')
#   $app = Resolve-App <app>
#
# <app> is one of:
#
#   a recipe        a folder holding recipe.psd1 (below), kept outside this
#                   repository
#   a Swift package a folder holding the app's own Package.swift, built as it
#                   is, with no recipe
#   a git URL       the app's repository, cloned and built with no recipe
#
# The app's own manifest is read with `swift package dump-package`: the
# executable target is the one named like the app, else the only one; its
# sources, resources and excluded files are the manifest's, and its tests are
# the test target that depends on it. Only an executable target that depends
# on no other target or package is supported.
#
# Everything made for the app goes to Apps\<Name> in this checkout (ignored by
# git): Upstream\ (the clone of a git source), Generated\ (the lowered
# sources), Package.swift (the adapter manifest, written by build-app.ps1),
# .build\, build.log and test-results\. <Name> is the last part of the source's
# URL or path.
#
# A recipe is only needed when an app does not build as it is. recipe.psd1
# holds a PowerShell hashtable; every key but Source is optional:
#
#   Source       the app's git URL, or a path to its package (relative to
#                the recipe)
#   Commit       the commit (or tag) a git source is built from; without it,
#                whatever was first cloned
#   Product      the executable target, when the rule above does not find it
#   Exclude      files of the app that are not compiled on Windows (names,
#                or paths relative to the target's folder)
#   InfoPlist    the app's Info.plist, a path in its checkout, put where
#                Foundation reads it for Bundle.main (Get-InfoPlistPath)
#   AfterBuild   a script run after every successful build-app.ps1
#   TestSetup    a script run before the app's tests (run-app-tests.ps1)
#   Icon         the executable's icon: an .ico file, or a script that writes
#                one, given -Out <path of the .ico to write>
#   DisplayName, Content, FolderExtensions
#                for package-app.ps1 (see its header)
#
# and two things are found by name in the recipe's folder:
#
#   Overlay\              Swift files compiled into the app's module
#   test-exclusions.txt   tests run-app-tests.ps1 does not run
#
# A recipe's scripts are paths relative to the recipe. Each is given, of the
# parameters it declares: -Upstream (the app's checkout), -WinSwiftUI (this
# checkout), -Work (Apps\<Name>), and those its key's description names.

$script:WinSwiftUIRoot = Split-Path -Parent $PSScriptRoot

function Invoke-Git {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $output = & git @args 2>&1
    $status = $LASTEXITCODE
    $ErrorActionPreference = $saved
    if ($status -ne 0) { throw "git $($args -join ' ') failed: $($output -join "`n")" }
    $output | Where-Object { $_ -is [string] }
}

# Clones a git source into $Destination, or brings an existing clone to $Commit.
function Sync-Checkout([string]$Url, [string]$Commit, [string]$Destination, [string]$Name) {
    if (-not (Test-Path (Join-Path $Destination '.git'))) {
        if ((Test-Path $Destination) -and (Get-ChildItem -Force $Destination | Select-Object -First 1)) {
            throw "$Destination is not empty and is not a git checkout"
        }
        # A git worktree of this repository clones from the main checkout's
        # copy when it has one, and needs no network.
        $from = $Url
        $common = $null
        try { $common = Invoke-Git -C $script:WinSwiftUIRoot rev-parse --path-format=absolute --git-common-dir } catch { }
        if ($common) {
            $main = Join-Path (Split-Path $common -Parent) "Apps\$Name\Upstream"
            if ((Test-Path (Join-Path $main '.git')) -and ((Resolve-Path $main).Path -ne [IO.Path]::GetFullPath($Destination))) { $from = $main }
        }
        # The files exactly as the repository holds them, as on a Mac: Git
        # for Windows would otherwise turn their line endings into CRLF.
        Write-Host "cloning $from"
        Invoke-Git clone --quiet --config core.autocrlf=false $from $Destination | Out-Null
        if ($from -ne $Url) { Invoke-Git -C $Destination remote set-url origin $Url | Out-Null }
    }
    if (-not $Commit) { return }
    $have = $null
    try { $have = Invoke-Git -C $Destination rev-parse --verify --quiet "$Commit^{commit}" } catch { }
    if (-not $have) {
        Write-Host "fetching $Commit"
        Invoke-Git -C $Destination fetch --quiet --tags origin | Out-Null
        $have = Invoke-Git -C $Destination rev-parse --verify "$Commit^{commit}"
    }
    if ((Invoke-Git -C $Destination rev-parse HEAD) -ne $have) {
        Write-Host "checking out $Commit"
        Invoke-Git -C $Destination checkout --quiet --detach $have | Out-Null
    }
}

function Test-GitUrl([string]$text) { $text -match '^(https?|ssh|git|file)://' -or $text -match '^[\w.-]+@[\w.-]+:' }

# The folder of a target: its declared path, else SwiftPM's default ones.
function Get-TargetFolder($package, $target, [string]$checkout, [string[]]$defaults) {
    if ($target.path) { return Join-Path $checkout $target.path }
    foreach ($folder in $defaults) {
        $candidate = Join-Path $checkout "$folder\$($target.name)"
        if (Test-Path $candidate) { return $candidate }
    }
    throw "the folder of target $($target.name) was not found in $checkout"
}

function Resolve-App([Parameter(Mandatory = $true)][string]$Spec) {
    $recipe = @{}
    $recipeFolder = $null
    $source = $Spec
    if (-not (Test-GitUrl $Spec) -and (Test-Path (Join-Path $Spec 'recipe.psd1'))) {
        $recipeFolder = (Resolve-Path $Spec).Path
        $recipe = Import-PowerShellDataFile (Join-Path $recipeFolder 'recipe.psd1')
        if (-not $recipe.Source) { throw "$recipeFolder\recipe.psd1 has no Source" }
        $source = $recipe.Source
        if (-not (Test-GitUrl $source)) { $source = Join-Path $recipeFolder $source }
    }

    if (Test-GitUrl $source) {
        $name = ($source.TrimEnd('/') -split '[/:]')[-1] -replace '\.git$', ''
        $work = Join-Path $script:WinSwiftUIRoot "Apps\$name"
        $checkout = Join-Path $work 'Upstream'
        Sync-Checkout -Url $source -Commit $recipe.Commit -Destination $checkout -Name $name
    } elseif (Test-Path (Join-Path $source 'Package.swift')) {
        $checkout = (Resolve-Path $source).Path
        $name = Split-Path -Leaf $checkout
        $work = Join-Path $script:WinSwiftUIRoot "Apps\$name"
    } elseif ($recipeFolder) {
        throw "the recipe's Source, $($recipe.Source), is neither a git URL nor a folder with Package.swift"
    } else {
        throw "'$Spec' is not a recipe (a folder with recipe.psd1), a Swift package (a folder with Package.swift) or a git URL"
    }
    New-Item -ItemType Directory -Force $work | Out-Null

    # The app's manifest, as SwiftPM reads it. Its scratch folder is in the
    # work folder: nothing is written in the app's checkout.
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $json = & swift package --package-path $checkout --scratch-path (Join-Path $work '.build-manifest') dump-package 2>&1
    $status = $LASTEXITCODE
    $ErrorActionPreference = $saved
    if ($status -ne 0) { throw "SwiftPM could not read $checkout\Package.swift:`n$($json -join "`n")" }
    $package = ($json | Where-Object { $_ -is [string] }) -join "`n" | ConvertFrom-Json

    $executables = @($package.targets | Where-Object { $_.type -eq 'executable' })
    $product = if ($recipe.Product) { $executables | Where-Object { $_.name -eq $recipe.Product } | Select-Object -First 1 }
               elseif ($executables.Count -eq 1) { $executables[0] }
               else { $executables | Where-Object { $_.name -eq $name -or $_.name -eq $package.name } | Select-Object -First 1 }
    if (-not $product) {
        throw "which executable target of $($package.name) to build is not clear ($(($executables | ForEach-Object name) -join ', ')); name it with Product in a recipe"
    }
    if (@($product.dependencies).Count -gt 0) {
        throw "$($product.name) depends on other targets or packages; only an executable target that depends on nothing else is supported"
    }
    $productFolder = Get-TargetFolder $package $product $checkout @('Sources', 'Source', 'src', 'srcs')

    $resources = @(foreach ($resource in @($product.resources)) {
        if (-not $resource) { continue }
        $rule = if ($resource.rule.PSObject.Properties.Name -contains 'copy') { 'copy' } else { 'process' }
        [pscustomobject]@{ Path = $resource.path -replace '\\', '/'; Rule = $rule; Source = Join-Path $productFolder $resource.path }
    })

    $tests = $package.targets | Where-Object {
        $_.type -eq 'test' -and (@($_.dependencies) | ConvertTo-Json -Depth 5 -Compress) -match "`"$([regex]::Escape($product.name))`""
    } | Select-Object -First 1
    $testsFolder = if ($tests) { Get-TargetFolder $package $tests $checkout @('Tests', 'Sources', 'Source', 'src', 'srcs') }

    $infoPlist = $null
    if ($recipe.InfoPlist) {
        $infoPlist = Join-Path $checkout $recipe.InfoPlist
        if (-not (Test-Path $infoPlist)) { throw "the recipe's InfoPlist, $($recipe.InfoPlist), is not in $checkout" }
    }
    $overlay = if ($recipeFolder -and (Test-Path (Join-Path $recipeFolder 'Overlay'))) { Join-Path $recipeFolder 'Overlay' }
    $exclusions = if ($recipeFolder -and (Test-Path (Join-Path $recipeFolder 'test-exclusions.txt'))) { Join-Path $recipeFolder 'test-exclusions.txt' }

    [pscustomobject]@{
        Name = $name
        Work = $work
        Checkout = $checkout
        Recipe = $recipe
        RecipeFolder = $recipeFolder
        Product = $product.name
        ProductFolder = $productFolder
        Resources = $resources
        Exclude = @(@($recipe.Exclude) + @($product.exclude) | Where-Object { $_ })
        Tests = $(if ($tests) { $tests.name })
        TestsFolder = $testsFolder
        TestsExclude = @(@($recipe.Exclude) + @($(if ($tests) { $tests.exclude })) | Where-Object { $_ })
        Overlay = $overlay
        TestExclusions = $exclusions
        InfoPlist = $infoPlist
    }
}

# Runs one of a recipe's scripts, named by $Key, with the parameters it
# declares among the standard ones and $Arguments. Returns its output.
function Invoke-RecipeHook($App, [string]$Key, [hashtable]$Arguments = @{}) {
    $script = Join-Path $App.RecipeFolder $App.Recipe[$Key]
    if (-not (Test-Path $script)) { throw "the recipe names $Key = $($App.Recipe[$Key]), which is not in $($App.RecipeFolder)" }
    $offered = @{ Upstream = $App.Checkout; WinSwiftUI = $script:WinSwiftUIRoot; Work = $App.Work } + $Arguments
    $declared = (Get-Command $script).Parameters.Keys
    $given = @{}
    foreach ($key in $offered.Keys) { if ($declared -contains $key) { $given[$key] = $offered[$key] } }
    & $script @given
}

# Where Foundation reads Bundle.main's Info.plist for an executable in
# $Folder. CoreFoundation tells a bundle's layout by its folders: one named
# Contents (a Mac app's) puts the file in Contents\, else one named Resources
# or Support Files (older layouts) in that folder, else it is beside the
# executable. A recipe that lays out the app's files as a Mac app's (in
# Contents\Resources) gets the Mac's place for it.
function Get-InfoPlistPath([string]$Folder) {
    foreach ($layout in 'Contents', 'Resources', 'Support Files') {
        if (Test-Path -LiteralPath (Join-Path $Folder $layout) -PathType Container) {
            return Join-Path $Folder "$layout\Info.plist"
        }
    }
    Join-Path $Folder 'Info.plist'
}

# Puts the app's Info.plist where Foundation reads it in $Folder, once the
# folder's other contents are in place, and takes away a copy an earlier
# build left where it is no longer read.
function Install-InfoPlist($App, [string]$Folder) {
    if (-not $App.InfoPlist) { return }
    $path = Get-InfoPlistPath $Folder
    $beside = Join-Path $Folder 'Info.plist'
    if ($path -ne $beside -and (Test-Path -LiteralPath $beside)) { Remove-Item -LiteralPath $beside -Force }
    Copy-Item -LiteralPath $App.InfoPlist $path -Force
}

# Compiles $Folder\app.res, the resources linked into the app's executable:
# the recipe's Icon (an .ico file, or a script given -Out, which writes one),
# as $Folder\app.ico, and with -Manifest the application manifest the caller
# wrote to $Folder\app.manifest, as resource 1 of type 24 (RT_MANIFEST), the
# one Windows reads for a process. app.res is replaced only when its bytes
# change, so its time says when they last did. Returns its path, or nothing
# when there is nothing to put in it.
function New-AppResources($App, [string]$Folder, [switch]$Manifest) {
    $Folder = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Folder)
    New-Item -ItemType Directory -Force $Folder | Out-Null
    $lines = @()
    if ($App.Recipe.ContainsKey('Icon')) {
        $icon = Join-Path $Folder 'app.ico'
        if ($App.Recipe['Icon'] -match '\.ps1$') {
            Invoke-RecipeHook $App 'Icon' @{ Out = $icon } | Select-Object -Last 1 | Write-Host
        } else {
            Copy-Item (Join-Path $App.RecipeFolder $App.Recipe['Icon']) $icon -Force
        }
        if (-not (Test-Path $icon)) { throw "the recipe's Icon, $($App.Recipe['Icon']), made no icon" }
        $lines += '1 ICON "app.ico"'
    }
    if ($Manifest) { $lines += '1 24 "app.manifest"' }
    if (-not $lines) { return }
    [IO.File]::WriteAllText((Join-Path $Folder 'app.rc'), ($lines -join "`n") + "`n", (New-Object Text.UTF8Encoding($false)))
    $compiler = Get-Command llvm-rc -ErrorAction SilentlyContinue
    if (-not $compiler) { $compiler = Get-Command rc.exe -ErrorAction SilentlyContinue }
    if (-not $compiler) { throw 'neither llvm-rc (Swift toolchain) nor rc.exe (Windows SDK) was found' }
    Push-Location $Folder
    try {
        & $compiler.Source /nologo /fo app.res.new app.rc
        if ($LASTEXITCODE -ne 0) { throw "$($compiler.Name) failed with exit code $LASTEXITCODE" }
    } finally { Pop-Location }
    $res = Join-Path $Folder 'app.res'
    if ((Test-Path $res) -and (Get-FileHash $res).Hash -eq (Get-FileHash "$res.new").Hash) {
        Remove-Item -Force "$res.new"
    } else {
        Move-Item -Force "$res.new" $res
    }
    $res
}

# What the lowering tool is built from, a line each: the compiler (its path
# names the toolchain's version), the SDK, the manifest, the resolved
# dependencies (swift-syntax's revision) and the tool's own sources, each file
# by the hash of its contents.
function Get-LowererInputs {
    $root = $script:WinSwiftUIRoot
    $compiler = Get-Item -LiteralPath (Get-Command swiftc).Source
    "compiler $($compiler.FullName) $($compiler.LastWriteTimeUtc.Ticks)"
    "sdk $env:SDKROOT"
    $files = @(Get-Item -LiteralPath (Join-Path $root 'Package.swift'), (Join-Path $root 'Package.resolved')) +
        @(Get-ChildItem -LiteralPath (Join-Path $root 'Sources\ObjCLowering'), (Join-Path $root 'Sources\objc-lower') -Recurse -File |
            Sort-Object FullName)
    foreach ($file in $files) {
        "$($file.FullName.Substring($root.Length + 1)) $((Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash)"
    }
}

# The lowering tool, built from this checkout. Returns its path. SwiftPM takes
# as long to find it up to date as to plan the whole package, 15 s or more, so
# the build is skipped while what the tool is built from (Get-LowererInputs)
# is as it was at the last build here and the tool is still the file that
# build left (the same write time: no other build has replaced it).
# .build\objc-lower.stamp records the tool's path, its write time and the
# inputs; a stamp that does not match in every line means a build.
function Get-Lowerer {
    $root = $script:WinSwiftUIRoot
    $stamp = Join-Path $root '.build\objc-lower.stamp'
    $inputs = @(Get-LowererInputs)
    if (Test-Path -LiteralPath $stamp) {
        $recorded = @(Get-Content -LiteralPath $stamp -Encoding UTF8)
        if ($recorded.Count -gt 2 -and (Test-Path -LiteralPath $recorded[0] -PathType Leaf) -and
            "$((Get-Item -LiteralPath $recorded[0]).LastWriteTimeUtc.Ticks)" -ceq $recorded[1] -and
            ($recorded[2..($recorded.Count - 1)] -join "`n") -ceq ($inputs -join "`n")) {
            return $recorded[0]
        }
    }
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    swift build --package-path $root --product objc-lower 2>&1 | Out-Null
    $status = $LASTEXITCODE
    $bin = (swift build --package-path $root --show-bin-path 2>$null | Select-Object -Last 1)
    $ErrorActionPreference = $saved
    if ($status -ne 0) { throw "objc-lower failed to build; run 'swift build --product objc-lower' to see why" }
    $exe = Join-Path $bin 'objc-lower.exe'
    if (Test-Path -LiteralPath $exe -PathType Leaf) {
        $lines = @($exe, "$((Get-Item -LiteralPath $exe).LastWriteTimeUtc.Ticks)") + $inputs
        [IO.File]::WriteAllLines($stamp, [string[]]$lines, (New-Object Text.UTF8Encoding($false)))
    }
    $exe
}

# The Apple modules the general layer has a shim for, as its manifest lists
# them.
function Get-ShimNames {
    @(Select-String -Path (Join-Path $script:WinSwiftUIRoot 'Package.swift') -Pattern 'Shim\(apple: "(\w+)"' |
        ForEach-Object { $_.Matches[0].Groups[1].Value })
}

# What every run of the lowering tool is told: the runtime, the module every
# file imports, and the frameworks that are one module each.
function Get-LoweringOptions {
    $arguments = @('--runtime', 'ObjectiveC', '--prelude', 'FoundationCompat')
    foreach ($name in Get-ShimNames) { $arguments += @('--framework', $name) }
    $arguments
}

# Lowers the app's sources (and its overlays) into Generated\<Product>.
function Invoke-Lowering($App) {
    $output = Join-Path $App.Work "Generated\$($App.Product)"
    $arguments = @('--output', $output, '--input', $App.ProductFolder,
                   '--input', (Join-Path $script:WinSwiftUIRoot 'Overlay\Standard'))
    if ($App.Overlay) { $arguments += @('--input', $App.Overlay) }
    foreach ($file in $App.Exclude) { $arguments += @('--exclude', $file) }
    foreach ($resource in $App.Resources) {
        if (Test-Path $resource.Source -PathType Container) { $arguments += @('--copy', "$($resource.Source)=$($resource.Path)") }
    }
    $arguments += Get-LoweringOptions
    & (Get-Lowerer) @arguments
    if ($LASTEXITCODE -ne 0) { throw 'lowering failed' }
    # A resource that is a single file: the tool copies only folders.
    foreach ($resource in $App.Resources) {
        if (Test-Path $resource.Source -PathType Leaf) {
            $target = Join-Path $output $resource.Path
            New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
            Copy-Item -LiteralPath $resource.Source $target -Force
        }
    }
}

# Writes the adapter manifest, Apps\<Name>\Package.swift: the lowered sources
# (and tests, once lowered) compiled against the shims they import, each seen
# under Apple's module name.
function Write-AdapterManifest($App) {
    $shims = @(Get-ShimNames)
    $generated = Join-Path $App.Work 'Generated'
    $testsLowered = $App.Tests -and (Test-Path (Join-Path $generated $App.Tests))
    $folders = @(Join-Path $generated $App.Product)
    if ($testsLowered) { $folders += Join-Path $generated $App.Tests }
    $imported = @{ ObjectiveC = $true }
    foreach ($file in Get-ChildItem $folders -Recurse -Filter *.swift) {
        foreach ($match in Select-String -LiteralPath $file.FullName -Pattern '^\s*(?:@[\w()]+\s+)*import\s+(?:(?:class|struct|enum|protocol|func|var|let|typealias)\s+)?(\w+)') {
            $imported[$match.Matches[0].Groups[1].Value] = $true
        }
    }
    $used = (@($shims | Where-Object { $imported.ContainsKey($_) }) | ForEach-Object { "`"$_`"" }) -join ', '
    $all = ($shims | ForEach-Object { "`"$_`"" }) -join ', '
    $resources = ($App.Resources | ForEach-Object { ".$($_.Rule)(`"$($_.Path)`")" }) -join ', '
    $resourceLine = if ($resources) { "`n            resources: [$resources]," } else { '' }
    $testTarget = ''
    if ($testsLowered) {
        $testTarget = @"

        .testTarget(
            name: "$($App.Tests)",
            dependencies: ["$($App.Product)"] + shims,
            path: "Generated/$($App.Tests)",
            swiftSettings: aliases
        ),
"@
    }
    $text = @"
// swift-tools-version: 6.0
// Written by WinSwiftUI's Scripts\build-app.ps1 for $($App.Name); it is
// rewritten on every build. The app's lowered sources compiled against the
// shims of the Apple modules they import.
import PackageDescription

/// The Apple modules the lowered sources import.
let imported = [$used]
/// Every Apple module the general layer has a shim for: the app's sources see
/// the shim WSU<name> under Apple's name.
let appleModules = [$all]

let shims: [Target.Dependency] = imported.map { .product(name: "WSU" + `$0, package: "WinSwiftUI") } + [
    .product(name: "FoundationCompat", package: "WinSwiftUI"),
    // The platform over the native bridge, which makes WinUI the default.
    // With WSU_PLATFORM=headless it is not used, and WSUBridge.dll is loaded
    // only for a web view, whose engine is the bridge's on every platform.
    .product(name: "WSUBridgePlatform", package: "WinSwiftUI"),
]
let aliases: [SwiftSetting] = [.unsafeFlags(appleModules.flatMap { ["-module-alias", "`\(`$0)=WSU`\(`$0)"] })]

let package = Package(
    name: "$($App.Name)",
    dependencies: [.package(name: "WinSwiftUI", path: "../..")],
    targets: [
        .executableTarget(
            name: "$($App.Product)",
            dependencies: shims,
            path: "Generated/$($App.Product)",$resourceLine
            swiftSettings: aliases
        ),$testTarget
    ],
    swiftLanguageModes: [.v5]
)

"@
    $path = Join-Path $App.Work 'Package.swift'
    $text = $text.Replace("`r`n", "`n")
    if (-not (Test-Path $path) -or [IO.File]::ReadAllText($path) -ne $text) {
        [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
    }
    # The adapter's dependencies are this checkout's: the same versions.
    Copy-Item (Join-Path $script:WinSwiftUIRoot 'Package.resolved') (Join-Path $App.Work 'Package.resolved') -Force
}

# The build's census: the number of compiler errors in a log, and the names
# most often missing. Each error is reported once per file and line.
function Write-Census([string]$Log) {
    $errorLines = Select-String -Path $Log -Pattern '^(.*?\.swift:\d+:\d+): error: (.*)$' |
        ForEach-Object { $_.Matches[0].Groups[1].Value + '|' + $_.Matches[0].Groups[2].Value } | Sort-Object -Unique
    $errors = $errorLines | ForEach-Object { ($_ -split '\|', 2)[1] }
    $files = $errorLines | ForEach-Object { (($_ -split '\|', 2)[0] -replace ':\d+:\d+$', '') } | Sort-Object -Unique
    "compiler errors: $(@($errors).Count) in $(@($files).Count) files"
    $missing = $errors | ForEach-Object {
        if ($_ -match "cannot find (?:type )?'([^']+)' in scope") { "scope   $($Matches[1])" }
        elseif ($_ -match "has no member '([^']+)'") { "member  $($Matches[1])" }
        elseif ($_ -match "no such module '([^']+)'") { "module  $($Matches[1])" }
    }
    if ($missing) {
        'most common missing names:'
        $missing | Group-Object | Sort-Object Count -Descending | Select-Object -First 40 |
            ForEach-Object { '  {0,5}  {1}' -f $_.Count, $_.Name }
    }
}

# Runs `swift build` on the adapter with the native build system, which keeps
# compiling after errors so that the log lists every file's (the default one
# stops at the first failed batch of files). Its cached build plan misses new
# lowered files and new dependency edges, so it is dropped first: a stale plan
# shows up as "0 errors" with a failing exit code. Output goes to $Log through
# cmd, so that long lines are not wrapped. Returns the exit code.
function Invoke-AdapterBuild($App, [string]$ScratchPath, [string]$Log, [string[]]$Extra) {
    $scratch = if ($ScratchPath) { $ScratchPath } else { Join-Path $App.Work '.build' }
    Get-ChildItem $scratch -Recurse -Filter description.json -ErrorAction SilentlyContinue | Remove-Item -Force
    $arguments = @('build', '--package-path', $App.Work, '--build-system', 'native',
                   '--scratch-path', $scratch, '-Xswiftc', '-continue-building-after-errors') + @($Extra | Where-Object { $_ })
    $quoted = $arguments | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
    cmd /c "swift $($quoted -join ' ') > `"$Log`" 2>&1"
    $LASTEXITCODE
}

# Where the adapter's debug products are.
function Get-AdapterBin($App, [string]$ScratchPath) {
    $scratch = if ($ScratchPath) { $ScratchPath } else { Join-Path $App.Work '.build' }
    Join-Path $scratch 'x86_64-unknown-windows-msvc\debug'
}

# Starts the native bridge's build (incremental) into Bridge\build\Release in
# a background job, so that it runs while Swift builds; with -Fetch, it
# fetches the bridge's dependencies first if they are missing. The job is a
# process of its own, so the compiler's environment, which the bridge's build
# takes over PATH with, stays in it. Wait-BridgeBuild waits for it.
function Start-BridgeBuild([switch]$Fetch) {
    Start-Job -ArgumentList (Join-Path $script:WinSwiftUIRoot 'Bridge'), $Fetch.IsPresent -ScriptBlock {
        param([string]$Bridge, [bool]$Fetch)
        $ErrorActionPreference = 'Stop'
        try { & (Join-Path $Bridge 'build.ps1') -NoTests | Select-Object -Last 1 }
        catch {
            if (-not $Fetch -or "$_" -notmatch 'fetch-dependencies') { throw }
            'fetching the bridge''s dependencies (once)'
            & (Join-Path $Bridge 'fetch-dependencies.ps1') | Select-Object -Last 1
            & (Join-Path $Bridge 'build.ps1') -NoTests | Select-Object -Last 1
        }
    }
}

# Waits for the bridge's build that Start-BridgeBuild started, prints what it
# printed (its compiler errors among them) and removes its job. Throws if the
# build failed.
function Wait-BridgeBuild($Job) {
    $null = Wait-Job $Job
    Receive-Job $Job -ErrorAction SilentlyContinue
    $failure = $Job.ChildJobs[0].JobStateInfo.Reason
    Remove-Job $Job
    if ($failure) { throw "the bridge did not build: $($failure.Message)" }
}
