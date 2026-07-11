<#
.SYNOPSIS
    Fetch the pinned MSLab release into the (gitignored) run area.

.DESCRIPTION
    Downloads the MSLab source archive for the tag recorded in tools\mslab.version
    (or -Version), extracts its Scripts\ folder to .run\mslab\<tag>\Scripts, and
    copies MSLab's License alongside it for attribution. Idempotent: skips the
    download if the version is already present unless -Force is given.

.PARAMETER Version
    MSLab release tag to fetch (e.g. v26.06.1). Defaults to tools\mslab.version.

.PARAMETER Force
    Re-download even if the pinned version is already present.

.PARAMETER Sha256
    Expected archive SHA-256. Defaults to tools\mslab.sha256 when using the
    pinned version. Required when -Version overrides the pin.

.EXAMPLE
    tools\Get-MSLab.ps1
.EXAMPLE
    tools\Get-MSLab.ps1 -Version v26.05.1 -Sha256 <64-character-hash> -Force
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Version,
    [ValidatePattern('^[a-fA-F0-9]{64}$')][string]$Sha256,
    [switch]$Force
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

$RepoRoot    = Split-Path -Parent $PSScriptRoot
$VersionFile = Join-Path $PSScriptRoot 'mslab.version'
$HashFile    = Join-Path $PSScriptRoot 'mslab.sha256'
$PinnedVersion = Read-ManifestValue -Path $VersionFile

if (-not $Version) {
    $Version = $PinnedVersion
}
if ($Version -notmatch '^v\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.-]+)?$') { throw "Invalid MSLab version '$Version'." }

if (-not $Sha256) {
    if ($Version -ne $PinnedVersion) { throw '-Sha256 is required when -Version differs from the pinned version.' }
    $Sha256 = Read-ManifestValue -Path $HashFile
}
if ($Sha256 -notmatch '^[a-fA-F0-9]{64}$') { throw "Invalid SHA-256 in $HashFile." }
$Sha256 = $Sha256.ToLowerInvariant()

$mslabRoot   = Join-Path $RepoRoot '.run\mslab'
$Dest        = Assert-SafeChildPath -Root $mslabRoot -Path (Join-Path $mslabRoot $Version) -Description 'MSLab destination'
$ScriptsDest = Join-Path $Dest 'Scripts'
$HashMarker  = Join-Path $Dest '.archive.sha256'
$stage = $null

if ((Test-Path -LiteralPath $ScriptsDest -PathType Container) -and
    (Test-Path -LiteralPath $HashMarker -PathType Leaf) -and
    ((Read-ManifestValue -Path $HashMarker) -eq $Sha256) -and -not $Force) {
    Write-Host "MSLab $Version already present at $ScriptsDest (use -Force to refresh)." -ForegroundColor Green
    return $ScriptsDest
}

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("mslab_" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
    $zipUrl  = "https://github.com/microsoft/MSLab/archive/refs/tags/$Version.zip"
    $zipPath = Join-Path $tmp 'mslab.zip'

    Write-Host "Downloading MSLab $Version ..." -ForegroundColor Cyan
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing

    $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $Sha256) {
        throw "MSLab archive checksum mismatch. Expected $Sha256 but downloaded $actualHash."
    }

    Expand-Archive -Path $zipPath -DestinationPath $tmp -Force
    $extracted = Get-ChildItem -Path $tmp -Directory | Where-Object { $_.Name -like 'MSLab-*' } | Select-Object -First 1
    if (-not $extracted) { throw "Could not find the extracted MSLab folder under $tmp." }

    $srcScripts = Join-Path $extracted.FullName 'Scripts'
    if (-not (Test-Path $srcScripts)) { throw "Scripts\ folder not found in the MSLab $Version archive." }

    $stage = Assert-SafeChildPath -Root $mslabRoot -Path (Join-Path $mslabRoot ('.staging-' + [Guid]::NewGuid().ToString('N'))) -Description 'MSLab staging directory'
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    Copy-Item -LiteralPath $srcScripts -Destination $stage -Recurse -Force

    $license = Join-Path $extracted.FullName 'License'
    if (Test-Path -LiteralPath $license) { Copy-Item -LiteralPath $license -Destination (Join-Path $stage 'LICENSE') -Force }
    Write-Utf8Text -Path (Join-Path $stage '.archive.sha256') -Content ($Sha256 + "`n")

    if (Test-Path -LiteralPath $Dest) { Remove-Item -LiteralPath $Dest -Recurse -Force }
    Move-Item -LiteralPath $stage -Destination $Dest

    Write-Host "MSLab $Version ready at $ScriptsDest" -ForegroundColor Green
    return $ScriptsDest
}
finally {
    if ($stage -and (Test-Path -LiteralPath $stage)) {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
