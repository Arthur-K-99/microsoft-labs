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

.EXAMPLE
    tools\Get-MSLab.ps1
.EXAMPLE
    tools\Get-MSLab.ps1 -Version v26.05.1 -Force
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Version,
    [switch]$Force
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot    = Split-Path -Parent $PSScriptRoot
$VersionFile = Join-Path $PSScriptRoot 'mslab.version'

if (-not $Version) {
    if (-not (Test-Path $VersionFile)) { throw "No -Version given and $VersionFile not found." }
    $Version = (Get-Content $VersionFile | Where-Object { $_ -and ($_ -notmatch '^\s*#') } | Select-Object -First 1).Trim()
}
if (-not $Version) { throw "No MSLab version pinned in $VersionFile." }

$Dest        = Join-Path $RepoRoot ".run\mslab\$Version"
$ScriptsDest = Join-Path $Dest 'Scripts'

if ((Test-Path $ScriptsDest) -and -not $Force) {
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

    Expand-Archive -Path $zipPath -DestinationPath $tmp -Force
    $extracted = Get-ChildItem -Path $tmp -Directory | Where-Object { $_.Name -like 'MSLab-*' } | Select-Object -First 1
    if (-not $extracted) { throw "Could not find the extracted MSLab folder under $tmp." }

    $srcScripts = Join-Path $extracted.FullName 'Scripts'
    if (-not (Test-Path $srcScripts)) { throw "Scripts\ folder not found in the MSLab $Version archive." }

    if (Test-Path $Dest) { Remove-Item -Path $Dest -Recurse -Force }
    New-Item -ItemType Directory -Path $Dest -Force | Out-Null
    Copy-Item -Path $srcScripts -Destination $Dest -Recurse -Force

    $license = Join-Path $extracted.FullName 'License'
    if (Test-Path $license) { Copy-Item -Path $license -Destination (Join-Path $Dest 'LICENSE') -Force }

    Write-Host "MSLab $Version ready at $ScriptsDest" -ForegroundColor Green
    return $ScriptsDest
}
finally {
    Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
