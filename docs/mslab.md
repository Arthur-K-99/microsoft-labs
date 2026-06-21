# MSLab

[MSLab](https://github.com/microsoft/MSLab) is a set of PowerShell scripts from
Microsoft that automate building nested Hyper-V labs. We treat it as a pinned,
external dependency — not part of our source.

## How we pin it

- The pinned release tag lives in [`tools/mslab.version`](../tools/mslab.version)
  (currently `v26.06.1`).
- [`tools/Get-MSLab.ps1`](../tools/Get-MSLab.ps1) downloads that exact release
  and extracts its `Scripts\` folder to `.run\mslab\<tag>\Scripts` (gitignored).
- MSLab's own MIT `License` is copied alongside the fetched scripts.

**Bumping the version:** edit `tools/mslab.version`, run `tools\Get-MSLab.ps1`,
then `tools\Build-Lab.ps1 -Name <lab> -Force` to re-assemble against the new
release. Pinning means a lab that worked yesterday still works tomorrow.

## The run-area model

We never run MSLab in the repo. `tools\Build-Lab.ps1 -Name <lab>` assembles a
disposable run folder:

```
.run\labs\<lab>\
├── 1_Prereq.ps1            \
├── 2_CreateParentDisks.ps1  |  pinned MSLab scripts
├── Deploy.ps1               |  (renamed from 3_Deploy.ps1 by 2_CreateParentDisks)
├── Cleanup.ps1             /
├── LabConfig.ps1           <- copied from labs\<lab>\LabConfig.ps1
├── ParentDisks\            <- built by 2_CreateParentDisks (large, gitignored)
└── <VM folders>            <- created by Deploy.ps1
```

## Three-phase workflow

Working directory matters. The rule is simple:

| Phase | Command(s) | Run from |
|-------|------------|----------|
| **Build** | `tools\Build-Lab.ps1 -Name <lab>` | repo root |
| **Run** | `.\1_Prereq.ps1` … `.\Deploy.ps1` | the lab's run folder |
| **Teardown** | `.\Cleanup.ps1` | the lab's run folder |

### Phase 2: build (repo root, elevated PowerShell)

```powershell
tools\Build-Lab.ps1 -Name <lab>
```

Assembles `.run\labs\<lab>\` from the pinned MSLab scripts + the lab's
`LabConfig.ps1`. Safe to re-run with `-Force` to reset.

### Phase 3: run (inside the run folder, elevated PowerShell)

```powershell
cd .run\labs\<lab>

.\1_Prereq.ps1                # downloads required DSC modules into this folder
.\2_CreateParentDisks.ps1     # opens a file browser - point it at your Server ISO
.\Deploy.ps1                  # provisions the VMs defined in LabConfig.ps1
```

### Teardown and redeploy

```powershell
# Still inside .run\labs\<lab>
.\Cleanup.ps1
```

`Cleanup.ps1` removes the VMs, virtual switches, and the `LAB\VMs\` + `temp\`
folders — but leaves `ParentDisks\` intact.

Because `Deploy.ps1` creates thin differencing disks off those parent VHDs rather
than copying them, a redeploy after cleanup skips `2_CreateParentDisks.ps1`
entirely and takes ~5–15 minutes instead of the 30–60+ minutes the initial parent
disk build requires. This makes cleanup → redeploy the normal iteration loop when
you want a fresh lab.

## Reusing parent disks across labs

Parent disks are expensive to build and identical across labs that use the same
OS. To avoid rebuilding per lab, build them once and point other labs at the
shared copy — either by copying the built `ParentDisks\` into a new run folder
before `Deploy.ps1`, or via MSLab's parent-disk path settings in `LabConfig.ps1`.
Record the OS build you built against in [isos.md](isos.md).
