param(
    [string]$Version = '',
    [Nullable[int]]$BuildNumber = $null,
    [Nullable[int]]$AndroidBuildNumber = $null,
    [string]$Notes = '',
    [string]$NotesFile = '',
    [ValidateSet('windows', 'android', 'all')][string]$Platform = 'all',
    [switch]$Mandatory,
    [string]$Channel = 'stable',
    [string]$ServerHost = $env:XX_RELEASE_SSH_HOST,
    [string]$SshUser = $env:XX_RELEASE_SSH_USER,
    [string]$BaseUrl = '',
    [string]$RemoteReleasesDir = $env:XX_RELEASE_DIR,
    [string]$RemoteDbPath = $env:XX_RELEASE_DB,
    [switch]$DryRun,
    [switch]$SkipUpload
)

$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' -or $Channel -cne 'stable') {
    throw 'Specify a numeric three-part version and the official stable channel.'
}
if ($Notes -and $NotesFile) { throw 'Specify at most one of -Notes or -NotesFile.' }

# Reuse the same local identity checks, immutable upload and transactional registration as CDN releases.
$publishArgs = @('-B', (Join-Path $PSScriptRoot 'register-cdn.py'), $Version, '--direct', '--platform', $Platform.ToLowerInvariant())
if ($DryRun) { $publishArgs += '--dry-run' } else { $publishArgs += '--publish' }
if ($Mandatory) { $publishArgs += '--mandatory' }
if ($SkipUpload) { $publishArgs += '--skip-upload' }
if ($BaseUrl) { $publishArgs += "--base-url=$BaseUrl" }
if ($null -ne $BuildNumber) { $publishArgs += "--windows-build=$BuildNumber" }
if ($null -ne $AndroidBuildNumber) { $publishArgs += "--android-build=$AndroidBuildNumber" }
if ($NotesFile) { $publishArgs += "--notes-file=$NotesFile" }
if ($Notes) { $publishArgs += "--notes=$Notes" }

$previous = @($env:XX_RELEASE_SSH_HOST, $env:XX_RELEASE_SSH_USER, $env:XX_RELEASE_DIR, $env:XX_RELEASE_DB)
try {
    $env:XX_RELEASE_SSH_HOST = $ServerHost
    $env:XX_RELEASE_SSH_USER = $SshUser
    $env:XX_RELEASE_DIR = $RemoteReleasesDir
    $env:XX_RELEASE_DB = $RemoteDbPath
    & python @publishArgs
    if ($LASTEXITCODE -ne 0) { throw "Direct release checks or publication failed ($LASTEXITCODE)." }
} finally {
    $env:XX_RELEASE_SSH_HOST, $env:XX_RELEASE_SSH_USER, $env:XX_RELEASE_DIR, $env:XX_RELEASE_DB = $previous
}
