# Lab roadmap and handoff

This document records the current validated state and the planned progression
from foundational Hyper-V automation into advanced Microsoft infrastructure
labs. It is the starting point for a new Codex chat.

## Current state

### Baseline

The repository baseline is merged and includes:

- A checksum-pinned MSLab dependency.
- SHA-256-pinned installation media manifests.
- Safe lab scaffolding and guarded run-folder assembly.
- PowerShell/Pester validation and GitHub Actions CI.

The `codex/win11-domain-client` milestone adds Lab 02, shared parent disks under
`.run\parent-disks`, and the state-aware lifecycle front door. The topology,
media manifests, cleanup, purge, and repository tests have been validated
locally as one foundational change for the advanced labs.

### `01-hello-lab`

Minimal Server 2025 smoke test. It proved host preparation, parent-disk
creation, domain-controller hydration, deployment, cleanup, and redeployment.

### `02-win11-domain-client`

First complete client/server lab:

- Windows Server 2025 DC and management VM.
- Windows 11 Enterprise 25H2 client, build `26200.6584`.
- Domain join and secure channel validated.
- AD DNS and DHCP validated.
- Client internet routing validated.
- WinRM management from `Management` to `Client01` validated.
- Secure Boot and vTPM validated from the host and guest.
- Restart persistence validated.
- DC time-server configuration corrected and AD health checks passed.

The lab definition sets `MGMTNICs = 1` for member VMs. MSLab otherwise creates
two DHCP management NICs, resulting in two DNS records per hostname. A clean
lifecycle-managed redeployment on July 15, 2026 completed in approximately
6 minutes 29 seconds, started all expected VMs, and created no `Management2`
adapter. The run was then cleanly removed with `Cleanup` and the guarded
delete-only `Purge` action.

Current disposable state is intentionally empty: `Status` reports
`Built: False`, `Prepared: no`, and `Deployed: no`. Shared Server 2025 Core,
Server 2025, Windows 11, and tools parent disks remain in
`.run\parent-disks`, so future labs reuse the expensive OS images.

## Immediate handoff

Lab 02 and the lifecycle tooling are ready for review as the foundation for lab
03. After this milestone is merged, begin `03-ad-security-baseline`. Lab 02 does
not need to stay deployed; rebuild it only when its topology is needed for a
replay or comparison.

Useful checks:

```powershell
.\tools\Lab.ps1 Status 02-win11-domain-client
# Optional replay from the current purged state.
.\tools\Lab.ps1 Up 02-win11-domain-client -MediaRoot .\ISOs

$credential = Get-Credential -UserName 'CORP\LabAdmin' `
    -Message 'Enter the lab domain administrator password'
Enter-PSSession -VMName MSLab-02-win11-DC -Credential $credential
Get-DhcpServerv4Lease -ScopeId 10.0.0.0 |
    Select-Object HostName,IPAddress,AddressState
Get-DnsServerResourceRecord -ZoneName 'corp.contoso.com' -RRType A |
    Where-Object HostName -in 'Client01','Management'
Exit-PSSession
```

From the repository root:

```powershell
.\tools\Lab.ps1 Test 02-win11-domain-client -MediaRoot .\ISOs
Invoke-Pester -Script .\tests\LabTools.Tests.ps1
```

## Next lab: `03-ad-security-baseline`

Build a repeatable Active Directory endpoint-security baseline on the proven
Server 2025/Windows 11 topology.

### Proposed topology

| VM | OS | Role |
|----|----|------|
| `DC` | Windows Server 2025 | AD DS, DNS, DHCP, Group Policy |
| `Management` | Windows Server 2025 Core | Administrative jump box and policy tooling |
| `Client01` | Windows 11 Enterprise 25H2 | Managed domain endpoint |
| `Collector` | Windows Server 2025 Core | Windows Event Collector |

### Capabilities

- Windows LAPS with password backup to Active Directory.
- Separate workstation, server, and privileged-administration OUs.
- Administrative accounts separated from everyday user accounts.
- Defender Firewall baseline by profile.
- Advanced audit policy.
- PowerShell script-block, module, and transcription logging.
- Windows Event Forwarding from client/server systems to `Collector`.
- Reproducible GPO backup/import or policy-as-code generation.

### Acceptance criteria

- `Client01` receives all intended GPOs (`gpresult /h`).
- LAPS rotates and stores a retrievable local administrator password.
- A standard domain user cannot perform privileged administration.
- PowerShell and security events arrive at `Collector`.
- Firewall policy remains active after reboot.
- Cleanup and redeployment recreate the same OU/GPO/security configuration.
- No configuration depends on manual edits made only inside a VM.

### Implementation guidance

Keep topology in `LabConfig.ps1`. Put security provisioning in versioned scripts
or DSC resources under the lab directory rather than embedding large command
strings in the topology file. Document every policy setting and its validation
command in the lab README.

## Later labs

### `04-adcs-pki`

- Offline standalone root CA.
- Domain enterprise issuing CA.
- Certificate templates and auto-enrollment.
- Client/server authentication certificates.
- CRL/AIA publication and revocation testing.

### `05-failover-cluster-s2d`

- Multi-node failover cluster.
- Storage Spaces Direct.
- Cluster networking and validation.
- Node/storage failure and recovery exercises.
- Higher host RAM and disk requirements than earlier labs.

### `06-hybrid-identity`

- Microsoft Entra Connect or Cloud Sync.
- Hybrid users and groups.
- Device registration and sign-in validation.
- Requires a suitable Microsoft cloud tenant and careful secret handling.

## Lifecycle tooling before lab 03

The repository now has a state-aware front door:

```powershell
.\tools\Lab.ps1 Status <lab>
.\tools\Lab.ps1 Up <lab> -MediaRoot .\ISOs
.\tools\Lab.ps1 Test <lab> -MediaRoot .\ISOs
.\tools\Lab.ps1 Cleanup <lab>
.\tools\Lab.ps1 Purge <lab>
```

`Prepare-Lab.ps1` orchestrates strict validation, assembly, prerequisite
download, manifest-driven shared-parent provenance, and Server/DC hydration. MSLab's
individual stages remain real, resumable checkpoints. `Deploy-Lab.ps1` guards
against stale config and missing parents, while `Get-LabStatus.ps1` explains
the current state and next action. Build stages lab-owned configuration and
acceptance hooks under `LabContent\` for the advanced labs.
`Cleanup` retains the prepared run for quick reuse; `Purge` is the guarded
delete-only reset when the whole lab-specific run folder should be discarded.

Review the Lab 02 topology and lifecycle tooling as distinct areas within this
foundational milestone; their shared parent-disk and state contracts are tested
together.

## Fresh-chat prompt

Use this prompt in a new chat:

> Read `README.md`, `docs/roadmap.md`, and the repository guidance. Inspect the
> current Git branch and worktree. Confirm the Lab 02/lifecycle milestone is
> merged, then help implement `03-ad-security-baseline`
> according to the roadmap. Preserve the shared parent-disk store and verify all
> changes with the existing Pester and lab-validation tooling.
