# =====================================================================
#  LabConfig.ps1  -  declarative definition for the "__LABNAME__" lab.
#  This is the only file you normally edit per lab. MSLab reads it to
#  build the VMs.  Docs: https://github.com/microsoft/MSLab/tree/master/Docs
# =====================================================================

$LabConfig = @{
    # A domain controller + domain is always provisioned for you by MSLab.
    DomainAdminName = 'LabAdmin'
    AdminPassword   = 'LS1setup!'
    DomainName      = 'corp.contoso.com'

    # Unique prefix keeps this lab's VMs and switch isolated from other labs.
    Prefix          = 'MSLab-__LABNAME__-'

    DCEdition       = '4'      # 4 = Datacenter
    Internet        = $true    # attach VMs to an external / NAT network

    AdditionalNetworksConfig = @()
    VMs = @()
}

# ---------------------------------------------------------------------
#  VMs - duplicate / edit these blocks to shape your lab.
#  ParentVHD must match a disk produced by 2_CreateParentDisks.ps1; look
#  in the run folder's ParentDisks\ for the exact file names available.
# ---------------------------------------------------------------------
$LabConfig.VMs += @{
    VMName             = 'Management'
    ParentVHD          = 'Win2025Core_G2.vhdx'   # <-- adjust to your built parent disk
    MemoryStartupBytes = 2GB
}
