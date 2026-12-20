<#
.SYNOPSIS
Cross-compiles `acpd-ffi` from sibling `../polyglot-acpd` for Android arm64-v8a
with 16 KB ELF page alignment and stages `libacpd_ffi.so` into `jniLibs/`.
#>
param(
    [string]$AcpdRepoPath = (Join-Path $PSScriptRoot '..\..\polyglot-acpd'),
    [string]$NdkPath = '',
    [int]$ApiLevel = 35
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($NdkPath)) {
    $sdkRoot = if ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } elseif ($env:ANDROID_HOME) { $env:ANDROID_HOME } else { '' }
    if ([string]::IsNullOrWhiteSpace($sdkRoot)) {
        throw 'Set ANDROID_SDK_ROOT / ANDROID_HOME or pass -NdkPath explicitly.'
    }
    $ndkRoot = Join-Path $sdkRoot 'ndk'
    $latest = Get-ChildItem $ndkRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1
    if (-not $latest) {
        throw "No NDK installed under $ndkRoot"
    }
    $NdkPath = $latest.FullName
}

$clang = Join-Path $NdkPath "toolchains\llvm\prebuilt\windows-x86_64\bin\aarch64-linux-android$ApiLevel-clang.cmd"
if (-not (Test-Path $clang)) {
    throw "Android NDK linker not found at $clang"
}

$resolvedRepo = (Resolve-Path $AcpdRepoPath).Path
$destDir = Join-Path $PSScriptRoot '..\android\app\src\main\jniLibs\arm64-v8a'
New-Item -ItemType Directory -Force -Path $destDir | Out-Null

Push-Location $resolvedRepo
try {
    $env:CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER = $clang
    $env:RUSTFLAGS = '-C link-arg=-Wl,-z,max-page-size=16384'
    cargo build --release --target aarch64-linux-android -p acpd-ffi
    if ($LASTEXITCODE -ne 0) {
        throw "cargo build failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$builtSo = Join-Path $resolvedRepo 'target\aarch64-linux-android\release\libacpd_ffi.so'
$destSo = Join-Path $destDir 'libacpd_ffi.so'
Copy-Item -Force $builtSo $destSo
$sizeMb = [Math]::Round((Get-Item $destSo).Length / 1MB, 2)
Write-Host "Staged $destSo ($sizeMb MB, 16 KB page aligned)"
