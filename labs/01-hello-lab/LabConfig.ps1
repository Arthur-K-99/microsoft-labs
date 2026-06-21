# =====================================================================
#  LabConfig.ps1  -  "01-hello-lab": a minimal smoke test.
#  One management server joined to the MSLab-provided domain. Use this to
#  validate that host prep, ISO, parent-disk build, and deploy all work
#  end to end before building anything more complex.
# =====================================================================

$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword   = 'LS1setup!'
    DomainName      = 'corp.contoso.com'

    Prefix          = 'MSLab-01-hello-'

    DCEdition       = '4'      # 4 = Datacenter
    Internet        = $true

    AdditionalNetworksConfig = @()
    VMs = @()
}

# A single management server. 'Win2025Core_G2.vhdx' is the name MSLab produces
# from a Windows Server 2025 (Core, Gen2) ISO - verified working for this lab.
# For a different OS/edition, set this to match a file in the run folder's
# ParentDisks\ after 2_CreateParentDisks.ps1.
$LabConfig.VMs += @{
    VMName             = 'Management'
    ParentVHD          = 'Win2025Core_G2.vhdx'
    MemoryStartupBytes = 2GB
}
