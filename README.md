# Microsoft Labs

A master repository for reproducible Microsoft / Hyper-V lab environments built
on [MSLab](https://github.com/microsoft/MSLab). It is designed to grow lab by
lab while staying organized, extensible, and reproducible.

## Learning comes before automation

Automation prepares the boring foundation; the learner configures the
technology the lab is teaching.

`Up` may build VMs, create the disposable domain, join prerequisite clients,
stage tools, generate credentials, and verify that the starting environment is
healthy. It must not create the LAPS policy, GPO, delegation, event
subscription, firewall rule, certificate service, or other outcome named in
the lesson. Tests observe learner work and explain failures; they do not repair
it.

This is the repository-wide rule for every lab going forward. The complete
contract, including the allowed foundation boundary and requirements for
`LEARN.md`, is in [docs/learning-model.md](docs/learning-model.md).

Labs also distinguish implementation from normal operations. After building a
technology with reproducible native commands, the learner uses the GUI,
console, portal, shell, or API that the real administrative role normally uses
for day-two work.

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
│   ├── learning-model.md       # foundation automation vs learner-owned work
│   ├── mslab.md                # how MSLab works + how we pin it
│   ├── vm-access.md            # VMConnect GUI access and credential paste workflow
│   └── roadmap.md              # validated state, handoff, and advanced labs
├── tools/
│   ├── mslab.version           # pinned MSLab release tag  (the pin)
│   ├── mslab.sha256            # verified hash of the pinned release archive
│   ├── convert-windows-image.sha256 # pin for MSLab's downloaded VHD converter
│   ├── Get-MSLab.ps1           # fetch the pinned MSLab release into .run/
│   ├── Install-LabHost.ps1     # idempotent Hyper-V host prep
│   ├── Initialize-ParentDiskStore.ps1 # seed shared VHDs with hard links
│   ├── Lab.ps1                 # status/prepare/deploy/test/recover/cleanup/purge
│   ├── Get-LabStatus.ps1       # state + config-drift inspection
│   ├── Prepare-Lab.ps1         # resumable, manifest-driven preparation
│   ├── Deploy-Lab.ps1          # guarded deployment wrapper
│   ├── Recover-LabHydration.ps1 # recover verified interrupted DC hydration
│   ├── New-WindowsParentDisk.ps1 # noninteractive client VHD creation
│   ├── New-Lab.ps1             # scaffold a new lab from the template
│   ├── Build-Lab.ps1           # assemble a run folder for a lab
│   └── Test-Lab.ps1            # validate source/media and observational checks
├── labs/
│   ├── _template/              # README + LEARN skeleton for a new lab
│   ├── 01-hello-lab/           # minimal smoke-test lab
│   ├── 02-win11-domain-client/ # Server management + secured Win11 client
│   └── 03-ad-security-baseline/ # learner-built Windows LAPS exercise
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

# Re-run repository/media checks plus a lab-owned observational check.
.\tools\Lab.ps1 Test 02-win11-domain-client -MediaRoot .\ISOs

# Tear down VMs and switches while preserving shared parent disks.
.\tools\Lab.ps1 Cleanup 02-win11-domain-client

# Optional from-scratch reset: delete the prepared run folder too.
.\tools\Lab.ps1 Purge 02-win11-domain-client
```

`Up` is state-aware: completed parent disks and DC hydration are reused. For a
long first preparation, reissue `Prepare` and then `Deploy`. If deployment was
interrupted, `Status` directs you to the guarded incremental resume path. When
MSLab already completed and only the lab-owned foundation hook failed, one
`Up <lab> -MediaRoot .\ISOs -Incremental` restages the hook and resumes it
without redeploying the VMs. A foundation hook may repair prerequisites, but
must never complete the lesson. Installation media selection and client-parent
creation are driven by `media.json`, so there are no ISO/edition/name prompts.

If DC hydration itself is interrupted, `Status` directs you to the guarded
`Recover` action before Purge and a fresh `Up`.

Lab 03's source now follows the learning boundary: it declares only `DC`,
`Management`, and `Client01`, prepares prerequisite management tools, checks
foundation health and clean LAPS state, and creates an explicit `Foundation`
checkpoint. The learner configures Windows LAPS. The three-VM foundation has
been freshly deployed and restored through its authenticated reset path.
Completing the guided exercise remains learner work, not a deployment step.

Lab 03 also establishes the credential pattern for future labs: `Prepare` or
`Up` generates a random lab-only credential and protects it with current-user
DPAPI in the disposable run folder. The learner should not have to invent or
reuse a password. `Lab.ps1 Session 03-ad-security-baseline` uses that protected
credential to enter `Management` through PowerShell Direct without displaying
or copying the password. `Lab.ps1 Reset 03-ad-security-baseline` explicitly
restores the authenticated `Foundation` checkpoints.

The password is never written to source, runtime `LabConfig.ps1`, command-line
arguments, lifecycle JSON, or transcripts. `Purge` deletes its protected
run-local copy; shared parent disks never receive the credential. Advanced
users may supply `-Credential` for a brand-new or not-yet-hydrated run; the
lifecycle validates it before long-running preparation begins.

### When `Up` stops

The lifecycle has four separate boundaries:

| Boundary | What failed | Normal response |
|----------|-------------|-----------------|
| **Preparation** | Media validation, parent creation, or DC hydration | Fix the reported prerequisite and rerun `Up`; use `Recover`/`Purge` only when `Status` explicitly identifies interrupted hydration. |
| **Deployment** | MSLab VM and switch creation | Run `Status` and follow its guarded incremental or cleanup instruction. |
| **Foundation configuration** | The VMs exist, but prerequisite setup stopped before the lesson | Correct the checked-in foundation hook and use the incremental command below. Do not complete the lesson through the hook. |
| **Exercise check** | `Lab.ps1 Test` found an incomplete or incorrect learner outcome | Read the reported evidence, return to the relevant `LEARN.md` step, and correct it with the native learner workflow. The test must not remediate it. |

The normal recovery command after a trusted deployment or configuration
failure is:

```powershell
.\tools\Lab.ps1 Up <lab> -MediaRoot .\ISOs -Incremental
```

That command always runs preparation first, which restages the complete current
lab-owned content. Deployment then permits a resume only when its provenance,
VM folders, and live Hyper-V inventory authenticate the existing deployment.

`Cleanup` is the normal parking state: it removes Hyper-V resources but keeps
the hydrated DC and other preparation checkpoints for a quick redeploy. Run
`Purge` when you also want `.run\labs\<lab>` removed; run `Cleanup` first when
deployment records, VM artifacts, or Hyper-V resources exist. Purge performs
an elevated Hyper-V safety check, prompts before deletion, and preserves a
linked shared parent-disk store. `-WhatIf` previews the operation and
`-Confirm:$false` is the explicit noninteractive form. A run-local
`ParentDisks` directory additionally requires `-DeleteIsolatedParentDisks`.

For Windows desktop access, VM names, generated-credential clipboard handling,
and the required VMConnect **Basic Session Mode** workflow, see
[Access lab VMs](docs/vm-access.md).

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
.\tools\New-Lab.ps1 -Name 04-ad-enterprise-topology
# Edit LabConfig.ps1 and media.json, then:
.\tools\Lab.ps1 Status 04-ad-enterprise-topology
.\tools\Lab.ps1 Up 04-ad-enterprise-topology -MediaRoot .\ISOs
```

Conventions:

- One folder per lab under `labs/`, numbered `NN-short-name`.
- Each lab is self-contained: its own `LabConfig.ps1` (the declarative
  definition), `media.json` (exact installation media), `README.md` (operator
  reference), and a short `LEARN.md` (guided learner path).
- `media.json` identifies one Server ISO, its supplied parent names, and an
  exact recipe for every non-server parent VHDX.
- A unique, wildcard-free `Prefix` per lab keeps VMs and switches isolated.
- Optional `scripts\Configure.ps1` and `tests\Test-Lab.ps1` hooks receive the
  generated run folder through a mandatory `-RunPath` parameter. All files
  under `scripts\` are staged and fingerprinted together. `Configure.ps1`
  prepares prerequisites only; it must not complete a learning objective.
  `Test-Lab.ps1` observes foundation and exercise state without repairing it.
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
5. **Disposable run area** — the foundation can be rebuilt, while guided
   learner changes remain deliberate, observable, and resettable rather than
   hidden deployment requirements.

Validate the repository, or verify local media against the manifest:

```powershell
tools\Test-Lab.ps1
tools\Test-Lab.ps1 -Name 01-hello-lab -MediaRoot C:\LabSources -Strict
```
