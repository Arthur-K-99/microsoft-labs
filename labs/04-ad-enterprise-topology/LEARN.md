# Learn Lab 04: Active Directory enterprise topology

You will turn a healthy single-controller forest into a small two-site design.
Automation has prepared the machines, addresses, consoles, credential, health
checks, and reset point. It has not installed AD DS on either candidate or
created any topology, replication, placement, time, gMSA, RODC, or cleanup
outcome.

Work one section at a time. This is an administration lab, not a script to
paste end to end.

## What kind of work are you doing?

Keep these four boundaries in view:

| Boundary | Typical work | Typical role |
|---|---|---|
| Prerequisite setup | VMs, base forest, domain join, stable addressing, consoles, credentials, reset | Lab automation or platform team |
| Engineering configuration | DC promotion, sites, subnets, links, GC/FSMO design, time policy, gMSA, RODC | Identity engineer |
| Normal daily operation | Server Manager health, replication status, finding a role holder, reviewing PRP, inspecting GPO scope | Server administrator or identity operations |
| Troubleshooting/recovery | `repadmin`, `dcdiag`, time diagnosis, forced demotion, metadata cleanup, FSMO seizure | Identity engineer or higher-tier support |

Help desk normally manages users, groups, and devices through delegated ADUC
or ADAC views. Help desk should not promote DCs, change replication, transfer
FSMO roles, edit time policy, or clean metadata.

> [!IMPORTANT]
> This is a disposable lab. The two AD subnet objects divide one flat virtual
> `/24` into logical `/25` ranges. That gives genuine AD site assignment and
> replication behavior, but it does not simulate WAN latency or routing
> failure.

## Before you begin

From an elevated **host** PowerShell prompt at the repository root, run the
read-only foundation observer:

```powershell
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
```

**Expected:** `Learner state: CLEAN START`.

Stop if foundation health fails. Do not use learner promotion or policy work
to repair a prerequisite.

Open the Management desktop:

1. Open **Hyper-V Manager as administrator**.
2. Select `MSLab-04-ad-enterprise-topology-Management`.
3. Select **Connect**.
4. Follow [Access the VM desktops with Hyper-V](README.md#access-the-vm-desktops-with-hyper-v).
5. Sign in as `CORP\LabAdmin`.

The sign-in workflow uses **Basic Session Mode** and
**Clipboard > Type clipboard text**. Clear the host clipboard immediately
after sign-in.

You can also keep a protected PowerShell Direct session open:

```powershell
.\tools\Lab.ps1 Session 04-ad-enterprise-topology
```

Unless a step says **Host**, perform it on `Management`.

## Exercise map

| Section | Outcome |
|---:|---|
| 1 | Confirm the clean foundation and open the native consoles |
| 2 | Prepare the forest KDS key while the test forest still has one DC |
| 3 | Promote `DC02` as a second writable DNS/GC domain controller |
| 4 | Establish a practical health baseline |
| 5 | Build sites, subnets, and the intersite link in Sites and Services |
| 6 | Observe replication and KCC connection objects |
| 7 | Inspect and safely transfer FSMO roles; confirm GC placement |
| 8 | Configure and verify the PDC time hierarchy |
| 9 | Create and validate a gMSA retrieval boundary |
| 10 | Promote and inspect `RODC01` |
| 11 | Operate the topology like an administrator |
| 12 | Break, diagnose, and repair outbound replication |
| 13 | Simulate permanent RODC loss and clean its metadata |
| 14 | Explain the design and restore Foundation |

## 1. Confirm the starting point

**Why:** Promotion should begin only after identity, DNS, addressing, and
secure channels are known good. A successful GUI logon alone proves none of
those things.

**Predict:** How many domain controllers will ADUC and Sites and Services show?

### Open the consoles you will use

On `Management`, open **Server Manager > Tools** and confirm these entries:

- **Active Directory Administrative Center**
- **Active Directory Users and Computers**
- **Active Directory Sites and Services**
- **DNS**
- **Group Policy Management**

Open **Active Directory Users and Computers**:

1. Expand `corp.contoso.com`.
2. Select **Domain Controllers**.
3. Confirm that only `DC` appears.
4. Select the built-in **Computers** container, or use **Find**, and confirm
   that `DC02`, `RODC01`, and `Management` are ordinary computer accounts.

Open **Active Directory Sites and Services**:

1. Expand **Sites > Default-First-Site-Name > Servers**.
2. Confirm that only `DC` has an **NTDS Settings** object.
3. Expand **Inter-Site Transports > IP**.
4. Observe the default `DEFAULTIPSITELINK`.
5. Confirm that **Subnets** is empty.

Open PowerShell as administrator on `Management` and run:

```powershell
Get-ADDomainController -Filter * |
    Format-Table Name, Site, IPv4Address, IsReadOnly, IsGlobalCatalog

Get-ADComputer DC02, RODC01 |
    Format-Table Name, DNSHostName, DistinguishedName
```

**Observe:** There is one writable GC named `DC`; both candidates are computer
objects but not domain controllers.

<details>
<summary>Hint 1</summary>

If a console is missing, return to the host observer. The foundation installs
the consoles; installing them manually would hide a foundation defect.

</details>

<details>
<summary>Hint 2</summary>

An `NTDS Settings` object beneath a server object identifies a domain
controller's directory service. A computer account alone does not.

</details>

> **Write down:** What evidence distinguishes a domain-joined server from a
> domain controller?

<details>
<summary>Model answer</summary>

A member server has a domain computer account and a working secure channel.
A domain controller also has the AD DS role, an NTDS service, a Domain
Controllers OU account, an NTDS Settings object in Sites and Services, and an
AD domain-controller locator record. ADUC, Sites and Services, and
`Get-ADDomainController` agree that only `DC` has those properties.

</details>

## 2. Prepare the KDS root key

**Why:** A gMSA depends on the Key Distribution Service. In production,
creating a KDS root key and waiting for it to become usable throughout the
forest is a planned forest change. This disposable test forest currently has
one DC, so Microsoft documents a test-only backdated effective time that
avoids a ten-hour classroom wait.

PowerShell is the normal interface for this forest-level operation.

**Predict:** What should `Get-KdsRootKey` return before you create the key?

At an elevated `Management` PowerShell prompt:

```powershell
Get-KdsRootKey
```

**Expected:** No key is returned.

Create exactly one test-forest key:

```powershell
Add-KdsRootKey -EffectiveTime (Get-Date).AddHours(-10)
```

Read-only check:

```powershell
Get-KdsRootKey |
    Select-Object KeyId, EffectiveTime, CreationTime
```

**Expected:** One key is present and its effective time is in the past.

> [!CAUTION]
> Do not repeat `Add-KdsRootKey` because output seemed quiet. Inspect first.
> Do not backdate a key in a production multi-DC forest. Production uses a
> planned propagation window.

<details>
<summary>Hint 1</summary>

`Get-KdsRootKey` is the authoritative read. A successful create command does
not need to print a friendly sentence.

</details>

<details>
<summary>Hint 2</summary>

The root key belongs to forest infrastructure, not to a particular gMSA.
Later, AD uses it to derive managed passwords that authorized hosts can
retrieve.

</details>

> **Write down:** Why did you create the key before adding another DC?

<details>
<summary>Model answer</summary>

The documented backdating shortcut is for a one-controller test environment.
Creating it now avoids a ten-hour wait while keeping the shortcut inside that
boundary. After `DC02` is promoted, normal AD replication carries the key to
the second writable DC before the gMSA is created.

</details>

## 3. Promote the second writable domain controller

**Why:** A second writable DC removes the first controller as a single point
of authentication and directory-write availability. Promotion is an identity
engineering change, not ordinary server onboarding.

**Predict:** Which existing services must `DC02` be able to reach before its
promotion can succeed?

### Add both candidates to Server Manager

On `Management`:

1. In **Server Manager**, select **All Servers**.
2. Select **Manage > Add Servers**.
3. On **Active Directory**, select **Find Now**.
4. Add `DC02` and `RODC01` to **Selected**.
5. Select **OK**.
6. Wait until both servers show **Manageability: Online**.

If either is not online, stop. Check DNS and WinRM before installing a role.

### Install AD DS on DC02

1. Select **Manage > Add Roles and Features**.
2. On **Before You Begin**, select **Next**.
3. Choose **Role-based or feature-based installation**, then **Next**.
4. Select `DC02.corp.contoso.com`, then **Next**.
5. Select **Active Directory Domain Services**.
6. In the prompt, select **Add Features**.
7. Select **Next** through **Features** and **AD DS**.
8. Select **Install**.
9. Leave **Restart the destination server automatically if required**
   unselected.

**Expected:** Role installation succeeds. `DC02` is still a member server
until the post-deployment wizard runs.

### Promote DC02

1. In Server Manager, select the notification flag.
2. Select **Promote this server to a domain controller** for `DC02`.
3. On **Deployment Configuration**, choose
   **Add a domain controller to an existing domain**.
4. Confirm the domain is `corp.contoso.com` and the supplied credential is
   `CORP\LabAdmin`.
5. On **Domain Controller Options**:
   - keep **Domain Name System (DNS) server** selected;
   - keep **Global Catalog (GC)** selected;
   - leave **Read only domain controller (RODC)** clear;
   - leave the site as `Default-First-Site-Name` for now; and
   - enter the generated lab credential in both DSRM password fields.
6. A DNS delegation warning is expected in this isolated forest. Read it,
   then continue.
7. On **Additional Options**, choose `DC.corp.contoso.com` as the replication
   source.
8. Accept the database, log, and SYSVOL paths.
9. Review the selections, then select **Install** only after prerequisite
   checks pass.

To enter the generated DSRM secret without revealing it, use the protected
clipboard procedure in
[Access the VM desktops with Hyper-V](README.md#access-the-vm-desktops-with-hyper-v):
copy it from the host, use VMConnect Basic Session Mode
**Clipboard > Type clipboard text**, then clear the host clipboard.

> [!NOTE]
> Reusing the generated lab-only domain credential for DSRM is a convenience
> for this isolated resettable lab. Production DSRM secrets must be distinct,
> protected, rotated, and recoverable through an approved process.

`DC02` restarts automatically.

### Observe the result

In Server Manager, wait for `DC02` to return **Online**. In ADUC, refresh
**Domain Controllers**. In Sites and Services, refresh
`Default-First-Site-Name > Servers`.

Read-only check:

```powershell
Get-ADDomainController -Filter * |
    Format-Table Name, Site, IPv4Address, IsReadOnly, IsGlobalCatalog
```

**Expected:** `DC` and `DC02` are writable GCs.

<details>
<summary>Hint 1</summary>

If the wizard cannot locate the domain, do not retry promotion. Verify that
`DC02` uses `10.0.0.1` for DNS and that `Resolve-DnsName
_ldap._tcp.dc._msdcs.corp.contoso.com` returns a locator record.

</details>

<details>
<summary>Hint 2</summary>

If prerequisite checks cite replication or SYSVOL, return to `DC` health.
Promotion consumes the existing directory; it does not repair it.

</details>

> **Write down:** Why are DNS and GC selected on the second writable DC?

<details>
<summary>Model answer</summary>

AD clients use DNS to locate directory services, so placing DNS with each
writable controller avoids a separate name-resolution dependency. A GC
supports forest-wide searches and universal-group membership evaluation.
With both writable DCs as DNS and GC servers, either can satisfy the common
authentication path in this single-domain lab.

</details>

## 4. Establish the first health baseline

**Why:** A promotion is not complete merely because the server restarted.
Check service advertisement, SYSVOL, DNS, and replication before designing
sites.

**Predict:** Should a healthy two-DC `repadmin /replsummary` show any failures?

Run these concise diagnostics from elevated PowerShell on `Management`:

```powershell
repadmin /replsummary
repadmin /showrepl DC02
dcdiag /s:DC02 /test:Advertising /test:Services /test:SysVolCheck /test:NetLogons
```

**Expected:**

- replication summary reports zero failures;
- `DC02` has successful inbound partners for its naming contexts; and
- the four focused `dcdiag` tests pass.

Now inspect the same system through Server Manager:

1. Select **AD DS** in the left navigation.
2. Review **SERVERS**, **EVENTS**, **SERVICES**, and **BEST PRACTICES ANALYZER**.
3. In **SERVERS**, confirm both DCs are online.
4. Do not treat every informational event as an incident. Open the event and
   correlate its time and server with the command evidence.

<details>
<summary>Hint 1</summary>

`repadmin /replsummary` is the fleet view. `repadmin /showrepl DC02` is the
destination controller's inbound-partner detail.

</details>

<details>
<summary>Hint 2</summary>

If replication fails, inspect DNS first, then the exact naming context,
partner, last-success time, and status code. Do not delete a connection object
as a first response.

</details>

> **Write down:** What different layer does each tool observe?

<details>
<summary>Model answer</summary>

Server Manager aggregates operational state and events. `dcdiag` tests a
controller's advertised services and directory prerequisites.
`repadmin /replsummary` summarizes forest replication, while
`repadmin /showrepl` exposes inbound partners and naming-context results for a
specific destination. Agreement across those layers is stronger evidence than
any one green icon.

</details>

## 5. Create sites, subnets, and the site link

**Why:** AD sites describe network locality. Subnet objects map client and
server addresses to sites; site links tell the KCC which sites can replicate,
at what cost, and on what interval.

The lab design is:

| Directory object | Value |
|---|---|
| HQ site | `HQ` |
| Branch site | `Branch` |
| HQ subnet | `10.0.0.0/25` |
| Branch subnet | `10.0.0.128/25` |
| Intersite link | `HQ-Branch`, cost `100`, interval `15` minutes, always available |
| HQ DC | `DC` (`10.0.0.1`) |
| Branch writable DC | `DC02` (`10.0.0.130`) |
| Later Branch RODC | `RODC01` (`10.0.0.131`) |

**Predict:** Which site should `DC02` match after the two subnet objects exist?

### Rename the default site and create Branch

In **Active Directory Sites and Services**:

1. Right-click **Default-First-Site-Name** and select **Rename**.
2. Enter `HQ`.
3. Right-click **Sites** and select **New Site**.
4. Enter `Branch`.
5. Select `DEFAULTIPSITELINK`, then select **OK**.
6. Read the confirmation explaining that subnets and domain controllers must
   be associated with the site.

Renaming preserves `DC` and the existing configuration. It avoids creating an
unused decorative site.

### Create the subnet mappings

1. Right-click **Subnets** and select **New Subnet**.
2. Enter prefix `10.0.0.0/25`.
3. Select site `HQ`, then **OK**.
4. Create prefix `10.0.0.128/25` and associate it with `Branch`.

**Expected:** Both subnet objects appear beneath **Subnets**, and their
properties name the intended site.

### Move DC02 to Branch

1. Expand **Sites > HQ > Servers**.
2. Right-click `DC02` and select **Move**.
3. Select `Branch`, then **OK**.
4. Leave `DC` in `HQ`.

The move changes the directory topology object. It does not change the
server's IP address.

### Configure one deliberate RPC site link

1. Expand **Inter-Site Transports > IP**.
2. Rename `DEFAULTIPSITELINK` to `HQ-Branch`.
3. Open its **Properties**.
4. Confirm `HQ` and `Branch` are both in **Sites in this site link**.
5. Set **Cost** to `100`.
6. Set **Replicate every** to `15` minutes.
7. Select **Change Schedule** and leave all blocks available.
8. Select **OK**, then **OK** again.

Use RPC over IP. Do not create an SMTP site link.

### Read-only verification

```powershell
Get-ADReplicationSite -Filter * |
    Select-Object Name

Get-ADReplicationSubnet -Filter * -Properties Site |
    Format-Table Name, Site

Get-ADReplicationSiteLink -Identity 'HQ-Branch' -Properties SitesIncluded |
    Format-List Name, Cost, ReplicationFrequencyInMinutes, SitesIncluded

Get-ADDomainController -Filter * |
    Format-Table Name, Site, IPv4Address
```

**Expected:** `DC` is in `HQ`; `DC02` is in `Branch`; both subnet-to-site
mappings and the 15-minute cost-100 link are visible.

<details>
<summary>Hint 1</summary>

Sites do not contain IP ranges. Subnet objects perform the address-to-site
mapping.

</details>

<details>
<summary>Hint 2</summary>

Cost chooses among possible paths; the interval controls frequency while the
schedule permits replication. This lab has one path, but the properties still
model the design.

</details>

> **Write down:** Why is moving a server object not a substitute for creating
> subnet objects?

<details>
<summary>Model answer</summary>

Moving the server object places that DC's NTDS Settings in a site, but it does
not teach clients or future servers how their IP addresses map to locality.
Subnet objects let DC Locator associate addresses with sites. Both controller
placement and address mapping are needed for a coherent topology.

</details>

## 6. Observe KCC topology and replication

**Why:** The Knowledge Consistency Checker creates connection objects from the
site/link design. A connection object is generated topology; it is not the
same thing as the site link that supplied the design inputs.

**Predict:** Will renaming the link immediately prove that every naming
context replicated successfully?

### Ask the KCC to recalculate

Run from elevated PowerShell on `Management`:

```powershell
repadmin /kcc DC
repadmin /kcc DC02
```

**Expected:** Both commands complete successfully.

### Inspect connection objects in the GUI

In **Active Directory Sites and Services**:

1. Expand **Sites > HQ > Servers > DC > NTDS Settings**.
2. Select **NTDS Settings** and inspect the connection objects in the details
   pane.
3. Repeat under
   **Sites > Branch > Servers > DC02 > NTDS Settings**.
4. Open a connection object's **Properties**.
5. Confirm it identifies a source server and is generated automatically.
6. Close the properties without changing it.

Right-click a connection object and select **Replicate Now** once.

**Expected:** The console reports that Active Directory Domain Services
replicated the connection. This tests one direction and one connection; it is
not a whole-forest health verdict.

### Prove a directory change crosses sites

Use ADUC, not a script:

1. In ADUC, right-click the domain and choose
   **Change Domain Controller**.
2. Select `DC02`.
3. Right-click `corp.contoso.com`, select **New > Organizational Unit**, and
   name it `Replication Proof`.
4. Leave accidental-deletion protection selected.
5. Change ADUC's domain controller to `DC`.
6. Refresh the domain root.

**Expected:** `Replication Proof` appears when viewing `DC`.

Remove only the proof object:

1. Select **View > Advanced Features**.
2. Open `Replication Proof` properties and clear
   **Protect object from accidental deletion** on the **Object** tab.
3. Delete the OU.
4. Use **Replicate Now** or wait, then confirm the deletion on `DC02`.

### Read-only replication baseline

```powershell
repadmin /replsummary
repadmin /showrepl * /errorsonly
dcdiag /e /test:Replications
```

**Expected:** zero summary failures, no `/errorsonly` entries, and the
replication test passes.

<details>
<summary>Hint 1</summary>

If the proof object does not appear, first verify which DC ADUC is connected
to. A stale console view is not replication evidence.

</details>

<details>
<summary>Hint 2</summary>

If a connection is absent, run KCC and inspect the site-link membership before
manually creating a connection object. Manual connections can conceal a
design error.

</details>

> **Write down:** What does the site link control, and what does the connection
> object represent?

<details>
<summary>Model answer</summary>

The site link describes connectivity between sites, including cost, schedule,
and interval. The KCC consumes that design and creates connection objects that
identify inbound replication paths between specific domain controllers.
`Replicate Now` exercises a connection, while `repadmin` and `dcdiag` verify
results across naming contexts and controllers.

</details>

## 7. Inspect FSMO roles and Global Catalog placement

**Why:** AD is mostly multi-master, but five operations require a single role
holder. A Global Catalog has a different job: it holds a searchable
forest-wide partial replica. Role holders must be writable DCs; an RODC can
never hold FSMO roles.

**Predict:** Where are all five roles after adding `DC02`?

Read-only inventory:

```powershell
netdom query fsmo

Get-ADDomain |
    Select-Object PDCEmulator, RIDMaster, InfrastructureMaster

Get-ADForest |
    Select-Object SchemaMaster, DomainNamingMaster
```

**Expected:** All roles remain on `DC`. Promotion does not automatically
rebalance them.

### Locate the role controls in native consoles

Do not transfer anything yet.

1. In **Active Directory Users and Computers**, right-click the domain and
   select **Operations Masters**. Inspect **RID**, **PDC**, and
   **Infrastructure**.
2. Open **Active Directory Domains and Trusts**, right-click its root node,
   and select **Operations Master** to inspect **Domain Naming Master**.
3. Open an elevated command prompt and run:

   ```text
   regsvr32 schmmgmt.dll
   ```

4. Run `mmc`, select **File > Add/Remove Snap-in**, add
   **Active Directory Schema**, and inspect its **Operations Master**.

These are three consoles because the roles govern different directory
boundaries.

### Perform one graceful transfer and return it

You will move only the PDC Emulator to prove the supported workflow, observe
it, then return it to the planned final holder `DC`.

1. In ADUC, right-click **Active Directory Users and Computers** and select
   **Change Domain Controller**.
2. Connect to `DC02`.
3. Right-click `corp.contoso.com` and select **Operations Masters > PDC**.
4. Confirm the current holder is `DC` and the target shown is `DC02`.
5. Select **Change**, confirm, then close the dialog.
6. Run `netdom query fsmo` and observe the new PDC holder.
7. Change ADUC's connected controller to `DC`.
8. Open **Operations Masters > PDC** and transfer the role back to `DC`.
9. Run `netdom query fsmo` again.

**Expected:** The PDC transfer succeeds in both directions and final placement
is back on `DC`.

> [!WARNING]
> A transfer is planned and contacts the current owner. A seizure is a
> recovery action used only when the previous owner cannot return. Never
> practice seizure against a healthy controller.

### Confirm GC placement

In Sites and Services:

1. Open **HQ > Servers > DC > NTDS Settings > Properties**.
2. Confirm **Global Catalog** is selected.
3. Open **Branch > Servers > DC02 > NTDS Settings > Properties**.
4. Confirm **Global Catalog** is selected.

The final design keeps both writable DCs as GCs. In this single-domain,
all-GC design, the old Infrastructure Master placement caveat does not require
a non-GC holder.

Read-only check:

```powershell
Get-ADDomainController -Filter * |
    Format-Table Name, IsReadOnly, IsGlobalCatalog, OperationMasterRoles
```

<details>
<summary>Hint 1</summary>

To transfer a domain-level role through ADUC, the console must be connected to
the intended new owner before you select **Change**.

</details>

<details>
<summary>Hint 2</summary>

If all DCs are GCs, they all hold current data relevant to the Infrastructure
Master caveat. Do not clear GC solely to satisfy an outdated rule without
considering forest design.

</details>

> **Write down:** Why did you return the PDC role instead of splitting roles
> merely because two writable DCs exist?

<details>
<summary>Model answer</summary>

Role placement should follow operational ownership, availability, and failure
plans, not visual symmetry. Consolidating the five roles on a healthy,
well-connected writable DC is simple and supportable in this small
single-domain forest, while `DC02` is a validated transfer target. The
exercise proved the transfer procedure without leaving an arbitrary split.

</details>

## 8. Configure the domain time hierarchy

**Why:** Kerberos depends on close clock agreement. Domain members normally
follow the AD hierarchy; the forest-root PDC Emulator is the top of that
hierarchy and should use an intentional external reference.

**Predict:** Which computer should match the PDC-only WMI filter?

### Record the current sources

```powershell
w32tm /monitor
w32tm /query /computer:DC /source
w32tm /query /computer:DC02 /source
w32tm /query /computer:Management /source
```

Do not expect every member to name the same DC. Expect a domain hierarchy.

### Create a PDC-only WMI filter

In **Group Policy Management**:

1. Expand **Forest: corp.contoso.com > Domains > corp.contoso.com**.
2. Right-click **WMI Filters** and select **New**.
3. Name it `PDC Emulator`.
4. Select **Add**.
5. Leave namespace `root\CIMv2`.
6. Enter:

   ```text
   SELECT * FROM Win32_ComputerSystem WHERE DomainRole = 5
   ```

7. Select **OK**, then **Save**.

`DomainRole = 5` identifies the PDC Emulator. The filter follows the role if
it is transferred later.

### Create and link the time GPO

1. Right-click the **Domain Controllers** OU and choose
   **Create a GPO in this domain, and Link it here**.
2. Name it `MSLab04 - PDC Time`.
3. Select the new GPO.
4. In the **WMI Filtering** list, choose `PDC Emulator`.
5. Confirm the filter assignment.
6. Right-click the GPO and select **Edit**.
7. Browse to **Computer Configuration > Policies > Administrative Templates
   > System > Windows Time Service > Time Providers**.
8. Open **Enable Windows NTP Client**, select **Enabled**, then **OK**.
9. Open **Configure Windows NTP Client**, select **Enabled**, and set:
   - **NtpServer:** `time.windows.com,0x8`
   - **Type:** `NTP`
   - **CrossSiteSyncFlags:** `2`
   - **ResolvePeerBackoffMinutes:** `15`
   - **ResolvePeerBackoffMaxTimes:** `7`
   - **SpecialPollInterval:** `3600`
   - **EventLogFlags:** `0`
10. Select **OK** and close the editor.

This lab uses a public peer because it is disposable. Production should use
approved redundant reference clocks and an explicit monitoring plan.

### Apply and verify

On `Management`:

```powershell
Invoke-Command DC {
    gpupdate.exe /target:computer /force
    Restart-Service w32time
    w32tm.exe /resync /rediscover
}
```

Then run:

```powershell
gpresult /s DC /scope computer /r
w32tm /query /computer:DC /configuration
w32tm /query /computer:DC /source
w32tm /query /computer:DC02 /source
w32tm /query /computer:Management /source
```

**Expected:**

- `MSLab04 - PDC Time` appears for `DC`;
- the PDC shows `Type: NTP` and the configured peer;
- `DC02` and `Management` continue to use the domain hierarchy; and
- if external access is available, `DC` reports the external peer after
  synchronization.

If the public peer is unreachable, the configuration evidence may be correct
while synchronization remains pending. Diagnose DNS, UDP 123, and the Windows
Time event log; do not change all domain members to external NTP.

<details>
<summary>Hint 1</summary>

Run `netdom query fsmo` again if the WMI filter appears not to match. The
filter follows the current PDC role.

</details>

<details>
<summary>Hint 2</summary>

Use `w32tm /query /computer:DC /configuration` to distinguish policy from
runtime source. A configured peer that cannot be reached is a network/time
source problem, not necessarily a GPO-scope problem.

</details>

> **Write down:** Why should ordinary members remain `NT5DS` instead of all
> querying the public peer?

<details>
<summary>Model answer</summary>

Domain hierarchy keeps Kerberos participants aligned with AD's authoritative
time chain. The forest-root PDC anchors that chain to an external reference.
If every member independently chose public time, differences in reachability
and peer selection could create inconsistent clocks and a harder operational
model.

</details>

## 9. Create and validate a gMSA boundary

**Why:** A gMSA lets AD generate and rotate a service password while limiting
which hosts may retrieve it. Administrators do not type or store that
password.

PowerShell is the normal interface for gMSA creation and validation. ADUC is
used for the host security group.

**Predict:** Should `RODC01` be allowed to retrieve this service password?

### Create the authorized-host group in ADUC

1. In ADUC, select the **Users** container.
2. Choose **Action > New > Group**.
3. Name it `GG-gMSA-TopologyHosts`.
4. Keep **Global** and **Security**, then select **OK**.
5. Open the group and select **Members > Add**.
6. Select **Object Types**, enable **Computers**, then **OK**.
7. Enter `Management`, select **Check Names**, then **OK** twice.

Only `Management` should be a member. Neither DC needs the service password.

### Confirm the KDS key replicated

```powershell
Get-KdsRootKey |
    Select-Object KeyId, EffectiveTime, CreationTime

repadmin /replsummary
```

Do not continue if the key is absent or replication is unhealthy.

### Create the gMSA

```powershell
New-ADServiceAccount -Name gmsaTopology `
    -DNSHostName gmsaTopology.corp.contoso.com `
    -PrincipalsAllowedToRetrieveManagedPassword GG-gMSA-TopologyHosts

Get-ADServiceAccount gmsaTopology `
    -Properties PrincipalsAllowedToRetrieveManagedPassword |
    Select-Object Name, DNSHostName,
        PrincipalsAllowedToRetrieveManagedPassword
```

The computer account must obtain a fresh token after its group membership
changes. Restart only `Management` from Server Manager:

1. In **Server Manager > All Servers**, right-click `Management`.
2. Select **Restart Server** and confirm.
3. Reconnect through VMConnect after the restart.

At elevated PowerShell on `Management`:

```powershell
Install-ADServiceAccount -Identity gmsaTopology
Test-ADServiceAccount -Identity gmsaTopology
```

**Expected:** `Test-ADServiceAccount` returns `True`.

Open ADAC and browse to
`corp (local) > System > Managed Service Accounts`. Confirm
`gmsaTopology` exists. ADAC is useful for finding the object; PowerShell
provides the clearest retrieval test.

<details>
<summary>Hint 1</summary>

If the test is false immediately after group membership changed, verify the
group and restart `Management`. Computer group membership is represented in
the machine's security context.

</details>

<details>
<summary>Hint 2</summary>

Verify the KDS key and replication before deleting or recreating anything.
Multiple root keys are not a general troubleshooting strategy.

</details>

> **Write down:** What does `Test-ADServiceAccount = True` prove, and what does
> it not prove?

<details>
<summary>Model answer</summary>

It proves that `Management` can locate the gMSA and retrieve usable managed
credentials under its current computer authorization. It does not prove that
a particular application or service is configured correctly, nor that
unauthorized hosts can retrieve the password. This lab validates the identity
boundary without adding a decorative workload.

</details>

## 10. Promote the read-only domain controller

**Why:** An RODC places authentication and directory-read capability in a
location where physical security or connectivity is weaker, while limiting
which credentials can be cached and preventing directory writes at that
server.

**Predict:** Can an RODC hold a FSMO role or accept an ordinary directory
write locally?

### Install AD DS on RODC01

In Server Manager on `Management`:

1. Select **Manage > Add Roles and Features**.
2. Choose role-based installation and select
   `RODC01.corp.contoso.com`.
3. Select **Active Directory Domain Services** and **Add Features**.
4. Continue and select **Install**.
5. After success, select the notification flag and
   **Promote this server to a domain controller**.

### Promote with read-only options

1. Choose **Add a domain controller to an existing domain**.
2. Confirm `corp.contoso.com` and `CORP\LabAdmin`.
3. On **Domain Controller Options**:
   - select **Domain Name System (DNS) server**;
   - select **Global Catalog (GC)**;
   - select **Read only domain controller (RODC)**;
   - choose site `Branch`; and
   - enter the protected generated lab credential in both DSRM fields.
4. On **RODC Options**, inspect:
   - delegated administrator;
   - accounts allowed to replicate passwords; and
   - accounts denied from replicating passwords.
5. Leave the secure defaults unchanged for this exercise.
6. On **Additional Options**, choose `DC02` as the replication source.
7. Accept the default paths, review, and install after prerequisites pass.

**Expected:** `RODC01` restarts and returns online.

### Inspect the result in ADUC

1. In ADUC, refresh **Domain Controllers**.
2. Open `RODC01` properties.
3. Select the **Password Replication Policy** tab.
4. Review the allowed and denied lists.
5. Select **Advanced** and inspect the two views:
   - accounts whose passwords are stored on this RODC; and
   - accounts that authenticated to this RODC.
6. Close without adding privileged accounts.

### Inspect the result in Sites and Services

1. Expand **Branch > Servers > RODC01**.
2. Confirm **NTDS Settings** exists.
3. Open its properties and confirm **Global Catalog** is selected.
4. Inspect its generated connection object.

Read-only checks:

```powershell
Get-ADDomainController -Identity RODC01 |
    Format-List Name, Site, IPv4Address, IsReadOnly, IsGlobalCatalog,
        OperationMasterRoles

repadmin /replsummary
dcdiag /s:RODC01 /test:Advertising /test:Services /test:SysVolCheck
```

**Expected:** `IsReadOnly` and `IsGlobalCatalog` are `True`, the site is
`Branch`, no operations master role is present, replication has zero failures,
and the focused diagnostics pass.

<details>
<summary>Hint 1</summary>

If `Branch` is unavailable in the wizard, return to Sites and Services and
verify the site and subnet objects replicated before retrying promotion.

</details>

<details>
<summary>Hint 2</summary>

RODC promotion requires a writable replication source. If `DC02` is
unhealthy, repair writable replication first.

</details>

> **Write down:** What security risk does the Password Replication Policy
> control?

<details>
<summary>Model answer</summary>

It controls which account credentials may be cached at the RODC. If the branch
server is stolen or compromised, only cached secrets are directly exposed to
offline attack. Privileged accounts are denied by default. The RODC can
service permitted branch authentication while directing directory writes to a
writable DC.

</details>

## 11. Operate it like an administrator

Configuration is occasional. Operations are daily. Perform these workflows
after the topology is healthy.

### Help desk: find an object without topology rights

**Role:** Help-desk technician with delegated rights to supported user and
computer OUs.

1. Open **Active Directory Administrative Center**.
2. Use **Global Search** to find `Management`.
3. Open the computer's properties and identify its DNS name and location.
4. Close without changing it.

**Expected:** Help desk can locate an object and view permitted properties.
They do not need Domain Admin, Sites and Services write access, FSMO control,
or RODC PRP modification rights.

Escalate authentication failures that involve DC locator, replication, time,
or RODC caching to identity operations. Do not give help desk broad directory
rights to avoid escalation.

### Server administrator: review service and event health

**Role:** Server administrator responsible for OS availability and patching,
not directory design.

1. In **Server Manager**, select **AD DS**.
2. Sort **SERVERS** by name and confirm all three controllers are online.
3. Review **SERVICES** for stopped automatic AD-related services.
4. Filter **EVENTS** to the last hour and open one event's detail.
5. Right-click `DC02` and inspect the normal restart, computer-management, and
   PowerShell entry points. Do not restart it now.

**Expected:** The administrator can identify which server and layer owns an
alert, then escalate directory-topology issues rather than changing AD
objects.

### Identity operations: verify one replication connection

**Role:** Identity operations or identity engineer.

1. Open **Active Directory Sites and Services**.
2. Browse to **Branch > Servers > DC02 > NTDS Settings**.
3. Open a connection object's properties and record its source.
4. Close it, right-click it, and choose **Replicate Now**.
5. Run `repadmin /showrepl DC02` and match the GUI source to the command
   evidence.

**Expected:** The GUI operation succeeds and the inbound partner shows a
recent success.

For one connection, the GUI is clear and safe. For fleet reporting, history,
or machine-readable evidence, `repadmin`, AD replication cmdlets, and
monitoring are preferable.

### Identity engineer: review policy and role placement

**Role:** Identity engineer.

1. In **Group Policy Management**, select `MSLab04 - PDC Time`.
2. Review **Scope**:
   - linked to **Domain Controllers**;
   - WMI filter `PDC Emulator`.
3. Review **Settings** and confirm the NTP client configuration.
4. Run `netdom query fsmo`.
5. Confirm the WMI-filter target and current PDC are the same machine.
6. In ADUC, open `RODC01 > Properties > Password Replication Policy` and
   inspect, but do not broaden, the caching boundary.

**Expected:** Policy scope, current role placement, and branch credential
policy form a coherent design.

### Higher-tier support: know the escalation boundary

Forced demotion, FSMO seizure, lingering-object work, database repair, and
metadata cleanup after permanent loss belong to experienced identity
engineers or higher-tier support. Preserve evidence and confirm that the old
controller cannot return before taking an irreversible recovery action.

> **Write down:** Which role owns each of these tickets: unlock a user, restart
> a healthy DC for patching, change a site-link schedule, or remove a
> permanently lost DC?

<details>
<summary>Model answer</summary>

Delegated help desk can handle the user unlock. A server administrator can
coordinate the routine restart after directory health and redundancy checks.
An identity engineer owns the site-link change because it alters replication
design. Permanent DC removal and metadata cleanup require higher-tier identity
support because the old controller must never return and the action affects
directory topology.

</details>

## 12. Break, diagnose, and repair replication

This is the safe break/fix exercise. You will disable only outbound
replication on `DC02`, observe the exact option and symptom, then remove that
same option. Do not stop services, change DNS, delete connections, or edit the
site design.

**Why:** Troubleshooting should isolate one layer. A reversible replication
option produces a controlled fault without corrupting directory data.

### Record the healthy state

```powershell
repadmin /replsummary
repadmin /options DC02
```

**Expected:** zero failures and no `DISABLE_OUTBOUND_REPL` option.

### Break one direction

```powershell
repadmin /options DC02 +DISABLE_OUTBOUND_REPL
repadmin /options DC02
```

**Predict:** Which controller can no longer use `DC02` as a source?

In ADUC, connect to `DC02` and create an OU named `Replication Break Proof`.
Then connect ADUC to `DC`, refresh, and ask `DC` to synchronize:

```powershell
repadmin /syncall DC /AdeP
repadmin /replsummary
repadmin /showrepl DC
```

**Observe:**

- `repadmin /options DC02` explicitly shows
  `DISABLE_OUTBOUND_REPL`;
- the proof OU does not arrive at `DC` while the source refuses outbound
  replication; and
- a forced synchronization reports the relevant failure instead of silently
  fixing it.

The host observer is also read-only:

```powershell
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
```

If partner metadata has recorded the fault, it reports
`Learner state: BROKEN - REPLICATION` and exits nonzero. If the replication
status has not yet aged into a failed partner record, the explicit option and
forced-sync result remain the primary evidence.

### Diagnose before repairing

Answer these questions:

1. Are DNS and both servers still reachable?
2. Is the site link still enabled and are both sites members?
3. Does the option output identify a deliberate replication block?
4. Which direction failed: inbound to `DC02`, or outbound from `DC02`?

Do not change topology when one explicit DSA option explains the symptom.

### Repair only what you broke

```powershell
repadmin /options DC02 -DISABLE_OUTBOUND_REPL
repadmin /syncall DC02 /AdeP
repadmin /replsummary
repadmin /showrepl * /errorsonly
```

In ADUC connected to `DC`, refresh and confirm `Replication Break Proof`
arrives. Then:

1. enable **View > Advanced Features**;
2. clear accidental-deletion protection on the proof OU;
3. delete it;
4. synchronize again; and
5. confirm deletion on both writable DCs.

Run the host observer again:

```powershell
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
```

**Expected:** `Learner state: CONFIGURED`.

<details>
<summary>Hint 1</summary>

`+DISABLE_OUTBOUND_REPL` adds the option. The exact inverse is
`-DISABLE_OUTBOUND_REPL`.

</details>

<details>
<summary>Hint 2</summary>

Outbound from `DC02` is inbound to its partners. `repadmin /showrepl` normally
describes the destination's inbound view, so read source and destination
labels carefully.

</details>

> **Write down:** Which evidence isolated the fault, and why was deleting a
> connection object the wrong repair?

<details>
<summary>Model answer</summary>

Name resolution, reachability, sites, subnets, and the link remained healthy.
The DSA option explicitly showed outbound replication disabled on `DC02`, and
the forced sync exposed the corresponding direction. Removing only that
option restored replication and carried the proof object. Deleting a
connection would have changed generated topology without removing the DSA
block, adding a second fault.

</details>

## 13. Practice metadata cleanup after permanent RODC loss

Metadata cleanup is not routine decommissioning. A healthy DC should be
demoted gracefully. This exercise intentionally treats `RODC01` as destroyed,
then removes its directory metadata through the supported GUI workflow.

> [!WARNING]
> After metadata cleanup, never start the old RODC installation again.
> Its directory identity is gone. In this lab, leave the VM off until
> Foundation reset replaces its disk state and directory state together.

### Capture the last good evidence

From the **host**:

```powershell
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
```

**Expected:** `Learner state: CONFIGURED`.

Record on `Management`:

```powershell
Get-ADDomainController -Identity RODC01 |
    Select-Object Name, Site, IsReadOnly, IsGlobalCatalog
repadmin /replsummary
```

### Simulate permanent loss

Exit any session to `RODC01`. From an elevated **host** prompt:

```powershell
Stop-VM -Name 'MSLab-04-ad-enterprise-topology-RODC01' -TurnOff
```

This abrupt power-off represents destroyed hardware. Do not start it again.

### Remove the lost controller through ADUC

On `Management`:

1. Open **Active Directory Users and Computers**.
2. Select **Domain Controllers**.
3. Right-click `RODC01` and select **Delete**.
4. Read the warning.
5. Select the checkbox stating that the domain controller is permanently
   offline and can no longer be demoted using the AD DS Installation Wizard.
6. Confirm the deletion.
7. If warned that it is a Global Catalog, confirm because the server is
   permanently lost and two writable GCs remain.

Current ADUC performs metadata cleanup when a DC computer account is deleted
through this permanent-offline workflow.

### Verify Sites and Services and DNS

1. Open **Active Directory Sites and Services**.
2. Refresh **Branch > Servers**.
3. Confirm `RODC01` and its **NTDS Settings** object are gone.
4. If an empty `RODC01` server object remains, delete that empty server object.
   Do not delete `DC02`.
5. Open **DNS Manager** and inspect the `corp.contoso.com` and
   `_msdcs.corp.contoso.com` zones.
6. Remove a stale `RODC01` host record only if it remains after refresh.
   Do not broadly delete `_ldap`, `_kerberos`, or other shared records.

Read-only verification:

```powershell
Get-ADDomainController -Filter * |
    Format-Table Name, Site, IsReadOnly

nltest /dclist:corp.contoso.com
repadmin /replsummary
dcdiag /e /test:Replications /test:DNS
```

**Expected:** Only `DC` and `DC02` remain, replication between them is
healthy, and no directory locator returns `RODC01`.

The Lab 04 observer is not expected to pass now: the configured RODC outcome
was deliberately removed, and the RODC VM is off. The observer does not
rebuild or start it.

<details>
<summary>Hint 1</summary>

If ADUC offers an ordinary delete without the permanent-offline choice, make
sure you selected the controller account in the **Domain Controllers** OU and
that Advanced Features is enabled.

</details>

<details>
<summary>Hint 2</summary>

Metadata cleanup removes directory references to a controller. It does not
repair or sanitize the old server disk. The old installation must not return.

</details>

> **Write down:** Why is metadata cleanup safe only after deciding the old
> controller is permanently gone?

<details>
<summary>Model answer</summary>

Cleanup tells the forest that the controller and its replication identity no
longer exist, removes topology references, and may handle roles the lost DC
owned. Bringing the old directory database online afterward would reintroduce
an identity the forest has retired and risk replication inconsistency. A
temporary outage calls for repair or graceful demotion, not metadata cleanup.

</details>

## 14. Explain the design and restore Foundation

Explain this chain in your own words:

1. stable IP addressing makes subnet-to-site mapping predictable;
2. sites and subnets describe locality;
3. a site link supplies cost, schedule, and interval to the KCC;
4. connection objects implement inbound replication paths;
5. writable GCs provide redundant authentication and directory writes;
6. FSMO roles remain on healthy writable controllers;
7. the PDC anchors domain time to an external reference;
8. a KDS key and host group bound gMSA password retrieval;
9. the RODC limits branch writes and credential caching; and
10. metadata cleanup is reserved for a controller that cannot return.

<details>
<summary>Model explanation</summary>

The network addresses map `DC` to HQ and the branch controllers to Branch.
The RPC site link expresses the allowed path and its operational properties;
the KCC creates specific connection objects and AD replication carries each
naming context over them. Both writable DCs are DNS/GC servers and safe FSMO
holders, while the PDC-only time policy keeps the domain hierarchy anchored.
The KDS root key enables a gMSA whose managed password only `Management` may
retrieve. `RODC01` provides branch reads, DNS, GC, and controlled credential
caching without accepting ordinary directory writes. When that RODC is
declared permanently lost, metadata cleanup removes its directory identity
and the old installation must not return.

</details>

Exit the Management PowerShell session if one is open. Do not reset from a VM
that Reset will stop.

From the elevated **host** prompt:

```powershell
.\tools\Lab.ps1 Reset 04-ad-enterprise-topology
```

Confirm the warning. Reset authenticates the recorded VM and checkpoint IDs,
stops all four VMs, restores the coordinated `Foundation` checkpoints, starts
the original `DC` before the members, and reruns the read-only observer.

Verify:

```powershell
.\tools\Lab.ps1 Test 04-ad-enterprise-topology
```

**Expected:** `Learner state: CLEAN START`.

## Troubleshooting map

Use evidence before making another change.

| Symptom | Likely boundary | First read-only evidence |
|---|---|---|
| Server Manager shows a candidate offline | DNS, WinRM, or guest availability | `Resolve-DnsName DC02`, `Test-WSMan DC02`, Hyper-V VM state |
| Promotion cannot find the domain | DNS/DC locator | candidate DNS servers; `nltest /dsgetdc:corp.contoso.com` |
| Promotion restarts but DC is absent | AD DS promotion boundary | Server Manager notification, Directory Service event log, `Get-ADDomainController -Filter *` |
| DC appears in the wrong site | subnet or server placement | IP address, subnet objects, Sites and Services server location |
| No generated connection object | site-link membership or KCC | link properties, `repadmin /kcc <DC>`, NTDS Settings |
| `repadmin` reports 1722 | RPC path, name resolution, service, or firewall | partner FQDN, port 135, RPC endpoint/service events |
| `dcdiag` DNS test fails | DNS registration/delegation/zone | DNS Manager, `dcdiag /test:DNS /v`, locator SRV records |
| PDC still uses domain hierarchy | GPO scope or WMI filter | `netdom query fsmo`, GPMC Scope, `gpresult /s DC /scope computer /r` |
| PDC policy is correct but peer is unreachable | external DNS/UDP 123/source | `w32tm /stripchart`, W32Time event log |
| `Test-ADServiceAccount` is false | host group token, KDS, or replication | group membership, reboot status, `Get-KdsRootKey`, replication summary |
| RODC promotion cannot use Branch | topology not replicated | site/subnet objects on both writable DCs |
| RODC caches an unexpected account | Password Replication Policy | ADUC RODC properties > PRP > Advanced |
| Observer reports `BROKEN - REPLICATION` | partner metadata has a failure | `repadmin /replsummary`, `/showrepl`, DSA options |
| Old DC was cleaned but appears again | retired server was restarted | isolate it immediately and escalate; do not attempt ordinary replication |

## Microsoft references

- [Install Active Directory Domain Services](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/deploy/install-active-directory-domain-services--level-100-)
- [AD DS Configuration Wizard page descriptions](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/deploy/ad-ds-installation-and-removal-wizard-page-descriptions)
- [Setting site link properties](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/setting-site-link-properties)
- [Create a site link design](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/creating-a-site-link-design)
- [Troubleshoot Active Directory replication](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/troubleshoot/troubleshooting-active-directory-replication-problems)
- [View and transfer FSMO roles](https://learn.microsoft.com/en-us/troubleshoot/windows-server/active-directory/view-transfer-fsmo-roles)
- [How Windows Time Service works](https://learn.microsoft.com/en-us/windows-server/networking/windows-time-service/how-the-windows-time-service-works)
- [Manage group Managed Service Accounts](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/group-managed-service-accounts/group-managed-service-accounts/manage-group-managed-service-accounts)
- [Clean up AD DS server metadata](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/deploy/ad-ds-metadata-cleanup)
