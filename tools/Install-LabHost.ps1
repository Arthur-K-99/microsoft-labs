<#
.SYNOPSIS
    Idempotent Hyper-V host preparation for running MSLab.

.DESCRIPTION
    Reports host readiness (RAM, free disk) and enables the Hyper-V feature plus
    management tools. Safe to run repeatedly. MSLab's own 1_Prereq /
    2_CreateParentDisks scripts handle everything past the hypervisor itself.

.NOTES
    Must be run elevated. Enabling Hyper-V on a client OS usually needs a reboot.
#>
#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Write-Host "== MSLab host preparation ==" -ForegroundColor Cyan

# --- Advisory checks ---------------------------------------------------
$os = Get-CimInstance Win32_OperatingSystem
Write-Host ("OS:   {0} (build {1})" -f $os.Caption, $os.BuildNumber)

$ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
Write-Host ("RAM:  {0} GB" -f $ramGB)
if ($ramGB -lt 16) { Write-Warning "16 GB+ RAM is recommended for most MSLab scenarios." }

$sysDriveLetter = $env:SystemDrive.TrimEnd(':')
$vol = Get-Volume -DriveLetter $sysDriveLetter
$freeGB = [math]::Round($vol.SizeRemaining / 1GB, 1)
Write-Host ("Free: {0} GB on {1}" -f $freeGB, $env:SystemDrive)
if ($freeGB -lt 100) { Write-Warning "100 GB+ free is recommended (parent disks + VMs are large)." }

# --- Enable Hyper-V ----------------------------------------------------
$rebootNeeded = $false
if ($os.ProductType -eq 1) {
    # Workstation (Windows 10/11 Pro/Enterprise)
    $feature = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
    if ($feature.State -ne 'Enabled') {
        Write-Host "Enabling Hyper-V (client OS)..." -ForegroundColor Yellow
        $result = Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All -NoRestart
        if ($result.RestartNeeded) { $rebootNeeded = $true }
    } else {
        Write-Host "Hyper-V already enabled." -ForegroundColor Green
    }
} else {
    # Server
    if (-not (Get-WindowsFeature -Name Hyper-V).Installed) {
        Write-Host "Installing Hyper-V (server OS)..." -ForegroundColor Yellow
        $result = Install-WindowsFeature -Name Hyper-V -IncludeManagementTools
        if ($result.RestartNeeded -eq 'Yes') { $rebootNeeded = $true }
    } else {
        Write-Host "Hyper-V already installed." -ForegroundColor Green
    }
}

Write-Host ""
if ($rebootNeeded) {
    Write-Warning "Reboot required to finish enabling Hyper-V. Reboot, then continue with tools\Get-MSLab.ps1."
} else {
    Write-Host "Host is ready. Next: tools\Get-MSLab.ps1" -ForegroundColor Green
}
