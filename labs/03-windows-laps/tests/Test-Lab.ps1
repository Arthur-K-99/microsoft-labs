#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptsRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
. (Join-Path $scriptsRoot 'Common.ps1')
$RunPath = Assert-Lab03RunPath -RunPath $RunPath

function Assert-Observed {
    param(
        [Parameter(Mandatory)][bool]$Condition,
        [Parameter(Mandatory)][string]$Message
    )
    if (-not $Condition) { throw $Message }
}

function Get-ObservedMapValue {
    param(
        [AllowNull()]$Map,
        [Parameter(Mandatory)][string]$Name
    )
    if ($null -eq $Map) { return $null }
    if ($Map -is [Collections.IDictionary]) {
        return $Map[$Name]
    }
    $property = $Map.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Get-ObservedMapCount {
    param([AllowNull()]$Map)
    if ($null -eq $Map) { return 0 }
    if ($Map -is [Collections.IDictionary]) { return $Map.Count }
    return @(
        $Map.PSObject.Properties | Where-Object {
            $_.Name -notin 'PSComputerName', 'RunspaceId', 'PSShowComputerName'
        }
    ).Count
}

function Test-ObservedPolicy {
    param(
        [AllowNull()]$Values,
        [Parameter(Mandatory)][Collections.IDictionary]$Expected
    )
    foreach ($entry in $Expected.GetEnumerator()) {
        if ([string](Get-ObservedMapValue -Map $Values -Name $entry.Key) -cne
            [string]$entry.Value) {
            return $false
        }
    }
    return $true
}

$definition = Get-Lab03Definition -RunPath $RunPath
$prefix = [string]$definition.Prefix
$expected = [ordered]@{
    DC = $prefix + 'DC'
    Management = $prefix + 'Management'
    Client01 = $prefix + 'Client01'
}
$foundationPath = Join-Path $RunPath '.lab-foundation.json'
Assert-Observed (Test-Path -LiteralPath $foundationPath -PathType Leaf) `
    'The authenticated Foundation checkpoint record is missing.'
$foundation = Get-Content -LiteralPath $foundationPath -Raw | ConvertFrom-Json
Assert-Observed ($foundation.checkpointName -eq 'Foundation') `
    'The reset checkpoint record does not name Foundation.'
Assert-Observed ([bool]$foundation.learnerStateInitiallyAbsent) `
    'Foundation was not recorded after proving that learner-owned LAPS state was absent.'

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

$credential = Get-Lab03DomainCredential -RunPath $RunPath `
    -UserName ([string]$definition.DomainAdminName)
$sessions = @{}
try {
    foreach ($entry in $expected.GetEnumerator()) {
        $session = New-Lab03VmSession -VMName $entry.Value -Credential $credential
        Assert-Lab03AdministratorSession -Session $session `
            -ExpectedIdentity $credential.UserName
        $sessions[$entry.Key] = $session
    }

    $stateScript = Join-Path $scriptsRoot 'guest\Get-FoundationState.ps1'
    $domainName = [string]$definition.DomainName
    $dcFqdn = "DC.$domainName"
    $dc = Invoke-Command -Session $sessions.DC -FilePath $stateScript `
        -ArgumentList @('DC', $domainName, $dcFqdn)
    $management = Invoke-Command -Session $sessions.Management -FilePath $stateScript `
        -ArgumentList @('Management', $domainName, $dcFqdn)
    $client = Invoke-Command -Session $sessions.Client01 -FilePath $stateScript `
        -ArgumentList @('Client', $domainName, $dcFqdn)

    foreach ($state in @($dc, $management, $client)) {
        Assert-Observed ([bool]$state.PartOfDomain -and $state.Domain -ieq $domainName) `
            "$($state.ComputerName) is not joined to $domainName."
        Assert-Observed ([bool]$state.DcLocatorReady) `
            "$($state.ComputerName) cannot locate the domain controller."
        Assert-Observed ([bool]$state.SecureChannel) `
            "$($state.ComputerName) has an unhealthy secure channel."
        Assert-Observed ([bool]$state.SysvolReady) `
            "$($state.ComputerName) cannot read SYSVOL."
    }

    $dcAddress = @($dc.IPv4Addresses | Where-Object {
        $_ -notlike '127.*'
    })[0]
    Assert-Observed (-not [string]::IsNullOrWhiteSpace([string]$dcAddress)) `
        'The domain controller has no usable IPv4 address.'
    foreach ($member in @($management, $client)) {
        Assert-Observed (@($member.IPv4DnsServers).Count -eq 1 -and
            @($member.IPv4DnsServers)[0] -eq $dcAddress) `
            "$($member.ComputerName) is not using only the DC for IPv4 DNS."
    }

    Assert-Observed ([bool]$dc.DnsZoneReady) 'The AD-integrated DNS zone is unhealthy.'
    Assert-Observed (@($dc.DhcpScopes | Where-Object {
        $_.State -eq 'Active'
    }).Count -ge 1) 'The DC has no active DHCP scope.'
    Assert-Observed (@($dc.Services | Where-Object {
        $_.Status -ne 'Running'
    }).Count -eq 0) 'A required AD/DNS/DHCP service is not running.'
    Assert-Observed (@($management.MissingFeatures).Count -eq 0) `
        'Management is missing prerequisite administration features.'
    Assert-Observed (@($management.MissingCommands).Count -eq 0) `
        'Management is missing prerequisite administration cmdlets.'
    Assert-Observed (@($management.DcPorts | Where-Object {
        -not $_.Reachable
    }).Count -eq 0) 'Management cannot reach all required DC ports.'
    Assert-Observed ([bool]$management.ClientWinRMReady) `
        'Management cannot reach Client01 over Kerberos WinRM.'
    Assert-Observed ($client.WinRMStatus -eq 'Running') `
        'Client01 WinRM is not running.'

    $passwordAttribute = Get-ObservedMapValue -Map $dc.ClientLapsProperties `
        -Name 'msLAPS-EncryptedPassword'
    if ([string]::IsNullOrWhiteSpace([string]$passwordAttribute)) {
        $passwordAttribute = Get-ObservedMapValue -Map $dc.ClientLapsProperties `
            -Name 'msLAPS-Password'
    }
    $expirationAttribute = Get-ObservedMapValue -Map $dc.ClientLapsProperties `
        -Name 'msLAPS-PasswordExpirationTime'
    $backedUpValues = @(
        @(
            $passwordAttribute,
            $expirationAttribute
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }
    )

    $startingState = (
        $dc.LapsOuCount -eq 0 -and
        $dc.LapsGroupCount -eq 0 -and
        $dc.LapsGpoCount -eq 0 -and
        -not [bool]$dc.LapsDelegationPresent -and
        -not [bool]$dc.LapsGpoLinked -and
        (Get-ObservedMapCount -Map $dc.LapsGpoPolicyValues) -eq 0 -and
        (Get-ObservedMapCount -Map $client.LapsPolicyValues) -eq 0 -and
        $backedUpValues.Count -eq 0
    )

    $requiredSchema = @(
        'msLAPS-Password',
        'msLAPS-EncryptedPassword',
        'msLAPS-PasswordExpirationTime'
    )
    $schemaReady = @(
        $requiredSchema | Where-Object {
            $_ -notin @($dc.LapsSchemaAttributes)
        }
    ).Count -eq 0
    $ouReady = $dc.LapsOuCount -eq 1
    $groupNames = @($dc.LapsGroups | ForEach-Object {
        [string]$_.SamAccountName
    })
    $groupsReady = (
        $dc.LapsGroupCount -eq 2 -and
        'GG-LAPS-Readers' -in $groupNames -and
        'GG-LAPS-Resetters' -in $groupNames
    )
    $delegationText = @($dc.LapsDelegationIdentities) -join '|'
    $extendedRightsText = @($dc.LapsExtendedRightHolders) -join '|'
    $delegationReady = (
        [bool]$dc.LapsDelegationPresent -and
        $delegationText -match 'SELF' -and
        $delegationText -match 'GG-LAPS-Readers' -and
        $delegationText -match 'GG-LAPS-Resetters' -and
        $extendedRightsText -match 'GG-LAPS-Readers'
    )
    $expectedPolicy = [ordered]@{
        BackupDirectory = '2'
        PasswordAgeDays = '1'
        PasswordComplexity = '4'
        PasswordLength = '16'
        ADPasswordEncryptionEnabled = '1'
        ADPasswordEncryptionPrincipal = (
            "$($dc.DomainNetBIOSName)\GG-LAPS-Readers"
        )
    }
    $gpoPolicyReady = Test-ObservedPolicy `
        -Values $dc.LapsGpoPolicyValues -Expected $expectedPolicy
    $gpoReady = (
        $dc.LapsGpoCount -eq 1 -and
        [bool]$dc.LapsGpoLinked -and
        [bool]$dc.LapsGpoLinkEnabled -and
        $gpoPolicyReady
    )
    $clientPolicyReady = (
        (Test-ObservedPolicy -Values $client.LapsPolicyValues `
            -Expected $expectedPolicy) -and
        [bool]$client.LapsGpoApplied
    )
    $backupReady = (
        -not [string]::IsNullOrWhiteSpace([string]$passwordAttribute) -and
        -not [string]::IsNullOrWhiteSpace([string]$expirationAttribute)
    )
    $processingReady = 10018 -in @($client.LapsEventIds)
    $serverDesignReady = (
        $schemaReady -and
        $ouReady -and
        $groupsReady -and
        $delegationReady -and
        $gpoReady
    )
    $correctState = (
        $serverDesignReady -and
        [bool]$dc.ClientInLapsOu -and
        $clientPolicyReady -and
        [bool]$client.LocalAdministratorEnabled -and
        $backupReady -and
        $processingReady
    )
    $brokenScopeState = (
        $serverDesignReady -and
        -not [bool]$dc.ClientInLapsOu
    )

    Write-Host 'Foundation health: PASS' -ForegroundColor Green
    Write-Host (
        'Windows LAPS schema attributes present: {0}' -f
        (@($dc.LapsSchemaAttributes).Count)
    )
    Write-Host "LAPS Workstations OU present: $([bool]($dc.LapsOuCount -eq 1))"
    Write-Host "Reader/resetter groups present: $([bool]($dc.LapsGroupCount -eq 2))"
    Write-Host "MSLab03 LAPS GPO present: $([bool]($dc.LapsGpoCount -eq 1))"
    Write-Host "GPO linked and configured: $gpoReady"
    Write-Host "Required delegation observed: $delegationReady"
    Write-Host "Client01 in LAPS Workstations: $([bool]$dc.ClientInLapsOu)"
    Write-Host "Client01 reports the GPO applied: $([bool]$client.LapsGpoApplied)"
    Write-Host (
        'Client01 policy values observed: {0}' -f
        (Get-ObservedMapCount -Map $client.LapsPolicyValues)
    )
    Write-Host "Client01 backup is populated: $backupReady"
    Write-Host "Client01 successful backup event observed: $processingReady"
    Write-Host "Client01 LAPS operational events observed: $(@($client.LapsEvents).Count)"
    Write-Host (
        'Client01 built-in Administrator enabled: {0}' -f
        [bool]$client.LocalAdministratorEnabled
    )

    if ($startingState) {
        Write-Host (
            'Learner state: CLEAN START. No Lab 03 OU, groups, GPO, delegation, ' +
            'client policy, or password backup was observed.'
        ) -ForegroundColor Green
    } elseif ($correctState) {
        Write-Host (
            'Learner state: CORRECT. Schema, scope, delegation, encrypted ' +
            'policy, client application, backup, and success-event evidence agree.'
        ) -ForegroundColor Green
    } elseif ($brokenScopeState) {
        Write-Host (
            'Learner state: BROKEN - SCOPE. The design remains present, but ' +
            'Client01 is outside LAPS Workstations. Restore only its intended OU placement.'
        ) -ForegroundColor Yellow
        throw 'Lab 03 deliberate scope break is still present; observation changed nothing.'
    } else {
        $missing = @()
        if (-not $schemaReady) { $missing += 'schema' }
        if (-not $ouReady) { $missing += 'OU' }
        if (-not $groupsReady) { $missing += 'operator groups' }
        if (-not $delegationReady) { $missing += 'delegation' }
        if (-not $gpoReady) { $missing += 'GPO link/settings' }
        if (-not [bool]$dc.ClientInLapsOu) { $missing += 'Client01 OU scope' }
        if (-not $clientPolicyReady) { $missing += 'effective client policy' }
        if (-not [bool]$client.LocalAdministratorEnabled) {
            $missing += 'enabled managed local account'
        }
        if (-not $backupReady) { $missing += 'AD password backup' }
        if (-not $processingReady) { $missing += 'client success event' }
        Write-Host (
            'Learner state: INCOMPLETE. Missing or inconsistent evidence: ' +
            ($missing -join ', ') + '. The test changed nothing.'
        ) -ForegroundColor Yellow
        throw 'Lab 03 learner outcome is incomplete or inconsistent.'
    }
} finally {
    foreach ($session in @($sessions.Values)) {
        if ($session) {
            Remove-PSSession -Session $session -ErrorAction SilentlyContinue
        }
    }
    $credential = $null
}
