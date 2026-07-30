#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param([Parameter(Mandatory)][string]$RunPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')
$RunPath = Assert-Lab04RunPath -RunPath $RunPath

if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
    throw 'The Hyper-V PowerShell module is required for Foundation reset.'
}

$foundationPath = Join-Path $RunPath '.lab-foundation.json'
if (-not (Test-Path -LiteralPath $foundationPath -PathType Leaf)) {
    throw 'The Foundation checkpoint record is missing. Reset cannot authenticate a target.'
}
$record = Get-Content -LiteralPath $foundationPath -Raw | ConvertFrom-Json
if ($record.schemaVersion -ne 1 -or
    $record.lab -ne '04-ad-enterprise-topology' -or
    $record.checkpointName -ne 'Foundation') {
    throw 'The Foundation checkpoint record is invalid.'
}

$expectedVmNames = @(Get-Lab04ExpectedVMs -RunPath $RunPath)
if ($expectedVmNames.Count -ne 4) {
    throw 'Lab 04 reset requires exactly DC, Management, DC02, and RODC01.'
}
$targets = @()
foreach ($vmName in $expectedVmNames) {
    $vm = Get-VM -Name $vmName -ErrorAction Stop
    $recordedVm = @($record.virtualMachines | Where-Object { $_.name -eq $vmName })
    if ($recordedVm.Count -ne 1 -or [string]$recordedVm[0].vmId -ne [string]$vm.Id) {
        throw "VM identity does not match the Foundation record: $vmName"
    }
    $snapshot = @(Get-VMSnapshot -VMName $vmName -Name 'Foundation' -ErrorAction Stop)
    if ($snapshot.Count -ne 1 -or
        [string]$snapshot[0].Id -ne [string]$recordedVm[0].checkpointId) {
        throw "Checkpoint identity does not match the Foundation record: $vmName"
    }
    $targets += [PSCustomObject]@{ VM = $vm; Snapshot = $snapshot[0] }
}

if (-not $PSCmdlet.ShouldProcess(
        ($expectedVmNames -join ', '),
        'Discard learner changes and restore the authenticated Foundation checkpoints'
    )) {
    return
}

Write-Host 'Stopping all Lab 04 VMs before coordinated restore...' -ForegroundColor Cyan
foreach ($target in $targets) {
    if ($target.VM.State -ne 'Off') {
        Stop-VM -VM $target.VM -TurnOff -Force -ErrorAction Stop
    }
}
foreach ($target in $targets) {
    Restore-VMSnapshot -VMSnapshot $target.Snapshot -Confirm:$false -ErrorAction Stop
}

$dcName = @($expectedVmNames | Where-Object { $_ -like '*-DC' })[0]
$dc = Get-VM -Name $dcName
if ($dc.State -ne 'Running') { Start-VM -VM $dc | Out-Null }
$credential = Get-Lab04DomainCredential -RunPath $RunPath
$dcSession = $null
try {
    $dcSession = New-Lab04VmSession -VMName $dcName -Credential $credential
} finally {
    if ($dcSession) { Remove-PSSession -Session $dcSession }
}

foreach ($vmName in @($expectedVmNames | Where-Object { $_ -ne $dcName })) {
    $vm = Get-VM -Name $vmName
    if ($vm.State -ne 'Running') { Start-VM -VM $vm | Out-Null }
}
foreach ($vmName in @($expectedVmNames | Where-Object { $_ -ne $dcName })) {
    $memberSession = $null
    try {
        $memberSession = New-Lab04VmSession -VMName $vmName `
            -Credential $credential
    } finally {
        if ($memberSession) { Remove-PSSession -Session $memberSession }
    }
}

Write-Host 'Foundation restored. Running the read-only Lab 04 observation...' `
    -ForegroundColor Cyan
& (Join-Path (Split-Path -Parent $PSScriptRoot) 'tests\Test-Lab.ps1') `
    -RunPath $RunPath
Write-Host 'Lab 04 is back at the Foundation starting state.' -ForegroundColor Green
$credential = $null
