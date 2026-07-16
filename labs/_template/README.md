# Lab: __LABNAME__

> One-line purpose of this lab.

## What it deploys

- **DC** — domain controller, provisioned automatically by MSLab.
- **Management** — _describe role_.

## Build & run

First, describe every required ISO/update in `media.json`, including its
SHA-256 and role. Client media that creates a VM parent also declares its exact
`parentDisk.fileName`, `imageName`, and `sizeGB` recipe.

The normal lifecycle stays at the repo root:

```powershell
.\tools\Lab.ps1 Status __LABNAME__
.\tools\Lab.ps1 Up __LABNAME__ -MediaRoot C:\LabSources
.\tools\Lab.ps1 Test __LABNAME__ -MediaRoot C:\LabSources
```

Use separate `Prepare` and `Deploy` actions when you want to stop between the
expensive, resumable preparation checkpoints.

### Manual MSLab path

**Step 1 — from the repo root** (elevated PowerShell):

```powershell
.\tools\Build-Lab.ps1 -Name __LABNAME__
# assembles .run\labs\__LABNAME__\ from pinned scripts + this LabConfig.ps1
```

By default, the run folder's `ParentDisks\` is a junction to the shared
`.run\parent-disks` store, so hydrated operating-system images are reused.

**Step 2 — from inside the run folder** (elevated PowerShell):

```powershell
cd .run\labs\__LABNAME__

.\1_Prereq.ps1                # downloads required DSC modules
.\2_CreateParentDisks.ps1     # opens a file browser - point it at your Server ISO
.\Deploy.ps1                  # provisions the VMs
```

## Teardown and redeploy

```powershell
.\tools\Lab.ps1 Cleanup __LABNAME__
```

Removes the VMs and virtual switches but leaves `ParentDisks\` intact.
To get a fresh lab afterwards, run `.\tools\Lab.ps1 Deploy __LABNAME__` from
the repo root; there is no need to redo parent-disk preparation.
To discard the prepared run as well, use `.\tools\Lab.ps1 Purge __LABNAME__`
after cleanup. Linked shared parent disks remain available to later labs.

## Notes

- Edit `LabConfig.ps1` to change the VM topology.
- Optional `scripts\Configure.ps1` and `tests\Test-Lab.ps1` hooks must accept a
  `-RunPath` parameter and should be safe to rerun.
- The checked-in password is for an isolated disposable lab only. Override it
  before connecting the lab to any untrusted network.
- Validated OS build: _record in docs\isos.md_.
