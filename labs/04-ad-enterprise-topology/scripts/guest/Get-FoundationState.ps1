#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('DC', 'Management', 'Candidate')]
    [string]$Role,
    [string]$DomainName = 'corp.contoso.com',
    [string]$DomainController = 'DC.corp.contoso.com',
    [string]$ExpectedIPv4Address = ''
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
$isDomainController = [int]$computerSystem.DomainRole -ge 4
$secureChannel = $true
if (-not $isDomainController) {
    try {
        $secureChannel = [bool](Test-ComputerSecureChannel -Server $DomainController)
    } catch {
        $secureChannel = $false
    }
}
$timeSource = [string](@(& "$env:SystemRoot\System32\w32tm.exe" /query /source 2>&1) -join ' ')

$result = [ordered]@{
    Role = $Role
    ComputerName = [string]$computerSystem.Name
    Domain = [string]$computerSystem.Domain
    PartOfDomain = [bool]$computerSystem.PartOfDomain
    IsDomainController = $isDomainController
    DomainRole = [int]$computerSystem.DomainRole
    IPv4Addresses = $ipv4Addresses
    IPv4DnsServers = @($ipv4DnsServers)
    ExpectedIPv4Address = $ExpectedIPv4Address
    ExpectedIPv4Present = (
        [string]::IsNullOrWhiteSpace($ExpectedIPv4Address) -or
        $ExpectedIPv4Address -in $ipv4Addresses
    )
    DcLocatorReady = ($locatorExitCode -eq 0)
    DcLocatorOutput = [string]($locatorOutput -join ' ')
    SecureChannel = $secureChannel
    SysvolReady = [bool]$sysvolReady
    WinRMStatus = [string](Get-Service -Name WinRM).Status
    TimeSource = $timeSource.Trim()
}

if ($Role -eq 'DC') {
    Import-Module ActiveDirectory
    Import-Module DnsServer
    Import-Module DhcpServer
    Import-Module GroupPolicy
    Import-Module Kds

    $domain = Get-ADDomain -Identity $DomainName
    $forest = Get-ADForest -Identity $DomainName
    $zone = Get-DnsServerZone -Name $DomainName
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
    $domainControllers = @(
        Get-ADDomainController -Filter * |
            Sort-Object HostName |
            ForEach-Object {
                [PSCustomObject]@{
                    Name = [string]$_.Name
                    HostName = [string]$_.HostName
                    IPv4Address = [string]$_.IPv4Address
                    Site = [string]$_.Site
                    IsReadOnly = [bool]$_.IsReadOnly
                    IsGlobalCatalog = [bool]$_.IsGlobalCatalog
                    OperationMasterRoles = @($_.OperationMasterRoles | ForEach-Object {
                        [string]$_
                    })
                }
            }
    )
    $sites = @(
        Get-ADReplicationSite -Filter * |
            Sort-Object Name |
            Select-Object -ExpandProperty Name
    )
    $subnets = @(
        Get-ADReplicationSubnet -Filter * -Properties Site |
            Sort-Object Name |
            ForEach-Object {
                [PSCustomObject]@{
                    Name = [string]$_.Name
                    Site = [string]$_.Site
                }
            }
    )
    $siteLinks = @(
        Get-ADReplicationSiteLink -Filter * -Properties SitesIncluded |
            Sort-Object Name |
            ForEach-Object {
                [PSCustomObject]@{
                    Name = [string]$_.Name
                    Cost = [int]$_.Cost
                    ReplicationFrequencyInMinutes = [int]$_.ReplicationFrequencyInMinutes
                    SitesIncluded = @($_.SitesIncluded | ForEach-Object {
                        [string]$_
                    })
                }
            }
    )
    $partnerMetadata = @()
    try {
        $partnerMetadata = @(
            Get-ADReplicationPartnerMetadata -Target * -Scope Forest |
                ForEach-Object {
                    [PSCustomObject]@{
                        Server = [string]$_.Server
                        Partner = [string]$_.Partner
                        Partition = [string]$_.Partition
                        ConsecutiveReplicationFailures = [int]$_.ConsecutiveReplicationFailures
                        LastReplicationResult = [int]$_.LastReplicationResult
                        LastReplicationSuccess = $_.LastReplicationSuccess
                    }
                }
        )
    } catch {
        # A clean single-DC foundation has no replication partners.
    }
    $gmsa = @(
        Get-ADServiceAccount -Filter "Name -eq 'gmsaTopology'" `
            -Properties PrincipalsAllowedToRetrieveManagedPassword |
            ForEach-Object {
                [PSCustomObject]@{
                    Name = [string]$_.Name
                    DNSHostName = [string]$_.DNSHostName
                    PrincipalsAllowedToRetrieveManagedPassword = @(
                        $_.PrincipalsAllowedToRetrieveManagedPassword |
                            ForEach-Object { [string]$_ }
                    )
                }
            }
    )
    $kdsRootKeys = @(Get-KdsRootKey)
    $timeGpo = @(Get-GPO -All | Where-Object {
        $_.DisplayName -eq 'MSLab04 - PDC Time'
    })
    $labSites = @($sites | Where-Object { $_ -in 'HQ', 'Branch' })
    $labSubnets = @($subnets | Where-Object {
        $_.Name -in '10.0.0.0/25', '10.0.0.128/25'
    })
    $labSiteLinks = @($siteLinks | Where-Object { $_.Name -eq 'HQ-Branch' })

    $dcdiagOutput = @(
        & "$env:SystemRoot\System32\dcdiag.exe" /s:DC /test:Advertising `
            /test:Services /test:SysVolCheck /test:NetLogons 2>&1
    )
    $dcdiagExitCode = $LASTEXITCODE

    $result.DomainDistinguishedName = [string]$domain.DistinguishedName
    $result.DomainNetBIOSName = [string]$domain.NetBIOSName
    $result.ForestName = [string]$forest.Name
    $result.PDCEmulator = [string]$domain.PDCEmulator
    $result.RIDMaster = [string]$domain.RIDMaster
    $result.InfrastructureMaster = [string]$domain.InfrastructureMaster
    $result.SchemaMaster = [string]$forest.SchemaMaster
    $result.DomainNamingMaster = [string]$forest.DomainNamingMaster
    $result.DnsZoneReady = [bool]$zone.IsDsIntegrated
    $result.DhcpScopes = @($scope | ForEach-Object {
        [PSCustomObject]@{
            ScopeId = [string]$_.ScopeId
            State = [string]$_.State
        }
    })
    $result.Services = $serviceState
    $result.DomainControllers = $domainControllers
    $result.Sites = $sites
    $result.Subnets = $subnets
    $result.SiteLinks = $siteLinks
    $result.LabSiteCount = $labSites.Count
    $result.LabSubnetCount = $labSubnets.Count
    $result.LabSiteLinkCount = $labSiteLinks.Count
    $result.ReplicationPartners = $partnerMetadata
    $result.ReplicationFailureCount = @($partnerMetadata | Where-Object {
        $_.ConsecutiveReplicationFailures -gt 0 -or
        $_.LastReplicationResult -ne 0
    }).Count
    $result.GmsaCount = $gmsa.Count
    $result.Gmsa = $gmsa
    $result.KdsRootKeyCount = $kdsRootKeys.Count
    $result.TimeGpoCount = $timeGpo.Count
    $result.DcdiagExitCode = [int]$dcdiagExitCode
    $result.DcdiagOutput = [string]($dcdiagOutput -join [Environment]::NewLine)
}

if ($Role -eq 'Management') {
    Import-Module ActiveDirectory
    $requiredFeatures = @('GPMC', 'RSAT-AD-Tools', 'RSAT-DHCP', 'RSAT-DNS-Server')
    $requiredCommands = @(
        'Get-ADDomainController',
        'Get-ADReplicationPartnerMetadata',
        'Get-ADReplicationSite',
        'Get-ADReplicationSiteLink',
        'Get-ADReplicationSubnet',
        'Get-GPO',
        'Get-KdsRootKey',
        'Install-ADServiceAccount',
        'New-ADServiceAccount',
        'Test-ADServiceAccount'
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
    $result.CandidateWinRM = @(
        foreach ($candidate in 'DC02', 'RODC01') {
            $ready = $true
            try {
                Test-WSMan -ComputerName $candidate -Authentication Kerberos |
                    Out-Null
            } catch {
                $ready = $false
            }
            [PSCustomObject]@{ Name = $candidate; Reachable = $ready }
        }
    )
    $gmsaUsable = $false
    if (Get-ADServiceAccount -Filter "Name -eq 'gmsaTopology'") {
        try {
            $gmsaUsable = [bool](Test-ADServiceAccount -Identity gmsaTopology)
        } catch {
            $gmsaUsable = $false
        }
    }
    $result.GmsaUsable = $gmsaUsable
}

if ($Role -eq 'Candidate') {
    $adDsFeature = Get-WindowsFeature -Name AD-Domain-Services
    $ntdsService = Get-Service -Name NTDS -ErrorAction SilentlyContinue
    $result.AdDsRoleInstalled = [bool]$adDsFeature.Installed
    $result.NtdsServicePresent = [bool]$ntdsService
    $result.NtdsServiceStatus = if ($ntdsService) {
        [string]$ntdsService.Status
    } else {
        ''
    }
}

[PSCustomObject]$result
