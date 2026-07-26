# Microsoft infrastructure mastery roadmap

This is the living curriculum and handoff for the repository. The goal is
deliberately broad: learn to design, build, secure, operate, troubleshoot,
recover, automate, and modernize Microsoft infrastructure from on-premises
Windows Server through hybrid services and into Azure and Microsoft 365.

The roadmap is lab-driven rather than certification-driven. Product coverage
is organized as a core path plus depth tracks because not every advanced topic
is a prerequisite for every other topic. Lab numbers show the recommended
learning order; the explicit dependency fields are authoritative.

## North star

By the end of this program, the lab should be able to model and explain:

- Enterprise Active Directory across sites and, in advanced tracks, forests.
- DNS, DHCP, IPAM, PKI, Group Policy, file services, network access, and RDS.
- Hyper-V, storage, failover clustering, high availability, backup, and
  disaster recovery.
- Windows deployment, patching, endpoint management, System Center, monitoring,
  and automation.
- Privileged access, endpoint and identity defense, detection engineering,
  incident response, and recovery from destructive attacks.
- Microsoft Entra, Intune, Configuration Manager cloud attach, Azure Arc,
  hybrid networking, hybrid storage, and unified security operations.
- Azure landing zones, identity, governance, IaaS, PaaS, networking, data
  protection, observability, reliability, security, and cost management.
- The tradeoffs between traditional, hybrid, and cloud-native designs rather
  than only the steps required to install a product.

No single lab is meant to imitate an entire production enterprise. Small labs
isolate a concept; capstones integrate several concepts and introduce realistic
failure, security, operational, and migration scenarios.

## Learning method

Every lab follows the same loop:

> Deploy foundation -> verify the starting point -> configure it yourself ->
> observe -> break -> diagnose -> repair -> explain

Automation removes prerequisite toil; it does not perform the lesson. Passing a
deployment script means only that the learner has a healthy place to start.
The learner then uses native administrative tools to create the state named in
the learning objectives.

Automation comes after understanding. A later exercise may ask the learner to
turn a previously completed manual procedure into PowerShell, DSC, Bicep, or
another repeatable form. That automation is itself the lesson; it is not a
substitute for the first encounter with the technology.

The repository-wide contract is defined in
[learning-model.md](learning-model.md).

## Resource and access classes

These are relative planning labels, not fixed hardware promises.

| Tag | Meaning |
|-----|---------|
| `small` | Similar to the current three-to-five-VM lab and suitable for frequent replay. |
| `medium` | More services or five-to-eight VMs; may need staged startup and careful memory allocation. |
| `large` | Nested clusters, many roles, or sustained storage/network load; verify host capacity first. |
| `physical` | The control plane can be learned virtually, but production-faithful RDMA, fault-domain, or multi-host behavior requires suitable physical hardware. |
| `licensed` | Requires evaluation media, product keys, trial entitlements, or subscriptions beyond the current Windows media. |
| `tenant` | Requires a Microsoft Entra or Microsoft 365 tenant and safe separation from real users and devices. |
| `cloud-cost` | Creates billable Azure resources; the lab must define a budget, expiry, and teardown test before deployment. |
| `legacy` | Teaches an installed-base technology so it can be secured, troubleshot, and migrated; it is not the default target design. |

Before implementing a `large`, `physical`, `licensed`, `tenant`, or
`cloud-cost` lab, record the concrete requirements and known limitations in
that lab's README.

## Definition of done for every new lab

Each lab must include all applicable items below:

1. Learning objectives, dependencies, topology, trust boundaries, and data
   flows.
2. CPU, memory, disk, media, license, tenant, and estimated cloud-cost
   requirements.
3. A unique wildcard-free prefix, `LabConfig.ps1`, pinned `media.json`, a lab
   README for operation, and a short `LEARN.md` that starts with one guided
   learner-owned task.
4. An explicit automation boundary: what deployment prepares, the exact
   starting state, what the learner configures, and what must still be absent
   when `Up` finishes. A foundation hook must not complete a learning
   objective.
5. An observational `tests\Test-Lab.ps1` hook that verifies foundation
   readiness and learner outcomes without remediation. It must accept the
   required `-RunPath` parameter.
6. Native administration and troubleshooting commands, plus the relevant
   advanced tools.
7. At least one deliberate break/fix exercise; advanced labs should have two or
   more independent faults.
8. Security, monitoring, patching, backup, rollback, and secret-handling
   considerations.
9. Machine-readable test evidence and a short operator runbook explaining the
   starting state, exercise states, normal progress messages, common failures,
   and the recovery path. Tests report evidence; they never make a failing
   exercise pass.
10. Foundation rebuild proof, an explicit reset to the same starting point,
    cleanup, and a recorded last validated date, commit, product version, and
    known limitations.

## Current engineering state

This section is a dated snapshot. A fresh task must verify the branch, worktree,
and runtime state before acting on it.

### Last reviewed: July 25, 2026

- The checksum-pinned MSLab, media-manifest, PowerShell/Pester, and GitHub
  Actions baseline is merged.
- Lab 02 remains the last fully recorded end-to-end lifecycle validation. Its
  historical milestone was commit `ab76eb8` on
  `codex/win11-domain-client`; verify current Git history rather than assuming
  that branch still describes the worktree.
- Lab 03 defines a DC/Management/Client01 foundation. Its hook installs
  prerequisite tools, checks foundation and negative LAPS state, and creates
  authenticated `Foundation` checkpoints. `Session` enters Management without
  revealing the generated credential; `Reset` restores those checkpoints
  explicitly.
- Lab 03 source validation passes. Its fresh three-VM foundation deployment
  and authenticated Foundation restore have been exercised. The complete
  guided learner exercise and repeat remain the end-to-end learning milestone.
- The source of truth is the repository; `.run\` is disposable runtime state.
- The shared Server 2025 Core, Server 2025 Desktop Experience, Windows 11, and
  tools parent disks remain under `.run\parent-disks`.
- Lab 02 was intentionally cleaned and purged after its last validation.
  `Status` reported `Built: False`, `Prepared: no`, and `Deployed: no`.
- Both existing introductory labs still use MSLab's public template password;
  repository validation warns about it. They are isolated teaching labs, not a
  credential pattern to carry into Lab 03 or any connected environment.
- Lab 03 chooses and protects its own runtime credentials automatically.
  Its learner-session action uses the protected value without requiring the
  user to invent, reset, print, or manually copy a password.

### `01-hello-lab`

Minimal Server 2025 smoke test. It proved host preparation, parent-disk
creation, domain-controller hydration, deployment, cleanup, and redeployment.

### `02-win11-domain-client`

The first complete client/server lab proved:

- A Windows Server 2025 domain controller and management VM.
- A Windows 11 Enterprise 25H2 domain client, build `26200.6584`.
- AD DS, DNS, DHCP, domain join, secure channel, and time service health.
- Client routing, name resolution, internet access, and WinRM administration.
- Secure Boot, vTPM, restart persistence, cleanup, and clean redeployment.
- Single management NIC behavior with `MGMTNICs = 1`, avoiding duplicate
  DHCP leases and DNS registrations for member VMs.

The last lifecycle-managed redeployment completed in approximately 6 minutes
29 seconds and created no `Management2` adapter. These timings and runtime
details are historical evidence, not permanent assumptions.

### Verify the handoff

From an elevated PowerShell at the repository root:

```powershell
git status --short --branch
.\tools\Lab.ps1 Status 03-ad-security-baseline
.\tools\Test-Lab.ps1
$pesterMajor = (Get-Module -ListAvailable Pester |
    Sort-Object Version -Descending |
    Select-Object -First 1).Version.Major
if ($pesterMajor -ge 5) {
    Invoke-Pester -Path .\tests -CI
} else {
    Invoke-Pester -Script .\tests\LabTools.Tests.ps1
}
```

Preserve unrelated worktree changes and `.run\parent-disks`. The next milestone
is to complete the Lab 03 learner guide, observe the configured and broken
states, restore Foundation, and repeat the exercise.

## Active milestone: `03-ad-security-baseline`

Lab 03 is a learner-built Active Directory security workshop. Its first
deliverable is Windows LAPS fundamentals. Deployment stops at a healthy
prerequisite environment; the learner performs the LAPS work with guided
native tools. Source validation is complete only after repository tests pass;
live validation additionally requires a fresh deploy, full exercise, reset,
and repeat.

**Depends on:** `02-win11-domain-client`

**Class:** `small`

### Learning objectives

- Explain what Windows LAPS protects and where its state is stored.
- Extend the AD schema for Windows LAPS using the native cmdlet.
- Create the target OU and delegate computer self-permission.
- Create, configure, and link a LAPS GPO.
- Apply policy to a client and verify it through event logs, `gpresult`, AD,
  and LAPS cmdlets.
- Delegate password read/reset rights, then prove an authorized and
  unauthorized result.
- Break one LAPS prerequisite, diagnose the evidence, and repair it.

### Foundation prepared by automation

| VM | OS | Starting role |
|---|---|---|
| `DC` | Windows Server 2025 | Healthy disposable AD DS, DNS, DHCP, and Group Policy prerequisite |
| `Management` | Windows Server 2025 | Domain-joined learner administration endpoint with required consoles/cmdlets |
| `Client01` | Windows 11 Enterprise 25H2 | Domain-joined target with no lab-created LAPS policy applied |

Automation may create and join these machines, generate the disposable
credential, install prerequisite management tools, verify DNS/secure-channel
health, and create a `Foundation` checkpoint.

When `Up` finishes, automation must **not** have:

- extended the LAPS schema;
- created or linked a LAPS GPO;
- delegated LAPS permissions;
- enabled LAPS policy on `Client01`;
- backed up or retrieved a LAPS password; or
- configured tiering, SCT security baselines, WEF, or lab-specific
  firewall/audit policy.

### Learner workflow

`LEARN.md` provides one task at a time:

1. Confirm the clean starting state.
2. Extend the schema.
3. Create the OU and permission boundary.
4. Build and link the policy.
5. Apply and observe it on `Client01`.
6. Retrieve and rotate the password with authorized access.
7. Prove that an unauthorized identity cannot read it.
8. Break one prerequisite, diagnose it, and repair it.
9. Reset to the `Foundation` checkpoint.

The guide explains each consequential choice but does not collapse the lesson
into a repository script. Native GPMC, AD Administrative Center, Event Viewer,
`gpresult`, and Windows LAPS cmdlets are the primary tools.

### Tests and reset

- The initial `Test` verifies foundation health and confirms that lesson-owned
  LAPS state is absent.
- Exercise checks are read-only and report which outcomes are present.
- Tests never extend the schema, create a GPO, delegate rights, run a repair,
  or rotate a password.
- Reset is an explicit checkpoint restore, separate from `Test`.
- A completed exercise is successful when the learner can explain the policy
  path and diagnose the deliberate failure, not merely when a script exits
  zero.

### Later security modules

Tiering and delegation, SCT baseline analysis, audit/firewall policy, and WEF
will receive their own guided modules under the same learning contract after
the LAPS module is reliable.

## Curriculum overview

| Phase | Focus | Exit gate |
|-------|-------|-----------|
| 0 | Reproducible lab engineering | Labs 01 and 02 rebuild cleanly from pinned inputs. |
| 1 | Secure Windows enterprise core | A two-site secured domain can be operated and recovered without routine Domain Admin use. |
| 2 | Hyper-V, storage, clustering, and resilience | A private datacenter scenario survives planned host, disk, network, and site faults within declared RTO/RPO. |
| 3 | Enterprise management, end-user computing, and defense | Devices and services can be deployed, patched, monitored, defended, and rolled back at scale. |
| 4 | Hybrid Microsoft infrastructure | Identity, devices, servers, network, data, and security operations are integrated with Azure through controlled pilots. |
| 5 | Azure and cloud architecture | A governed, private, observable, resilient workload platform is deployed through code and defended under failure. |

Phases are progression gates, not a claim that every numbered lab is a hard
dependency. Specialty tracks can run in parallel after their listed
prerequisites are complete.

Every curriculum entry below describes work the learner performs. Automation
may provide the prerequisite machines, network, base domain, media, credentials,
and reset path; it must not pre-complete the listed technology. A later entry
may inherit a result from an earlier completed lab only when that dependency is
stated explicitly.

The earlier `04-adcs-pki`, `05-failover-cluster-s2d`, and
`06-hybrid-identity` entries were provisional and had no lab directories. They
are deliberately reordered below: enterprise AD and network operations now
precede PKI, clustering follows the storage/virtualization foundation, and a
safe tenant foundation precedes hybrid identity.

## Phase 1 - Secure Windows enterprise core

| Lab | Build and learn | Depends on | Class |
|-----|-----------------|------------|-------|
| `03-ad-security-baseline` | Hands-on Windows LAPS first: the learner extends the schema, delegates rights, builds policy, verifies rotation/access, and repairs a deliberate failure. Later security topics become separate guided modules. | 02 | `small` |
| `04-ad-enterprise-topology` | A second DC, Sites and Services, subnets, site links, replication, FSMO/GC placement, time hierarchy, gMSAs, RODC, metadata cleanup, and health baselines. | 03 | `medium` |
| `05-dns-dhcp-ipam` | Secure dynamic DNS, delegation, conditional forwarding, aging/scavenging, DNSSEC concepts, DHCP failover, policies/options, IPAM, and packet-level diagnosis. | 04 | `medium` |
| `06-adcs-pki` | Offline standalone root CA, enterprise issuing CA, AIA/CRL, templates, enrollment, auto-enrollment, OCSP/revocation, key protection, and CA recovery. | 03, 04, 05 | `medium`, `licensed` |
| `07-privileged-access-authentication` | PAW operations, JEA, authentication policies/silos, Kerberos/SPNs, gMSAs, delegation choices, Windows Hello for Business concepts, and emergency access. | 03, 04, 06 | `medium` |
| `08-file-storage-services` | NTFS/share authorization, ABE, FSRM, quotas, DFS-N/DFS-R, data deduplication, SMB signing/encryption, iSCSI, and standalone Storage Spaces. | 05, 07 | `medium` |
| `09-network-access-services` | Hyper-V VLAN topology, RRAS routing/NAT, NPS/RADIUS, IPsec, certificate-based access, and Always On VPN. | 05, 06 | `medium` |
| `10-operations-observability` | Server Core, Windows Admin Center, WinRM, JEA endpoints, WEF, PerfMon, ETW/WPR/WPA, Sysinternals, BPA, and scheduled automation. | 03, 04 | `medium` |
| `11-backup-forest-recovery` | AD Recycle Bin, system state, DSRM, authoritative/non-authoritative restore, bare-metal concepts, GPO/CA/file recovery, forest recovery, and measured RTO/RPO. | 04, 06, 08, 10 | `large` |

### Phase 1 capstone - two-site secured enterprise

Build two AD sites with redundant AD/DNS, DHCP failover, PKI, secure endpoints,
file services, remote access, centralized event collection, delegated
administration, and recovery runbooks. Break replication, DNS, a certificate
chain, a client secure channel, and one domain controller; diagnose and recover
each fault without bypassing the administrative model.

## Phase 2 - Hyper-V, storage, clustering, and resilience

| Lab | Build and learn | Depends on | Class |
|-----|-----------------|------------|-------|
| `12-hyperv-advanced` | Virtual switches, VLANs, QoS, Dynamic Memory, NUMA, checkpoints, nested virtualization, vTPM, migration options, resource metering, and performance measurement. | 02, 05, 10 | `large` |
| `13-datacenter-fabric` | Management/compute/storage networks, SMB Multichannel/Direct concepts, iSCSI, MPIO concepts, Storage Replica, SOFS, CSV design, and storage benchmarking. | 08, 12 | `large`, `physical` |
| `14-failover-cluster-core` | Cluster validation, quorum and witnesses, cluster identities, CSV, clustered roles, live migration, Cluster-Aware Updating, and node/network failure. | 05, 06, 12, 13 | `large` |
| `15-failover-cluster-s2d` | Storage Spaces Direct pools, cache/tiering, resiliency, fault domains, repair jobs, capacity/performance analysis, and disk/node loss. | 14 | `large`, `physical` |
| `16-virtualization-security-dr` | Hyper-V Replica, planned/unplanned failover, extended replication, host hardening, guarded fabric concepts, Host Guardian Service, and shielded-VM extension work. | 07, 12, 14 | `large`, `physical` |

Nested labs teach the control plane and failure workflow. They do not prove
production RDMA throughput, firmware compatibility, physical switch behavior,
or real rack/site fault isolation.

### Phase 2 capstone - resilient private datacenter

Operate clustered compute and storage through node, disk, network, and simulated
site failures. Restore services inside declared recovery objectives and produce
an incident timeline, evidence bundle, root-cause analysis, and remediation
plan.

## Phase 3 - Enterprise management, end-user computing, and defense

| Lab | Build and learn | Depends on | Class |
|-----|-----------------|------------|-------|
| `17-sql-infrastructure` | Service identities, TLS, firewall, permissions, backup/restore, maintenance, performance basics, and introductory FCI/Always On design. | 06, 08, 10, 14 | `medium`, `licensed` |
| `18-patch-management` | Rings, maintenance windows, approvals, supersedence, reporting, failed-update rollback, WSUS installed-base operation, and modern update-strategy comparison. | 05, 10, 17 | `medium`, `legacy` |
| `19-configmgr-foundation` | Supported current-branch hierarchy, SQL, site roles, boundaries, discovery, client deployment, collections, inventory, RBAC, and content distribution. | 17, 18 | `large`, `licensed` |
| `20-configmgr-workloads` | Applications/packages, compliance baselines, Endpoint Protection, reporting, remote control, software update point, and pilot/production rings. | 19 | `large`, `licensed` |
| `21-configmgr-osd` | ADK/WinPE, custom boot images, supported PXE/WDS boundaries, task sequences, drivers, USMT, BitLocker, bare-metal deployment, and failure diagnosis. | 06, 19, 20 | `large`, `licensed` |
| `22-rds-farm` | Connection Broker, Web Access, Gateway, Licensing, Session Hosts, certificates, collections, RemoteApp, and secure external access. | 06, 08, 09, 17 | `large`, `licensed` |
| `23-rds-ha-fslogix` | Broker and gateway resilience, load balancing, FSLogix profiles, drain/patch operations, and profile/broker failure recovery. | 14, 22 | `large`, `licensed` |
| `24-endpoint-defense` | Defender Antivirus, Firewall, ASR, Controlled Folder Access, BitLocker, Credential Guard, Windows Hello, application control with AppLocker/WDAC, and tamper-resistant evidence. | 03, 06, 20 | `medium`, `licensed` |
| `25-identity-detection-response` | Kerberos/NTLM abuse paths, AD CS attack paths, lateral movement, attack-path analysis, Defender detections, safe purple-team exercises, containment, and credential recovery. | 07, 11, 24 | `large`, `licensed` |
| `26-enterprise-automation` | Advanced PowerShell, remoting, JEA, DSC/configuration-as-code, Pester, CI, secret handling, Windows Admin Center, orchestration, and reusable evidence collection. | 10, 19 | `medium` |

WSUS is retained for installed-base literacy and migration practice, not as the
unchallenged future target. Microsoft has deprecated WSUS development. MDT is
not on the core path because it is retired; use supported ConfigMgr OSD,
Autopilot, and current WDS/PXE boundaries when those topics are implemented.

### Phase 3 capstone - managed and defended enterprise

Provision a workstation, deploy applications, assess compliance, patch through
pilot and production rings, publish a RemoteApp, monitor the estate, detect a
controlled identity attack, roll back a bad release, and restore a failed
service without abandoning least privilege.

## Phase 4 - Hybrid Microsoft infrastructure

This phase starts with a small cloud control-plane foundation because safe
tenant governance, identity, logging, and budgets must exist before any hybrid
connector is installed.

| Lab | Build and learn | Depends on | Class |
|-----|-----------------|------------|-------|
| `27-cloud-tenant-safety` | An isolated learning tenant/subscription, owned custom domain, cloud-only emergency accounts, MFA, Conditional Access in a safe pilot, PIM, RBAC, budgets, tags, audit logs, and secret rules. | Phase 1 | `tenant`, `cloud-cost` |
| `28-hybrid-identity-sync` | A recorded Cloud Sync versus Connect Sync decision; source anchors, pilot OU filtering, PHS, matching, accidental-deletion protection, staging/migration, monitoring, rollback, and synthetic identities. | 04, 05, 07, 27 | `medium`, `tenant`, `licensed` |
| `29-hybrid-device-authentication` | Microsoft Entra join versus hybrid join, PRT, SSO, Windows Hello for Business, Cloud Kerberos trust, Conditional Access, and sign-in failure diagnosis. | 06, 24, 28 | `tenant`, `licensed` |
| `30-intune-autopilot` | Enrollment, Settings Catalog, security baselines, applications, compliance, update rings, Autopilot, remediation scripts, and device retirement. | 21, 24, 27, 29 | `tenant`, `licensed` |
| `31-configmgr-cloud-attach` | Tenant attach, endpoint analytics, co-management pilots, controlled workload movement, and CMG as a related but independent capability. | 20, 28, 30 | `large`, `tenant`, `licensed`, `cloud-cost` |
| `32-arc-server-management` | Azure Arc onboarding, managed identity/RBAC, extensions, Azure Monitor Agent, VM insights, Machine Configuration, Azure Policy, and Azure Update Manager. | 18, 26, 27 | `tenant`, `cloud-cost` |
| `33-hybrid-networking` | Site-to-site VPN, hub-spoke routing, private DNS, Private Resolver, Private Link, Azure Firewall evaluation, hybrid name resolution, and ExpressRoute design comparison. | 05, 09, 27 | `medium`, `tenant`, `cloud-cost` |
| `34-hybrid-files-backup` | Azure Files identity, Azure File Sync, cloud tiering, private endpoints, Azure Backup, restore, and ransomware-aware retention. | 08, 11, 32, 33 | `tenant`, `cloud-cost` |
| `35-unified-security-operations` | Defender for Identity, Defender for Endpoint, Defender for Cloud, Microsoft Sentinel, KQL, analytics, workbooks, incidents, hunting, automation, and safe purple-team validation. | 24, 25, 28, 32 | `tenant`, `licensed`, `cloud-cost` |
| `36-hybrid-disaster-recovery` | Azure Site Recovery, dependency mapping, test failover, failback, recovery plans, runbooks, and measured RTO/RPO. | 16, 32, 33, 34 | `large`, `tenant`, `cloud-cost` |
| `37-azure-local` | Azure Local architecture and lifecycle, Arc integration, HCI storage/networking, workload management, Azure services, and comparison with Windows Server S2D. | 15, 16, 27, 32 | `large`, `physical`, `tenant`, `licensed`, `cloud-cost` |

Before Lab 28, add an owned and verified tenant UPN suffix to the existing AD
forest; do not try to verify `contoso.com`. Use separate synthetic identities
and never let Cloud Sync and Connect Sync manage the same objects. If Connect
Sync is selected for a comparison or required feature, use a dedicated server
with a currently supported Desktop Experience configuration and recheck its
support matrix at implementation time.

### Phase 4 capstone - hybrid Contoso

Synchronize a scoped identity pilot using an explicitly justified tool; manage
clients through Intune and Configuration Manager; manage servers through Arc;
connect privately to Azure; tier and restore files; centralize security
incidents; perform an Azure Site Recovery exercise; and prove that teardown
removes billable resources without damaging the on-premises environment.

## Phase 5 - Azure and cloud architecture

| Lab | Build and learn | Depends on | Class |
|-----|-----------------|------------|-------|
| `38-enterprise-landing-zone-iac` | Management groups, subscriptions, Policy, RBAC/PIM, budgets, locks, naming/tags, Bicep, Terraform comparison, deployment pipelines, and `what-if`. | 27, 33 | `tenant`, `cloud-cost` |
| `39-cloud-identity-application-auth` | Managed identities, workload identities, app registrations, service principals, federation, certificates/secrets, Key Vault, and rotation. | 28, 38 | `tenant`, `cloud-cost` |
| `40-azure-network-architecture` | Hub-spoke, vWAN comparison, NSGs/ASGs, UDRs, NAT Gateway, Load Balancer, Application Gateway/WAF, Front Door, Firewall, DDoS, Private Link, and DNS. | 33, 38 | `tenant`, `cloud-cost` |
| `41-cloud-compute-images` | Windows/Linux VMs, availability zones, VM scale sets, Compute Gallery, extensions, Bastion, patching, image pipelines, and Windows containers. | 32, 38, 40 | `tenant`, `cloud-cost` |
| `42-cloud-storage-data` | Blob/Files, redundancy, lifecycle, immutability, identity-based access, encryption, SQL IaaS/PaaS comparison, backup, and restore. | 34, 38, 40 | `tenant`, `cloud-cost` |
| `43-cloud-application-platforms` | App Service, Functions, Container Apps, AKS as an advanced branch, managed identity, private connectivity, deployment slots, and release rollback. | 39, 40, 41, 42 | `tenant`, `cloud-cost` |
| `44-cloud-observability-automation` | Azure Monitor, Log Analytics, KQL, Application Insights, alerts, workbooks, Automation, event-driven remediation, SLOs, and incident runbooks. | 35, 38, 41 | `tenant`, `cloud-cost` |
| `45-cloud-security-zero-trust` | Defender for Cloud, Policy initiatives, JIT, vulnerability management, Sentinel/Defender integration, attack paths, least privilege, and threat-model validation. | 35, 39, 44 | `tenant`, `licensed`, `cloud-cost` |
| `46-cloud-resilience-finops` | Zones/regions, backup/replication, global failover, chaos exercises, capacity, cost allocation, optimization, quotas, and measured service objectives. | 40-45 | `tenant`, `cloud-cost` |

### Phase 5 capstone - production-style cloud platform

Deploy a governed landing zone and a private, monitored, policy-compliant
multi-tier workload entirely through code. Exercise regional failure and
restore, investigate a security incident, and deliver an architecture decision
record, threat model, operational runbook, evidence bundle, and cost report.

## Expert and specialty tracks

These are first-class goals, but they should not block the core path when their
hardware, licensing, or product scope is disproportionate.

### Identity, migration, and branch office

- Multi-forest trusts, selective authentication, SID filtering, name-suffix
  routing, merger/divestiture design, migration tooling, and identity lifecycle.
- RODC deployment, delegated administration, BranchCache, DFS-R, DHCP policies,
  print services, and disconnected-site recovery.
- AD FS and Web Application Proxy as `legacy` federation and migration topics.

### Data, applications, and collaboration

- SQL Server Failover Cluster Instances, Always On Availability Groups,
  encryption, performance, and Azure SQL migration.
- IIS web farms, NLB/load-balancing comparison, Kerberos constrained
  delegation, gMSAs, TLS, and deployment automation.
- Exchange Server Subscription Edition, Exchange hybrid/Online, mail flow,
  identity, certificates, availability, backup, migration, and coexistence.
- SharePoint Server Subscription Edition and Microsoft 365 integration;
  SharePoint Online, OneDrive, Teams, and Purview governance.

### System Center and enterprise operations

- System Center Virtual Machine Manager, Operations Manager, Data Protection
  Manager, Orchestrator, and Service Manager.
- Azure Monitor versus SCOM, Azure Backup versus DPM, Arc versus VMM, and
  explicit coexistence/migration decisions.

### End-user computing and application delivery

- Azure Virtual Desktop, Windows 365, FSLogix, application packaging, profile
  containers, identity, network latency, image lifecycle, and cost control.
- Windows Autopilot device preparation, advanced Intune analytics, proactive
  remediation, mobile platforms, and bring-your-own-device boundaries.

### Advanced platform engineering

- Azure Local at production scale, Network Controller/SDN, software-defined
  networking, Arc-enabled Kubernetes, AKS, multicloud governance, and edge
  scenarios.
- GitHub Actions and Azure DevOps pipelines, signed artifacts, secretless
  federation, policy-as-code, Bicep modules, Terraform, and release promotion.

### Security engineering and incident response

- PAW architecture, advanced JEA/WDAC, credential hygiene, authentication
  policy silos, certificate-services hardening, and attack-path reduction.
- Microsoft Defender XDR, Sentinel detection engineering, threat hunting,
  identity compromise, ransomware, forensics, evidence preservation, and full
  forest/tenant recovery exercises.
- Third-party assessment tools may be used only in the isolated lab with their
  provenance recorded and their findings verified using native evidence.

### Installed-base recognition and migration

Learn WSUS, WDS, AD FS/WAP, DirectAccess, classic deployment workflows, NTLM,
and other installed-base technologies well enough to operate and migrate them.
Keep retired or deprecated products clearly tagged `legacy`; do not build a new
target architecture around them.

## Advanced tooling spine

| Domain | Tools to learn and use deliberately |
|--------|-------------------------------------|
| AD DS and authentication | AD Administrative Center, GPMC, `dcdiag`, `repadmin`, `ntdsutil`, `nltest`, `netdom`, `setspn`, `klist`, LDP, ADSI Edit, and PowerShell AD cmdlets. |
| DNS, DHCP, and network | DNS/DHCP/IPAM consoles and cmdlets, `Resolve-DnsName`, `Test-NetConnection`, `pktmon`, Wireshark, PortQry, RRAS/NPS tracing, and packet captures correlated with event logs. |
| PKI | Certification Authority, Certificate Templates, PKIView, `certutil`, `certreq`, enrollment policy, chain validation, and revocation testing. |
| Windows platform | Windows Admin Center, Server Manager, Hyper-V Manager, Failover Cluster Manager, PowerShell, Sysinternals, PerfMon, Resource Monitor, WPR/WPA, ETW, DiskSpd, and Best Practices Analyzer. |
| Endpoint and management | Configuration Manager, Intune, Windows Autopilot, Windows ADK/WinPE, Defender portals, Group Policy, Security Compliance Toolkit, LGPO, Policy Analyzer, AppLocker, and WDAC tooling. |
| Automation and code | Windows PowerShell 5.1, PowerShell 7, remoting/JEA, DSC/configuration-as-code, Pester, Git, GitHub Actions, Azure DevOps, Bicep, Az PowerShell, Azure CLI, and Terraform comparison. |
| Observability and security | WEF/WEC, Azure Monitor, Log Analytics, KQL, SCOM, Microsoft Defender XDR, Defender for Identity/Endpoint/Cloud, Microsoft Sentinel, and documented attack-path assessment tools. |
| Recovery and performance | Windows Server Backup, DPM/Azure Backup, Azure Site Recovery, Hyper-V Replica, Storage Replica, VSS tooling, performance counters, failure injection, and RTO/RPO measurement. |

The point is not to collect GUIs and commands. Each tool exercise should answer
which layer it observes, what evidence it produces, what it can change, and how
its result is independently verified.

## Lifecycle contract for all roadmap labs

The state-aware lifecycle front door is implemented and is the required path
for future labs:

```powershell
.\tools\Lab.ps1 Status <lab>
.\tools\Lab.ps1 Up <lab> -MediaRoot .\ISOs
.\tools\Lab.ps1 Test <lab> -MediaRoot .\ISOs
.\tools\Lab.ps1 Cleanup <lab>
.\tools\Lab.ps1 Purge <lab>
```

`Prepare-Lab.ps1` performs strict validation, assembly, prerequisite download,
manifest-driven shared-parent provenance, and Server/DC hydration.
`Deploy-Lab.ps1` guards against stale configuration and missing parents.
`Get-LabStatus.ps1` explains current state and the next safe action. MSLab's
individual stages remain real, resumable checkpoints.

Every advanced lab should stage its `scripts\` and `tests\` content under
`LabContent\`, fingerprint it, and expose read-only foundation/outcome checks
through `Lab.ps1 Test`. A staged script may prepare prerequisites, but it must
not perform the current lesson. `Cleanup` is the normal parking state and
retains reusable prepared state. `Purge` is the guarded delete-only reset after
cleanup and must preserve the shared parent-disk store.

`Up` restages current lab-owned content before a trusted incremental
foundation resume. Foundation hooks must distinguish credential rejection,
authentication without authorization, and verified prerequisite readiness.
They stop before learner-owned configuration. When the learner later changes
authorization or policy, the guide explains how to obtain a fresh token and
how to verify the result; the test observes it without applying or repairing
the policy.

Repository-wide checks remain:

```powershell
.\tools\Test-Lab.ps1
$pesterMajor = (Get-Module -ListAvailable Pester |
    Sort-Object Version -Descending |
    Select-Object -First 1).Version.Major
if ($pesterMajor -ge 5) {
    Invoke-Pester -Path .\tests -CI
} else {
    Invoke-Pester -Script .\tests\LabTools.Tests.ps1
}
```

## Tenant, licensing, cost, and secret guardrails

Before the first connected lab:

- Use a dedicated learning tenant/subscription, synthetic identities, and a
  domain the learner owns. Never connect the `contoso.com` example namespace to
  a real organization or attempt to verify it.
- Create and test cloud-only emergency access before synchronization or
  Conditional Access enforcement.
- Record required licenses and current support matrices; recheck them before
  each implementation because cloud and subscription products change.
- Store no password, certificate private key, client secret, tenant credential,
  or recovery key in git, transcripts, test output, or reusable images.
- Prefer managed identity, workload identity federation, and interactive
  authentication over stored secrets when supported.
- Define an Azure budget, a maximum expected spend, resource tags, an expiry,
  and an automated teardown/evidence check before creating billable resources.
- Use pilot groups, scoped OUs, report-only policy, staged rollout, rollback,
  and break-glass validation before broad enforcement.

## Official reference anchors

Product behavior and recommendations are rechecked when each lab begins. These
were reviewed for this roadmap on July 15, 2026:

- [Windows Server documentation](https://learn.microsoft.com/en-us/windows-server/)
- [Active Directory administrative tier model](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/tier-model)
- [Restricted Groups behavior](https://learn.microsoft.com/en-us/troubleshoot/windows-server/group-policy/description-of-group-policy-restricted-groups)
- [Group Membership policy-file syntax](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-gpsb/261a0469-65bd-40b2-95b8-3e802a3d1a9c)
- [GPO version-number update requirements](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-gpol/70fd86b1-926a-4dcf-9ce7-6f9d2149c20d)
- [Storage Spaces Direct overview](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-direct-overview)
- [Microsoft Entra synchronization tools](https://learn.microsoft.com/en-us/entra/identity/hybrid/sync-tools)
- [Cloud Sync and Connect Sync decision guide](https://learn.microsoft.com/en-us/entra/identity/hybrid/cloud-sync/connect-to-cloud-sync-decision-guide)
- [Configuration Manager cloud attach](https://learn.microsoft.com/en-us/intune/configmgr/cloud-attach/overview)
- [Azure Arc-enabled servers](https://learn.microsoft.com/en-us/azure/azure-arc/servers/overview)
- [Azure Update Manager](https://learn.microsoft.com/en-us/azure/update-manager/overview)
- [Azure landing zones](https://learn.microsoft.com/en-us/azure/cloud-adoption-framework/ready/landing-zone/)
- [Azure Well-Architected Framework](https://learn.microsoft.com/en-us/azure/well-architected/)
- [Windows Server removed and deprecated features](https://learn.microsoft.com/en-us/windows-server/get-started/removed-deprecated-features-windows-server)
- [MDT retirement guidance](https://learn.microsoft.com/en-us/troubleshoot/mem/configmgr/mdt/mdt-retirement)
- [Windows Deployment Services support boundaries](https://learn.microsoft.com/en-us/windows/deployment/wds-boot-support)

## Fresh-task handoff

Use this prompt to resume from a new Codex task:

> From the repository root, read `README.md`, `docs/roadmap.md`,
> `docs/mslab.md`, `docs/isos.md`, and
> `labs/03-ad-security-baseline/README.md`. Read
> `labs/03-ad-security-baseline/LEARN.md` to preserve the deliberately simple
> learner path. Run
> `git status --short --branch` and preserve all unrelated worktree changes.
> Read `docs/learning-model.md` first. Preserve `.run\parent-disks`. Validate
> the current source with `.\tools\Test-Lab.ps1` and the Pester-compatible
> repository command. The next milestone is a fresh Lab 03 deployment,
> completing `LEARN.md` through native tools, confirming observational test
> output, restoring the `Foundation` checkpoints, and repeating the clean-start
> check. Record live runtime validation only after those steps succeed.
