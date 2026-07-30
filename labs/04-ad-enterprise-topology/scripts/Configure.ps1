#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')
$RunPath = Assert-Lab04RunPath -RunPath $RunPath

if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
    throw 'The Hyper-V PowerShell module is required for Lab 04 foundation setup.'
}

$definition = Get-Lab04Definition -RunPath $RunPath
$prefix = [string]$definition.Prefix
$expectedVmNames = @(
    ($prefix + 'DC')
    ($prefix + 'Management')
    ($prefix + 'DC02')
    ($prefix + 'RODC01')
)
$credential = Get-Lab04DomainCredential -RunPath $RunPath `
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
    Assert-FoundationCondition ($vms.Count -eq 4) `
        'Lab 04 requires exactly DC, Management, DC02, and RODC01.'
    foreach ($vm in $vms) {
        if ($vm.State -ne 'Running') {
            Start-VM -VM $vm -ErrorAction Stop | Out-Null
        }
    }

    foreach ($shortName in 'DC', 'Management', 'DC02', 'RODC01') {
        $vmName = $prefix + $shortName
        $session = New-Lab04VmSession -VMName $vmName -Credential $credential
        Assert-Lab04AdministratorSession -Session $session `
            -ExpectedIdentity $credential.UserName
        $sessions[$shortName] = $session
    }

    Write-Host 'Installing prerequisite administration tools on Management...' `
        -ForegroundColor Cyan
    Invoke-Command -Session $sessions.Management `
        -FilePath (Join-Path $PSScriptRoot 'guest\Install-ManagementTools.ps1') |
        Out-Null

    # These static addresses deliberately occupy the upper half of MSLab's
    # flat /24. The learner later maps the two /25 address ranges to AD sites.
    # No AD site, subnet, site link, or domain-controller role is created here.
    Write-Host 'Applying stable prerequisite addresses to the two candidate servers...' `
        -ForegroundColor Cyan
    $networkScript = Join-Path $PSScriptRoot 'guest\Set-CandidateNetworking.ps1'
    Invoke-Command -Session $sessions.DC02 -FilePath $networkScript `
        -ArgumentList @('10.0.0.130', '10.0.0.1', '10.0.0.1') | Out-Null
    Invoke-Command -Session $sessions.RODC01 -FilePath $networkScript `
        -ArgumentList @('10.0.0.131', '10.0.0.1', '10.0.0.1') | Out-Null

    Invoke-Command -Session $sessions.DC -ScriptBlock {
        $scopeId = '10.0.0.0'
        $internalInterface = Get-NetIPAddress -IPAddress '10.0.0.1' `
            -AddressFamily IPv4 -ErrorAction Stop
        Get-DnsClient | Where-Object {
            $_.InterfaceIndex -ne $internalInterface.InterfaceIndex -and
            $_.InterfaceAlias -ne 'Loopback Pseudo-Interface 1'
        } | Set-DnsClient -RegisterThisConnectionsAddress $false

        $dcRecords = @(
            Get-DnsServerResourceRecord -ZoneName 'corp.contoso.com' `
                -Name 'DC' -RRType A -ErrorAction SilentlyContinue
        )
        foreach ($record in @($dcRecords | Where-Object {
                [string]$_.RecordData.IPv4Address -ne '10.0.0.1'
            })) {
            Remove-DnsServerResourceRecord -ZoneName 'corp.contoso.com' `
                -InputObject $record -Force
        }
        if (-not @($dcRecords | Where-Object {
                [string]$_.RecordData.IPv4Address -eq '10.0.0.1'
            })) {
            Add-DnsServerResourceRecordA -ZoneName 'corp.contoso.com' `
                -Name 'DC' -IPv4Address '10.0.0.1'
        }

        $existingExclusions = @(Get-DhcpServerv4ExclusionRange -ScopeId $scopeId)
        if (-not @($existingExclusions | Where-Object {
                [string]$_.StartRange -eq '10.0.0.128' -and
                [string]$_.EndRange -eq '10.0.0.191'
            })) {
            Add-DhcpServerv4ExclusionRange -ScopeId $scopeId `
                -StartRange '10.0.0.128' -EndRange '10.0.0.191'
        }

        foreach ($entry in @(
            @{ Name = 'DC02'; Address = '10.0.0.130' }
            @{ Name = 'RODC01'; Address = '10.0.0.131' }
        )) {
            $records = @(
                Get-DnsServerResourceRecord -ZoneName 'corp.contoso.com' `
                    -Name $entry.Name -RRType A -ErrorAction SilentlyContinue
            )
            foreach ($record in @($records | Where-Object {
                    [string]$_.RecordData.IPv4Address -ne $entry.Address
                })) {
                Remove-DnsServerResourceRecord -ZoneName 'corp.contoso.com' `
                    -InputObject $record -Force
            }
            if (-not @($records | Where-Object {
                    [string]$_.RecordData.IPv4Address -eq $entry.Address
                })) {
                Add-DnsServerResourceRecordA -ZoneName 'corp.contoso.com' `
                    -Name $entry.Name -IPv4Address $entry.Address
            }
        }
    }

    foreach ($candidateSession in @($sessions.DC02, $sessions.RODC01)) {
        Invoke-Command -Session $candidateSession -ScriptBlock {
            Clear-DnsClientCache
            & "$env:SystemRoot\System32\nltest.exe" `
                '/dsgetdc:corp.contoso.com' '/force' | Out-Null
        }
    }

    $stateScript = Join-Path $PSScriptRoot 'guest\Get-FoundationState.ps1'
    $domainName = [string]$definition.DomainName
    $dcFqdn = "DC.$domainName"
    $dcState = Invoke-Command -Session $sessions.DC -FilePath $stateScript `
        -ArgumentList @('DC', $domainName, $dcFqdn, '10.0.0.1')
    $managementState = Invoke-Command -Session $sessions.Management -FilePath $stateScript `
        -ArgumentList @('Management', $domainName, $dcFqdn, '')
    $dc02State = Invoke-Command -Session $sessions.DC02 -FilePath $stateScript `
        -ArgumentList @('Candidate', $domainName, $dcFqdn, '10.0.0.130')
    $rodcState = Invoke-Command -Session $sessions.RODC01 -FilePath $stateScript `
        -ArgumentList @('Candidate', $domainName, $dcFqdn, '10.0.0.131')

    foreach ($state in @($dcState, $managementState, $dc02State, $rodcState)) {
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
        Assert-FoundationCondition ($state.WinRMStatus -eq 'Running') `
            "WinRM is not running on $($state.ComputerName)."
    }

    Assert-FoundationCondition ($dcState.ComputerName -ieq 'DC') `
        'The domain controller has the wrong computer name.'
    Assert-FoundationCondition ($managementState.ComputerName -ieq 'Management') `
        'The management server has the wrong computer name.'
    Assert-FoundationCondition ($dc02State.ComputerName -ieq 'DC02') `
        'The writable-DC candidate has the wrong computer name.'
    Assert-FoundationCondition ($rodcState.ComputerName -ieq 'RODC01') `
        'The RODC candidate has the wrong computer name.'
    Assert-FoundationCondition ([bool]$dcState.DnsZoneReady) `
        'The AD-integrated DNS zone is unavailable.'
    Assert-FoundationCondition (@($dcState.DhcpScopes | Where-Object {
        $_.State -eq 'Active'
    }).Count -ge 1) 'No active DHCP scope is available.'
    Assert-FoundationCondition (@($dcState.Services | Where-Object {
        $_.Status -ne 'Running'
    }).Count -eq 0) 'A required domain service is not running.'
    Assert-FoundationCondition ($dcState.DcdiagExitCode -eq 0) `
        'The initial domain controller failed the focused dcdiag baseline.'
    Assert-FoundationCondition (@($managementState.MissingFeatures).Count -eq 0) `
        'Management is missing a required Windows feature.'
    Assert-FoundationCondition (@($managementState.MissingCommands).Count -eq 0) `
        'Management is missing a required administration cmdlet.'
    Assert-FoundationCondition (@($managementState.DcPorts | Where-Object {
        -not $_.Reachable
    }).Count -eq 0) 'Management cannot reach every required AD service port.'
    Assert-FoundationCondition (@($managementState.CandidateWinRM | Where-Object {
        -not $_.Reachable
    }).Count -eq 0) 'Management cannot reach both candidates over Kerberos WinRM.'

    foreach ($candidate in @($dc02State, $rodcState)) {
        Assert-FoundationCondition ([bool]$candidate.ExpectedIPv4Present) `
            "$($candidate.ComputerName) does not have its documented static IPv4 address."
        Assert-FoundationCondition (
            @($candidate.IPv4DnsServers).Count -eq 1 -and
            @($candidate.IPv4DnsServers)[0] -eq '10.0.0.1'
        ) "$($candidate.ComputerName) is not using only DC for IPv4 DNS."
        Assert-FoundationCondition (-not [bool]$candidate.IsDomainController) `
            "$($candidate.ComputerName) is already a domain controller."
        Assert-FoundationCondition (-not [bool]$candidate.AdDsRoleInstalled) `
            "$($candidate.ComputerName) already has the learner-owned AD DS role."
        Assert-FoundationCondition (-not [bool]$candidate.NtdsServicePresent) `
            "$($candidate.ComputerName) already has an NTDS service."
    }

    # The checkpoint is permitted only while every Lab 04 lesson outcome is
    # absent. These checks report unexpected state; they never remove it.
    Assert-FoundationCondition (@($dcState.DomainControllers).Count -eq 1) `
        'The learner-owned additional domain controllers already exist.'
    Assert-FoundationCondition ($dcState.LabSiteCount -eq 0) `
        'A learner-owned HQ or Branch site already exists.'
    Assert-FoundationCondition ($dcState.LabSubnetCount -eq 0) `
        'A learner-owned Lab 04 subnet object already exists.'
    Assert-FoundationCondition ($dcState.LabSiteLinkCount -eq 0) `
        'The learner-owned HQ-Branch site link already exists.'
    Assert-FoundationCondition ($dcState.KdsRootKeyCount -eq 0) `
        'A learner-owned KDS root key already exists.'
    Assert-FoundationCondition ($dcState.GmsaCount -eq 0) `
        'The learner-owned gmsaTopology account already exists.'
    Assert-FoundationCondition ($dcState.TimeGpoCount -eq 0) `
        'The learner-owned PDC time GPO already exists.'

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
    if ($existingSnapshots.Count -notin 0, 4) {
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

    Assert-FoundationCondition ($existingSnapshots.Count -eq 4) `
        'The Foundation checkpoint was not created for all four VMs.'

    if ($createdFoundation) {
        $foundationRecord = [ordered]@{
            schemaVersion = 1
            lab = '04-ad-enterprise-topology'
            checkpointName = 'Foundation'
            createdAtUtc = [DateTime]::UtcNow.ToString('o')
            learnerStateInitiallyAbsent = $true
            candidateAddresses = [ordered]@{
                DC02 = '10.0.0.130'
                RODC01 = '10.0.0.131'
            }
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
        Write-Lab04Json -InputObject $foundationRecord -Path $foundationPath
    } else {
        Assert-FoundationCondition (
            Test-Path -LiteralPath $foundationPath -PathType Leaf
        ) 'Foundation checkpoints exist without their authentication record.'
        $foundationRecord = Get-Content -LiteralPath $foundationPath -Raw |
            ConvertFrom-Json
        Assert-FoundationCondition (
            $foundationRecord.schemaVersion -eq 1 -and
            $foundationRecord.lab -eq '04-ad-enterprise-topology' -and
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

    Write-Host (
        'Lab 04 foundation is healthy; DC promotion, sites, replication design, ' +
        'FSMO/GC placement, time policy, gMSA, RODC, and cleanup remain learner-owned.'
    ) -ForegroundColor Green
    Write-Host (
        'Next: .\tools\Lab.ps1 Session 04-ad-enterprise-topology'
    ) -ForegroundColor Cyan
} finally {
    foreach ($session in @($sessions.Values)) {
        if ($session) {
            Remove-PSSession -Session $session -ErrorAction SilentlyContinue
        }
    }
    $credential = $null
}
