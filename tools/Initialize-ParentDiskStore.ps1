<#
.SYNOPSIS
    Seed the shared parent-disk store without copying large VHD files.

.DESCRIPTION
    Creates NTFS hard links in .run\parent-disks for VHD/VHDX files from an
    existing MSLab ParentDisks directory. Both paths remain valid, use no
    additional disk space, and survive deletion of either link.

.PARAMETER SourcePath
    Existing ParentDisks directory containing reusable parent VHDs.

.PARAMETER StorePath
    Shared store to seed. Defaults to .run\parent-disks.
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourcePath,
    [string]$StorePath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot
$runRoot = Join-Path $repoRoot '.run'
if (-not $StorePath) { $StorePath = Join-Path $runRoot 'parent-disks' }
elseif (-not [IO.Path]::IsPathRooted($StorePath)) { $StorePath = Join-Path $repoRoot $StorePath }

$source = (Resolve-Path -LiteralPath $SourcePath -ErrorAction Stop).Path
$store = Assert-SafeChildPath -Root $runRoot -Path ([IO.Path]::GetFullPath($StorePath)) -Description 'Shared parent-disk store'
if ($source -eq $store) { throw 'SourcePath and StorePath must be different directories.' }

New-Item -ItemType Directory -Path $store -Force | Out-Null
$vhdFiles = @(Get-ChildItem -LiteralPath $source -File | Where-Object Extension -in '.vhd', '.vhdx')
if (-not $vhdFiles.Count) { throw "No VHD or VHDX files found in $source" }

foreach ($file in $vhdFiles) {
    $destination = Join-Path $store $file.Name
    if (Test-Path -LiteralPath $destination) {
        $existing = Get-Item -LiteralPath $destination
        if ($existing.Length -ne $file.Length) {
            throw "A different-sized file already exists at $destination"
        }
        Write-Host "Already present: $($file.Name)" -ForegroundColor Green
        continue
    }

    try {
        New-Item -ItemType HardLink -Path $destination -Target $file.FullName | Out-Null
    } catch {
        throw "Could not hard-link '$($file.FullName)' into '$store'. Source and store must be on the same NTFS volume. $($_.Exception.Message)"
    }
    Write-Host "Linked: $($file.Name)" -ForegroundColor Green
}

Write-Host "Shared parent-disk store ready: $store" -ForegroundColor Cyan
