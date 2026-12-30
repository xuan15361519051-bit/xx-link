$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$AndroidDir = Join-Path $RepoRoot 'flutter\android'
$KeystorePath = Join-Path $AndroidDir 'community-release.jks'
$KeyPropsPath = Join-Path $AndroidDir 'community-key.properties'
$jdk = if ($env:JAVA_HOME) { $env:JAVA_HOME } else { Join-Path $env:USERPROFILE 'jdk17' }
$KeytoolPath = Join-Path $jdk 'bin\keytool.exe'

if (-not (Test-Path $KeytoolPath)) {
    $cmd = Get-Command keytool -ErrorAction SilentlyContinue
    if ($null -eq $cmd) {
        throw "keytool.exe not found at '$KeytoolPath' or in PATH."
    }
    $KeytoolPath = $cmd.Source
}

$hasKeystore = Test-Path $KeystorePath
$hasProps = Test-Path $KeyPropsPath

if ($hasKeystore -and $hasProps) {
    Write-Host "Community keystore and community-key.properties already exist; skipping generation."
    exit 0
}

if ($hasKeystore -ne $hasProps) {
    throw "Incomplete community signing pair. Restore the missing file before continuing."
}

function New-RandomPassword([int]$Length = 24) {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $bytes) {
        [void]$sb.Append($chars[$b % $chars.Length])
    }
    return $sb.ToString()
}

$password = New-RandomPassword 24
$alias = 'community'

& $KeytoolPath -genkeypair `
    -v `
    -keystore $KeystorePath `
    -storetype JKS `
    -keyalg RSA `
    -keysize 2048 `
    -validity 10000 `
    -alias $alias `
    -storepass $password `
    -keypass $password `
    -dname 'CN=XX Link Community' `
    -noprompt | Out-Null

if ($LASTEXITCODE -ne 0) {
    throw "keytool failed with exit code $LASTEXITCODE."
}

$propsContent = @(
    "storePassword=$password"
    "keyPassword=$password"
    "keyAlias=$alias"
    "storeFile=community-release.jks"
) -join "`n"
$propsContent += "`n"

[System.IO.File]::WriteAllText(
    $KeyPropsPath,
    $propsContent,
    (New-Object System.Text.UTF8Encoding($false))
)

Write-Host "Generated Android release keystore at '$KeystorePath' and '$KeyPropsPath'."
