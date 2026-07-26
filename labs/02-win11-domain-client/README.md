# Lab: 02-win11-domain-client

The first full lab: a Windows 11 25H2 endpoint joined to a Windows Server 2025
Active Directory domain and administered from a dedicated management VM.

## Learning boundary

Lab 02 proves the reusable prerequisite foundation. Automation creates the DC,
basic DNS/DHCP, management VM, and domain-joined Windows 11 client because
future lessons should not repeatedly spend the learner's time installing a
forest or joining the same kind of client.

It intentionally does not establish LAPS, custom security GPOs, administrative
tiering, delegated support roles, Windows Event Forwarding, PKI, or other
later lesson outcomes. Those controls must be created by the learner in the
lab that teaches them.

See the repository [learning model](../../docs/learning-model.md).
Use [LEARN.md](LEARN.md) to inspect the reusable foundation.

## Topology

| VM | OS | RAM | Role |
|----|----|-----|------|
| `DC` | Windows Server 2025 | MSLab default | AD DS, DNS, DHCP, routing |
| `Management` | Windows Server 2025 Core | 2 GB | Domain administration jump box |
| `Client01` | Windows 11 Enterprise 25H2 | 4 GB | Domain client with Secure Boot and vTPM |

All VMs use the isolated `MSLab-02-win11-` prefix and MSLab lab switch. Member
VMs explicitly use one management NIC; MSLab otherwise defaults to two DHCP
NICs and registers two DNS addresses for each hostname.

## Run the lab

From an elevated PowerShell at the repository root:

```powershell
.\tools\Lab.ps1 Status 02-win11-domain-client
.\tools\Lab.ps1 Up 02-win11-domain-client -MediaRoot .\ISOs
.\tools\Lab.ps1 Test 02-win11-domain-client -MediaRoot .\ISOs
```

The one-time migration from legacy artifacts was completed on July 15, 2026.
The validated disposable run was subsequently cleaned up and purged, so `Up`
is now the normal one-command path from the current clean state.

`Up` validates both ISO checksums, assembles or resumes the run folder, reuses
the shared Server 2025 parents, creates `Win1125H2_G2.vhdx` from the manifest if
it is missing, hydrates the DC, and deploys the topology. Completed preparation
checkpoints are detected from their real artifacts. If deployment itself is
interrupted, `Status` gives the explicit incremental-resume or cleanup command.

For a long first run, preparation and deployment can be kept separate:

```powershell
.\tools\Lab.ps1 Prepare 02-win11-domain-client -MediaRoot .\ISOs
.\tools\Lab.ps1 Deploy 02-win11-domain-client
```

The build links `ParentDisks\` to the shared `.run\parent-disks` store. Existing
Server 2025 and Windows 11 parents are reused without copying large VHD files.

## Manual MSLab checkpoints

The lower-level path remains available for troubleshooting. From the assembled
run folder, run prerequisites and Server/DC preparation first:

```powershell
.\1_Prereq.ps1
.\2_CreateParentDisks.ps1
```

Select the Server 2025 ISO from `ISOs\`. MSLab will detect the existing Server
parents in the shared store, then prepare the lab's reusable DC image.

MSLab's own current-client helper is interactive. The lifecycle runner instead
uses the separate manifest-driven `tools\New-WindowsParentDisk.ps1`; the
original MSLab helper remains available for manual use:

```powershell
.\ParentDisks\CreateParentDisk.ps1
```

In the prompts:

1. Select the Windows 11 Business 25H2 ISO from `ISOs\`.
2. Skip MSU selection unless separate updates are intentionally being tested.
3. Select the Windows 11 Enterprise image.
4. Enter `Win1125H2_G2.vhdx` as the VHD name.
5. Accept the default 127 GB dynamic size.

The explicit name avoids MSLab treating newer client build numbers as Insider
media and keeps `LabConfig.ps1` stable.

## Manual deploy

After both parent-disk steps complete:

```powershell
.\Deploy.ps1
```

`TelemetryLevel = 'Basic'` and `AutoStartAfterDeploy = 'All'` are declared in
`LabConfig.ps1`, so repeat deployments do not ask the telemetry or VM-start
questions again.

## Validated deployments

Validated on July 11, 2026 against MSLab `v26.06.1`:

- Windows Server parent build: `26100.32995`.
- Windows 11 Enterprise 25H2 parent build: `26200.6584`.
- `DC`, `Management`, and `Client01` provisioned and started successfully.
- Client vTPM, WinRM enablement, WCF disablement, domain-join unattend, tools
  disk, lab networking, and internet routing were applied.
- Deployment completed in approximately 5 minutes 48 seconds.

That deployment predates the `MGMTNICs = 1` correction and its transcript shows
MSLab adding `Management2`. It remains the historical in-guest acceptance run.

The lifecycle-managed topology was then cleanly redeployed on July 15, 2026:

- Existing shared Server 2025 and Windows 11 parent disks were adopted without
  rebuilding or copying them.
- Cleanup removed the legacy VMs and switch before a fresh deployment.
- The corrected deployment completed in approximately 6 minutes 29 seconds,
  started all three expected VMs, and was reported live-verified by `Status`.
- The deployment transcript contains no `Management2` adapter creation; each
  member VM uses the configured single management NIC.
- Strict media validation and the repository Pester suite passed.
- Final cleanup and `Purge` were verified after validation.

At this handoff, `.run\labs\02-win11-domain-client` is intentionally absent:
`Status` reports `Built: False`, `Prepared: no`, and `Deployed: no`. The shared
`Win2025_G2.vhdx`, `Win2025Core_G2.vhdx`, and `Win1125H2_G2.vhdx` parents remain
under `.run\parent-disks`, ready for this lab or the advanced labs.

## Acceptance checks

- `DC`, `Management`, and `Client01` are running.
- `Client01` is joined to `corp.contoso.com`.
- Secure Boot and vTPM are enabled on `Client01`.
- `Client01` resolves the domain, reaches the internet, and can be managed from
  `Management`.
- Cleanup followed by deployment produces the same topology without rebuilding
  parent disks.

## Teardown

```powershell
.\tools\Lab.ps1 Cleanup 02-win11-domain-client
```

Run that command from the repository root. Cleanup removes this lab's VMs and
switches; shared parent disks remain under `.run\parent-disks` for later labs.
To also discard the hydrated DC, logs, and lifecycle state after cleanup, run
this from an elevated PowerShell at the repository root:

```powershell
.\tools\Lab.ps1 Purge 02-win11-domain-client
```

Purge removes `.run\labs\02-win11-domain-client` but preserves the linked
shared parent-disk store. A later deployment must start with `Prepare` again.

```powershell
.\tools\Lab.ps1 Prepare 02-win11-domain-client -MediaRoot .\ISOs
```
