# Lab: 01-hello-lab

> Minimal smoke test — proves the whole pipeline works end to end.

## Learning boundary

This is an infrastructure smoke test, not a product-configuration lesson.
Automation is expected to complete the DC and joined management-VM setup
because the thing being tested is the lab lifecycle itself. Later labs reuse
this foundation but leave their stated technology for the learner.

See the repository [learning model](../../docs/learning-model.md).
Use [LEARN.md](LEARN.md) for the short guided exercise.

## What it deploys

- **DC** — domain controller, provisioned automatically by MSLab.
- **Management** — one Server Core VM joined to `corp.contoso.com`.

## Build & run

The required ISO, parent names, and SHA-256 are described in `media.json`.
From an elevated repository-root PowerShell:

```powershell
.\tools\Lab.ps1 Status 01-hello-lab
.\tools\Lab.ps1 Up 01-hello-lab -MediaRoot .\ISOs
.\tools\Lab.ps1 Test 01-hello-lab -MediaRoot .\ISOs
```

### Manual MSLab checkpoints

**Step 1 — from the repo root** (elevated PowerShell):

```powershell
.\tools\Build-Lab.ps1 -Name 01-hello-lab
# assembles .run\labs\01-hello-lab\ from pinned scripts + this LabConfig.ps1
```

**Step 2 — from inside the run folder** (elevated PowerShell):

```powershell
cd .run\labs\01-hello-lab

.\1_Prereq.ps1                # downloads required DSC modules
.\2_CreateParentDisks.ps1     # opens a file browser - point it at your Server ISO
.\Deploy.ps1                  # provisions the VMs
```

When `Deploy.ps1` finishes you should have a `DC` and a `Management` VM running
in Hyper-V Manager. That confirms the host, ISO, MSLab pin, and tooling are good.

## Teardown and redeploy

```powershell
.\tools\Lab.ps1 Cleanup 01-hello-lab
```

Removes the VMs and virtual switches but leaves `ParentDisks\` intact.
To get a fresh lab afterwards, run `.\tools\Lab.ps1 Deploy 01-hello-lab` from
the repo root; there is no need to redo parent-disk preparation.
To discard the prepared run as well, use
`.\tools\Lab.ps1 Purge 01-hello-lab` after cleanup. Linked shared parent disks
remain available to later labs.

## Notes

- Set `ParentVHD` to match the disk you actually built in `ParentDisks\`.
- `LS1setup!` is a public disposable-lab password. Do not reuse it or expose
  this lab directly to an untrusted network.
- Record the validated OS build in [../../docs/isos.md](../../docs/isos.md).
