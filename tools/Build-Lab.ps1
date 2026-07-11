<#
.SYNOPSIS
    Assemble a disposable run folder for a lab.

.DESCRIPTION
    Composes .run\labs\<Name> from the pinned MSLab scripts (fetching them first
    if needed) plus the lab's own LabConfig.ps1. This is where MSLab actually
    runs and writes parent disks / VMs - none of which touches the repo.

.PARAMETER Name
    Lab folder name under labs\ (e.g. 01-hello-lab).

.PARAMETER Refresh
    Refresh MSLab scripts and LabConfig in an existing run folder without
    deleting parent disks, VMs, logs, or other generated state.

.PARAMETER Purge
    Delete the entire existing run folder before rebuilding. The legacy -Force
    name remains an alias. This also deletes parent disks and generated VM data.

.EXAMPLE
    tools\Build-Lab.ps1 -Name 01-hello-lab
.EXAMPLE
    tools\Build-Lab.ps1 -Name 01-hello-lab -Refresh
.EXAMPLE
    tools\Build-Lab.ps1 -Name 01-hello-lab -Purge
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })]
    [string]$Name,
    [switch]$Refresh,
    [Alias('Force')][switch]$Purge
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

if ($Refresh -and $Purge) { throw 'Choose either -Refresh or -Purge, not both.' }
Assert-LabName -Name $Name

$RepoRoot  = Split-Path -Parent $PSScriptRoot
$labsRoot  = Join-Path $RepoRoot 'labs'
$runsRoot  = Join-Path $RepoRoot '.run\labs'
$labSrc    = Assert-SafeChildPath -Root $labsRoot -Path (Join-Path $labsRoot $Name) -Description 'Lab source'
$labConfig = Join-Path $labSrc 'LabConfig.ps1'

if (-not (Test-Path -LiteralPath $labConfig -PathType Leaf)) { throw "No LabConfig.ps1 for lab '$Name' (looked in $labSrc)." }

$runDir = Assert-SafeChildPath -Root $runsRoot -Path (Join-Path $runsRoot $Name) -Description 'Lab run directory'
$runExists = Test-Path -LiteralPath $runDir -PathType Container
if ($runExists) {
    if (-not $Refresh -and -not $Purge) {
        throw "Run folder already exists: $runDir. Use -Refresh to preserve generated state or -Purge to delete everything and rebuild."
    }
    $deployedVmDir = Join-Path $runDir 'LAB\VMs'
    if ($Purge -and (Test-Path -LiteralPath $deployedVmDir -PathType Container) -and
        @(Get-ChildItem -LiteralPath $deployedVmDir -Force).Count) {
        throw "Deployed VM data exists under $deployedVmDir. Run .\Cleanup.ps1 from the run folder before using -Purge."
    }
    if ($Refresh -and (Test-Path -LiteralPath $deployedVmDir -PathType Container)) {
        Write-Warning 'Refreshing files does not reconfigure already deployed VMs. Cleanup and redeploy to apply LabConfig changes.'
    }
}

# Resolve the pinned MSLab version and ensure it is fetched.
$versionFile = Join-Path $PSScriptRoot 'mslab.version'
$version = Read-ManifestValue -Path $versionFile
$scripts = Join-Path $RepoRoot ".run\mslab\$version\Scripts"

# Get-MSLab also verifies the checksum marker for a cached dependency.
& (Join-Path $PSScriptRoot 'Get-MSLab.ps1') | Out-Null
if (-not (Test-Path -LiteralPath $scripts -PathType Container)) { throw "MSLab scripts still not found at $scripts." }

if ($runExists -and $Purge) { Remove-Item -LiteralPath $runDir -Recurse -Force }
if (-not (Test-Path -LiteralPath $runDir)) { New-Item -ItemType Directory -Path $runDir -Force | Out-Null }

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
