param(
    [switch]$Android
)

& {
    param([bool]$EnableAndroid)
    $ErrorActionPreference = 'Stop'

    $requestedVcpkgRoot = $env:VCPKG_ROOT
    # Import VS2022 BuildTools x64 environment once per session before prepending pinned toolchain paths.
    if ($env:DESKLINK_VCVARS_LOADED -ne '1' -or [string]::IsNullOrEmpty($env:VCINSTALLDIR) -or [string]::IsNullOrEmpty($env:INCLUDE)) {
        $vcvars = $env:DESKLINK_VCVARS
        if (-not $vcvars) {
            $finder = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
            if (Test-Path -LiteralPath $finder) {
                $vs = & $finder -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
                if ($vs) { $vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat' }
            }
        }
        if (-not $vcvars) { throw 'Install Visual Studio 2022 C++ tools or set DESKLINK_VCVARS.' }
        $env:DESKLINK_VCVARS = $vcvars
        if (-not (Test-Path -LiteralPath $vcvars)) {
            throw "vcvars64.bat not found at '$vcvars'"
        }

        $vsEnvLines = & cmd.exe /d /c "`"$vcvars`" >nul 2>&1 && set"
        if ($LASTEXITCODE -ne 0) {
            throw "vcvars64.bat failed with exit code $LASTEXITCODE"
        }

        foreach ($line in $vsEnvLines) {
            if ($line -match '^([^=]+)=(.*)$') {
                $varName = $matches[1]
                $varValue = $matches[2]
                # Windows PowerShell 5.1 deletes empty environment values when reassigning them.
                if ($varName -ieq 'PROMPT' -or [string]::IsNullOrEmpty($varValue)) {
                    continue
                }
                [System.Environment]::SetEnvironmentVariable($varName, $varValue, 'Process')
            }
        }

        $env:DESKLINK_VCVARS_LOADED = '1'
    }

    if (-not $env:DESKLINK_TOOLCHAIN) { $env:DESKLINK_TOOLCHAIN = Join-Path $env:USERPROFILE '.desklink-toolchain' }
    if ($requestedVcpkgRoot) {
        $env:VCPKG_ROOT = $requestedVcpkgRoot
    } elseif (Test-Path -LiteralPath (Join-Path $env:USERPROFILE 'dlvcpkg')) {
        $env:VCPKG_ROOT = Join-Path $env:USERPROFILE 'dlvcpkg'
    }
    if (-not $env:LIBCLANG_PATH) { $env:LIBCLANG_PATH = Join-Path $env:DESKLINK_TOOLCHAIN 'llvm-15.0.6\bin' }
    if (-not $env:JAVA_HOME) { $env:JAVA_HOME = Join-Path $env:USERPROFILE 'jdk17' }
    if (-not $env:ANDROID_HOME) {
        $env:ANDROID_HOME = if ($env:ANDROID_SDK_ROOT) { $env:ANDROID_SDK_ROOT } else { Join-Path $env:USERPROFILE 'android-sdk' }
    }
    $env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
    $defaultNdk = Join-Path $env:ANDROID_HOME 'ndk\28.2.13676358'
    if ([string]::IsNullOrWhiteSpace($env:ANDROID_NDK_HOME)) {
        $env:ANDROID_NDK_HOME = if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_NDK_ROOT)) { $env:ANDROID_NDK_ROOT } else { $defaultNdk }
    }
    if ([string]::IsNullOrWhiteSpace($env:ANDROID_NDK_ROOT)) {
        $env:ANDROID_NDK_ROOT = $env:ANDROID_NDK_HOME
    }
    if (-not $env:CARGO_HOME) { $env:CARGO_HOME = Join-Path $env:USERPROFILE '.cargo' }
    if (-not $env:RUSTUP_HOME) { $env:RUSTUP_HOME = Join-Path $env:USERPROFILE '.rustup' }

    # Target-prefixed Android OpenSSL / cc-rs / bindgen vars do not affect Windows x64 builds.
    if (-not $env:DESKLINK_WINDOW_INJECTION_DLL) {
        $env:DESKLINK_WINDOW_INJECTION_DLL = Join-Path $env:DESKLINK_TOOLCHAIN 'RustDeskTempTopMostWindow\WindowInjection\x64\Release\WindowInjection.dll'
    }
    $androidOpenSslDir = Join-Path $env:DESKLINK_TOOLCHAIN 'android-arm64-deps\openssl'
    $env:AARCH64_LINUX_ANDROID_OPENSSL_NO_VENDOR = '1'
    $env:AARCH64_LINUX_ANDROID_OPENSSL_DIR = $androidOpenSslDir
    $env:AARCH64_LINUX_ANDROID_OPENSSL_STATIC = '1'
    $env:CFLAGS_aarch64_linux_android = '-D__ANDROID_API__=21 -D__ANDROID_MIN_SDK_VERSION__=21'
    $env:CXXFLAGS_aarch64_linux_android = '-D__ANDROID_API__=21 -D__ANDROID_MIN_SDK_VERSION__=21'
    $androidSysroot = ($env:ANDROID_NDK_HOME.TrimEnd('\', '/') -replace '\\', '/') + '/toolchains/llvm/prebuilt/windows-x86_64/sysroot'
    $env:BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android = "--sysroot=$androidSysroot -I$androidSysroot/usr/include/aarch64-linux-android"

    # SODIUM_LIB_DIR is NOT target-prefixed in libsodium-sys 0.2.7; keep it scoped to -Android builds
    # so Win64 builds continue using libsodium-sys's bundled msvc/x64/Release/v142 library.
    $androidSodiumLibDir = Join-Path $env:DESKLINK_TOOLCHAIN 'android-arm64-deps\libsodium\lib'
    if ($EnableAndroid) {
        $env:SODIUM_LIB_DIR = $androidSodiumLibDir
    } elseif ($env:SODIUM_LIB_DIR -eq $androidSodiumLibDir) {
        Remove-Item Env:SODIUM_LIB_DIR -ErrorAction SilentlyContinue
    }

    $cargoShim = Join-Path $env:CARGO_HOME 'bin\cargo.exe'
    $rustupToolchainBin = Join-Path $env:RUSTUP_HOME 'toolchains\1.75.0-x86_64-pc-windows-msvc\bin'
    $toolchainCargo = Join-Path $rustupToolchainBin 'cargo.exe'
    $toolchainRustc = Join-Path $rustupToolchainBin 'rustc.exe'
    $useToolchainFallback = (Test-Path -LiteralPath $cargoShim) -and ((Get-Item -LiteralPath $cargoShim).Length -eq 0) -and (Test-Path -LiteralPath $toolchainCargo)
    if ($useToolchainFallback) {
        $env:CARGO = $toolchainCargo
        if (Test-Path -LiteralPath $toolchainRustc) {
            $env:RUSTC = $toolchainRustc
        }
    }

    $prependPaths = @()
    if ($useToolchainFallback) {
        $prependPaths += $rustupToolchainBin
    }
    if (-not $env:DESKLINK_FLUTTER_ROOT) {
        $env:DESKLINK_FLUTTER_ROOT = Join-Path $env:DESKLINK_TOOLCHAIN 'flutter-3.24.5\flutter'
    }
    $prependPaths += @(
        (Join-Path $env:CARGO_HOME 'bin'),
        (Join-Path $env:DESKLINK_FLUTTER_ROOT 'bin'),
        $env:LIBCLANG_PATH,
        (Join-Path $env:DESKLINK_TOOLCHAIN 'bin'),
        (Join-Path $env:JAVA_HOME 'bin'),
        (Join-Path $env:ANDROID_HOME 'platform-tools'),
        (Join-Path $env:ANDROID_HOME 'build-tools\36.0.0'),
        $env:VCPKG_ROOT
    )

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $merged = New-Object 'System.Collections.Generic.List[string]'

    foreach ($entry in ($prependPaths + ($env:PATH -split ';'))) {
        if ([string]::IsNullOrWhiteSpace($entry)) {
            continue
        }
        $norm = $entry.Trim()
        if ($norm.Length -gt 3) {
            $norm = $norm.TrimEnd('\')
        }
        if ($seen.Add($norm)) {
            $merged.Add($entry.Trim())
        }
    }

    $env:PATH = $merged -join ';'
} ([bool]$Android)
