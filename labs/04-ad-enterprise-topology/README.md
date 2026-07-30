# Lab 04: Active Directory enterprise topology

Lab 04 is a practical Active Directory operations lab. Automation provides one
healthy writable domain controller, a management desktop, and two stable
domain-joined candidate servers. The learner promotes the additional
controllers and builds every enterprise-topology outcome.

## What automation prepares

| VM | Foundation role | Foundation address |
|---|---|---:|
| `DC` | Existing Windows Server 2025 writable DC with AD DS, DNS, DHCP, SYSVOL, and all five FSMO roles | `10.0.0.1/24` |
| `Management` | Domain-joined Windows Server 2025 Desktop Experience with Server Manager, AD DS/ADAC/ADUC, Sites and Services, GPMC, DNS, DHCP, `repadmin`, `dcdiag`, `netdom`, and AD PowerShell tools | DHCP, lower half of `10.0.0.0/24` |
| `DC02` | Domain-joined Windows Server 2025 Desktop Experience candidate; no AD DS role and no NTDS service | `10.0.0.130/24` |
| `RODC01` | Domain-joined Windows Server 2025 Desktop Experience candidate; no AD DS role and no NTDS service | `10.0.0.131/24` |

MSLab creates the disposable `corp.contoso.com` forest, the four VMs, domain
joins, networking, and generated `LabAdmin` credential. The foundation hook:

- installs only the management consoles and diagnostic tools;
- reserves `10.0.0.128-10.0.0.191` from the DHCP pool;
- gives `DC02` and `RODC01` stable prerequisite addresses and registers their
  DNS records;
- proves identity, DNS, secure-channel, SYSVOL, WinRM, service, port, and
  focused `dcdiag` health;
- proves every Lab 04 outcome is still absent; and
- creates one authenticated production checkpoint named `Foundation` per VM.

The lifecycle stores the random lab-only password as current-user
DPAPI-protected CLIXML in the ignored run folder. It is not stored in source,
printed, or passed on a command line.

## Exact starting state

At `Foundation`:

- `DC` is the only domain controller and is in
  `Default-First-Site-Name`;
- `DC02` and `RODC01` are ordinary domain-joined member servers;
- the AD DS role is not installed on either candidate;
- the only network is MSLab's reliable flat `10.0.0.0/24` management network;
- no `HQ` or `Branch` AD site exists;
- no `10.0.0.0/25` or `10.0.0.128/25` AD subnet object exists;
- no `HQ-Branch` site link exists;
- no Lab 04 KDS root key or `gmsaTopology` account exists;
- no `MSLab04 - PDC Time` GPO exists; and
- the learner has not changed replication, FSMO, GC, time, RODC, or metadata
  state.

For resource efficiency, the two directory subnet objects created in the
lesson divide a single lab `/24` into two logical `/25` address ranges. This
produces real AD site assignment and replication-topology behavior without a
router VM. It does not reproduce WAN latency, packet loss, route failure, or
bandwidth constraints. A production site design must follow real routed
subnets.

## What the learner configures

[LEARN.md](LEARN.md) guides the learner through:

- promoting `DC02` as a second writable DNS/GC domain controller;
- creating `HQ` and `Branch`, their subnets, and an RPC site link;
- observing KCC connection objects and replication with native consoles,
  `repadmin`, and `dcdiag`;
- inspecting and safely transferring FSMO roles, then choosing final
  writable-DC placement;
- confirming GC placement and configuring a PDC-scoped time GPO;
- creating a KDS root key and a practical `gmsaTopology` retrieval boundary;
- promoting `RODC01`, inspecting its Password Replication Policy, and
  understanding branch-office risk;
- performing day-two Server Manager, Sites and Services, ADUC/ADAC, and GPMC
  workflows;
- safely disabling and restoring outbound replication on `DC02`; and
- simulating permanent RODC loss and performing GUI metadata cleanup before
  resetting the lab.

## What automation intentionally does not configure

No lifecycle, foundation, session, test, or reset hook:

- installs AD DS on `DC02` or `RODC01`;
- promotes or demotes a domain controller;
- creates, renames, or moves an AD site, subnet, server, NTDS Settings, or
  site-link object;
- runs KCC, forces replication, or changes a replication option;
- transfers or seizes a FSMO role;
- changes Global Catalog placement;
- creates a KDS root key, gMSA, host group, or service identity;
- creates or links a time GPO or changes Windows Time policy;
- configures an RODC Password Replication Policy; or
- removes domain-controller metadata.

Tests are read-only. They do not run `gpupdate`, `repadmin /syncall`, KCC,
promotion, demotion, role transfer, time reconfiguration, metadata cleanup, or
checkpoint restore.

## Resource requirements

This `medium` lab uses four Windows Server 2025 VMs. Allow approximately:

- 12 GB of configured startup memory across member VMs, plus the hydrated DC;
- four virtual processors in normal use, with host scheduling shared across
  guests;
- four differencing disks backed by the shared Windows Server parent; and
- enough host capacity to run all four VMs together during promotion and
  replication.

Only the pinned Windows Server 2025 ISO in `media.json` is required. No
tenant, cloud subscription, product key beyond evaluation rights, or support
archive is required.

## Build, test, and enter

From an elevated Windows PowerShell prompt at the repository root:

```powershell
.\tools\Lab.ps1 Status 04-ad-enterprise-topology
.\tools\Lab.ps1 Up 04-ad-enterprise-topology -MediaRoot .\ISOs
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
.\tools\Lab.ps1 Session 04-ad-enterprise-topology
```

`Session` opens PowerShell Direct on `Management` as `CORP\LabAdmin` using the
protected credential. Type `exit` to return to the host. The graphical
consoles in `LEARN.md` require the Management desktop.

If VM deployment succeeds but the prerequisite hook stops, inspect `Status`,
correct only the foundation issue, and use the guarded resume:

```powershell
.\tools\Lab.ps1 Up 04-ad-enterprise-topology -MediaRoot .\ISOs -Incremental
```

Do not promote a candidate as an improvised foundation repair.

## Access the VM desktops with Hyper-V

Follow the reusable [VM access guide](../../docs/vm-access.md). Open
**Hyper-V Manager as administrator**, select the required VM, and choose
**Connect**:

| Foundation role | Hyper-V VM name |
|---|---|
| Existing DC | `MSLab-04-ad-enterprise-topology-DC` |
| Management desktop | `MSLab-04-ad-enterprise-topology-Management` |
| Writable-DC candidate | `MSLab-04-ad-enterprise-topology-DC02` |
| RODC candidate | `MSLab-04-ad-enterprise-topology-RODC01` |

Sign in as `CORP\LabAdmin`. To copy the generated password without displaying
it, run this from an elevated host PowerShell prompt at the repository root:

```powershell
(Import-Clixml -LiteralPath '.\.run\labs\04-ad-enterprise-topology\.lab-credential.clixml').GetNetworkCredential().Password |
    Set-Clipboard
```

In VMConnect:

1. Switch from Enhanced Session Mode to **Basic Session Mode** if necessary.
2. Select **Other user** and enter `CORP\LabAdmin`.
3. Click the password field.
4. Choose **Clipboard > Type clipboard text**.
5. Sign in and immediately clear the host clipboard:

   ```powershell
   Set-Clipboard -Value ''
   ```

The lesson also uses the same generated lab-only secret in the DSRM password
fields during promotion. This avoids asking for a reused personal password.
Using one secret for both domain administration and DSRM is acceptable only in
this isolated disposable lab, not in production.

Do not manually change the generated password. `Session`, `Test`, deployment
resume, and `Reset` depend on it.

## Observe progress

From an elevated host prompt:

```powershell
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
```

The observer always checks the authenticated VMs and focused foundation
health. It then reports one state:

- `CLEAN START` — one DC and no Lab 04 outcomes;
- `CONFIGURED` — high-value topology, replication, placement, time-GPO, and
  gMSA evidence agrees;
- `BROKEN - REPLICATION` — topology exists but partner metadata reports a
  replication failure; or
- `INCOMPLETE` — evidence is missing or inconsistent.

Clean and configured states pass. Broken and incomplete states fail without
changing anything. The observer intentionally checks a small number of useful
outcomes rather than reproducing every learner click as a fragile test.

## Reset

Reset deliberately discards all learner changes:

```powershell
.\tools\Lab.ps1 Reset 04-ad-enterprise-topology
```

The command authenticates all four VM and checkpoint IDs, asks for
confirmation, stops the VMs, restores only their coordinated `Foundation`
checkpoints, starts `DC` before the three members, and runs the read-only
observer. It does not delete or modify `.run\parent-disks`.

Use `Cleanup` to remove the VMs while retaining prepared state. Use `Purge`
only after cleanup when the disposable run folder should also be removed.
Both paths preserve the shared parent-disk store.

## Validation status

Source validation and the Pester contract are separate from live Hyper-V
validation. Record a live result only after `Up` and the Lab 04 observational
test actually complete successfully:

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

The learner exercises are intentionally not part of deployment validation.
