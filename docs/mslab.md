# MSLab

[MSLab](https://github.com/microsoft/MSLab) is a set of PowerShell scripts from
Microsoft that automate building nested Hyper-V labs. We treat it as a pinned,
external dependency — not part of our source.

MSLab is foundation automation. It removes the repetitive work of creating
disks, VMs, networks, a disposable domain, and joined prerequisite machines.
It does not define the lesson and must not configure the technology the learner
is meant to practice. See [learning-model.md](learning-model.md).

## How we pin it

- The release tag and archive SHA-256 live in
  [`tools/mslab.version`](../tools/mslab.version) and
  [`tools/mslab.sha256`](../tools/mslab.sha256) (currently `v26.06.1`).
- MSLab downloads `Convert-WindowsImage.ps1` separately during prerequisites;
  [`tools/convert-windows-image.sha256`](../tools/convert-windows-image.sha256)
  pins that executable helper before either Server or client parent creation.
- [`tools/Get-MSLab.ps1`](../tools/Get-MSLab.ps1) downloads that exact release
  and extracts its `Scripts\` folder to `.run\mslab\<tag>\Scripts` (gitignored).
- MSLab's own MIT `License` is copied alongside the fetched scripts.

**Bumping the version:** download the new release archive, update both manifest
files, then run `tools\Get-MSLab.ps1 -Force`. Refresh a lab with
`tools\Build-Lab.ps1 -Name <lab> -Refresh`, or cleanup and use `-Purge` for a
complete rebuild. The download is rejected unless its SHA-256 matches.

## The run-area model

We never run MSLab in the repo. `tools\Build-Lab.ps1 -Name <lab>` assembles a
disposable run folder:

```
.run\labs\<lab>\
├── 1_Prereq.ps1            \
├── 2_CreateParentDisks.ps1  |  pinned MSLab scripts
├── 3_Deploy.ps1             |  renamed to Deploy.ps1 by 2_CreateParentDisks
├── Cleanup.ps1             /
├── LabConfig.ps1           <- copied from labs\<lab>\LabConfig.ps1
├── LabContent\             <- staged lab-owned hooks/docs/config
├── .lab-state.json         <- preparation inputs + artifact provenance
├── .lab-deployment-attempt.json <- trusted resume record while deployment runs
├── .lab-deployment.json    <- successful deployment/configuration record
├── ParentDisks\            <- junction to .run\parent-disks by default
└── <VM folders>            <- created by Deploy.ps1
```

## Lifecycle front door

`tools\Lab.ps1` keeps everyday work at the repository root while preserving
MSLab's original stages underneath:

| Action | Purpose |
|--------|---------|
| `Status` | Inspect config drift, parent disks, preparation, deployment artifacts, and the exact next command. |
| `Prepare` | Strictly verify media, assemble/resume the run, create declared parents, and hydrate the DC. |
| `Deploy` | Refuse stale or incomplete state, then invoke MSLab deployment. |
| `Up` | Run `Prepare` followed by `Deploy`; lab-owned content is restaged and completed preparation checkpoints are reused. |
| `Test` | Validate source/media and run an observational foundation or exercise check when present; never remediate learner state. |
| `Session` | Enter a lab-provided learner session with the protected run credential; no password is displayed or copied. |
| `Reset` | Explicitly discard learner changes by restoring a lab-provided authenticated foundation checkpoint. |
| `Cleanup` | Invoke MSLab teardown without changing directories. |
| `Recover` | Safely remove a run-owned temporary VM and switch after interrupted DC hydration. |
| `Purge` | When undeployed, delete the disposable run folder while preserving linked shared parent disks. |

Preparation appends machine-local settings only to the ignored runtime copy of
`LabConfig.ps1`: the exact manifest-selected Server ISO plus MSLab's automatic
cleanup/window-close switches. `.lab-state.json` records hashes and provenance,
but status always verifies the actual files as well. The checked-in source is
never rewritten with host-specific paths.

A lab may declare `CredentialEnvironmentVariable` and leave `AdminPassword`
empty in source. When no protected credential exists, its first `Prepare` or
`Up` automatically generates a cryptographically random, 32-character
lab-only credential for the configured domain administrator. No prompt is
shown, and the password is never displayed. Supplying `-Credential` is an
optional override for a new or not-yet-hydrated run; the lifecycle validates
it before long-running preparation begins. A custom credential must use the
configured administrator name and a 20–127 character password with uppercase,
lowercase, digit, and symbol characters. To remain safe through MSLab's
generated files, only ASCII letters, digits, and `!@#%^*-_=+` are accepted,
and the password cannot contain an account name used during hydration,
including the configured administrator or built-in `Administrator`.

The lifecycle exports the credential with Windows DPAPI into the lab's ignored
run directory, restricts its ACL, and gives child processes only the file path
through a process-scoped environment variable. The plaintext never appears in
source, the staged `LabConfig.ps1`, command arguments, lifecycle state, or
logs. The same protected credential enables resumable deployment and clean
redeployment. If it is lost or unreadable after DC hydration—for example,
because a different Windows account or machine is used—run Cleanup if the lab
is deployed, then Purge and prepare a new run. Changing the credential after
hydration requires the same Cleanup/Purge sequence.

A hands-on lab must also give the learner a simple, safe way to enter the
required administrative session. Requiring the learner to extract CLIXML,
invent a replacement password, or copy a secret through logs is not
acceptable. A lab that needs interactive credentials provides a staged
`Enter-LearnerSession.ps1` hook and is entered through `Lab.ps1 Session`.

When a learner needs a Windows desktop, use the repository-wide
[VM access guide](vm-access.md). It documents Hyper-V VMConnect, why the
pre-logon clipboard workflow uses Basic Session Mode, how generated
credentials are copied without displaying them, and what every lab README
must say about GUI sign-in.

### Recover an interrupted DC hydration

If `Status` reports an interrupted DC hydration, do not rerun `Prepare`.
Recover the temporary Hyper-V resources, discard the partial run, and start
again:

```powershell
.\tools\Lab.ps1 Recover <lab>
.\tools\Lab.ps1 Purge <lab>
.\tools\Lab.ps1 Up <lab> -MediaRoot .\ISOs
```

`Recover` removes a VM named `DC` only when its configuration and every
attached disk are inside that lab's disposable run directory. It removes a
`DC_HydrationSwitch_<guid>` only when that private switch is attached to the
verified VM and no other VM uses it. A switch named only in the transcript is
left for manual inspection. `Recover` never deletes the run folder or shared
parent disks; the separate guarded `Purge` action remains explicit. If recovery
itself is interrupted, run `Recover` again: a DPAPI-protected in-progress
journal preserves the already-verified Hyper-V identities until it finishes.

Manifest entries with `"role": "support"` are copied from `-MediaRoot` to
`LabSupport\` only after checksum and optional byte-length verification. Their
staged hashes are part of preparation provenance and are rechecked before
deployment, so a foundation hook cannot consume an unpinned baseline or
tool archive.

Every manifest-declared shared parent receives a small provenance record under
`ParentDisks\.metadata\`, including the Server parents created by MSLab and
client parents created from an explicit recipe. Reusing the same VHDX filename
with different source media, image name, or size is rejected instead of
silently sharing the wrong OS.

An interrupted deployment is deliberately not guessed at from folders alone.
`Status` calls a deployment live-verified only after a successful elevated
Hyper-V query; otherwise it distinguishes recorded/unverified state from
partial or stale artifacts. `Deploy` writes a provenance record before MSLab
starts; `Deploy -Incremental` is allowed only when that attempt or a prior
successful deployment authenticates the existing artifacts. Legacy/unverified
VMs require `Cleanup` instead of being silently certified as current. Cleanup
independently verifies the runtime prefix, configuration provenance, and pinned
MSLab scripts.

If MSLab completed but a lab-owned foundation hook failed, the incremental
path requires the successful MSLab transcript plus the complete expected VM
folders and live Hyper-V inventory. It then skips MSLab and resumes only the
foundation hook. `Lab.ps1 Up <lab> -MediaRoot .\ISOs -Incremental` is the
single-command path when corrected lab-owned scripts also need to be restaged.
Every `Up`, including an incremental one, runs `Prepare` first; preparation
replaces the staged `LabContent\` tree with the current lab source before the
guarded deployment decision.

### Failure boundaries and recovery

Treat the last completed boundary as evidence instead of treating every failure
as a broken VM:

- **Preparation** validates media and builds reusable parents and the hydrated
  DC checkpoint. Fix the reported input and rerun `Up`. Interrupted DC
  hydration is the exception: use the `Recover` sequence above when `Status`
  directs it.
- **Deployment** is MSLab topology creation. `Status` decides whether the
  recorded attempt and live Hyper-V objects support an incremental resume or
  require Cleanup.
- **Foundation configuration** starts only after the MSLab deployment exists.
  A hook may prepare prerequisites but must stop before the first learner task.
  Its failure normally preserves useful VMs and preparation checkpoints.
- **Exercise checking** is the separate `Test` action. It reports whether the
  foundation is ready or which learner outcomes exist; it does not repair that
  state.

For a trusted deployment or configuration failure, correct the source and use
one recovery command:

```powershell
.\tools\Lab.ps1 Up <lab> -MediaRoot .\ISOs -Incremental
```

Do not use the learner exercise as an improvised repair for a broken
foundation. Correct prerequisite automation in source and resume it. After the
foundation is healthy, manual guest administration described by `LEARN.md` is
the point of the lab. Do not Purge merely because a foundation hook failed;
Purge is reserved for the explicit from-scratch cases reported by `Status`.

Cleanup is the normal teardown because it retains preparation checkpoints for
fast redeployment. `Lab.ps1 Purge <lab>` is the separate from-scratch reset:
run Cleanup first when deployment evidence exists. Purge requires elevated
Hyper-V safety checks, prompts before deleting `.run\labs\<lab>`, and leaves
that run folder absent. `-WhatIf` previews it and `-Confirm:$false` deliberately
suppresses the prompt. A linked shared `ParentDisks` target survives; deleting
an isolated run-local parent directory requires `-DeleteIsolatedParentDisks`.

Builds also stage the complete lab definition under `LabContent\`. Advanced
labs may define `scripts\Configure.ps1` (run from the staged copy after deploy)
and `tests\Test-Lab.ps1` (run from checked-in source by the `Test` action). The
lifecycle wrappers pass `-RunPath` to both hooks. The complete `scripts\` tree
is fingerprinted, so changes to helper or policy files cannot be hidden behind
an unchanged `Configure.ps1`. The configuration hook is restricted to the
declared foundation. Use guarded incremental `Up` to restage prerequisite
fixes, never to apply the lesson for the learner.

### Foundation-hook design

Before writing a hook, list the lab's learning objectives. The hook may prepare
only what the learner needs in order to begin. If it creates a policy, role,
delegation, subscription, certificate, or security setting named in those
objectives, its scope is wrong.

Typical allowed work includes:

- validating and starting prerequisite services;
- installing a management console or module that is not itself the lesson;
- joining prerequisite machines to the disposable domain;
- correcting foundation-only DNS and networking;
- verifying computer identity, domain membership, DNS, secure channel, and
  required service reachability; and
- creating the documented starting checkpoint.

The hook should also support a negative starting-state assertion: the first
learner outcome must still be absent.

A successful PowerShell Direct or remoting connection proves authentication,
not authorization. Before privileged prerequisite work, check the effective
token in the same session and fail closed. PowerShell Direct also bypasses the
guest network, so separately verify the network path the learner will use.

The hook must not silently repair exercise-owned state. For example, a LAPS
foundation check may report that the schema or policy is already configured,
but it must not extend the schema, create the policy, delegate rights, or rotate
a password.

`Test-Lab.ps1` follows the same boundary. It may identify starting, completed,
and broken exercise states and produce evidence. It may not change one state
into another. Checkpoint restore or exercise cleanup is a separate explicit
action.

## Three-phase workflow (manual checkpoints)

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
`LabConfig.ps1`. A plain build creates a new run folder and refuses to overlay
an existing one. Use `-Refresh` to preserve generated state, or cleanup the lab
and use `-Purge` for a guarded delete-and-rebuild. That legacy shortcut routes
through `Lab.ps1 Purge`, including elevation, Hyper-V checks, and confirmation;
`-Force` remains an alias for `-Purge`. Shared parent disks are outside the run
folder and survive either operation.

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
OS. `Build-Lab.ps1` creates a directory junction from each new run folder's
`ParentDisks\` to `.run\parent-disks`. MSLab continues using its expected local
path while every lab sees the same VHD files.

Seed the store from an older isolated run without copying multi-gigabyte VHDs:

```powershell
tools\Initialize-ParentDiskStore.ps1 `
  -SourcePath .run\labs\01-hello-lab\ParentDisks
```

The script creates NTFS hard links, so both old and shared paths remain valid
and consume only one file's worth of storage. Source and store must be on the
same NTFS volume. New parent disks created through any linked lab immediately
appear in the shared store.

Use `Build-Lab.ps1 -Name <lab> -IsolatedParentDisks` for a lab that intentionally
needs private parents. A purge deletes isolated parents, but always detaches a
shared-store junction before recursively deleting the run folder.

Record the exact source media and hash in the lab's `media.json`; see
[isos.md](isos.md).
