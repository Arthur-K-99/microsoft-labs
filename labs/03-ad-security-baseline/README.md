# Lab 03: Hands-on Windows LAPS

Lab 03 is a learner-built Windows LAPS exercise. Automation creates a reliable
three-VM prerequisite environment and stops before the first LAPS task.

## What automation prepares

| VM | Foundation role |
|---|---|
| `DC` | Windows Server 2025 AD DS, DNS, DHCP, SYSVOL, and Group Policy prerequisite |
| `Management` | Domain-joined Windows Server 2025 Desktop Experience with AD, Group Policy, DNS, DHCP, and Windows LAPS management tools |
| `Client01` | Domain-joined Windows 11 Enterprise target with WinRM, Secure Boot, and vTPM |

MSLab creates the disposable `corp.contoso.com` forest, DNS/DHCP services,
domain joins, networking, and VMs. The Lab 03 foundation hook installs only
management tools, proves identity/DNS/secure-channel/SYSVOL/connectivity
health, confirms that Lab 03 LAPS state is absent, and creates one production
checkpoint named `Foundation` on each VM.

The lifecycle generates a random lab-only `LabAdmin` password and stores it as
current-user DPAPI-protected CLIXML under the ignored run folder. It is never
displayed, copied into source, or passed on a command line.

## Exact starting state

At the `Foundation` checkpoint:

- only `DC`, `Management`, and `Client01` belong to this lab;
- both member computers use the DC as their only IPv4 DNS server;
- DC location, member secure channels, SYSVOL, DHCP, DNS, required services,
  Kerberos WinRM, and AD service ports are healthy;
- the Windows LAPS management cmdlets are available on `Management`;
- no `LAPS Workstations` OU exists;
- no `GG-LAPS-Readers` or `GG-LAPS-Resetters` group exists;
- no `MSLab03 - Windows LAPS` GPO exists;
- no Lab 03 LAPS delegation exists;
- `Client01` has no Windows LAPS policy values or backed-up password; and
- the built-in Administrator on `Client01` starts disabled, so enabling the
  learner-selected managed account is the first lesson change; and
- the observer records whether the base forest already contains Windows LAPS
  schema attributes. It does not assume or change that platform state.

## What the learner configures

The learner performs every Windows LAPS outcome in [LEARN.md](LEARN.md):

- inspect or extend the schema;
- enable the built-in local Administrator that Windows LAPS will manage;
- create the target OU and move `Client01`;
- delegate computer self-permission;
- create, configure, and link the LAPS GPO;
- apply and diagnose policy;
- retrieve and rotate the password;
- use the Active Directory Users and Computers LAPS properties page for the
  normal single-device help-desk workflow;
- create scoped readers/resetters and prove access denial; and
- break and repair policy scope.

All steps use native Windows administration cmdlets and logs.

## What automation intentionally does not configure

No lifecycle, foundation, test, session, or reset hook:

- runs `Update-LapsADSchema`;
- creates a LAPS OU, group, GPO, or delegation;
- writes or applies LAPS policy;
- retrieves, expires, or rotates a LAPS password;
- configures administrative tiering;
- imports Security Compliance Toolkit baselines;
- configures WEF; or
- applies lesson-specific audit, firewall, or PowerShell policy.

Tests are observational. They do not run `gpupdate`, repair a secure channel,
move a computer, change AD, change policy, or restore a checkpoint.

## Build and enter the lab

From an elevated Windows PowerShell prompt at the repository root:

```powershell
.\tools\Lab.ps1 Up 03-ad-security-baseline -MediaRoot .\ISOs
.\tools\Lab.ps1 Test 03-ad-security-baseline
.\tools\Lab.ps1 Session 03-ad-security-baseline
```

`Session` opens PowerShell Direct on `Management` as `CORP\LabAdmin` using the
protected run credential. The learner does not invent, decrypt, print, or
paste a password. Type `exit` to leave the learner session.

## Access the VM desktops with Hyper-V

The PowerShell learner session is the simplest way to complete the exercise,
but you can also use each VM's Windows desktop. The complete reusable procedure
is in [Access lab VMs](../../docs/vm-access.md). Open **Hyper-V Manager as
administrator**, select a VM, and choose **Connect**:

| Foundation role | Hyper-V VM name |
|---|---|
| Domain controller | `MSLab-03-ad-security-DC` |
| Management desktop | `MSLab-03-ad-security-Management` |
| Windows client | `MSLab-03-ad-security-Client01` |

Sign in to any of them as `CORP\LabAdmin`. The built-in
`Client01\Administrator` account is disabled at Foundation and later becomes
the LAPS-managed account, so do not use it for the initial sign-in.

VMConnect does not accept ordinary `Ctrl+V` at the basic Windows sign-in
screen. From an elevated host PowerShell prompt at the repository root, copy
the protected run password to the host clipboard without displaying it:

```powershell
(Import-Clixml -LiteralPath '.\.run\labs\03-ad-security-baseline\.lab-credential.clixml').GetNetworkCredential().Password |
    Set-Clipboard
```

In the VMConnect window:

1. If it is using Enhanced Session Mode, switch to **Basic Session Mode** from
   the VMConnect toolbar or **View** menu.
2. Select **Other user** and enter `CORP\LabAdmin`.
3. Click the password field.
4. Select **Clipboard > Type clipboard text** from the VMConnect menu.
5. Sign in, then immediately clear the host clipboard:

   ```powershell
   Set-Clipboard -Value ''
   ```

**Type clipboard text** is a Basic Session Mode command; that menu option is
not shown while VMConnect is using Enhanced Session Mode. Do not manually
change the generated password: `Session`, `Test`, and `Reset` all depend on
the protected credential matching the deployed domain.

## Observe progress

Run this from an elevated host prompt at any point:

```powershell
.\tools\Lab.ps1 Test 03-ad-security-baseline
```

The command first validates source/media, then reports foundation health and
classifies the observed learner state as `CLEAN START`, `CORRECT`,
`BROKEN - SCOPE`, or `INCOMPLETE`. Clean and correct states pass. Broken and
incomplete states fail with evidence about what to inspect. No state causes
remediation.

## Reset

Reset is deliberate and destructive to learner changes:

```powershell
.\tools\Lab.ps1 Reset 03-ad-security-baseline
```

The command authenticates the recorded VM and checkpoint IDs, asks for
confirmation, stops the three VMs, restores only their `Foundation`
checkpoints, starts the DC before the members, and runs the read-only observer.
It does not delete or rebuild `.run\parent-disks`.

Use `Cleanup` to remove VMs while retaining prepared state, or `Purge` after
cleanup to discard the run folder. Both preserve the shared parent-disk store.

## Validation status

The source and Pester contracts can be validated without deploying:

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

Source validation is not live runtime validation. The lab must be freshly
deployed, completed from `LEARN.md`, reset, and repeated before an end-to-end
runtime result is recorded.
