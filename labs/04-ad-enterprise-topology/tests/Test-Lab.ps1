#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptsRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scriptsRoot 'Common.ps1')
$RunPath = Assert-Lab04RunPath -RunPath $RunPath

function Assert-Observed {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not $Condition) { throw $Message }
}

$definition = Get-Lab04Definition -RunPath $RunPath
$prefix = [string]$definition.Prefix
$expected = [ordered]@{
    DC = $prefix + 'DC'
    Management = $prefix + 'Management'
    DC02 = $prefix + 'DC02'
    RODC01 = $prefix + 'RODC01'
}
$foundationPath = Join-Path $RunPath '.lab-foundation.json'
Assert-Observed (Test-Path -LiteralPath $foundationPath -PathType Leaf) `
    'The authenticated Foundation checkpoint record is missing.'
$foundation = Get-Content -LiteralPath $foundationPath -Raw | ConvertFrom-Json
Assert-Observed ($foundation.schemaVersion -eq 1 -and
    $foundation.lab -eq '04-ad-enterprise-topology' -and
    $foundation.checkpointName -eq 'Foundation') `
    'The reset checkpoint record is invalid.'
Assert-Observed ([bool]$foundation.learnerStateInitiallyAbsent) `
    'Foundation was not recorded after proving learner-owned topology state was absent.'

foreach ($entry in $expected.GetEnumerator()) {
    $vm = Get-VM -Name $entry.Value -ErrorAction Stop
    Assert-Observed ($vm.State -eq 'Running') "$($entry.Key) is not running."
    $recordedVm = @($foundation.virtualMachines | Where-Object {
        $_.name -eq $entry.Value
    })
    Assert-Observed ($recordedVm.Count -eq 1 -and
        [string]$recordedVm[0].vmId -eq [string]$vm.Id) `
        "$($entry.Key) does not match the recorded Foundation VM identity."
    $snapshot = @(Get-VMSnapshot -VMName $entry.Value -Name 'Foundation' `
        -ErrorAction Stop)
    Assert-Observed ($snapshot.Count -eq 1 -and
        [string]$snapshot[0].Id -eq [string]$recordedVm[0].checkpointId) `
        "$($entry.Key) does not have the authenticated Foundation checkpoint."
}

$credential = Get-Lab04DomainCredential -RunPath $RunPath `
    -UserName ([string]$definition.DomainAdminName)
$sessions = @{}
try {
    foreach ($entry in $expected.GetEnumerator()) {
        $session = New-Lab04VmSession -VMName $entry.Value -Credential $credential
        Assert-Lab04AdministratorSession -Session $session `
            -ExpectedIdentity $credential.UserName
        $sessions[$entry.Key] = $session
    }

    $stateScript = Join-Path $scriptsRoot 'guest\Get-FoundationState.ps1'
    $domainName = [string]$definition.DomainName
    $dcFqdn = "DC.$domainName"
    $dc = Invoke-Command -Session $sessions.DC -FilePath $stateScript `
        -ArgumentList @('DC', $domainName, $dcFqdn, '10.0.0.1')
    $management = Invoke-Command -Session $sessions.Management -FilePath $stateScript `
        -ArgumentList @('Management', $domainName, $dcFqdn, '')
    $dc02 = Invoke-Command -Session $sessions.DC02 -FilePath $stateScript `
        -ArgumentList @('Candidate', $domainName, $dcFqdn, '10.0.0.130')
    $rodc01 = Invoke-Command -Session $sessions.RODC01 -FilePath $stateScript `
        -ArgumentList @('Candidate', $domainName, $dcFqdn, '10.0.0.131')

    foreach ($state in @($dc, $management, $dc02, $rodc01)) {
        Assert-Observed ([bool]$state.PartOfDomain -and $state.Domain -ieq $domainName) `
            "$($state.ComputerName) is not joined to $domainName."
        Assert-Observed ([bool]$state.DcLocatorReady) `
            "$($state.ComputerName) cannot locate a domain controller."
        Assert-Observed ([bool]$state.SecureChannel) `
            "$($state.ComputerName) has an unhealthy secure channel."
        Assert-Observed ([bool]$state.SysvolReady) `
            "$($state.ComputerName) cannot read SYSVOL."
        Assert-Observed ($state.WinRMStatus -eq 'Running') `
            "WinRM is not running on $($state.ComputerName)."
    }

    Assert-Observed ([bool]$dc.DnsZoneReady) `
        'The AD-integrated DNS zone is unhealthy.'
    Assert-Observed (@($dc.DhcpScopes | Where-Object {
        $_.State -eq 'Active'
    }).Count -ge 1) 'The DC has no active DHCP scope.'
    Assert-Observed (@($dc.Services | Where-Object {
        $_.Status -ne 'Running'
    }).Count -eq 0) 'A required AD/DNS/DHCP service is not running on DC.'
    Assert-Observed ($dc.DcdiagExitCode -eq 0) `
        'DC failed the focused read-only dcdiag baseline.'
    Assert-Observed (@($management.MissingFeatures).Count -eq 0) `
        'Management is missing prerequisite administration features.'
    Assert-Observed (@($management.MissingCommands).Count -eq 0) `
        'Management is missing prerequisite administration cmdlets.'
    Assert-Observed (@($management.DcPorts | Where-Object {
        -not $_.Reachable
    }).Count -eq 0) 'Management cannot reach all required DC ports.'
    Assert-Observed (@($management.CandidateWinRM | Where-Object {
        -not $_.Reachable
    }).Count -eq 0) 'Management cannot reach both candidates over Kerberos WinRM.'
    Assert-Observed ([bool]$dc02.ExpectedIPv4Present) `
        'DC02 does not have its stable 10.0.0.130 address.'
    Assert-Observed ([bool]$rodc01.ExpectedIPv4Present) `
        'RODC01 does not have its stable 10.0.0.131 address.'

    $controllerNames = @($dc.DomainControllers | ForEach-Object {
        [string]$_.Name
    })
    $dc02Directory = @($dc.DomainControllers | Where-Object Name -eq 'DC02')
    $rodcDirectory = @($dc.DomainControllers | Where-Object Name -eq 'RODC01')
    $cleanStart = (
        @($dc.DomainControllers).Count -eq 1 -and
        -not [bool]$dc02.IsDomainController -and
        -not [bool]$dc02.AdDsRoleInstalled -and
        -not [bool]$dc02.NtdsServicePresent -and
        -not [bool]$rodc01.IsDomainController -and
        -not [bool]$rodc01.AdDsRoleInstalled -and
        -not [bool]$rodc01.NtdsServicePresent -and
        $dc.LabSiteCount -eq 0 -and
        $dc.LabSubnetCount -eq 0 -and
        $dc.LabSiteLinkCount -eq 0 -and
        $dc.KdsRootKeyCount -eq 0 -and
        $dc.GmsaCount -eq 0 -and
        $dc.TimeGpoCount -eq 0
    )

    $controllersReady = (
        @($dc.DomainControllers).Count -eq 3 -and
        'DC' -in $controllerNames -and
        $dc02Directory.Count -eq 1 -and
        -not [bool]$dc02Directory[0].IsReadOnly -and
        $rodcDirectory.Count -eq 1 -and
        [bool]$rodcDirectory[0].IsReadOnly -and
        [bool]$dc02.IsDomainController -and
        [bool]$rodc01.IsDomainController
    )
    $sitesReady = (
        'HQ' -in @($dc.Sites) -and
        'Branch' -in @($dc.Sites) -and
        $dc.LabSiteCount -eq 2
    )
    $hqSubnet = @($dc.Subnets | Where-Object Name -eq '10.0.0.0/25')
    $branchSubnet = @($dc.Subnets | Where-Object Name -eq '10.0.0.128/25')
    $subnetsReady = (
        $hqSubnet.Count -eq 1 -and
        [string]$hqSubnet[0].Site -match '(?i)CN=HQ,' -and
        $branchSubnet.Count -eq 1 -and
        [string]$branchSubnet[0].Site -match '(?i)CN=Branch,'
    )
    $link = @($dc.SiteLinks | Where-Object Name -eq 'HQ-Branch')
    $siteLinkReady = (
        $link.Count -eq 1 -and
        $link[0].Cost -eq 100 -and
        $link[0].ReplicationFrequencyInMinutes -eq 15 -and
        (@($link[0].SitesIncluded) -join '|') -match '(?i)CN=HQ,' -and
        (@($link[0].SitesIncluded) -join '|') -match '(?i)CN=Branch,'
    )
    $sitePlacementReady = (
        @($dc.DomainControllers | Where-Object {
            $_.Name -eq 'DC' -and $_.Site -eq 'HQ'
        }).Count -eq 1 -and
        @($dc.DomainControllers | Where-Object {
            $_.Name -eq 'DC02' -and $_.Site -eq 'Branch'
        }).Count -eq 1 -and
        @($dc.DomainControllers | Where-Object {
            $_.Name -eq 'RODC01' -and $_.Site -eq 'Branch'
        }).Count -eq 1
    )
    $replicationReady = (
        @($dc.ReplicationPartners).Count -gt 0 -and
        $dc.ReplicationFailureCount -eq 0
    )
    $gcPlacementReady = (
        @($dc.DomainControllers | Where-Object {
            $_.Name -eq 'DC' -and $_.IsGlobalCatalog
        }).Count -eq 1 -and
        @($dc.DomainControllers | Where-Object {
            $_.Name -eq 'DC02' -and $_.IsGlobalCatalog
        }).Count -eq 1 -and
        @($dc.DomainControllers | Where-Object {
            $_.Name -eq 'RODC01' -and $_.IsGlobalCatalog
        }).Count -eq 1
    )
    $fsmoHolders = @(
        $dc.PDCEmulator,
        $dc.RIDMaster,
        $dc.InfrastructureMaster,
        $dc.SchemaMaster,
        $dc.DomainNamingMaster
    ) | ForEach-Object { ([string]$_ -split '\.')[0].ToUpperInvariant() }
    $fsmoPlacementReady = @($fsmoHolders | Where-Object {
        $_ -notin 'DC', 'DC02'
    }).Count -eq 0
    $gmsaReady = (
        $dc.KdsRootKeyCount -ge 1 -and
        $dc.GmsaCount -eq 1 -and
        [bool]$management.GmsaUsable
    )
    $timeReady = $dc.TimeGpoCount -eq 1
    $configured = (
        $controllersReady -and
        $sitesReady -and
        $subnetsReady -and
        $siteLinkReady -and
        $sitePlacementReady -and
        $replicationReady -and
        $gcPlacementReady -and
        $fsmoPlacementReady -and
        $gmsaReady -and
        $timeReady
    )
    $topologyPresent = (
        $controllersReady -and
        $sitesReady -and
        $subnetsReady -and
        $siteLinkReady -and
        $sitePlacementReady
    )

    Write-Host 'Foundation health: PASS' -ForegroundColor Green
    Write-Host "Domain controllers observed: $(@($dc.DomainControllers).Count)"
    Write-Host "Writable DC02 observed: $($dc02Directory.Count -eq 1 -and -not [bool]$dc02Directory[0].IsReadOnly)"
    Write-Host "RODC01 observed as read-only: $($rodcDirectory.Count -eq 1 -and [bool]$rodcDirectory[0].IsReadOnly)"
    Write-Host "HQ and Branch sites ready: $sitesReady"
    Write-Host "HQ and Branch subnet mappings ready: $subnetsReady"
    Write-Host "HQ-Branch site link ready: $siteLinkReady"
    Write-Host "Domain-controller site placement ready: $sitePlacementReady"
    Write-Host "Replication partner failures: $($dc.ReplicationFailureCount)"
    Write-Host "GC placement ready: $gcPlacementReady"
    Write-Host "FSMO roles held only by writable DCs: $fsmoPlacementReady"
    Write-Host "KDS root key count: $($dc.KdsRootKeyCount)"
    Write-Host "gmsaTopology usable on Management: $([bool]$management.GmsaUsable)"
    Write-Host "PDC time GPO present: $timeReady"
    Write-Host "DC focused dcdiag exit code: $($dc.DcdiagExitCode)"

    if ($cleanStart) {
        Write-Host (
            'Learner state: CLEAN START. The candidates remain member servers, ' +
            'and no Lab 04 sites, subnets, site link, KDS key, gMSA, or time GPO was observed.'
        ) -ForegroundColor Green
    } elseif ($configured) {
        Write-Host (
            'Learner state: CONFIGURED. Writable/RODC placement, sites, subnets, ' +
            'site link, replication, GC/FSMO safety, gMSA, and time-policy evidence agree.'
        ) -ForegroundColor Green
    } elseif ($topologyPresent -and -not $replicationReady) {
        Write-Host (
            'Learner state: BROKEN - REPLICATION. Topology objects are present, ' +
            'but replication partner metadata reports a failure. Diagnose before changing design.'
        ) -ForegroundColor Yellow
        throw 'Lab 04 replication is unhealthy; observation changed nothing.'
    } else {
        $missing = @()
        if (-not $controllersReady) { $missing += 'writable DC and RODC' }
        if (-not $sitesReady) { $missing += 'HQ/Branch sites' }
        if (-not $subnetsReady) { $missing += 'subnet mappings' }
        if (-not $siteLinkReady) { $missing += 'HQ-Branch link properties' }
        if (-not $sitePlacementReady) { $missing += 'DC site placement' }
        if (-not $replicationReady) { $missing += 'healthy replication evidence' }
        if (-not $gcPlacementReady) { $missing += 'GC placement' }
        if (-not $fsmoPlacementReady) { $missing += 'writable FSMO placement' }
        if (-not $gmsaReady) { $missing += 'usable gMSA' }
        if (-not $timeReady) { $missing += 'PDC time GPO' }
        Write-Host (
            'Learner state: INCOMPLETE. Missing or inconsistent evidence: ' +
            ($missing -join ', ') + '. The test changed nothing.'
        ) -ForegroundColor Yellow
        throw 'Lab 04 learner outcome is incomplete or inconsistent.'
    }
} finally {
    foreach ($session in @($sessions.Values)) {
        if ($session) {
            Remove-PSSession -Session $session -ErrorAction SilentlyContinue
        }
    }
    $credential = $null
}
