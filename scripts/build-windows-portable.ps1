# Build only the self-contained portable Windows x64 application.
# Output: dist\DayanVPN-<version>-Windows-x64.zip, containing one DayanVPN
# folder. No installer, source tree, development tools, or benchmark files
# are copied into the package.
#Requires -Version 7
param(
    [string]$AppVersion,
    [string]$WebView2RuntimePath
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$appName = 'DayanVPN'
$match = Select-String -Path "$root\app\pubspec.yaml" -Pattern '^version:\s*(\d+\.\d+\.\d+)\+(\d+)'
if (-not $match) { throw 'No version and build in app\pubspec.yaml' }
$version = $match.Matches[0].Groups[1].Value
$build = $match.Matches[0].Groups[2].Value
if ($AppVersion) { $version = $AppVersion }

$dist = "$root\dist"
$packageRoot = "$dist\.portable-stage-$version"
$app = "$packageRoot\$appName"
$zip = "$dist\$appName-$version-Windows-x64.zip"
foreach ($path in $packageRoot, $zip) {
    if (Test-Path $path) { throw "$path already exists; use a clean build directory" }
}
New-Item -ItemType Directory -Force $dist | Out-Null
New-Item -ItemType Directory -Force $packageRoot | Out-Null

# Embed only the public half when a release key is available. Private keys
# and signing tools are never staged.
$public = (& "$PSScriptRoot\signing-key.ps1")
if ($null -eq $public) { $public = '' }
$public = "$public".Trim()

Write-Host 'Portable: resolving Flutter packages and building the Windows release'
Push-Location "$root\app"
$oldPortableWebView2 = $env:DAYN_VPN_PORTABLE_WEBVIEW2
$env:DAYN_VPN_PORTABLE_WEBVIEW2 = '1'
try {
    flutter pub get --offline
    if ($LASTEXITCODE -ne 0) { flutter pub get }
    if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed' }
    $dartDefines = @(
        "--dart-define=APP_VERSION=$version",
        "--dart-define=APP_BUILD=$build"
    )
    foreach ($name in 'UPDATE_PUBLIC_KEY', 'UPDATE_CHANNEL', 'APP_STORE_URL', 'TESTFLIGHT_URL', 'UPDATE_MANIFEST_URL', 'UPDATE_MANIFEST_MIRROR') {
        $value = [Environment]::GetEnvironmentVariable($name)
        if (-not [string]::IsNullOrEmpty($value)) { $dartDefines += "--dart-define=$name=$value" }
    }
    if ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('UPDATE_PUBLIC_KEY')) -and $public) {
        $dartDefines += "--dart-define=UPDATE_PUBLIC_KEY=$public"
    }
    flutter build windows --release --no-pub @dartDefines
    if ($LASTEXITCODE -ne 0) { throw 'flutter build windows failed' }
} finally {
    $env:DAYN_VPN_PORTABLE_WEBVIEW2 = $oldPortableWebView2
    Pop-Location
}

$release = "$root\app\build\windows\x64\runner\Release"
if (-not (Test-Path $release)) { throw "Flutter release directory is missing: $release" }
# Copy the complete Flutter release, including the engine, AOT data, assets,
# and native Windows plugin libraries, not just the GUI executable.
Copy-Item $release $app -Recurse
# Use the repository's portable marker so browser sign-in selects the bundled
# fixed WebView2 runtime only for this package, not for an installed app.
New-Item -ItemType File -Force "$app\portable" | Out-Null

# Use the current Flutter assets in the staged copy without deleting files in
# an existing developer build directory.
$assets = "$root\app\build\flutter_assets"
if (Test-Path $assets) {
    $stagedAssets = "$app\data\flutter_assets"
    if (Test-Path $stagedAssets) { Remove-Item -LiteralPath $stagedAssets -Recurse -Force }
    Copy-Item $assets $stagedAssets -Recurse
}

Write-Host 'Portable: staging the Flutter release and dynamic WebView2 loader'
# The dynamic WebView2 loader is a runtime discovery dependency. Find the
# x64 copy produced by the plugin/NuGet build and place it beside the runner.
$loader = $null
$releaseLoader = "$release\WebView2Loader.dll"
if (Test-Path $releaseLoader) {
    $loader = $releaseLoader
} else {
    $loader = Get-ChildItem -Path "$root\app\build\windows" -Filter 'WebView2Loader.dll' -Recurse -File |
        Where-Object { $_.FullName -match '[\\/]x64[\\/]WebView2Loader\.dll$' -or $_.FullName -match '[\\/]win-x64[\\/]WebView2Loader\.dll$' } |
        Select-Object -First 1
    if ($loader) { $loader = $loader.FullName }
}
if (-not $loader -or -not (Test-Path $loader)) {
    throw 'WebView2Loader.dll (x64) was not produced; check the WebView2 NuGet/plugin build'
}
Copy-Item $loader "$app\WebView2Loader.dll" -Force

Write-Host 'Portable: staging and checking the fixed WebView2 runtime'
# The caller supplies a Fixed Version runtime extracted from Microsoft's CAB.
# Do not auto-discover an Evergreen installation here: copying that folder does
# not make a self-contained fixed-version package. The workflow sets
# WEBVIEW2_FIXED_RUNTIME after verifying the download and extraction.
if ([string]::IsNullOrWhiteSpace($WebView2RuntimePath)) {
    $WebView2RuntimePath = $env:WEBVIEW2_FIXED_RUNTIME
}
if ([string]::IsNullOrWhiteSpace($WebView2RuntimePath) -or
    -not (Test-Path -LiteralPath $WebView2RuntimePath)) {
    throw 'A fixed WebView2 runtime extracted from the FixedVersionRuntime CAB is required; pass -WebView2RuntimePath or set WEBVIEW2_FIXED_RUNTIME'
}
$runtimeBrowser = Join-Path $WebView2RuntimePath 'msedgewebview2.exe'
if (-not (Test-Path -LiteralPath $runtimeBrowser)) {
    # CAB extraction normally creates one versioned folder below the destination.
    # Accept that folder or its parent, but never search machine-wide locations.
    $browser = Get-ChildItem -LiteralPath $WebView2RuntimePath -Filter 'msedgewebview2.exe' -Recurse -File |
        Select-Object -First 1
    if ($browser) {
        $runtimeBrowser = $browser.FullName
        $WebView2RuntimePath = $browser.DirectoryName
    }
}
if (-not (Test-Path -LiteralPath $runtimeBrowser)) {
    throw 'The fixed WebView2 runtime does not contain msedgewebview2.exe'
}
$WebView2RuntimePath = (Resolve-Path -LiteralPath $WebView2RuntimePath).Path
$runtimeOut = "$app\webview2"
New-Item -ItemType Directory -Force $runtimeOut | Out-Null
# Keep the complete fixed runtime payload, but never package an installer or
# other build-time metadata. The fixed CAB is not an Evergreen Installer folder.
Get-ChildItem -LiteralPath $WebView2RuntimePath -Force |
    Where-Object { $_.Name -ne 'Installer' } |
    Copy-Item -Destination $runtimeOut -Recurse -Force
$runtimeRequired = @(
    'msedgewebview2.exe',
    'msedge.dll',
    'icudtl.dat',
    'resources.pak',
    'v8_context_snapshot.bin',
    'Locales',
    'EBWebView\x64\EmbeddedBrowserWebView.dll'
)
foreach ($name in $runtimeRequired) {
    if (-not (Test-Path (Join-Path $runtimeOut $name))) {
        throw "The staged fixed WebView2 runtime is missing $name"
    }
}

# Validate the deployment ACLs on the Windows build runner without replacing
# any existing ACEs. ZIP does not preserve ACLs, so browser_signin.dart repeats
# these additive grants after extraction and falls back to an installed runtime
# if the user cannot grant them. Never disable WebView2's sandbox as a workaround.
foreach ($sid in 'S-1-15-2-1', 'S-1-15-2-2') {
    $grant = "*${sid}:(OI)(CI)(RX)"
    & icacls.exe $runtimeOut /grant $grant 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "icacls could not grant $sid read/execute access to the staged fixed runtime"
    }
}

# Fail instead of shipping a bundle with missing Flutter, plugin, DirectX, or
# Visual C++ runtime files.
$required = @(
    "$($appName).exe",
    'portable',
    'flutter_windows.dll',
    'd3dcompiler_47.dll',
    'msvcp140.dll',
    'vcruntime140.dll',
    'vcruntime140_1.dll',
    'file_selector_windows_plugin.dll',
    'webview_windows_plugin.dll',
    'WebView2Loader.dll',
    'data\icudtl.dat',
    'data\app.so'
)
foreach ($name in $required) {
    if (-not (Test-Path (Join-Path $app $name))) { throw "Portable payload is missing $name" }
}
if (-not (Test-Path "$app\data\flutter_assets")) { throw 'Portable payload is missing Flutter assets' }

Write-Host 'Portable: building the Go core and TUN service'
New-Item -ItemType Directory -Force "$app\core" | Out-Null
$oldGoos, $oldGoarch, $oldCgo = $env:GOOS, $env:GOARCH, $env:CGO_ENABLED
Push-Location "$root\core"
try {
    $env:GOOS = 'windows'
    $env:GOARCH = 'amd64'
    $env:CGO_ENABLED = '0'
    $env:APP_VERSION = $version
    go generate ./cmd/dayan-vpn-core
    if ($LASTEXITCODE -ne 0) { throw 'go generate failed (dayan-vpn-core)' }
    $coreLdflags = "-s -w -X github.com/dayanvpn/dayanvpn/core/internal/version.Current=$version"
    if ($public) { $coreLdflags += " -X github.com/dayanvpn/dayanvpn/core/internal/signing.Key=$public" }
    go build -trimpath -ldflags $coreLdflags -o "$app\core\dayan-vpn-core.exe" ./cmd/dayan-vpn-core
    if ($LASTEXITCODE -ne 0) { throw 'go build failed (dayan-vpn-core)' }

    go generate ./cmd/dayan-vpn-tun
    if ($LASTEXITCODE -ne 0) { throw 'go generate failed (dayan-vpn-tun)' }
    $tunLdflags = "-s -w -H windowsgui -X github.com/dayanvpn/dayanvpn/core/internal/version.Current=$version"
    if ($public) { $tunLdflags += " -X github.com/dayanvpn/dayanvpn/core/internal/signing.Key=$public" }
    go build -tags with_gvisor -trimpath -ldflags $tunLdflags -o "$app\core\dayan-vpn-tun.exe" ./cmd/dayan-vpn-tun
    if ($LASTEXITCODE -ne 0) { throw 'go build failed (dayan-vpn-tun with_gvisor)' }
    if ($public) {
        go run ./tools/sign "$app\core\dayan-vpn-tun.exe"
        if ($LASTEXITCODE -ne 0) { throw 'signing the TUN service failed' }
    } else {
        Remove-Item "$app\core\dayan-vpn-tun.exe.sig" -ErrorAction SilentlyContinue
    }
} finally {
    Remove-Item Env:APP_VERSION -ErrorAction SilentlyContinue
    $env:GOOS = $oldGoos
    $env:GOARCH = $oldGoarch
    $env:CGO_ENABLED = $oldCgo
    Pop-Location
}

# WARP is optional and only included when its runtime is already present in
# the source checkout. The required TUN service is always built with gVisor.
$warpEngine = "$root\third_party\aether\windows-x64\aether.exe"
if (Test-Path $warpEngine) { Copy-Item $warpEngine "$app\core\aether.exe" -Force }

Write-Host 'Portable: creating and checking the ZIP archive'
# Create one archive with a single application root and inspect its entries.
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($packageRoot, $zip)
$archive = [System.IO.Compression.ZipFile]::OpenRead($zip)
try {
    $entries = @($archive.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
} finally { $archive.Dispose() }
$requiredEntries = @(
    "$appName/$($appName).exe",
    "$appName/portable",
    "$appName/flutter_windows.dll",
    "$appName/d3dcompiler_47.dll",
    "$appName/msvcp140.dll",
    "$appName/vcruntime140.dll",
    "$appName/vcruntime140_1.dll",
    "$appName/file_selector_windows_plugin.dll",
    "$appName/webview_windows_plugin.dll",
    "$appName/WebView2Loader.dll",
    "$appName/core/dayan-vpn-core.exe",
    "$appName/core/dayan-vpn-tun.exe",
    "$appName/webview2/msedgewebview2.exe",
    "$appName/webview2/msedge.dll",
    "$appName/webview2/icudtl.dat",
    "$appName/webview2/resources.pak",
    "$appName/webview2/v8_context_snapshot.bin",
    "$appName/webview2/EBWebView/x64/EmbeddedBrowserWebView.dll"
)
foreach ($name in $requiredEntries) {
    if ($entries -notcontains $name) { throw "ZIP is missing $name" }
}
$forbiddenEntries = @($entries | Where-Object {
    $_ -match 'benchmark|(^|/)(\.git|installer|user-data)(/|$)|\.iss$|DayanVPN-Setup'
})
if ($forbiddenEntries.Count -gt 0) {
    throw "ZIP contains installer, benchmark, metadata, or user-data files: $($forbiddenEntries[0])"
}
if (@($entries | Where-Object { -not $_.StartsWith("$appName/") }).Count -gt 0) {
    throw 'ZIP does not have exactly one application root folder'
}
if (@($entries | Where-Object { $_.StartsWith("$appName/data/flutter_assets/") }).Count -eq 0) {
    throw 'ZIP is missing Flutter assets'
}
if (@($entries | Where-Object { $_.StartsWith("$appName/webview2/Locales/") }).Count -eq 0) {
    throw 'ZIP is missing WebView2 locales'
}

Remove-Item -LiteralPath $packageRoot -Recurse -Force
Write-Host "Built $zip"
Get-FileHash -LiteralPath $zip -Algorithm SHA256 | Format-List
