# =====================================================================
#  LabConfig.ps1 - Server 2025 management + Windows 11 domain client.
# =====================================================================

$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword   = 'LS1setup!'
    DomainName      = 'corp.contoso.com'

    Prefix          = 'MSLab-02-win11-'

    DCEdition       = '4'      # Windows Server Datacenter
    Internet        = $true
    TelemetryLevel  = 'Basic'  # matches the consent recorded on first deploy
    AutoStartAfterDeploy = 'All'

    AdditionalNetworksConfig = @()
    VMs = @()
}

# Server Core administration jump box, joined to the lab domain.
$LabConfig.VMs += @{
    VMName             = 'Management'
    Configuration      = 'Simple'
    ParentVHD          = 'Win2025Core_G2.vhdx'
    MemoryStartupBytes = 2GB
    MGMTNICs           = 1
    AddToolsVHD        = $true
}

# Windows 11 Enterprise client with the security features expected on a
# current physical endpoint. MSLab joins it to corp.contoso.com during deploy.
$LabConfig.VMs += @{
    VMName             = 'Client01'
    Configuration      = 'Simple'
    ParentVHD          = 'Win1125H2_G2.vhdx'
    MemoryStartupBytes = 4GB
    MGMTNICs           = 1
    AddToolsVHD        = $true
    DisableWCF         = $true
    EnableWinRM        = $true
    vTPM               = $true
    SecureBoot         = 'Windows'
}
