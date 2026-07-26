#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')
$RunPath = Assert-Lab03RunPath -RunPath $RunPath

if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
    throw 'The Hyper-V PowerShell module is required for Lab 03 foundation setup.'
}

$definition = Get-Lab03Definition -RunPath $RunPath
$prefix = [string]$definition.Prefix
$expectedVmNames = @(
    ($prefix + 'DC')
    ($prefix + 'Management')
    ($prefix + 'Client01')
)
$credential = Get-Lab03DomainCredential -RunPath $RunPath `
    -UserName ([string]$definition.DomainAdminName)
$sessions = @{}

function Assert-FoundationCondition {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not $Condition) { throw $Message }
}

try {
    $vms = @(Get-VM -Name $expectedVmNames -ErrorAction Stop)
    Assert-FoundationCondition ($vms.Count -eq 3) `
        'Lab 03 requires exactly DC, Management, and Client01.'
    foreach ($vm in $vms) {
        if ($vm.State -ne 'Running') {
            Start-VM -VM $vm -ErrorAction Stop | Out-Null
        }
    }

    foreach ($shortName in 'DC', 'Management', 'Client01') {
        $vmName = $prefix + $shortName
        $session = New-Lab03VmSession -VMName $vmName -Credential $credential
        Assert-Lab03AdministratorSession -Session $session `
            -ExpectedIdentity $credential.UserName
        $sessions[$shortName] = $session
    }

    Write-Host 'Installing prerequisite administration tools on Management...' `
        -ForegroundColor Cyan
    Invoke-Command -Session $sessions.Management `
        -FilePath (Join-Path $PSScriptRoot 'guest\Install-ManagementTools.ps1') |
        Out-Null

    $stateScript = Join-Path $PSScriptRoot 'guest\Get-FoundationState.ps1'
    $domainName = [string]$definition.DomainName
    $dcFqdn = "DC.$domainName"
    $dcState = Invoke-Command -Session $sessions.DC -FilePath $stateScript `
        -ArgumentList @('DC', $domainName, $dcFqdn)
    $managementState = Invoke-Command -Session $sessions.Management -FilePath $stateScript `
        -ArgumentList @('Management', $domainName, $dcFqdn)
    $clientState = Invoke-Command -Session $sessions.Client01 -FilePath $stateScript `
        -ArgumentList @('Client', $domainName, $dcFqdn)

    foreach ($state in @($dcState, $managementState, $clientState)) {
        Assert-FoundationCondition ($state.Domain -ieq $domainName) `
            "$($state.ComputerName) is not in $domainName."
        Assert-FoundationCondition ([bool]$state.PartOfDomain) `
            "$($state.ComputerName) is not domain joined."
        Assert-FoundationCondition ([bool]$state.DcLocatorReady) `
            "$($state.ComputerName) cannot locate a domain controller."
        Assert-FoundationCondition ([bool]$state.SecureChannel) `
            "$($state.ComputerName) has an unhealthy secure channel."
        Assert-FoundationCondition ([bool]$state.SysvolReady) `
            "$($state.ComputerName) cannot read SYSVOL."
    }

    Assert-FoundationCondition ($dcState.ComputerName -ieq 'DC') `
        'The domain controller has the wrong computer name.'
    Assert-FoundationCondition ($managementState.ComputerName -ieq 'Management') `
        'The management computer has the wrong computer name.'
    Assert-FoundationCondition ($clientState.ComputerName -ieq 'Client01') `
        'The client has the wrong computer name.'
    Assert-FoundationCondition ([bool]$dcState.DnsZoneReady) `
        'The AD-integrated DNS zone is unavailable.'
    $dcAddress = @($dcState.IPv4Addresses | Where-Object {
        $_ -notlike '127.*'
    })[0]
    Assert-FoundationCondition (-not [string]::IsNullOrWhiteSpace(
        [string]$dcAddress
    )) 'The domain controller has no usable IPv4 address.'
    foreach ($memberState in @($managementState, $clientState)) {
        Assert-FoundationCondition (
            @($memberState.IPv4DnsServers).Count -eq 1 -and
            @($memberState.IPv4DnsServers)[0] -eq $dcAddress
        ) "$($memberState.ComputerName) is not using only the DC for IPv4 DNS."
    }
    Assert-FoundationCondition (@($dcState.DhcpScopes | Where-Object {
        $_.State -eq 'Active'
    }).Count -ge 1) 'No active DHCP scope is available.'
    Assert-FoundationCondition (@($dcState.Services | Where-Object {
        $_.Status -ne 'Running'
    }).Count -eq 0) 'A required domain service is not running.'
    Assert-FoundationCondition (@($managementState.MissingFeatures).Count -eq 0) `
        'Management is missing a required Windows feature.'
    Assert-FoundationCondition (@($managementState.MissingCommands).Count -eq 0) `
        'Management is missing a required administration cmdlet.'
    Assert-FoundationCondition (@($managementState.DcPorts | Where-Object {
        -not $_.Reachable
    }).Count -eq 0) 'Management cannot reach every required AD service port.'
    Assert-FoundationCondition ([bool]$managementState.ClientWinRMReady) `
        'Management cannot reach Client01 through domain-authenticated WinRM.'
    Assert-FoundationCondition ($clientState.WinRMStatus -eq 'Running') `
        'WinRM is not running on Client01.'

    # The starting checkpoint is created only while every learner-owned LAPS
    # outcome is absent. These checks never remove or repair learner work.
    Assert-FoundationCondition ($dcState.LapsOuCount -eq 0) `
        'The learner-owned LAPS Workstations OU already exists.'
    Assert-FoundationCondition ($dcState.LapsGroupCount -eq 0) `
        'A learner-owned LAPS reader/resetter group already exists.'
    Assert-FoundationCondition ($dcState.LapsGpoCount -eq 0) `
        'The learner-owned Windows LAPS GPO already exists.'
    Assert-FoundationCondition (-not [bool]$dcState.LapsDelegationPresent) `
        'Learner-owned LAPS delegation is already present.'
    Assert-FoundationCondition (@($dcState.ClientLapsProperties.Values | Where-Object {
        -not [string]::IsNullOrWhiteSpace([string]$_)
    }).Count -eq 0) 'Client01 already has a backed-up Windows LAPS value.'
    Assert-FoundationCondition ($clientState.LapsPolicyValues.Count -eq 0) `
        'Client01 already has an effective Windows LAPS policy.'

    foreach ($session in @($sessions.Values)) {
        Remove-PSSession -Session $session -ErrorAction SilentlyContinue
    }
    $sessions.Clear()

    $foundationPath = Join-Path $RunPath '.lab-foundation.json'
    $existingSnapshots = @(
        foreach ($vmName in $expectedVmNames) {
            @(Get-VMSnapshot -VMName $vmName -Name 'Foundation' `
                -ErrorAction SilentlyContinue)
        }
    )
    if ($existingSnapshots.Count -notin 0, 3) {
        throw 'The Foundation checkpoint set is incomplete. Cleanup and redeploy; no checkpoint was changed.'
    }

    $createdFoundation = $false
    if ($existingSnapshots.Count -eq 0) {
        Write-Host 'Creating the coordinated Foundation reset checkpoint...' `
            -ForegroundColor Cyan
        foreach ($vm in $vms) {
            Set-VM -VM $vm -CheckpointType ProductionOnly
        }
        Checkpoint-VM -VM $vms -SnapshotName 'Foundation' -ErrorAction Stop
        $existingSnapshots = @(
            foreach ($vmName in $expectedVmNames) {
                @(Get-VMSnapshot -VMName $vmName -Name 'Foundation' -ErrorAction Stop)
            }
        )
        $createdFoundation = $true
    }

    Assert-FoundationCondition ($existingSnapshots.Count -eq 3) `
        'The Foundation checkpoint was not created for all three VMs.'

    if ($createdFoundation) {
        $foundationRecord = [ordered]@{
            schemaVersion = 1
            lab = '03-ad-security-baseline'
            checkpointName = 'Foundation'
            createdAtUtc = [DateTime]::UtcNow.ToString('o')
            learnerStateInitiallyAbsent = $true
            schemaAttributesInitiallyPresent = @($dcState.LapsSchemaAttributes)
            virtualMachines = @(
                foreach ($vmName in $expectedVmNames) {
                    $vm = Get-VM -Name $vmName
                    $snapshot = Get-VMSnapshot -VMName $vmName -Name 'Foundation'
                    [ordered]@{
                        name = $vmName
                        vmId = [string]$vm.Id
                        checkpointId = [string]$snapshot.Id
                    }
                }
            )
        }
        Write-Lab03Json -InputObject $foundationRecord -Path $foundationPath
    } else {
        Assert-FoundationCondition (
            Test-Path -LiteralPath $foundationPath -PathType Leaf
        ) 'Foundation checkpoints exist without their authentication record.'
        $foundationRecord = Get-Content -LiteralPath $foundationPath -Raw |
            ConvertFrom-Json
        Assert-FoundationCondition (
            $foundationRecord.schemaVersion -eq 1 -and
            $foundationRecord.lab -eq '03-ad-security-baseline' -and
            $foundationRecord.checkpointName -eq 'Foundation' -and
            [bool]$foundationRecord.learnerStateInitiallyAbsent
        ) 'The existing Foundation authentication record is invalid.'
        foreach ($vmName in $expectedVmNames) {
            $vm = Get-VM -Name $vmName
            $snapshot = Get-VMSnapshot -VMName $vmName -Name 'Foundation'
            $recordedVm = @($foundationRecord.virtualMachines | Where-Object {
                $_.name -eq $vmName
            })
            Assert-FoundationCondition (
                $recordedVm.Count -eq 1 -and
                [string]$recordedVm[0].vmId -eq [string]$vm.Id -and
                [string]$recordedVm[0].checkpointId -eq [string]$snapshot.Id
            ) "The existing Foundation identity does not match $vmName."
        }
    }

    Write-Host 'Lab 03 foundation is healthy and Windows LAPS remains learner-owned.' `
        -ForegroundColor Green
    Write-Host (
        'Next: .\tools\Lab.ps1 Session 03-ad-security-baseline'
    ) -ForegroundColor Cyan
} finally {
    foreach ($session in @($sessions.Values)) {
        if ($session) {
            Remove-PSSession -Session $session -ErrorAction SilentlyContinue
        }
    }
    $credential = $null
}
