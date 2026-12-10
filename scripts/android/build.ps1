# build.ps1 [-Out dir] [-Test] [-PlayerOnly]: PowerShell counterpart to
# build.sh. Uses the same Docker/Podman image and scripts/android/Containerfile.
# -Test builds io.github.pocketnative.test with a test key; otherwise set
# KEYSTORE to the release keystore. KEYSTORE_PASS defaults to "android".
# -PlayerOnly skips the LLVM build and on-phone builder; build games on a PC.
# The full Android compiler build targets Android 9.
param(
    [string]$Out = "",
    [switch]$Test,
    [switch]$PlayerOnly
)
$ErrorActionPreference = "Stop"

function Invoke-ContainerEngine([string[]]$Arguments, [switch]$Quiet, [switch]$AllowFailure) {
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        if ($Quiet) {
            & $script:engine @Arguments *> $null
        } else {
            & $script:engine @Arguments 2>&1 | Out-Host
        }
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    if ($exitCode -ne 0 -and -not $AllowFailure) {
        throw "'$script:engine' failed with exit code $exitCode."
    }
    return $exitCode
}

$repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\..")).Path
if (-not $Out) { $Out = Join-Path $repo "build" }
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$Out = (Resolve-Path -LiteralPath $Out).Path
$work = Join-Path $Out ".work-android"
New-Item -ItemType Directory -Force -Path $work | Out-Null

$engineCommand = Get-Command podman.exe -ErrorAction SilentlyContinue
if (-not $engineCommand) { $engineCommand = Get-Command docker.exe -ErrorAction SilentlyContinue }
if (-not $engineCommand) { throw "The Android build needs Docker Desktop or Podman." }
$script:engine = $engineCommand.Source
$engineExitCode = Invoke-ContainerEngine -Arguments @("info") -Quiet -AllowFailure
if ($engineExitCode -ne 0) {
    throw "$($engineCommand.Name) is not running. Start it, then run this script again."
}

$containerfile = Join-Path $repo "scripts\android\Containerfile"
$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $containerfile).Hash.ToLowerInvariant().Substring(0, 12)
$image = "pocket-native-android:$hash"
$imageExitCode = Invoke-ContainerEngine -Arguments @("image", "inspect", $image) -Quiet -AllowFailure
if ($imageExitCode -ne 0) {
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
    $insideArgs = @("/out/pocket-native.apk", "/keys/$keyName", "io.github.pocketnative")
}
if ($PlayerOnly) { $insideArgs += "player-only" }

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
