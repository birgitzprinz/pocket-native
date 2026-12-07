# build.ps1 [-Out dir] [-Test] [-LlvmZip file]: PowerShell counterpart to
# build.sh. Uses the same Docker/Podman image and scripts/android/Containerfile.
# -Test builds io.github.pocketnative.test with a test key; otherwise set
# KEYSTORE to the release keystore. KEYSTORE_PASS defaults to "android".
# LlvmZip or LLVM_ZIP names llvm-<version>-android.zip from kit/build-llvm.sh.
param(
    [string]$Out = "",
    [switch]$Test,
    [string]$LlvmZip = ""
)
$ErrorActionPreference = "Stop"

function Invoke-ContainerEngine([string[]]$Arguments) {
    & $script:engine @Arguments 2>&1 | Out-Host
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "'$script:engine' failed with exit code $exitCode."
    }
}

$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\..")).Path
if (-not $Out) { $Out = Join-Path $repo "build" }
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Out = (Resolve-Path -LiteralPath $Out).Path
$work = Join-Path $Out ".work-android"
New-Item -ItemType Directory -Force -Path $work | Out-Null

$builder = Get-Content -LiteralPath (Join-Path $repo "scripts\android\java\io\github\pocketnative\Builder.java") -Raw
if ($builder -notmatch 'static final String LLVM = "([^"]+)"') {
    throw "Could not read the LLVM version from Builder.java."
}
$llvmVersion = $Matches[1]
if ($builder -notmatch 'LLVM_SHA256 = "([0-9a-fA-F]{64})"') {
    throw "Could not read the LLVM checksum from Builder.java."
}
$llvmHash = $Matches[1].ToLowerInvariant()
if (-not $LlvmZip) { $LlvmZip = $env:LLVM_ZIP }
if (-not $LlvmZip -or -not (Test-Path -LiteralPath $LlvmZip -PathType Leaf)) {
    throw "Set LLVM_ZIP or -LlvmZip to llvm-$llvmVersion-android.zip, made by kit/build-llvm.sh android."
}
$LlvmZip = (Resolve-Path -LiteralPath $LlvmZip).Path
if ((Get-FileHash -Algorithm SHA256 -LiteralPath $LlvmZip).Hash.ToLowerInvariant() -ne $llvmHash) {
    throw "$LlvmZip isn't the compiler Builder.java expects (LLVM_SHA256)."
}
Copy-Item -LiteralPath $LlvmZip -Destination (Join-Path $work "llvm-$llvmVersion-android.zip") -Force

$engineCommand = Get-Command podman.exe -ErrorAction SilentlyContinue
if (-not $engineCommand) { $engineCommand = Get-Command docker.exe -ErrorAction SilentlyContinue }
if (-not $engineCommand) { throw "The Android build needs Docker Desktop or Podman." }
$script:engine = $engineCommand.Source
$null = & $script:engine info 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "$($engineCommand.Name) is not running. Start it, then run this script again."
}

$containerfile = Join-Path $repo "scripts\android\Containerfile"
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $containerfile).Hash.ToLowerInvariant().Substring(0, 12)
$image = "pocket-native-android:$hash"
$null = & $script:engine image inspect $image 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "== making the Android build container, once (the NDK is about 1 GB)"
    Invoke-ContainerEngine -Arguments @(
        "build", "-f", $containerfile, "-t", $image, (Join-Path $repo "scripts\android")
    )
}

$mounts = @(
    "--mount", "type=bind,source=$repo,target=/src,readonly",
    "--mount", "type=bind,source=$work,target=/work",
    "--mount", "type=bind,source=$Out,target=/out"
)
if ($Test) {
    $insideArgs = @("/out/pocket-native-test.apk", "/work/test.keystore", "io.github.pocketnative.test")
} else {
    if (-not $env:KEYSTORE -or -not (Test-Path -LiteralPath $env:KEYSTORE -PathType Leaf)) {
        throw "KEYSTORE names the release keystore; use -Test to build without it."
    }
    $keystore = (Resolve-Path -LiteralPath $env:KEYSTORE).Path
    $keyDirectory = Split-Path -Parent $keystore
    $keyName = [IO.Path]::GetFileName($keystore)
    $mounts += @("--mount", "type=bind,source=$keyDirectory,target=/keys,readonly")
    $insideArgs = @("/out/pocket-native.apk", "/keys/$keyName")
}

$pass = $env:KEYSTORE_PASS
if (-not $pass) { $pass = "android" }
$runArgs = @("run", "--rm")
if ([IO.Path]::GetFileNameWithoutExtension($script:engine) -eq "podman") {
    $runArgs += "--userns=keep-id"
}
$runArgs += $mounts
$runArgs += @(
    "-e", "CARGO_HOME=/work/cargo",
    "-e", "CARGO_TARGET_DIR=/work/target",
    "-e", "HOME=/work",
    "-e", "KEYSTORE_PASS=$pass",
    $image, "bash", "/src/scripts/android/inside.sh"
)
$runArgs += $insideArgs
Invoke-ContainerEngine -Arguments $runArgs
Write-Host "== $Out\$([IO.Path]::GetFileName($insideArgs[0]))"
