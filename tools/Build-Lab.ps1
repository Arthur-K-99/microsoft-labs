<#
.SYNOPSIS
    Assemble a disposable run folder for a lab.

.DESCRIPTION
    Composes .run\labs\<Name> from the pinned MSLab scripts (fetching them first
    if needed) plus the lab's own LabConfig.ps1. This is where MSLab actually
    runs and writes parent disks / VMs - none of which touches the repo.

.PARAMETER Name
    Lab folder name under labs\ (e.g. 01-hello-lab).

.PARAMETER Force
    Recreate the run folder from scratch (deletes any existing .run\labs\<Name>).

.EXAMPLE
    tools\Build-Lab.ps1 -Name 01-hello-lab
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Name,
    [switch]$Force
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot  = Split-Path -Parent $PSScriptRoot
$labSrc    = Join-Path $RepoRoot "labs\$Name"
$labConfig = Join-Path $labSrc 'LabConfig.ps1'

if (-not (Test-Path $labConfig)) { throw "No LabConfig.ps1 for lab '$Name' (looked in $labSrc)." }

# Resolve the pinned MSLab version and ensure it is fetched.
$versionFile = Join-Path $PSScriptRoot 'mslab.version'
$version = (Get-Content $versionFile | Where-Object { $_ -and ($_ -notmatch '^\s*#') } | Select-Object -First 1).Trim()
$scripts = Join-Path $RepoRoot ".run\mslab\$version\Scripts"

if (-not (Test-Path $scripts)) {
    Write-Host "MSLab $version not fetched yet; fetching..." -ForegroundColor Yellow
    & (Join-Path $PSScriptRoot 'Get-MSLab.ps1') | Out-Null
}
if (-not (Test-Path $scripts)) { throw "MSLab scripts still not found at $scripts." }

$runDir = Join-Path $RepoRoot ".run\labs\$Name"
if ((Test-Path $runDir) -and $Force) { Remove-Item -Path $runDir -Recurse -Force }
if (-not (Test-Path $runDir))        { New-Item -ItemType Directory -Path $runDir -Force | Out-Null }

# Pinned MSLab scripts, then overlay this lab's LabConfig.
Copy-Item -Path (Join-Path $scripts '*') -Destination $runDir -Recurse -Force
Copy-Item -Path $labConfig -Destination (Join-Path $runDir 'LabConfig.ps1') -Force

Write-Host ("Assembled run folder for '{0}':" -f $Name) -ForegroundColor Green
Write-Host ("  {0}" -f $runDir)
Write-Host ""
Write-Host "Next steps (elevated PowerShell):" -ForegroundColor Cyan
Write-Host ("  cd `"{0}`"" -f $runDir)
Write-Host "  .\1_Prereq.ps1"
Write-Host "  .\2_CreateParentDisks.ps1     # needs a Windows Server ISO - see docs\isos.md"
Write-Host "  .\3_Deploy.ps1"
