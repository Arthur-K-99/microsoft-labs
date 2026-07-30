# =====================================================================
#  LabConfig.ps1 - Active Directory enterprise-topology foundation.
# =====================================================================

# Lab 04 uses the protected generated-credential channel established by
# Lab 03. The lifecycle exposes the current-user DPAPI-protected credential
# only while preparing, deploying, configuring, testing, entering, or
# resetting this disposable lab.
$credentialEnvironmentVariable = 'MICROSOFT_LABS_CREDENTIAL_PATH'
$credentialPath = [Environment]::GetEnvironmentVariable(
    $credentialEnvironmentVariable,
    [EnvironmentVariableTarget]::Process
)
$adminPassword = $null
if ($credentialPath) {
    if (-not (Test-Path -LiteralPath $credentialPath -PathType Leaf)) {
        throw "Runtime credential file does not exist: $credentialPath"
    }
    $runtimeCredential = Import-Clixml -LiteralPath $credentialPath
    if ($runtimeCredential -isnot [Management.Automation.PSCredential]) {
        throw "Runtime credential file did not contain a PSCredential: $credentialPath"
    }
    $adminPassword = $runtimeCredential.GetNetworkCredential().Password
}

$LabConfig = @{
    DomainAdminName               = 'LabAdmin'
    AdminPassword                 = $adminPassword
    CredentialEnvironmentVariable = $credentialEnvironmentVariable
    DomainName                    = 'corp.contoso.com'

    Prefix                        = 'MSLab-04-ad-enterprise-topology-'
    DCEdition                     = '4'      # Windows Server Datacenter
    DHCPscope                     = '10.0.0.0'
    Internet                      = $true
    TelemetryLevel                = 'Basic'
    AutoStartAfterDeploy          = 'All'

    AdditionalNetworksConfig      = @()
    VMs                           = @()
}

# Desktop Experience keeps the lab practical: Server Manager and the native
# AD consoles are the primary learner interfaces.
$LabConfig.VMs += @{
    VMName             = 'Management'
    Configuration      = 'Simple'
    ParentVHD          = 'Win2025_G2.vhdx'
    MemoryStartupBytes = 4GB
    MGMTNICs           = 1
    AddToolsVHD        = $true
    EnableWinRM        = $true
}

# These are ordinary domain-joined member servers at Foundation. The learner
# installs AD DS and promotes them; automation must never do so.
$LabConfig.VMs += @{
    VMName             = 'DC02'
    Configuration      = 'Simple'
    ParentVHD          = 'Win2025_G2.vhdx'
    MemoryStartupBytes = 3GB
    MGMTNICs           = 1
    AddToolsVHD        = $true
    EnableWinRM        = $true
}

$LabConfig.VMs += @{
    VMName             = 'RODC01'
    Configuration      = 'Simple'
    ParentVHD          = 'Win2025_G2.vhdx'
    MemoryStartupBytes = 3GB
    MGMTNICs           = 1
    AddToolsVHD        = $true
    EnableWinRM        = $true
}

Remove-Variable runtimeCredential, credentialPath, adminPassword -ErrorAction SilentlyContinue
