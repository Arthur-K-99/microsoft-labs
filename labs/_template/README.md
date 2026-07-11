# Lab: __LABNAME__

> One-line purpose of this lab.

## What it deploys

- **DC** — domain controller, provisioned automatically by MSLab.
- **Management** — _describe role_.

## Build & run

First, describe every required ISO/update in `media.json`, including its
SHA-256. Validate it with `tools\Test-Lab.ps1 -Name __LABNAME__ -MediaRoot
C:\LabSources -Strict`.

**Step 1 — from the repo root** (elevated PowerShell):

```powershell
tools\Build-Lab.ps1 -Name __LABNAME__
# assembles .run\labs\__LABNAME__\ from pinned scripts + this LabConfig.ps1
```

**Step 2 — from inside the run folder** (elevated PowerShell):

```powershell
cd .run\labs\__LABNAME__

.\1_Prereq.ps1                # downloads required DSC modules
.\2_CreateParentDisks.ps1     # opens a file browser - point it at your Server ISO
.\Deploy.ps1                  # provisions the VMs
```

## Teardown and redeploy

```powershell
cd .run\labs\__LABNAME__
.\Cleanup.ps1
```

Removes the VMs and virtual switches but leaves `ParentDisks\` intact.
To get a fresh lab afterwards, just run `.\Deploy.ps1` again (~5–15 min) —
no need to redo `2_CreateParentDisks.ps1`.

## Notes

- Edit `LabConfig.ps1` to change the VM topology.
- The checked-in password is for an isolated disposable lab only. Override it
  before connecting the lab to any untrusted network.
- Validated OS build: _record in docs\isos.md_.
