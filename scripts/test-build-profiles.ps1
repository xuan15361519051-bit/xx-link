$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $temp ('xxlink-profile-' + [Guid]::NewGuid().ToString('N'))

function Assert-DeskLinkRejected([scriptblock]$Action) {
    try { & $Action | Out-Null } catch { return }
    throw "Expected rejection of: $Action"
}

try {
    foreach ($dir in @('scripts', 'config', 'libs\portable', 'flutter')) {
        [void][IO.Directory]::CreateDirectory((Join-Path $work $dir))
    }
    foreach ($path in @('scripts\build-common.ps1', 'config\community.json', 'Cargo.toml', 'libs\portable\Cargo.toml', 'flutter\pubspec.yaml')) {
        Copy-Item -LiteralPath (Join-Path $root $path) -Destination (Join-Path $work $path)
    }
    . (Join-Path $work 'scripts\build-common.ps1')
    $community = Get-DeskLinkBuildProfile
    if ($community.appName -cne 'XXLinkCommunity' -or $community.authBaseUrl -or
        $community.updateBaseUrl -cne 'https://github.com/xuan15361519051-bit/xx-link' -or
        $community.sourceUrl -cne $community.updateBaseUrl -or
        -not $community.autoUpdate -or $community.updateChannel -cne 'community-stable') {
        throw 'Invalid default Community profile'
    }
    Assert-DeskLinkRejected { Get-DeskLinkBuildProfile -Edition official }
    Copy-Item -LiteralPath (Join-Path $root 'config\official.example.json') -Destination (Join-Path $work 'config\official.local.json')
    Assert-DeskLinkRejected { Get-DeskLinkBuildProfile -Edition official }
    Assert-DeskLinkRejected { Get-DeskLinkBuildProfile -AuthBaseUrl 'http://untrusted.example.org' }
    $localUrl = 'http://127.0.0.1:18443'
    if ((Get-DeskLinkBuildProfile -AuthBaseUrl $localUrl).authBaseUrl -cne $localUrl) { throw 'Loopback development failed' }
    $community.updateChannel = 'stable'
    $community | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $work 'config\community.local.json') -Encoding UTF8
    Assert-DeskLinkRejected { Get-DeskLinkBuildProfile }
    $version = Get-DeskLinkVersion
    if ((Get-DeskLinkDartDefines $community) -cnotcontains "--dart-define=DESKLINK_BUILD_VERSION=$($version.Name)") {
        throw 'Missing Community version fallback'
    }
    Assert-DeskLinkRejected { Get-DeskLinkVersion '9.99.999' }
    $lock = Enter-DeskLinkBuild
    try { Assert-DeskLinkRejected { Enter-DeskLinkBuild } } finally { $lock.Dispose() }
    (Enter-DeskLinkBuild).Dispose()
    $local = Join-Path $root 'config\official.local.json'
    if (Test-Path -LiteralPath $local -PathType Leaf) {
        . (Join-Path $root 'scripts\build-common.ps1')
        $official = Get-DeskLinkBuildProfile -Edition official
        if ($official.appName -cne 'DeskLink' -or $official.updateChannel -cne 'stable' -or !$official.autoUpdate) {
            throw 'Invalid official profile'
        }
        Assert-DeskLinkRejected { Get-DeskLinkBuildProfile -Edition official -AllowLocalSelfSignedTls }
        Assert-DeskLinkRejected { Get-DeskLinkBuildProfile -Edition official -AuthBaseUrl $localUrl }
        Assert-DeskLinkRejected { Get-DeskLinkBuildProfile -Edition community -AuthBaseUrl $official.authBaseUrl }
        Write-Host 'Private official identity and endpoint separation passed.'
    }
    Write-Host "Build profile, version and lock checks passed ($($version.Name)+$($version.Build))."
} finally {
    if (Test-Path -LiteralPath $work) {
        $resolved = (Resolve-Path -LiteralPath $work).Path
        if ($resolved -cne $work -or [IO.Path]::GetDirectoryName($resolved) -ne $temp.TrimEnd('\') -or
            [IO.Path]::GetFileName($resolved) -notmatch '^xxlink-profile-[a-f0-9]{32}$') { throw "Unsafe temporary path: $resolved" }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
