function Get-DeskLinkBuildProfile {
    param(
        [ValidateSet('community', 'official')][string]$Edition = 'community',
        [string]$AuthBaseUrl = '',
        [switch]$AllowLocalSelfSignedTls
    )
    $edition = $Edition.ToLowerInvariant()
    $official = $edition -eq 'official'
    $configDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'config'
    $path = Join-Path $configDir "$edition.local.json"
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        if ($official) { throw 'Missing config/official.local.json. No fallback to Community is permitted.' }
        $path = Join-Path $configDir 'community.json'
    }
    $profile = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $name = if ($official) { 'DeskLink' } else { 'XXLinkCommunity' }
    if ($profile.edition -cne $edition -or $profile.appName -cne $name -or
        $profile.autoUpdate -isnot [bool] -or $profile.updateChannel -cnotmatch '^[A-Za-z0-9-]{1,64}$') {
        throw "Invalid edition identity or update policy in $path"
    }
    if ($official) {
        if ($AuthBaseUrl -or $AllowLocalSelfSignedTls -or -not $profile.authBaseUrl -or
            -not $profile.updateBaseUrl -or $profile.updateChannel -cne 'stable' -or -not $profile.autoUpdate) {
            throw 'Official requires the private HTTPS endpoints, stable updates and normal TLS. No command-line overrides.'
        }
    } else {
        if ($AuthBaseUrl) { $profile.authBaseUrl = $AuthBaseUrl.Trim() }
        if ($profile.updateChannel -eq 'stable' -or ($profile.autoUpdate -and -not $profile.updateBaseUrl)) {
            throw 'Community requires its own channel and an explicit endpoint for automatic updates.'
        }
    }
    foreach ($key in @('authBaseUrl', 'updateBaseUrl', 'sourceUrl')) {
        $value = $profile.$key
        if ($value -isnot [string]) { throw "Missing string $key in $path" }
        if (-not $value) { continue }
        $uri = $null
        if ($value -match '[\s\\?#"''<>]' -or -not [Uri]::TryCreate($value, [UriKind]::Absolute, [ref]$uri) -or
            -not $uri.Host -or $uri.UserInfo -or
            ($uri.Scheme -ne 'https' -and ($official -or $key -eq 'sourceUrl' -or $uri.Scheme -ne 'http' -or
              $uri.Host -notin @('localhost','127.0.0.1','[::1]'))) -or
            ($official -and ($uri.IsLoopback -or $uri.Host -match '(^|\.)((invalid|test|example)|example\.(com|net|org))\.?$'))) {
            throw "Invalid $key in $path"
        }
        if ($key -ne 'sourceUrl') {
            # Do not let a profile typo switch existing users to another account service.
            if ($official -and $value.TrimEnd('/') -cne $uri.AbsoluteUri.TrimEnd('/')) {
                throw "Use the canonical official $key as recorded in the release profile."
            }
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $bytes = [Text.Encoding]::UTF8.GetBytes($uri.AbsoluteUri.TrimEnd('/'))
                $fingerprint = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
            } finally {
                $sha.Dispose()
            }
            $officialEndpoint = $fingerprint -ceq 'db8501a8e01f0c68e8b22a79da5b597c18beaa6e4e3351044572e3b84d24c499'
            if ($official -ne $officialEndpoint) { throw "$key does not match the selected edition." }
        }
    }
    $profile
}

function Get-DeskLinkDartDefines {
    param($Profile, [switch]$AllowLocalSelfSignedTls)
    "--dart-define=DESKLINK_EDITION=$($Profile.edition)"
    "--dart-define=DESKLINK_AUTH_BASE_URL=$($Profile.authBaseUrl)"
    "--dart-define=DESKLINK_UPDATE_BASE_URL=$($Profile.updateBaseUrl)"
    "--dart-define=DESKLINK_UPDATE_CHANNEL=$($Profile.updateChannel)"
    "--dart-define=DESKLINK_AUTO_UPDATE=$($Profile.autoUpdate.ToString().ToLowerInvariant())"
    "--dart-define=DESKLINK_SOURCE_URL=$($Profile.sourceUrl)"
    if ($Profile.edition -ceq 'community') {
        "--dart-define=DESKLINK_BUILD_VERSION=$((Get-DeskLinkVersion).Name)"
    }
    if ($AllowLocalSelfSignedTls) { '--dart-define=DESKLINK_ALLOW_LOCAL_SELF_SIGNED_TLS=true' }
}

function Get-DeskLinkVersion {
    param([string]$Version)
    $root = Split-Path -Parent $PSScriptRoot
    $row = Select-String -LiteralPath (Join-Path $root 'flutter\pubspec.yaml') -Pattern '^version:\s*(\d+\.\d+\.\d+)\+([1-9]\d*)\s*$'
    if (-not $row -or ($Version -and $Version -cne $row.Matches[0].Groups[1].Value)) {
        throw 'Version must match the numeric version in flutter/pubspec.yaml.'
    }
    $name = $row.Matches[0].Groups[1].Value
    foreach ($file in @('Cargo.toml', 'libs\portable\Cargo.toml')) {
        $pkg = Select-String -LiteralPath (Join-Path $root $file) -Pattern '^version\s*=\s*"(\d+\.\d+\.\d+)"' | Select-Object -First 1
        if (-not $pkg -or $pkg.Matches[0].Groups[1].Value -cne $name) { throw "Version in $file must match flutter/pubspec.yaml." }
    }
    [pscustomobject]@{ Name = $name; Build = [int]$row.Matches[0].Groups[2].Value }
}

function Enter-DeskLinkBuild {
    # Cargo, Flutter and the Android JNI staging directory are shared in one checkout.
    $dist = Join-Path (Split-Path -Parent $PSScriptRoot) 'dist'
    [void][IO.Directory]::CreateDirectory($dist)
    $path = Join-Path $dist '.build.lock'
    try {
        [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] {
        throw "Cannot lock $path. Build serially or use a separate checkout. $($_.Exception.Message)"
    }
}

function Get-DeskLinkSourceRevision {
    $root = Split-Path -Parent $PSScriptRoot
    if (-not (Test-Path -LiteralPath (Join-Path $root '.git'))) { return 'local-unversioned' }
    $rev = & git -C $root rev-parse HEAD
    if ($LASTEXITCODE -ne 0) { throw 'Cannot determine source revision.' }
    $changes = & git -C $root status --porcelain --untracked-files=normal
    if ($LASTEXITCODE -ne 0) { throw 'Cannot verify source tree.' }
    if ($changes) { return "$rev-dirty" }
    $rev
}

function Write-DeskLinkBuildManifest {
    param($Profile, [string]$Version, [int]$Build, [string]$Revision, [string[]]$Files, [string]$Path)
    $hashes = [ordered]@{}
    foreach ($file in $Files) {
        $hashes[(Split-Path -Leaf $file)] = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    if ($Revision -cne (Get-DeskLinkSourceRevision)) { throw 'Source changed during the build.' }
    $data = [ordered]@{
        edition = $Profile.edition; version = $Version; buildNumber = $Build
        appName = $Profile.appName; authBaseUrl = $Profile.authBaseUrl
        updateBaseUrl = $Profile.updateBaseUrl; updateChannel = $Profile.updateChannel
        autoUpdate = $Profile.autoUpdate; sourceUrl = $Profile.sourceUrl
        artifacts = $hashes; sourceRevision = $Revision
    }
    [IO.File]::WriteAllText($Path, ($data | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
}
