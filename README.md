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
│   ├── mslab.md                # how MSLab works + how we pin it
│   └── roadmap.md              # validated state, handoff, and advanced labs
├── tools/
│   ├── mslab.version           # pinned MSLab release tag  (the pin)
│   ├── mslab.sha256            # verified hash of the pinned release archive
│   ├── convert-windows-image.sha256 # pin for MSLab's downloaded VHD converter
│   ├── Get-MSLab.ps1           # fetch the pinned MSLab release into .run/
│   ├── Install-LabHost.ps1     # idempotent Hyper-V host prep
│   ├── Initialize-ParentDiskStore.ps1 # seed shared VHDs with hard links
│   ├── Lab.ps1                 # status/prepare/deploy/test/cleanup/purge front door
│   ├── Get-LabStatus.ps1       # state + config-drift inspection
│   ├── Prepare-Lab.ps1         # resumable, manifest-driven preparation
│   ├── Deploy-Lab.ps1          # guarded deployment wrapper
│   ├── New-WindowsParentDisk.ps1 # noninteractive client VHD creation
│   ├── New-Lab.ps1             # scaffold a new lab from the template
│   ├── Build-Lab.ps1           # assemble a run folder for a lab
│   └── Test-Lab.ps1            # validate configs and optional media hashes
├── labs/
│   ├── _template/              # copy this to start a new lab
│   ├── 01-hello-lab/           # minimal smoke-test lab
│   └── 02-win11-domain-client/ # Server management + secured Win11 client
└── .run/                       # (gitignored) assembled runs, parent disks, VMs
```

## Quickstart

For normal use, open an elevated PowerShell, stay at the repository root, and
use the lifecycle command:

```powershell
# See what exists and the exact next action.
.\tools\Lab.ps1 Status 02-win11-domain-client

# Assemble or resume preparation, then deploy.
.\tools\Lab.ps1 Up 02-win11-domain-client -MediaRoot .\ISOs

# Re-run repository/media checks plus a lab-owned acceptance test, when present.
.\tools\Lab.ps1 Test 02-win11-domain-client -MediaRoot .\ISOs

# Tear down VMs and switches while preserving shared parent disks.
.\tools\Lab.ps1 Cleanup 02-win11-domain-client

# Optional from-scratch reset: delete the prepared run folder too.
.\tools\Lab.ps1 Purge 02-win11-domain-client
```

`Up` is state-aware: completed parent disks and DC hydration are reused. For a
long first preparation, reissue `Prepare` and then `Deploy`. If deployment was
interrupted after creating only part of the topology, `Status` directs you to
the explicit `Deploy -Incremental` resume path. Installation media selection
and client-parent creation are driven by `media.json`, so there are no
ISO/edition/name prompts.

`Cleanup` is the normal parking state: it removes Hyper-V resources but keeps
the hydrated DC and other preparation checkpoints for a quick redeploy. Run
`Purge` when you also want `.run\labs\<lab>` removed; run `Cleanup` first when
deployment records, VM artifacts, or Hyper-V resources exist. Purge performs
an elevated Hyper-V safety check, prompts before deletion, and preserves a
linked shared parent-disk store. `-WhatIf` previews the operation and
`-Confirm:$false` is the explicit noninteractive form. A run-local
`ParentDisks` directory additionally requires `-DeleteIsolatedParentDisks`.

The lower-level three phases remain available as transparent checkpoints for
troubleshooting or MSLab development.

### Manual phase 1 — one-time host setup (repo root, elevated PowerShell)

```powershell
# Enable Hyper-V. May require a reboot.
tools\Install-LabHost.ps1

# Acquire a Windows Server ISO and save it anywhere outside the repo.
# 2_CreateParentDisks.ps1 will open a file browser so you can point it at the ISO.
# See docs\isos.md for which build to use and what to record.

# Download the pinned MSLab scripts into .run\ (gitignored).
tools\Get-MSLab.ps1
```

### Manual phase 2 — design + build (repo root, elevated PowerShell)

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

# Low-level delete-and-rebuild. Shared parent disks remain intact.
tools\Build-Lab.ps1 -Name 01-hello-lab -Purge
```

The plain build command refuses to overlay an existing run folder. The legacy
`Build-Lab.ps1 -Purge` rebuild shortcut now routes deletion through the same
elevated, confirmed `Lab.ps1 Purge` safety checks. New labs link `ParentDisks\`
to `.run\parent-disks` by default, so expensive VHDs survive purges and are
reused across labs. Use `-IsolatedParentDisks` only when a lab requires its own
disposable parent images; on a rebuild it also provides explicit consent to
delete the existing isolated parent directory.

### Manual phase 3 — run (inside the lab's run folder, elevated PowerShell)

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
.\tools\New-Lab.ps1 -Name 03-storage-spaces
# Edit LabConfig.ps1 and media.json, then:
.\tools\Lab.ps1 Status 03-storage-spaces
.\tools\Lab.ps1 Up 03-storage-spaces -MediaRoot .\ISOs
```

Conventions:

- One folder per lab under `labs/`, numbered `NN-short-name`.
- Each lab is self-contained: its own `LabConfig.ps1` (the declarative
  definition), `media.json` (exact installation media), and `README.md`.
- `media.json` identifies one Server ISO, its supplied parent names, and an
  exact recipe for every non-server parent VHDX.
- A unique, wildcard-free `Prefix` per lab keeps VMs and switches isolated.
- Optional `scripts\Configure.ps1` and `tests\Test-Lab.ps1` hooks receive the
  generated run folder through a mandatory `-RunPath` parameter. All files
  under `scripts\` are staged and fingerprinted together.
- Parent disks are expensive to build and reusable. Builds link each lab to the
  shared `.run\parent-disks` store; see `docs/mslab.md` for seeding details.

See [docs/roadmap.md](docs/roadmap.md) for the current validated state, the
fresh-chat handoff, and the planned advanced lab sequence.

## Reproducibility

What makes a lab here reproducible:

1. **Pinned MSLab archive** — version plus SHA-256 in `tools/mslab.version` and
   `tools/mslab.sha256` (currently `v26.06.1`). Downloads are rejected if the
   checksum differs. The separately downloaded `Convert-WindowsImage.ps1`
   helper also has its own checksum pin.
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
