param(
    [string]$Version = '',
    [ValidateSet('community', 'official')][string]$Edition = 'community',
    [string]$BuildNumber = '',
    [switch]$DebugOnly,
    [switch]$ReleaseOnly,
    [switch]$SkipVerify,
    [string]$AuthBaseUrl = '',
    [switch]$AllowLocalSelfSignedTls
)

$ErrorActionPreference = 'Stop'
if ($DebugOnly -and $ReleaseOnly) {
    throw 'Specify at most one of -DebugOnly or -ReleaseOnly.'
}

$RepoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'build-common.ps1')
$profileConfig = Get-DeskLinkBuildProfile -Edition $Edition -AuthBaseUrl $AuthBaseUrl -AllowLocalSelfSignedTls:$AllowLocalSelfSignedTls
$official = $profileConfig.edition -eq 'official'
if ($SkipVerify -and ($official -or -not $DebugOnly)) { throw 'Only Community debug builds may skip verification.' }
$releaseVersion = Get-DeskLinkVersion $Version
$Version = $releaseVersion.Name
if (-not $BuildNumber) { $BuildNumber = [string]$releaseVersion.Build }
if ($BuildNumber -notmatch '^[1-9]\d{0,2}$' -or ($official -and [int]$BuildNumber -ne $releaseVersion.Build)) {
    throw 'Expected a build number from 1 to 999. Official must match flutter/pubspec.yaml.'
}
$appName = $profileConfig.appName
$appId = if ($official) { 'com.desklink.app' } else { 'com.desklink.app.community' }
$keyProperties = if ($official) { 'key.properties' } else { 'community-key.properties' }
$revision = Get-DeskLinkSourceRevision
$BuildDebugLiteral = if ($ReleaseOnly) { '$false' } else { '$true' }
$BuildReleaseLiteral = if ($DebugOnly) { '$false' } else { '$true' }
$dartDefines = Get-DeskLinkDartDefines $profileConfig -AllowLocalSelfSignedTls:$AllowLocalSelfSignedTls
$DartDefineArrayLiteral = '@(' + (($dartDefines | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ', ') + ')'

$childScript = @"
`$ErrorActionPreference = 'Stop'
Set-Location '$($RepoRoot.Replace("'", "''"))'
. '.\scripts\env.ps1' -Android
`$env:CARGO_TARGET_DIR = Join-Path (Get-Location).Path 'target'
`$env:DESKLINK_EDITION = '$($profileConfig.edition)'
`$env:DESKLINK_VERSION = '$Version'
Write-Host "Android build env: SODIUM_LIB_DIR=`$env:SODIUM_LIB_DIR"

if ($BuildReleaseLiteral) {
    `$keyPropsPath = '.\flutter\android\$keyProperties'
    if (-not (Test-Path -LiteralPath `$keyPropsPath)) {
        throw 'Missing Android release signing file (flutter\android\$keyProperties). Restore the matching key for this edition. Never generate a replacement official key.'
    }
    `$storeFile = `$null
    foreach (`$line in (Get-Content -LiteralPath `$keyPropsPath)) {
        `$trimmed = `$line.Trim()
        if ([string]::IsNullOrEmpty(`$trimmed) -or `$trimmed.StartsWith('#') -or `$trimmed.StartsWith('!')) {
            continue
        }
        if (`$trimmed -match '^storeFile\s*=\s*(.+)$') {
            `$storeFile = `$matches[1].Trim().Replace('\\', '\')
            break
        }
    }
    `$storeExists = `$false
    if (-not [string]::IsNullOrWhiteSpace(`$storeFile)) {
        if ([System.IO.Path]::IsPathRooted(`$storeFile)) {
            `$storeExists = Test-Path -LiteralPath `$storeFile
        } else {
            `$storeExists = (Test-Path -LiteralPath (Join-Path '.\flutter\android' `$storeFile)) -or (Test-Path -LiteralPath (Join-Path '.\flutter\android\app' `$storeFile))
        }
    }
    if (-not `$storeExists) {
        throw "Missing Android release keystore referenced by storeFile='`$storeFile' in flutter\android\$keyProperties. Restore the matching key for this edition. Never generate a replacement official key."
    }
}

Write-Host '[1/4] Building aarch64-linux-android librustdesk.so via cargo-ndk...'
& cargo ndk --platform 21 --target aarch64-linux-android build --locked --release --features flutter,hwcodec
if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }

Write-Host '[2/4] Staging arm64-v8a jniLibs...'
`$jniDir = '.\flutter\android\app\src\main\jniLibs\arm64-v8a'
New-Item -ItemType Directory -Force -Path `$jniDir | Out-Null
Copy-Item -Force '.\target\aarch64-linux-android\release\liblibrustdesk.so' (Join-Path `$jniDir 'librustdesk.so')
`$ndkHome = `$env:ANDROID_NDK_HOME
`$ndkCpp = Join-Path `$ndkHome 'toolchains\llvm\prebuilt\windows-x86_64\sysroot\usr\lib\aarch64-linux-android\libc++_shared.so'
if (-not (Test-Path `$ndkCpp)) {
    throw "libc++_shared.so not found at '`$ndkCpp'"
}
Copy-Item -Force `$ndkCpp (Join-Path `$jniDir 'libc++_shared.so')

`$dartDefineArgs = $DartDefineArrayLiteral
`$flutterVersionArgs = @('--no-pub', '--build-name=$Version', '--build-number=$BuildNumber')
New-Item -ItemType Directory -Force -Path '.\dist\android' | Out-Null
Push-Location '.\flutter'
try {
    if ($BuildDebugLiteral) {
        Write-Host '[3/4] Building Android arm64-v8a Debug APK...'
        `$debugBuildArgs = @('build', 'apk', '--debug', '--target-platform', 'android-arm64', '--split-per-abi') + `$flutterVersionArgs + `$dartDefineArgs
        & flutter @debugBuildArgs
        if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }
        Copy-Item -Force '.\build\app\outputs\flutter-apk\app-arm64-v8a-debug.apk' '..\dist\android\$appName-$Version-arm64-v8a-debug.apk'
    }
    if ($BuildReleaseLiteral) {
        Write-Host '[3/4] Building Android arm64-v8a Release Signed APK...'
        `$releaseBuildArgs = @('build', 'apk', '--release', '--target-platform', 'android-arm64', '--split-per-abi') + `$flutterVersionArgs + `$dartDefineArgs
        & flutter @releaseBuildArgs
        if (`$LASTEXITCODE -ne 0) { exit `$LASTEXITCODE }
        Copy-Item -Force '.\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk' '..\dist\android\$appName-$Version-arm64-v8a-release.apk'
    }
} finally {
    Pop-Location
}
"@

$bytes = [System.Text.Encoding]::Unicode.GetBytes($childScript)
$encoded = [Convert]::ToBase64String($bytes)

# With -EncodedCommand, redirected cargo stderr is parsed as CLIXML by PowerShell 7.
$buildLock = Enter-DeskLinkBuild
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -OutputFormat Text -Command `
        "& ([ScriptBlock]::Create([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('$encoded'))))"
    if ($LASTEXITCODE -ne 0) {
        throw "Android child build failed with exit code $LASTEXITCODE"
    }

    if (-not $SkipVerify) {
        Write-Host '[4/4] Verifying staged APKs with apksigner and aapt2...'
        $sdkHome = if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_HOME)) { $env:ANDROID_HOME } elseif (-not [string]::IsNullOrWhiteSpace($env:ANDROID_SDK_ROOT)) { $env:ANDROID_SDK_ROOT } else { Join-Path $env:USERPROFILE 'android-sdk' }
        $buildToolsRoot = Join-Path $sdkHome 'build-tools'
        $buildToolsDir = Join-Path $buildToolsRoot '36.0.0'
        if (-not (Test-Path $buildToolsDir) -and (Test-Path $buildToolsRoot)) {
            $buildToolsDir = Get-ChildItem -Path $buildToolsRoot -Directory | Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
        }
        $apksigner = if ($buildToolsDir) { Join-Path $buildToolsDir 'apksigner.bat' } else { '' }
        $aapt2 = if ($buildToolsDir) { Join-Path $buildToolsDir 'aapt2.exe' } else { '' }
        if ([string]::IsNullOrWhiteSpace($apksigner) -or -not (Test-Path $apksigner)) {
            $apksignerCmd = Get-Command apksigner -ErrorAction SilentlyContinue
            if ($apksignerCmd) { $apksigner = $apksignerCmd.Source }
        }
        if ([string]::IsNullOrWhiteSpace($aapt2) -or -not (Test-Path $aapt2)) {
            $aapt2Cmd = Get-Command aapt2 -ErrorAction SilentlyContinue
            if ($aapt2Cmd) { $aapt2 = $aapt2Cmd.Source }
        }
        if ([string]::IsNullOrWhiteSpace($apksigner) -or -not (Test-Path $apksigner)) { throw "apksigner not found under '$buildToolsRoot' or PATH" }
        if ([string]::IsNullOrWhiteSpace($aapt2) -or -not (Test-Path $aapt2)) { throw "aapt2 not found under '$buildToolsRoot' or PATH" }
        $targets = @()
        if (-not $ReleaseOnly) {
            $targets += @{ Path = (Join-Path $RepoRoot "dist\android\$appName-$Version-arm64-v8a-debug.apk"); Pkg = "$appId.debug" }
        }
        if (-not $DebugOnly) {
            $targets += @{ Path = (Join-Path $RepoRoot "dist\android\$appName-$Version-arm64-v8a-release.apk"); Pkg = $appId }
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $nativeHash = (Get-FileHash -LiteralPath (Join-Path $RepoRoot 'target\aarch64-linux-android\release\liblibrustdesk.so') -Algorithm SHA256).Hash
        foreach ($t in $targets) {
            if (-not (Test-Path $t.Path)) {
                throw "Expected APK missing: '$($t.Path)'"
            }
            $certOut = & $apksigner verify --print-certs $t.Path
            if ($LASTEXITCODE -ne 0) {
                throw "apksigner verify failed for '$($t.Path)'"
            }
            $certOut | ForEach-Object { Write-Host $_ }
            if ($t.Pkg -eq $appId) {
                $expectedSha256 = '8890f79bc3e1b3695fe53973c0ab4a3694b490c144668485d42929fc784d62e6'
                $certText = $certOut -join "`n"
                $signers = [regex]::Matches($certText, '(?m)^Signer #[0-9]+ certificate SHA-256 digest:\s*([0-9a-fA-F:]+)\s*$')
                if ($signers.Count -ne 1) {
                    throw "Expected exactly one signing certificate for '$($t.Path)'"
                }
                $actualSha256 = $signers[0].Groups[1].Value.Replace(':', '').ToLowerInvariant()
                if (-not $official -and $actualSha256 -eq $expectedSha256) {
                    throw 'Community APK was signed with the official certificate.'
                }
                if ($official -and $actualSha256 -ne $expectedSha256) {
                    throw "Release APK signing certificate SHA-256 mismatch for '$($t.Path)': got '$actualSha256', expected '$expectedSha256'"
                }
            }
            $badging = & $aapt2 dump badging $t.Path
            if ($LASTEXITCODE -ne 0) {
                throw "aapt2 dump badging failed for '$($t.Path)'"
            }
            $badgingText = $badging -join "`n"
            if ($badgingText -notmatch "package: name='$([regex]::Escape($t.Pkg))'") {
                throw "Unexpected package id in '$($t.Path)' (expected $($t.Pkg))"
            }
            if ($badgingText -notmatch "versionCode='([0-9]+)'" -or [int]$matches[1] -ne (2000 + [int]$BuildNumber)) {
                throw "Unexpected arm64 versionCode in '$($t.Path)'"
            }
            if ($badgingText -notmatch "versionName='$([regex]::Escape($Version.Trim()))'") {
                throw "Unexpected versionName in '$($t.Path)' (expected $($Version.Trim()))"
            }
            if ($badgingText -notmatch "native-code: 'arm64-v8a'") {
                throw "Missing arm64-v8a ABI in '$($t.Path)'"
            }
            $zip = [System.IO.Compression.ZipFile]::OpenRead($t.Path)
            try {
                $entries = $zip.Entries | ForEach-Object { $_.FullName }
                foreach ($so in @('lib/arm64-v8a/librustdesk.so', 'lib/arm64-v8a/libc++_shared.so')) {
                    if ($entries -notcontains $so) {
                        throw "Missing '$so' inside '$($t.Path)'"
                    }
                }
                $stream = $zip.GetEntry('lib/arm64-v8a/librustdesk.so').Open()
                try {
                    if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -cne $nativeHash) {
                        throw "Packaged Rust library differs from this build: $($t.Path)"
                    }
                } finally {
                    $stream.Dispose()
                }
            } finally {
                $zip.Dispose()
            }
            Write-Host "[OK] Verified $($t.Path) ($($t.Pkg))"
        }
    }

    if (-not $DebugOnly -and -not $SkipVerify) {
        $apk = Join-Path $RepoRoot "dist\android\$appName-$Version-arm64-v8a-release.apk"
        $manifest = Join-Path $RepoRoot "dist\android\$appName-$Version-arm64-v8a.json"
        Write-DeskLinkBuildManifest $profileConfig $Version (2000 + [int]$BuildNumber) $revision @($apk) $manifest
    }
    Write-Host "Android arm64-v8a build complete under '$RepoRoot\dist\android'."
} finally {
    $buildLock.Dispose()
}
