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
$missing = @($requiredCommands | Where-Object {
    -not (Get-Command -Name $_ -ErrorAction SilentlyContinue)
})
if ($missing.Count) {
    throw "Required management cmdlets are unavailable: $($missing -join ', ')"
}

[PSCustomObject]@{
    ComputerName = $env:COMPUTERNAME
    Features = $requiredFeatures
    Commands = $requiredCommands
    RestartNeeded = [string]$result.RestartNeeded
}
