#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')
$RunPath = Assert-Lab04RunPath -RunPath $RunPath

$definition = Get-Lab04Definition -RunPath $RunPath
$vmName = [string]$definition.Prefix + 'Management'
$foundationPath = Join-Path $RunPath '.lab-foundation.json'
if (-not (Test-Path -LiteralPath $foundationPath -PathType Leaf)) {
    throw 'The Foundation checkpoint record is missing. Complete a fresh Lab 04 deployment first.'
}
$vm = Get-VM -Name $vmName -ErrorAction Stop
if ($vm.State -ne 'Running') {
    throw "$vmName is not running. Inspect the lab with Lab.ps1 Status before entering it."
}
$record = Get-Content -LiteralPath $foundationPath -Raw | ConvertFrom-Json
$recordedVm = @($record.virtualMachines | Where-Object { $_.name -eq $vmName })
if ($recordedVm.Count -ne 1 -or [string]$recordedVm[0].vmId -ne [string]$vm.Id) {
    throw 'The Management VM does not match the recorded Foundation identity.'
}

$credential = Get-Lab04DomainCredential -RunPath $RunPath `
    -UserName ([string]$definition.DomainAdminName)
Write-Host 'Entering Management as the generated lab administrator.' -ForegroundColor Cyan
Write-Host 'The password remains protected; type exit when the lesson tells you to leave.' `
    -ForegroundColor DarkGray
try {
    Enter-PSSession -VMName $vmName -Credential $credential
} finally {
    $credential = $null
}
