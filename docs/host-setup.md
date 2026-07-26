# Host setup

The lab host runs Hyper-V and nests the lab VMs inside it.

Host preparation is deliberately automated prerequisite work. It gives the
learner a reliable place to start; it is not allowed to configure the
technology taught inside a lab. See [learning-model.md](learning-model.md).

## Requirements

- **OS:** Windows 11 Pro/Enterprise, Windows 10 Pro/Enterprise, or Windows Server.
- **CPU:** virtualization (Intel VT-x / AMD-V) enabled in firmware. If you intend
  to run nested workloads (e.g. Hyper-V *inside* a lab VM), the host CPU and
  MSLab's nested-virt settings must support it.
- **RAM:** 16 GB minimum; 32 GB+ is comfortable for multi-VM scenarios.
- **Disk:** an SSD with 100 GB+ free. Parent disks and VMs are large; more is
  better. Keep `.run/` on a fast drive.

## Steps

1. Open an **elevated** PowerShell at the repo root.
2. Run the host-prep script:

   ```powershell
   tools\Install-LabHost.ps1
   ```

   It reports RAM/free-disk, then enables the Hyper-V feature plus management
   tools. It is idempotent — safe to re-run.

3. **Reboot** if prompted (enabling Hyper-V on a client OS requires it).

## Running the lab host itself inside a VM

If your host is a VM (e.g. a cloud VM or another Hyper-V guest), enable nested
virtualization on that VM *before* starting:

```powershell
Set-VMProcessor -VMName <thisHostVM> -ExposeVirtualizationExtensions $true
```

After the host is ready, continue with [mslab.md](mslab.md) and [isos.md](isos.md).
After deployment, use [vm-access.md](vm-access.md) for Hyper-V GUI access and
the VMConnect sign-in clipboard workflow.
