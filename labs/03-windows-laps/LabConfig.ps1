# =====================================================================
#  LabConfig.ps1 - Windows LAPS learning foundation.
# =====================================================================

# Lab 03 never stores a reusable password in source or in the staged
# LabConfig. The lifecycle runner exposes a Windows DPAPI-protected
# PSCredential file to child processes only while the lab is being prepared,
# deployed, configured, or tested.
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

    Prefix                        = 'MSLab-03-windows-laps-'

    DCEdition                     = '4'      # Windows Server Datacenter
    Internet                      = $true
    TelemetryLevel                = 'Basic'
    AutoStartAfterDeploy          = 'All'

    AdditionalNetworksConfig      = @()
    VMs                           = @()
}

# Use Desktop Experience so the learner can use Group Policy Management and
# Active Directory Administrative Center as well as the native PowerShell
# modules. MSLab joins this machine to the disposable domain.
$LabConfig.VMs += @{
    VMName             = 'Management'
    Configuration      = 'Simple'
    ParentVHD          = 'Win2025_G2.vhdx'
    MemoryStartupBytes = 4GB
    MGMTNICs           = 1
    AddToolsVHD        = $true
    EnableWinRM        = $true
}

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

Remove-Variable runtimeCredential, credentialPath, adminPassword -ErrorAction SilentlyContinue
