#Requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$requiredFeatures = @(
    'GPMC',
    'RSAT-AD-Tools',
    'RSAT-DHCP',
    'RSAT-DNS-Server'
)
$result = Install-WindowsFeature -Name $requiredFeatures -IncludeAllSubFeature
if (-not $result.Success) {
    throw "Required management tools did not install successfully: $($result.ExitCode)"
}
if ($result.RestartNeeded -eq 'Yes') {
    throw 'Management-tool installation requested a restart. Restart Management, then resume Up -Incremental.'
}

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
$missing = @($requiredCommands | Where-Object {
    -not (Get-Command -Name $_ -ErrorAction SilentlyContinue)
})
if ($missing.Count) {
    throw "Required management cmdlets are unavailable: $($missing -join ', ')"
}
foreach ($nativeTool in 'dcdiag.exe', 'netdom.exe', 'repadmin.exe', 'w32tm.exe') {
    if (-not (Get-Command -Name $nativeTool -ErrorAction SilentlyContinue)) {
        throw "Required native administration tool is unavailable: $nativeTool"
    }
}

[PSCustomObject]@{
    ComputerName = $env:COMPUTERNAME
    Features = $requiredFeatures
    Commands = $requiredCommands
    RestartNeeded = [string]$result.RestartNeeded
}
