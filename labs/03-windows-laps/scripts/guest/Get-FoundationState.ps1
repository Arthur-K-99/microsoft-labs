#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('DC', 'Management', 'Client')]
    [string]$Role,
    [string]$DomainName = 'corp.contoso.com',
    [string]$DomainController = 'DC.corp.contoso.com'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$computerSystem = Get-CimInstance -ClassName Win32_ComputerSystem
$activeAdapters = @(
    Get-NetIPConfiguration |
        Where-Object {
            $_.NetAdapter -and
            $_.NetAdapter.Status -eq 'Up' -and
            @($_.IPv4Address | Where-Object {
                $_.IPAddress -notlike '169.254.*'
            }).Count -gt 0
        }
)
$dnsServers = @(
    $activeAdapters |
        ForEach-Object { @($_.DNSServer.ServerAddresses) } |
        Where-Object { $_ } |
        Sort-Object -Unique
)
$ipv4Addresses = @(
    $activeAdapters.IPv4Address.IPAddress |
        Where-Object { $_ -and $_ -notlike '169.254.*' } |
        Sort-Object -Unique
)
$ipv4DnsServers = @(
    foreach ($adapter in $activeAdapters) {
        @(
            Get-DnsClientServerAddress -InterfaceIndex $adapter.InterfaceIndex `
                -AddressFamily IPv4
        ).ServerAddresses
    }
) | Where-Object { $_ } | Sort-Object -Unique

$locatorOutput = @(& "$env:SystemRoot\System32\nltest.exe" "/dsgetdc:$DomainName" 2>&1)
$locatorExitCode = $LASTEXITCODE
$sysvolReady = Test-Path -LiteralPath "\\$DomainController\SYSVOL\$DomainName\Policies" `
    -PathType Container

$secureChannel = $true
if ($Role -ne 'DC') {
    try {
        $secureChannel = [bool](Test-ComputerSecureChannel -Server $DomainController)
    } catch {
        $secureChannel = $false
    }
}

$result = [ordered]@{
    Role = $Role
    ComputerName = [string]$computerSystem.Name
    Domain = [string]$computerSystem.Domain
    PartOfDomain = [bool]$computerSystem.PartOfDomain
    IPv4Addresses = $ipv4Addresses
    DnsServers = $dnsServers
    IPv4DnsServers = @($ipv4DnsServers)
    DcLocatorReady = ($locatorExitCode -eq 0)
    DcLocatorOutput = [string]($locatorOutput -join ' ')
    SecureChannel = $secureChannel
    SysvolReady = [bool]$sysvolReady
}

if ($Role -eq 'DC') {
    Import-Module ActiveDirectory
    Import-Module DnsServer
    Import-Module DhcpServer
    Import-Module GroupPolicy

    $domain = Get-ADDomain -Identity $DomainName
    $forest = Get-ADForest -Identity $DomainName
    $scope = @(Get-DhcpServerv4Scope)
    $requiredServices = @('ADWS', 'DNS', 'DHCPServer', 'KDC', 'Netlogon', 'NTDS')
    $serviceState = @(
        foreach ($serviceName in $requiredServices) {
            $service = Get-Service -Name $serviceName
            [PSCustomObject]@{
                Name = $serviceName
                Status = [string]$service.Status
            }
        }
    )
    $zone = Get-DnsServerZone -Name $DomainName
    $schemaBase = (Get-ADRootDSE).schemaNamingContext
    $lapsSchemaNames = @(
        'msLAPS-Password',
        'msLAPS-EncryptedPassword',
        'msLAPS-PasswordExpirationTime'
    )
    $lapsSchemaObjects = @(
        Get-ADObject -SearchBase $schemaBase -LDAPFilter (
            '(|' + (($lapsSchemaNames | ForEach-Object {
                "(lDAPDisplayName=$_)"
            }) -join '') + ')'
        ) -Properties lDAPDisplayName -ErrorAction SilentlyContinue
    )
    # Query by cn as well because lDAPDisplayName spelling varies by platform
    # servicing level. This is observation only; the lesson decides whether an
    # extension is needed.
    $lapsSchemaObjects += @(
        Get-ADObject -SearchBase $schemaBase -LDAPFilter (
            '(|' + (($lapsSchemaNames | ForEach-Object {
                "(cn=$($_ -replace '^msLAPS', 'ms-LAPS'))"
            }) -join '') + ')'
        ) -Properties lDAPDisplayName -ErrorAction SilentlyContinue
    )
    $schemaAttributes = @(
        $lapsSchemaObjects |
            ForEach-Object { [string]$_.lDAPDisplayName } |
            Where-Object { $_ } |
            Sort-Object -Unique
    )

    $lapsOuName = 'LAPS Workstations'
    $lapsOu = @(Get-ADOrganizationalUnit -LDAPFilter "(ou=$lapsOuName)" -SearchBase $domain.DistinguishedName)
    $lapsGroups = @(
        Get-ADGroup -LDAPFilter '(|(sAMAccountName=GG-LAPS-Readers)(sAMAccountName=GG-LAPS-Resetters))' `
            -SearchBase $domain.DistinguishedName -Properties SID
    )
    $lapsGroupDetails = @(
        $lapsGroups |
            Sort-Object SamAccountName |
            ForEach-Object {
                [PSCustomObject]@{
                    SamAccountName = [string]$_.SamAccountName
                    Sid = [string]$_.SID
                }
            }
    )
    $lapsGpos = @(
        Get-GPO -All |
            Where-Object { $_.DisplayName -eq 'MSLab03 - Windows LAPS' }
    )
    $lapsPolicyKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
    $gpoPolicyValues = [ordered]@{}
    if ($lapsGpos.Count -eq 1) {
        try {
            foreach ($setting in @(
                Get-GPRegistryValue -Name $lapsGpos[0].DisplayName `
                    -Key $lapsPolicyKey -ErrorAction Stop
            )) {
                $gpoPolicyValues[[string]$setting.ValueName] = [string]$setting.Value
            }
        } catch {
            # An existing but unconfigured GPO is learner progress, not a
            # foundation-observation failure.
        }
    }

    $client = Get-ADComputer -Identity 'Client01'
    $clientLapsProperties = [ordered]@{}
    foreach ($attribute in $schemaAttributes) {
        $freshClient = Get-ADComputer -Identity $client.DistinguishedName -Properties $attribute
        $clientLapsProperties[$attribute] = [string]$freshClient.$attribute
    }

    $delegationIdentities = @()
    $extendedRightHolders = @()
    $gpoLinked = $false
    $gpoLinkEnabled = $false
    if ($lapsOu.Count -eq 1) {
        # The AD provider expects AD:<distinguished-name>. A backslash after
        # AD: is interpreted relative to //RootDSE and does not resolve the OU.
        $rules = @((Get-Acl -Path ('AD:' + $lapsOu[0].DistinguishedName)).Access)
        $delegationIdentities = @(
            $rules |
                Where-Object { -not $_.IsInherited } |
                ForEach-Object { [string]$_.IdentityReference } |
                Sort-Object -Unique
        )
        try {
            $extendedRightHolders = @(
                Find-LapsADExtendedRights -Identity $lapsOu[0].DistinguishedName |
                    ForEach-Object { @($_.ExtendedRightHolders) } |
                    ForEach-Object { [string]$_ } |
                    Sort-Object -Unique
            )
        } catch {
            # Before schema extension there may be no LAPS extended rights to
            # resolve. The empty observation is the expected evidence.
        }
        $link = @(
            (Get-GPInheritance -Target $lapsOu[0].DistinguishedName).GpoLinks |
                Where-Object { $_.DisplayName -eq 'MSLab03 - Windows LAPS' }
        )
        $gpoLinked = $link.Count -eq 1
        if ($gpoLinked) {
            $gpoLinkEnabled = [bool]$link[0].Enabled
        }
    }
    $delegationPresent = @(
        $delegationIdentities | Where-Object {
            $_ -match 'SELF|GG-LAPS-(Readers|Resetters)'
        }
    ).Count -gt 0

    $result.DomainDistinguishedName = [string]$domain.DistinguishedName
    $result.DomainNetBIOSName = [string]$domain.NetBIOSName
    $result.ForestName = [string]$forest.Name
    $result.DnsZoneReady = [bool]$zone.IsDsIntegrated
    $result.DhcpScopes = @($scope | ForEach-Object {
        [PSCustomObject]@{
            ScopeId = [string]$_.ScopeId
            State = [string]$_.State
        }
    })
    $result.Services = $serviceState
    $result.LapsSchemaAttributes = $schemaAttributes
    $result.LapsOuCount = $lapsOu.Count
    $result.LapsGroupCount = $lapsGroups.Count
    $result.LapsGroups = $lapsGroupDetails
    $result.LapsGpoCount = $lapsGpos.Count
    $result.LapsGpoLinked = $gpoLinked
    $result.LapsGpoLinkEnabled = $gpoLinkEnabled
    $result.LapsGpoPolicyValues = $gpoPolicyValues
    $result.LapsDelegationPresent = $delegationPresent
    $result.LapsDelegationIdentities = $delegationIdentities
    $result.LapsExtendedRightHolders = $extendedRightHolders
    $result.ClientDistinguishedName = [string]$client.DistinguishedName
    $result.ClientInLapsOu = (
        $lapsOu.Count -eq 1 -and
        $client.DistinguishedName -like "*,$($lapsOu[0].DistinguishedName)"
    )
    $result.ClientLapsProperties = $clientLapsProperties
}

if ($Role -eq 'Management') {
    $requiredFeatures = @('GPMC', 'RSAT-AD-Tools', 'RSAT-DHCP', 'RSAT-DNS-Server')
    $requiredCommands = @(
        'Find-LapsADExtendedRights',
        'Get-ADDomain',
        'Get-GPO',
        'Get-LapsADPassword',
        'Invoke-LapsPolicyProcessing',
        'Set-LapsADComputerSelfPermission',
        'Set-LapsADPasswordExpirationTime',
        'Set-LapsADReadPasswordPermission',
        'Set-LapsADResetPasswordPermission',
        'Update-LapsADSchema'
    )
    $result.MissingFeatures = @(
        Get-WindowsFeature -Name $requiredFeatures |
            Where-Object { -not $_.Installed } |
            Select-Object -ExpandProperty Name
    )
    $result.MissingCommands = @(
        $requiredCommands | Where-Object {
            -not (Get-Command -Name $_ -ErrorAction SilentlyContinue)
        }
    )
    $result.DcPorts = @(
        foreach ($port in 53, 88, 135, 389, 445) {
            [PSCustomObject]@{
                Port = $port
                Reachable = [bool](
                    Test-NetConnection -ComputerName $DomainController -Port $port `
                        -InformationLevel Quiet
                )
            }
        }
    )
    try {
        Test-WSMan -ComputerName 'Client01' -Authentication Kerberos | Out-Null
        $result.ClientWinRMReady = $true
    } catch {
        $result.ClientWinRMReady = $false
    }
}

if ($Role -eq 'Client') {
    $policyPath = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
    $policyValues = [ordered]@{}
    if (Test-Path -LiteralPath $policyPath) {
        $properties = Get-ItemProperty -LiteralPath $policyPath
        foreach ($property in $properties.PSObject.Properties) {
            if ($property.Name -notmatch '^PS(Path|ParentPath|ChildName|Drive|Provider)$') {
                $policyValues[$property.Name] = [string]$property.Value
            }
        }
    }
    $lapsEvents = @(
        Get-WinEvent -FilterHashtable @{
            LogName = 'Microsoft-Windows-LAPS/Operational'
            StartTime = (Get-Date).AddDays(-30)
        } -MaxEvents 20 -ErrorAction SilentlyContinue |
            Select-Object TimeCreated, Id, LevelDisplayName, Message
    )
    $gpResult = @(& "$env:SystemRoot\System32\gpresult.exe" /scope computer /r 2>&1)
    $localAdministrator = Get-LocalUser -Name 'Administrator'
    $result.LapsPolicyValues = $policyValues
    $result.LapsEvents = $lapsEvents
    $result.LapsEventIds = @($lapsEvents | ForEach-Object { [int]$_.Id })
    $result.LapsGpoApplied = [bool](
        [string]($gpResult -join [Environment]::NewLine) -match
            '(?im)^\s*MSLab03 - Windows LAPS\s*$'
    )
    $result.LocalAdministratorEnabled = [bool]$localAdministrator.Enabled
    $result.WinRMStatus = [string](Get-Service -Name WinRM).Status
}

[PSCustomObject]$result
