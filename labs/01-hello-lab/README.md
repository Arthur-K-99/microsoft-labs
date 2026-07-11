# Lab: 01-hello-lab

> Minimal smoke test — proves the whole pipeline works end to end.

## What it deploys

- **DC** — domain controller, provisioned automatically by MSLab.
- **Management** — one Server Core VM joined to `corp.contoso.com`.

## Build & run

The required ISO and its SHA-256 are described in `media.json`. Verify the local
copy with `tools\Test-Lab.ps1 -Name 01-hello-lab -MediaRoot ISOs -Strict`.

**Step 1 — from the repo root** (elevated PowerShell):

```powershell
tools\Build-Lab.ps1 -Name 01-hello-lab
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
cd .run\labs\01-hello-lab
.\Cleanup.ps1
```

Removes the VMs and virtual switches but leaves `ParentDisks\` intact.
To get a fresh lab afterwards, just run `.\Deploy.ps1` again (~5–15 min) —
no need to redo `2_CreateParentDisks.ps1`.

## Notes

- Set `ParentVHD` to match the disk you actually built in `ParentDisks\`.
- `LS1setup!` is a public disposable-lab password. Do not reuse it or expose
  this lab directly to an untrusted network.
- Record the validated OS build in [../../docs/isos.md](../../docs/isos.md).
