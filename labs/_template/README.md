# Lab: __LABNAME__

> One-line purpose of this lab.

## What it deploys

- **DC** — domain controller, provisioned automatically by MSLab.
- **Management** — _describe role_.

## Learning boundary

**Automation prepares:**

- _list only the topology and prerequisites needed to begin_;
- _state the exact domain/network/join state_; and
- _name any prerequisite tools installed for the learner_.

**The learner configures:**

- _list the technology and decisions this lab teaches_.

**Automation intentionally does not configure:**

- _name the GPOs, roles, policies, delegation, subscriptions, or other outcomes
  that must still be absent when deployment finishes_.

If deployment completes a learning objective, move that work out of the
configuration hook and into `LEARN.md`. See
[../../docs/learning-model.md](../../docs/learning-model.md).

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

After deployment, run the foundation check, then open `LEARN.md`. It should
guide the learner through one small configuration task at a time instead of
repeating this operator reference.

Document the exact VM names, qualified GUI sign-in account, credential source,
and whether GUI access is required. Link learners to the shared
[VM access guide](../../docs/vm-access.md), including its VMConnect Basic
Session Mode clipboard workflow, rather than assuming that `Ctrl+V` works at
the Windows sign-in screen.

Also identify the interface used for normal day-two operations and the real
operator role that uses it. `LEARN.md` must include a performed operational
workflow, not only implementation commands and verification.

The first test must confirm that the declared foundation is healthy **and that
the first learner outcome has not already been configured**. Later tests may
report exercise progress, but must not remediate it.

Use separate `Prepare` and `Deploy` actions when you want to stop between the
expensive, resumable preparation checkpoints.

If VM deployment succeeds but a foundation hook stops, do not perform the
lesson as an improvised repair and do not purge the lab. Inspect `Status`,
correct only the versioned prerequisite hook, and use the guarded resume:

```powershell
.\tools\Lab.ps1 Up __LABNAME__ -MediaRoot C:\LabSources -Incremental
```

`Up` restages the current lab-owned content before it resumes. Reserve
`Cleanup` and `Purge` for the cases where `Status` cannot trust the deployed
topology or a clean-redeployment exercise explicitly requires them.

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
- `Configure.ps1` is a foundation hook. It may establish prerequisite
  networking, domain membership, tools, and checkpoints; it must not configure
  anything named in the learning objectives.
- `Test-Lab.ps1` is observational. It can distinguish starting, completed, and
  broken states, but it must not change a failed state into a passing one.
- Reset or remediation belongs in a separate, explicit learner action.
- A successful remote logon proves authentication, not authorization.
  Foundation hooks must still fail closed before privileged prerequisite work.
- PowerShell Direct bypasses guest networking. Foundation health checks must
  independently prove the network services the learner needs.
- Give each setting one owner. During an exercise, that owner is normally the
  learner using the native tool described in `LEARN.md`.
- Automating a technology is allowed only when automation itself is the stated
  lesson or the technology was taught in an earlier prerequisite lab.
- The checked-in password is for an isolated disposable lab only. Override it
  before connecting the lab to any untrusted network.
- Validated OS build: _record in docs\isos.md_.
