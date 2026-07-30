#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^\d{1,3}(?:\.\d{1,3}){3}$')]
    [string]$IPAddress,
    [string]$DnsServer = '10.0.0.1',
    [string]$DefaultGateway = '10.0.0.1'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$configuration = @(
    Get-NetIPConfiguration |
        Where-Object {
            $_.NetAdapter -and
            $_.NetAdapter.Status -eq 'Up' -and
            @($_.IPv4Address).Count -gt 0
        }
)
if ($configuration.Count -ne 1) {
    throw "Expected one active IPv4 management adapter; found $($configuration.Count)."
}
$interfaceIndex = [int]$configuration[0].InterfaceIndex
$interfaceAlias = [string]$configuration[0].InterfaceAlias
$current = @(
    Get-NetIPAddress -InterfaceIndex $interfaceIndex -AddressFamily IPv4 |
        Where-Object { $_.IPAddress -notlike '169.254.*' }
)

if (@($current | Where-Object {
        $_.IPAddress -eq $IPAddress -and $_.PrefixLength -eq 24
    }).Count -ne 1) {
    # netsh replaces the complete IPv4 address atomically. This avoids the
    # transient invalid-parameter behavior Remove-NetIPAddress can exhibit
    # against a just-created DHCP-origin address during first boot.
    $netshOutput = @(
        & "$env:SystemRoot\System32\netsh.exe" interface ipv4 set address `
            name="$interfaceAlias" source=static address=$IPAddress `
            mask=255.255.255.0 gateway=$DefaultGateway gwmetric=1 2>&1
    )
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to set the static IPv4 address: $($netshOutput -join ' ')"
    }
}

Set-DnsClientServerAddress -InterfaceIndex $interfaceIndex `
    -ServerAddresses $DnsServer
Clear-DnsClientCache
ipconfig.exe /registerdns | Out-Null

[PSCustomObject]@{
    ComputerName = $env:COMPUTERNAME
    InterfaceIndex = $interfaceIndex
    IPv4Address = @(
        Get-NetIPAddress -InterfaceIndex $interfaceIndex -AddressFamily IPv4 |
            Where-Object { $_.IPAddress -notlike '169.254.*' } |
            Select-Object -ExpandProperty IPAddress
    )
    IPv4DnsServers = @(
        Get-DnsClientServerAddress -InterfaceIndex $interfaceIndex `
            -AddressFamily IPv4 |
            Select-Object -ExpandProperty ServerAddresses
    )
}
