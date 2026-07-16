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
    Route deletion through the guarded Lab.ps1 Purge action, then rebuild. The
    legacy -Force name remains an alias. This requires an elevated Hyper-V
    safety preflight and confirmation. Shared parent disks remain intact;
    isolated parent disks require -IsolatedParentDisks as explicit consent.

.PARAMETER ParentDiskStore
    Shared parent-disk directory to expose as the run folder's ParentDisks
    junction. Defaults to .run\parent-disks.

.PARAMETER IsolatedParentDisks
    Use a normal ParentDisks directory inside this lab instead of the shared
    store. Parent disks will then be deleted by -Purge.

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
    [Alias('Force')][switch]$Purge,
    [string]$ParentDiskStore,
    [switch]$IsolatedParentDisks
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

if ($Refresh -and $Purge) { throw 'Choose either -Refresh or -Purge, not both.' }
if ($ParentDiskStore -and $IsolatedParentDisks) { throw 'Choose either -ParentDiskStore or -IsolatedParentDisks, not both.' }
Assert-LabName -Name $Name

$RepoRoot  = Split-Path -Parent $PSScriptRoot
$labsRoot  = Join-Path $RepoRoot 'labs'
$runsRoot  = Join-Path $RepoRoot '.run\labs'
$labSrc    = Assert-SafeChildPath -Root $labsRoot -Path (Join-Path $labsRoot $Name) -Description 'Lab source'
$labConfig = Join-Path $labSrc 'LabConfig.ps1'

if (-not $IsolatedParentDisks) {
    if (-not $ParentDiskStore) { $ParentDiskStore = Join-Path $RepoRoot '.run\parent-disks' }
    if (-not [IO.Path]::IsPathRooted($ParentDiskStore)) { $ParentDiskStore = Join-Path $RepoRoot $ParentDiskStore }
    $ParentDiskStore = [IO.Path]::GetFullPath($ParentDiskStore)
}

if (-not (Test-Path -LiteralPath $labConfig -PathType Leaf)) { throw "No LabConfig.ps1 for lab '$Name' (looked in $labSrc)." }

$runDir = Assert-SafeChildPath -Root $runsRoot -Path (Join-Path $runsRoot $Name) -Description 'Lab run directory'
if (-not $IsolatedParentDisks) {
    $runPrefix = [IO.Path]::GetFullPath($runDir).TrimEnd('\') + '\'
    if ($ParentDiskStore.StartsWith($runPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Parent-disk store cannot be inside its lab run folder: $ParentDiskStore"
    }
}
$runExists = Test-Path -LiteralPath $runDir -PathType Container
if ($runExists) {
    if (-not $Refresh -and -not $Purge) {
        throw "Run folder already exists: $runDir. Use -Refresh to preserve generated state or -Purge to delete everything and rebuild."
    }
    $deployedVmDir = Join-Path $runDir 'LAB\VMs'
    if ($Purge -and (Test-Path -LiteralPath $deployedVmDir -PathType Container) -and
        @(Get-ChildItem -LiteralPath $deployedVmDir -Force).Count) {
        throw "Deployed VM data exists under $deployedVmDir. Run .\tools\Lab.ps1 Cleanup $Name from the repository root before using -Purge."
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

if ($runExists -and $Purge) {
    $purgeArguments = @{ Action = 'Purge'; Name = $Name }
    if ($IsolatedParentDisks) { $purgeArguments.DeleteIsolatedParentDisks = $true }
    & (Join-Path $PSScriptRoot 'Lab.ps1') @purgeArguments
    if (Test-Path -LiteralPath $runDir) {
        Write-Host "Build cancelled; the existing run folder was left unchanged: $runDir" -ForegroundColor Yellow
        return
    }
}
if (-not (Test-Path -LiteralPath $runDir)) { New-Item -ItemType Directory -Path $runDir -Force | Out-Null }

# Pinned MSLab scripts, then overlay this lab's LabConfig.
Copy-Item -Path (Join-Path $scripts '*') -Destination $runDir -Recurse -Force
Copy-Item -Path $labConfig -Destination (Join-Path $runDir 'LabConfig.ps1') -Force

# Stage the complete lab source in a namespaced folder. Advanced labs can put
# provisioning and acceptance scripts under labs\<Name> without colliding with
# MSLab's own mutable files.
$labContent = Join-Path $runDir 'LabContent'
if (Test-Path -LiteralPath $labContent) {
    Remove-Item -LiteralPath $labContent -Recurse -Force
}
New-Item -ItemType Directory -Path $labContent -Force | Out-Null
Get-ChildItem -LiteralPath $labSrc -Force | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $labContent -Recurse -Force
}

$runParentDisks = Join-Path $runDir 'ParentDisks'
if ($IsolatedParentDisks) {
    if (-not (Test-Path -LiteralPath $runParentDisks)) {
        New-Item -ItemType Directory -Path $runParentDisks -Force | Out-Null
    }
} else {
    New-Item -ItemType Directory -Path $ParentDiskStore -Force | Out-Null

    if (Test-Path -LiteralPath $runParentDisks) {
        $parentItem = Get-Item -LiteralPath $runParentDisks -Force
        if (($parentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            Write-Warning "Existing ParentDisks is a normal directory; leaving it isolated: $runParentDisks"
        } else {
            $actualTarget = [IO.Path]::GetFullPath([string]$parentItem.Target)
            if ($actualTarget -ne $ParentDiskStore) {
                throw "ParentDisks junction targets '$actualTarget', not '$ParentDiskStore'."
            }
        }
    } else {
        New-Item -ItemType Junction -Path $runParentDisks -Target $ParentDiskStore | Out-Null
    }
}

Write-Host ("Assembled run folder for '{0}':" -f $Name) -ForegroundColor Green
Write-Host ("  {0}" -f $runDir)
if (-not $IsolatedParentDisks) { Write-Host ("Shared parent disks: {0}" -f $ParentDiskStore) }
Write-Host ""
Write-Host "Recommended next step (elevated PowerShell, from the repo root):" -ForegroundColor Cyan
Write-Host ("  .\tools\Lab.ps1 Prepare {0} -MediaRoot .\ISOs" -f $Name)
Write-Host ""
Write-Host "Manual MSLab checkpoints:" -ForegroundColor Cyan
Write-Host ("  cd `"{0}`"" -f $runDir)
Write-Host "  .\1_Prereq.ps1"
Write-Host "  .\2_CreateParentDisks.ps1     # needs a Windows Server ISO - see docs\isos.md"
Write-Host "  .\Deploy.ps1                  # stage 2 renames 3_Deploy.ps1"
