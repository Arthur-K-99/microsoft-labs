# Microsoft Labs

A master repository for reproducible Microsoft / Hyper-V lab environments built
on [MSLab](https://github.com/microsoft/MSLab). It is designed to grow lab by
lab while staying organized, extensible, and reproducible.

## The model: source of truth vs. run area

This repo keeps a hard line between two things:

| Layer | Where | In git? | What it holds |
|-------|-------|---------|---------------|
| **Source of truth** | the repo | ✅ yes | Declarative `LabConfig.ps1` and `media.json` files, docs, host-prep scripts, and the pinned MSLab version/checksum. Small, reviewable, deterministic. |
| **Run area** | `.run/` | ❌ ignored | A *disposable* working copy: the fetched MSLab scripts, assembled run folders, parent disks, and the actual VMs. Blow it away and rebuild anytime. |

We never run MSLab directly in the repo — MSLab dumps gigabytes of parent disks,
VMs, and downloaded modules next to its scripts. Instead, a build step assembles
a clean run folder under `.run/` from *pinned MSLab scripts + the LabConfig you
chose*.

## Layout

```
microsoft-labs/
├── README.md
├── .gitignore                  # ignores .run/, ISOs, parent disks, VMs
├── docs/
│   ├── host-setup.md           # enable Hyper-V, host requirements
│   ├── isos.md                 # which ISOs/MSUs, build numbers, where to put them
│   └── mslab.md                # how MSLab works + how we pin it
├── tools/
│   ├── mslab.version           # pinned MSLab release tag  (the pin)
│   ├── mslab.sha256            # verified hash of the pinned release archive
│   ├── Get-MSLab.ps1           # fetch the pinned MSLab release into .run/
│   ├── Install-LabHost.ps1     # idempotent Hyper-V host prep
│   ├── New-Lab.ps1             # scaffold a new lab from the template
│   ├── Build-Lab.ps1           # assemble a run folder for a lab
│   └── Test-Lab.ps1            # validate configs and optional media hashes
├── labs/
│   ├── _template/              # copy this to start a new lab
│   └── 01-hello-lab/           # minimal smoke-test lab
└── .run/                       # (gitignored) assembled runs, parent disks, VMs
```

## Quickstart

There are three distinct phases, each with a different working directory.

### Phase 1 — one-time host setup (repo root, elevated PowerShell)

```powershell
# Enable Hyper-V. May require a reboot.
tools\Install-LabHost.ps1

# Acquire a Windows Server ISO and save it anywhere outside the repo.
# 2_CreateParentDisks.ps1 will open a file browser so you can point it at the ISO.
# See docs\isos.md for which build to use and what to record.

# Download the pinned MSLab scripts into .run\ (gitignored).
tools\Get-MSLab.ps1
```

### Phase 2 — design + build (repo root, elevated PowerShell)

```powershell
# Edit the lab's LabConfig.ps1 to define your VM topology.
# (labs\01-hello-lab\LabConfig.ps1 is already ready for a smoke test.)

# Assemble a disposable run folder from the pinned scripts + your LabConfig.
tools\Build-Lab.ps1 -Name 01-hello-lab
# -> creates .run\labs\01-hello-lab\
```

If the run folder already exists, choose the lifecycle operation explicitly:

```powershell
# Update scripts + LabConfig without deleting generated state.
tools\Build-Lab.ps1 -Name 01-hello-lab -Refresh

# Full rebuild, including deletion of parent disks. Cleanup deployed VMs first.
tools\Build-Lab.ps1 -Name 01-hello-lab -Purge
```

The plain build command refuses to overlay an existing run folder. `-Purge`
also refuses to remove a run folder while deployed VM data is present.

### Phase 3 — run (inside the lab's run folder, elevated PowerShell)

```powershell
cd .run\labs\01-hello-lab

.\1_Prereq.ps1                # downloads required DSC modules into this folder
.\2_CreateParentDisks.ps1     # opens a file browser - point it at your Server ISO
.\Deploy.ps1                  # provisions the VMs defined in LabConfig.ps1
```

Tear the lab down from the same run folder:

```powershell
.\Cleanup.ps1
```

> **Key rule:** `tools\*.ps1` (phases 1-2) always run from the **repo root**.
> MSLab scripts (phase 3) always run from **inside the run folder**.

## Adding a new lab

```powershell
# From the repo root:
tools\New-Lab.ps1 -Name 02-storage-spaces
# Edit labs\02-storage-spaces\LabConfig.ps1, then:
tools\Build-Lab.ps1 -Name 02-storage-spaces
cd .run\labs\02-storage-spaces
# ... phase 3 as above
```

Conventions:

- One folder per lab under `labs/`, numbered `NN-short-name`.
- Each lab is self-contained: its own `LabConfig.ps1` (the declarative
  definition), `media.json` (exact installation media), and `README.md`.
- A unique `Prefix` per lab keeps VMs and switches isolated.
- Parent disks are expensive to build and reusable — see `docs/mslab.md` for
  sharing them across labs instead of rebuilding per lab.

## Reproducibility

What makes a lab here reproducible:

1. **Pinned MSLab archive** — version plus SHA-256 in `tools/mslab.version` and
   `tools/mslab.sha256` (currently `v26.06.1`). Downloads are rejected if the
   checksum differs.
2. **Pinned OS media** — exact filename, image metadata, and SHA-256 in each
   lab's `media.json`.
3. **Declarative LabConfig** — the lab topology lives in source control.
4. **Idempotent host prep** — `tools/Install-LabHost.ps1`.
5. **Disposable run area** — clone → build → run, with nothing hand-tweaked.

Validate the repository, or verify local media against the manifest:

```powershell
tools\Test-Lab.ps1
tools\Test-Lab.ps1 -Name 01-hello-lab -MediaRoot C:\LabSources -Strict
```
