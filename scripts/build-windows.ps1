param(
    [string]$Version = '',
    [ValidateSet('community', 'official')][string]$Edition = 'community',
    [switch]$SkipSetupExe,
    [string]$AuthBaseUrl = '',
    [switch]$AllowLocalSelfSignedTls
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot

function Remove-DeskLinkBuildDirectory([string]$Path) {
    $resolved = (Resolve-Path -LiteralPath $Path).Path
    if ($resolved -cne [IO.Path]::GetFullPath($Path) -or
        -not $resolved.StartsWith("$RepoRoot\", [StringComparison]::OrdinalIgnoreCase)) {
        throw "Unexpected build directory: $resolved"
    }
    for ($dir = Get-Item -LiteralPath $resolved; $dir.FullName -ne $RepoRoot; $dir = $dir.Parent) {
        if (-not $dir -or $dir.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Unsafe build directory: $resolved"
        }
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}

. (Join-Path $PSScriptRoot 'build-common.ps1')
$profileConfig = Get-DeskLinkBuildProfile -Edition $Edition -AuthBaseUrl $AuthBaseUrl -AllowLocalSelfSignedTls:$AllowLocalSelfSignedTls
$releaseVersion = Get-DeskLinkVersion $Version
$Version = $releaseVersion.Name
$appName = $profileConfig.appName
$revision = Get-DeskLinkSourceRevision
$previousTargetDir = $env:CARGO_TARGET_DIR
$previousEdition = $env:DESKLINK_EDITION
$previousDesklinkVersion = $env:DESKLINK_VERSION
$buildLock = Enter-DeskLinkBuild
Push-Location $RepoRoot
try {
    . (Join-Path $PSScriptRoot 'env.ps1')
    if (-not [string]::IsNullOrEmpty($env:SODIUM_LIB_DIR)) {
        throw "Win64 build requires SODIUM_LIB_DIR to be unset, got '$env:SODIUM_LIB_DIR'."
    }
    $env:CARGO_TARGET_DIR = Join-Path $RepoRoot 'target'
    $env:DESKLINK_VERSION = $Version
    $env:DESKLINK_EDITION = $profileConfig.edition

    Write-Host '[1/5] Building virtual display dylib (release)...'
    Push-Location (Join-Path $RepoRoot 'libs\virtual_display\dylib')
    try {
        & cargo build --locked --release
        if ($LASTEXITCODE -ne 0) {
            throw "virtual_display dylib build failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }

    Write-Host '[2/5] Building librustdesk.dll (release, flutter,hwcodec,vram)...'
    & cargo build --locked --features flutter,hwcodec,vram --lib --release
    if ($LASTEXITCODE -ne 0) {
        throw "cargo build --release failed with exit code $LASTEXITCODE"
    }

    Write-Host '[3/5] Building Flutter Windows x64 release runner...'
    $winBuildDir = Join-Path $RepoRoot 'flutter\build\windows\x64'
    $cmakeCache = Join-Path $winBuildDir 'CMakeCache.txt'
    if (Test-Path $cmakeCache) {
        $staleTarget = Select-String -Path $cmakeCache -Pattern 'TARGET_FILE_DIR:rustdesk' -SimpleMatch -Quiet
        if ($staleTarget) {
            Write-Host 'Cleaning stale baseline CMake cache in flutter\build\windows\x64...'
            Remove-DeskLinkBuildDirectory $winBuildDir
        }
    }
    $runnerReleaseDir = Join-Path $winBuildDir 'runner\Release'
    if (Test-Path $runnerReleaseDir) {
        Remove-DeskLinkBuildDirectory $runnerReleaseDir
    }
    $runnerIconSrc = Join-Path $RepoRoot 'flutter\windows\runner\resources\app_icon.ico'
    $dmwIconDst = Join-Path $RepoRoot 'flutter\windows\flutter\ephemeral\.plugin_symlinks\desktop_multi_window\windows\resources\app_icon.ico'
    if ((Test-Path $runnerIconSrc) -and (Test-Path (Split-Path -Parent $dmwIconDst))) {
        [System.IO.File]::WriteAllBytes($dmwIconDst, [System.IO.File]::ReadAllBytes($runnerIconSrc))
    }
    foreach ($resSearchDir in @(
        (Join-Path $winBuildDir "runner\$appName.dir"),
        (Join-Path $winBuildDir 'plugins\desktop_multi_window')
    )) {
        if (Test-Path $resSearchDir) {
            Get-ChildItem -Path $resSearchDir -Recurse -Filter '*.res' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        }
    }

    $flutterBuildArgs = @('build', 'windows', '--release', '--no-pub', "--build-name=$Version", "--build-number=$($releaseVersion.Build)")
    $flutterBuildArgs += Get-DeskLinkDartDefines $profileConfig -AllowLocalSelfSignedTls:$AllowLocalSelfSignedTls

    Push-Location (Join-Path $RepoRoot 'flutter')
    try {
        & flutter @flutterBuildArgs
        if ($LASTEXITCODE -ne 0) {
            throw "flutter build windows --release failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
    }

    Write-Host "[4/5] Staging portable bundle and verifying $appName.exe --version..."
    $portableDir = Join-Path $RepoRoot "dist\windows\$appName-$Version-windows-x64-portable"
    if (Test-Path $portableDir) {
        Remove-DeskLinkBuildDirectory $portableDir
    }
    New-Item -ItemType Directory -Force -Path $portableDir | Out-Null

    Copy-Item -Recurse -Force (Join-Path $runnerReleaseDir '*') $portableDir
    Copy-Item -Force (Join-Path $RepoRoot 'target\release\deps\dylib_virtual_display.dll') $portableDir
    if ($profileConfig.edition -eq 'official') {
        $windowInjection = $env:DESKLINK_WINDOW_INJECTION_DLL
        if (-not (Test-Path -LiteralPath $windowInjection -PathType Leaf)) {
            throw "WindowInjection.dll not found at '$windowInjection'"
        }
        Copy-Item -Force -LiteralPath $windowInjection -Destination $portableDir
    }
    Copy-Item -Force (Join-Path $RepoRoot 'LICENCE') $portableDir
    Copy-Item -Force (Join-Path $RepoRoot 'NOTICE.md') $portableDir

    $desklinkExe = Join-Path $portableDir "$appName.exe"
    foreach ($required in @($desklinkExe, (Join-Path $portableDir 'librustdesk.dll'), (Join-Path $portableDir 'flutter_windows.dll'), (Join-Path $portableDir 'data'))) {
        if (-not (Test-Path $required)) {
            throw "Expected staged output missing: '$required'"
        }
    }

    $versionInfo = (Get-Item -LiteralPath $desklinkExe).VersionInfo
    $nativeHash = (Get-FileHash -LiteralPath (Join-Path $RepoRoot 'target\release\librustdesk.dll') -Algorithm SHA256).Hash
    if ((Get-FileHash -LiteralPath (Join-Path $portableDir 'librustdesk.dll') -Algorithm SHA256).Hash -cne $nativeHash) {
        throw 'Packaged Rust library differs from this Windows build.'
    }
    if ($versionInfo.OriginalFilename -cne "$appName.exe" -or $versionInfo.ProductVersion -cne "$Version+$($releaseVersion.Build)") {
        throw "Unexpected Windows executable identity or build number: $appName"
    }
    $reportedVersion = (& $desklinkExe --version | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $reportedVersion -ne $Version) {
        throw "$appName.exe --version check failed: output='$reportedVersion' exit=$LASTEXITCODE (expected '$Version')"
    }
    Write-Host "Verified $appName.exe --version => $reportedVersion"

    $portableZip = "$portableDir.zip"
    Compress-Archive -Path (Join-Path $portableDir '*') -DestinationPath $portableZip -Force
    Write-Host "Staged portable archive: $portableZip"

    $artifacts = @($portableZip)
    if (-not $SkipSetupExe) {
        Write-Host '[5/5] Packing self-extracting Windows setup executable...'
        $portableCrateDir = Join-Path $RepoRoot 'libs\portable'
        Push-Location $portableCrateDir
        try {
            & python '.\generate.py' `
                -f "..\..\dist\windows\$appName-$Version-windows-x64-portable" `
                -o '.' `
                -e "..\..\dist\windows\$appName-$Version-windows-x64-portable\$appName.exe"
            if ($LASTEXITCODE -ne 0) {
                throw "generate.py failed with exit code $LASTEXITCODE"
            }
        } finally {
            Pop-Location
        }

        $packerExe = Join-Path $RepoRoot 'target\release\rustdesk-portable-packer.exe'
        if (-not (Test-Path $packerExe)) {
            throw "Expected packer binary missing: '$packerExe'"
        }
        $setupInfo = (Get-Item -LiteralPath $packerExe).VersionInfo
        if ($setupInfo.OriginalFilename -cne "$appName.exe" -or $setupInfo.ProductVersion -cne $Version) {
            throw "Unexpected Windows installer identity or version: $appName"
        }
        $setupExe = Join-Path $RepoRoot "dist\windows\$appName-$Version-windows-x64-setup.exe"
        Copy-Item -Force $packerExe $setupExe

        Remove-Item -Force `
            (Join-Path $portableCrateDir 'app_metadata.toml'), `
            (Join-Path $portableCrateDir 'data.bin') `
            -ErrorAction SilentlyContinue

        $artifacts += $setupExe
        Write-Host "Staged setup executable: $setupExe"
    }
    $manifest = Join-Path $RepoRoot "dist\windows\$appName-$Version-windows-x64.json"
    Write-DeskLinkBuildManifest $profileConfig $Version $releaseVersion.Build $revision $artifacts $manifest
    Write-Host "Windows x64 build complete under '$RepoRoot\dist\windows'."
} finally {
    $buildLock.Dispose()
    $env:CARGO_TARGET_DIR = $previousTargetDir
    $env:DESKLINK_EDITION = $previousEdition
    $env:DESKLINK_VERSION = $previousDesklinkVersion
    Pop-Location
}
