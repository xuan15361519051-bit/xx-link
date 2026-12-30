param(
    [ValidateSet('community', 'official')][string]$Edition = 'community',
    [switch]$ApplyFlutterPatch,
    [switch]$RunPubGet,
    [switch]$RunCodegen,
    [switch]$GenerateKeystore
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot

. (Join-Path $PSScriptRoot 'env.ps1')

$checks = @(
    @{ Name = 'VS2022 vcvars64.bat'; Path = $env:DESKLINK_VCVARS },
    @{ Name = 'Cargo'; Path = (Get-Command cargo.exe).Source },
    @{ Name = 'Rustc'; Path = (Get-Command rustc.exe).Source },
    @{ Name = 'cargo-ndk'; Path = (Join-Path $env:CARGO_HOME 'bin\cargo-ndk.exe') },
    @{ Name = 'LLVM libclang'; Path = (Join-Path $env:LIBCLANG_PATH 'libclang.dll') },
    @{ Name = 'Flutter 3.24.5'; Path = (Join-Path $env:DESKLINK_FLUTTER_ROOT 'bin\flutter.bat') },
    @{ Name = 'vcpkg root'; Path = $env:VCPKG_ROOT },
    @{ Name = 'JDK 17'; Path = (Join-Path $env:JAVA_HOME 'bin\java.exe') },
    @{ Name = 'Android NDK r28c'; Path = (Join-Path $env:ANDROID_NDK_HOME 'toolchains\llvm\prebuilt\windows-x86_64\sysroot\usr\lib\aarch64-linux-android\libc++_shared.so') },
    @{ Name = 'Android apksigner'; Path = (Join-Path $env:ANDROID_HOME 'build-tools\36.0.0\apksigner.bat') },
    @{ Name = 'Android aapt2'; Path = (Join-Path $env:ANDROID_HOME 'build-tools\36.0.0\aapt2.exe') },
    @{ Name = 'Android OpenSSL libcrypto.a'; Path = (Join-Path $env:AARCH64_LINUX_ANDROID_OPENSSL_DIR 'lib\libcrypto.a') },
    @{ Name = 'Android libsodium'; Path = (Join-Path $env:DESKLINK_TOOLCHAIN 'android-arm64-deps\libsodium\lib\liblibsodium.a') },
    @{ Name = 'Android host libsodium'; Path = (Join-Path $env:DESKLINK_TOOLCHAIN 'android-arm64-deps\libsodium\lib\libsodium.lib') }
)
if ($Edition -eq 'official') {
    $checks += @{ Name = 'WindowInjection.dll'; Path = $env:DESKLINK_WINDOW_INJECTION_DLL }
    if ($GenerateKeystore) { throw 'Never generate a replacement official signing key.' }
}

$missing = @()
foreach ($item in $checks) {
    $exists = Test-Path -LiteralPath $item.Path
    $status = if ($exists) { 'OK' } else { 'MISSING' }
    Write-Host ("[{0}] {1}: {2}" -f $status, $item.Name, $item.Path)
    if (-not $exists) {
        $missing += $item
    }
}

$installedTargets = (& rustup target list --installed) -split "`r?`n"
foreach ($target in @('x86_64-pc-windows-msvc', 'aarch64-linux-android')) {
    if ($installedTargets -contains $target) {
        Write-Host "[OK] Rust target: $target"
    } else {
        Write-Host "[MISSING] Rust target: $target (install via: rustup target add $target)"
        $missing += @{ Name = "Rust target $target"; Path = $target }
    }
}

$pyCheck = & python -c "import brotli; print('ok')" 2>&1
if ($LASTEXITCODE -eq 0) {
    Write-Host "[OK] Python brotli module"
} else {
    Write-Host "[MISSING] Python brotli module ($pyCheck)"
    $missing += @{ Name = 'Python brotli'; Path = 'python -m pip install brotli' }
}

if ($ApplyFlutterPatch) {
    $flutterRoot = $env:DESKLINK_FLUTTER_ROOT
    $patchFile = Join-Path $RepoRoot '.github\patches\flutter_3.24.4_dropdown_menu_enableFilter.diff'
    Push-Location $flutterRoot
    try {
        & git apply --reverse --check $patchFile *> $null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "[OK] Flutter dropdown_menu patch already applied."
        } else {
            & git apply $patchFile
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to apply Flutter patch '$patchFile'."
            }
            Write-Host "[OK] Applied Flutter dropdown_menu patch."
        }
    } finally {
        Pop-Location
    }
}

if ($RunPubGet) {
    Push-Location (Join-Path $RepoRoot 'flutter')
    try {
        & flutter pub get
        if ($LASTEXITCODE -ne 0) {
            throw "flutter pub get failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }
}

if ($RunCodegen) {
    Push-Location $RepoRoot
    try {
        & flutter_rust_bridge_codegen `
            --llvm-path (Split-Path -Parent $env:LIBCLANG_PATH) `
            --rust-input '.\src\flutter_ffi.rs' `
            --dart-output '.\flutter\lib\generated_bridge.dart' `
            --c-output '.\flutter\macos\Runner\bridge_generated.h'
        if ($LASTEXITCODE -ne 0) {
            throw "flutter_rust_bridge_codegen failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }
}

if ($GenerateKeystore) {
    & (Join-Path $PSScriptRoot 'gen-android-keystore.ps1')
    if ($LASTEXITCODE -ne 0) {
        throw "gen-android-keystore.ps1 failed with exit code $LASTEXITCODE"
    }
}

if ($missing.Count -gt 0) {
    throw "$($missing.Count) required toolchain component(s) missing. See output above."
}

Write-Host "All DeskLink pinned toolchain checks passed."
