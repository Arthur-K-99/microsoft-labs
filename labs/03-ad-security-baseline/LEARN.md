# Learn Lab 03: Windows LAPS

In this lab, you build a small Windows LAPS design yourself. Automation has
prepared only the disposable domain, three VMs, management tools, generated
credential, foundation health checks, and reset point. It has not extended the
LAPS schema or created any LAPS OU, group, delegation, GPO, policy, or password
backup.

By the end, you will be able to explain and demonstrate:

- how Windows LAPS stores an encrypted local administrator password in AD;
- how OU placement, ACLs, and Group Policy perform different jobs;
- why password readers and password resetters are separate roles;
- how to prove policy application, backup, retrieval, denial, and rotation;
- how authorized support staff retrieve and expire a password through the
  Active Directory Users and Computers LAPS properties page;
- how to diagnose a deliberate Group Policy scope failure; and
- how to return the entire lab to its clean Foundation state.

> [!IMPORTANT]
> This is a disposable lab. Do not use these names, short password age, or
> test identities as a production design.

## Before you begin

Open an **elevated Windows PowerShell** prompt on the host, change to the
repository root, and enter the learner session:

```powershell
.\tools\Lab.ps1 Session 03-ad-security-baseline
```

You should see a prompt similar to:

```text
[MSLab-03-ad-security-Management]: PS C:\Users\LabAdmin\Documents>
```

That prefix means you are on `Management` as the generated lab administrator.
The lab entered the VM without displaying or asking you to invent its password.

> [!TIP]
> Prefer a Windows desktop? Follow
> [Access the VM desktops with Hyper-V](README.md#access-the-vm-desktops-with-hyper-v).
> It lists the three VM names and explains the required Basic Session Mode
> **Clipboard > Type clipboard text** sign-in workflow.

Unless a block is explicitly labeled **Host**, run it at the remote
`Management` prompt. Start by proving your context and loading the native
management modules:

```powershell
$env:COMPUTERNAME
whoami
Import-Module ActiveDirectory
Import-Module GroupPolicy
Import-Module LAPS
```

**Expected:**

- computer name: `MSLab-03-ad-security-Management`;
- identity: `CORP\LabAdmin`; and
- no module import errors.

> [!TIP]
> Each exercise follows the same rhythm: understand **why**, make a
> **prediction**, run one change, inspect the **evidence**, and answer the
> **reflection** before revealing the model answer.

Work one numbered section at a time. Read the expected result before
continuing. Do not paste the entire guide as one script.

> [!CAUTION]
> Commands avoid printing the managed password except for one clearly marked
> optional command. Do not paste a password or password-bearing object into
> notes, issues, or chat.

## Exercise map

| Section | Learner outcome |
|---:|---|
| 1 | Inspect the clean foundation and enable the managed local account |
| 2 | Inspect or extend the Windows LAPS forest schema |
| 3 | Create the managed-computer OU |
| 4 | Delegate computer self-permission |
| 5 | Separate password reader and resetter roles |
| 6 | Create and link the encrypted AD-backed LAPS GPO |
| 7 | Prove client policy processing and the first AD backup |
| 8 | Prove authorized retrieval and denied retrieval |
| 9 | Request and observe password rotation |
| 10 | Perform the normal single-device LAPS workflow in the GUI |
| 11 | Break, diagnose, and repair GPO scope |
| 12 | Explain the design and restore Foundation |

## 1. Inspect the clean start

**Why:** Windows LAPS protects a local account on a managed device. It does not
replace your domain identity or manage the domain administrator password.

**Predict:** Which account could provide recovery access if the domain were
unavailable?

```powershell
Get-ADComputer Client01 |
    Select-Object Name, DNSHostName, DistinguishedName

Invoke-Command Client01 {
    [pscustomobject]@{
        ComputerName = $env:COMPUTERNAME
        Domain = (Get-CimInstance Win32_ComputerSystem).Domain
        AdministratorEnabled = [bool](
            Get-LocalUser -Name Administrator
        ).Enabled
        LapsPolicyKeyPresent = Test-Path -LiteralPath `
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
    }
}
```

**Observe:**

- `Client01` is joined to `corp.contoso.com`;
- its computer object is initially in `CN=Computers`;
- its built-in Administrator starts disabled; and
- no Windows LAPS Group Policy key exists.

Windows LAPS can manage the password of a disabled account, but that account
cannot provide recovery access until it is enabled. Enable the account that
this exercise will manage:

```powershell
Invoke-Command Client01 {
    Enable-LocalUser -Name Administrator
    Get-LocalUser -Name Administrator |
        Select-Object Name, Enabled, PasswordLastSet
}
```

**Expected:** `Enabled` is `True`.

**Hint 1:** The managed account belongs to `Client01`, not to AD. Because
`AdministratorAccountName` will remain unconfigured, Windows LAPS identifies
the built-in Administrator by its well-known RID, even if the account is
renamed.

**Hint 2:** Windows LAPS Group Policy stores effective settings under
`HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS`. The shorter
`HKLM\Software\Microsoft\Policies\LAPS` path belongs to the LAPS CSP, not Group
Policy.

> **Write down:** Why must both password management and account enablement be
> true for a recovery login to work?

<details>
<summary>Model answer</summary>

Windows LAPS can generate, rotate, and back up the built-in Administrator's
password whether that account is enabled or disabled. A disabled account still
cannot authenticate. Recovery access therefore requires both a known,
LAPS-managed password and an enabled local account. This local account can
authenticate when a domain controller is unavailable because it belongs to
`Client01`, not to the domain.

</details>

## 2. Inspect or extend the schema

**Why:** AD needs schema attributes in which a computer can store password
metadata and an encrypted password. Schema extension is a one-time forest
operation, not a per-client policy.

**Predict:** Will this newly built Server 2025 forest already contain the three
attributes this exercise needs?

```powershell
$domain = Get-ADDomain
$domainDn = $domain.DistinguishedName
$domainNetbios = $domain.NetBIOSName
$schema = (Get-ADRootDSE).schemaNamingContext
$requiredSchema = @(
    'msLAPS-Password'
    'msLAPS-EncryptedPassword'
    'msLAPS-PasswordExpirationTime'
)
$schemaFilter = '(|' + (($requiredSchema | ForEach-Object {
    "(lDAPDisplayName=$_)"
}) -join '') + ')'
$presentSchema = @(
    Get-ADObject -SearchBase $schema -LDAPFilter $schemaFilter `
        -Properties lDAPDisplayName |
        Select-Object -ExpandProperty lDAPDisplayName
)
$missingSchema = @(
    $requiredSchema | Where-Object { $_ -notin $presentSchema }
)
[pscustomobject]@{
    DomainMode = $domain.DomainMode
    Present = $presentSchema -join ', '
    Missing = $missingSchema -join ', '
}
```

If `Missing` is not empty, extend the schema:

```powershell
Update-LapsADSchema -Verbose
```

Now repeat the read-only check:

```powershell
$presentSchema = @(
    Get-ADObject -SearchBase $schema -LDAPFilter $schemaFilter `
        -Properties lDAPDisplayName |
        Select-Object -ExpandProperty lDAPDisplayName
)
$missingSchema = @(
    $requiredSchema | Where-Object { $_ -notin $presentSchema }
)
$presentSchema | Sort-Object
if ($missingSchema.Count -ne 0) {
    throw "Windows LAPS schema attributes are missing: $($missingSchema -join ', ')"
}
```

**Expected:** All three names are listed and no exception is thrown. The domain
functional level must be Windows Server 2016 or later for AD password
encryption.

**Hint 1:** `Update-LapsADSchema` also installs other Windows LAPS attributes used
for password history and DSRM scenarios. This exercise checks the three needed
for its current encrypted client-password workflow.

**Hint 2:** If the first query is already complete, do not repeat the forest write.
Inspecting current state before changing it is part of the lesson.

> **Write down:** Why is schema state a forest fact rather than a client policy?

<details>
<summary>Model answer</summary>

The schema defines which object classes and attributes can exist throughout
the directory. It is shared and replicated by the forest's domain controllers,
so `Update-LapsADSchema` is a one-time forest change. Client policy is
different: it tells an individual managed computer whether and how to use
those already-defined attributes.

</details>

## 3. Create the managed OU

**Why:** An OU creates an intentional boundary for policy scope and delegated
administration. Moving a computer object does not itself configure Windows
LAPS.

**Predict:** What will change in AD, and what will remain unchanged on
`Client01`?

```powershell
$lapsOu = New-ADOrganizationalUnit -Name 'LAPS Workstations' `
    -Path $domainDn -PassThru
Get-ADComputer Client01 |
    Move-ADObject -TargetPath $lapsOu.DistinguishedName
```

Read-only check:

```powershell
Get-ADComputer Client01 |
    Select-Object Name, DistinguishedName
```

**Expected:** The distinguished name ends with
`OU=LAPS Workstations,DC=corp,DC=contoso,DC=com`.

**Hint 1:** The OU is scope; it is not policy.

**Hint 2:** `Client01` still has no LAPS policy because no GPO has been created or
linked.

> **Write down:** Why is OU placement useful for both Group Policy and
> delegation?

<details>
<summary>Model answer</summary>

An OU gives both mechanisms the same intentional scope. A GPO linked to the OU
targets the computer objects beneath it, while inheritable ACLs on the OU grant
those computers and selected operators only the rights needed in that
boundary. Moving a computer into or out of the OU therefore changes both
policy targeting and delegated administration in a predictable way.

</details>

## 4. Delegate computer self-permission

**Why:** The `Client01` computer account must be allowed to update its own Windows
LAPS attributes. This permission is separate from a human operator's ability
to read a password.

**Predict:** Does granting computer self-permission make a help-desk operator a
password reader?

```powershell
Set-LapsADComputerSelfPermission -Identity $lapsOu.DistinguishedName
```

Read-only check of the OU ACL:

```powershell
(Get-Acl -Path "AD:$($lapsOu.DistinguishedName)").Access |
    Where-Object { $_.IdentityReference -match 'SELF' } |
    Select-Object IdentityReference, ActiveDirectoryRights, AccessControlType,
        IsInherited
```

**Expected:** Explicit `NT AUTHORITY\SELF` permission entries are present.

You can also inspect broad Windows LAPS extended-right holders:

```powershell
Find-LapsADExtendedRights -Identity $lapsOu.DistinguishedName
```

**Hint 1:** `SELF` means each computer object receives rights over its own
attributes. It does not mean the current human user.

**Hint 2:** `Find-LapsADExtendedRights` is useful for discovering principals with
broad read rights. The OU ACL is the clearer evidence for the computer's
specific self-permission.

> **Write down:** Why does least privilege separate computer write permission
> from operator read permission?

<details>
<summary>Model answer</summary>

`Client01` needs narrowly scoped permission to write its own password and
expiration attributes; it does not need to read other computers' passwords.
Operators may need to recover a password, but they should not be able to forge
or overwrite the value that a client stores. Separating the rights prevents a
managed computer and a human operator from receiving unnecessary authority.

</details>

## 5. Create the operator roles

**Why:** Retrieving a password and forcing its expiration are different
administrative duties. Create separate groups before policy names its
authorized decryptor.

**Predict:** Should an operator who can request rotation automatically be able to
read the resulting password?

```powershell
$readers = New-ADGroup -Name 'GG-LAPS-Readers' `
    -SamAccountName 'GG-LAPS-Readers' -GroupScope Global -PassThru
$resetters = New-ADGroup -Name 'GG-LAPS-Resetters' `
    -SamAccountName 'GG-LAPS-Resetters' -GroupScope Global -PassThru

$readerPrincipal = "$domainNetbios\$($readers.SamAccountName)"
$resetterPrincipal = "$domainNetbios\$($resetters.SamAccountName)"

Set-LapsADReadPasswordPermission -Identity $lapsOu.DistinguishedName `
    -AllowedPrincipals $readerPrincipal
Set-LapsADResetPasswordPermission -Identity $lapsOu.DistinguishedName `
    -AllowedPrincipals $resetterPrincipal
```

Read-only checks:

```powershell
Find-LapsADExtendedRights -Identity $lapsOu.DistinguishedName

(Get-Acl -Path "AD:$($lapsOu.DistinguishedName)").Access |
    Where-Object {
        $_.IdentityReference -match 'GG-LAPS-(Readers|Resetters)'
    } |
    Select-Object IdentityReference, ActiveDirectoryRights, AccessControlType,
        IsInherited
```

**Expected:**

- `CORP\GG-LAPS-Readers` appears among extended-right holders;
- ACL entries exist for both operator groups; and
- the two groups have different rights.

**Hint 1:** LAPS permission cmdlets require a fully qualified domain name or UPN
for non-built-in principals. That is why the commands use `$readerPrincipal`
and `$resetterPrincipal`, not only the groups' short names.

**Hint 2:** AD read permission and encrypted-password decryption are related but
separate controls. The next step configures which principal can decrypt.

> **Write down:** Why are reader and resetter separate groups?

<details>
<summary>Model answer</summary>

Reading exposes a usable secret, while resetting only changes the AD
expiration value so the client will rotate that secret. Keeping the roles
separate supports least privilege and separation of duties: an operator can
request that a potentially exposed password be replaced without gaining the
ability to retrieve either the old or new password.

</details>

## 6. Create and link the Windows LAPS GPO

**Why:** Delegation permits storage and access. Group Policy tells the client
whether to manage a password, where to back it up, and which principal can
decrypt it.

**Predict:** Will creating an unlinked GPO affect `Client01`?

```powershell
$gpoName = 'MSLab03 - Windows LAPS'
$gpo = New-GPO -Name $gpoName
$lapsKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'

Set-GPRegistryValue -Name $gpoName -Key $lapsKey `
    -ValueName BackupDirectory -Type DWord -Value 2
Set-GPRegistryValue -Name $gpoName -Key $lapsKey `
    -ValueName PasswordAgeDays -Type DWord -Value 1
Set-GPRegistryValue -Name $gpoName -Key $lapsKey `
    -ValueName PasswordComplexity -Type DWord -Value 4
Set-GPRegistryValue -Name $gpoName -Key $lapsKey `
    -ValueName PasswordLength -Type DWord -Value 16
Set-GPRegistryValue -Name $gpoName -Key $lapsKey `
    -ValueName ADPasswordEncryptionEnabled -Type DWord -Value 1
Set-GPRegistryValue -Name $gpoName -Key $lapsKey `
    -ValueName ADPasswordEncryptionPrincipal -Type String `
    -Value $readerPrincipal

New-GPLink -Name $gpoName -Target $lapsOu.DistinguishedName | Out-Null
```

Read-only checks:

```powershell
Get-GPInheritance -Target $lapsOu.DistinguishedName |
    Select-Object -ExpandProperty GpoLinks |
    Where-Object DisplayName -eq $gpoName |
    Select-Object DisplayName, Enabled, Enforced

Get-GPRegistryValue -Name $gpoName -Key $lapsKey |
    Sort-Object ValueName |
    Select-Object ValueName, Type, Value
```

Expected policy values:

| Setting | Value | Meaning |
|---|---:|---|
| `BackupDirectory` | `2` | Back up to Active Directory |
| `PasswordAgeDays` | `1` | Rotate after one day for this short lab |
| `PasswordComplexity` | `4` | Upper/lowercase, numbers, and symbols |
| `PasswordLength` | `16` | Generate a 16-character password |
| `ADPasswordEncryptionEnabled` | `1` | Store an encrypted AD password |
| `ADPasswordEncryptionPrincipal` | `CORP\GG-LAPS-Readers` | Group allowed to decrypt |

The link should be enabled. `AdministratorAccountName` is intentionally absent,
so Windows LAPS uses the built-in Administrator account by RID.

**Hint 1:** `BackupDirectory = 2` is the minimum setting that enables AD backup.
If it were absent or zero, other LAPS settings would be ignored.

**Hint 2:** An invalid `ADPasswordEncryptionPrincipal` causes policy processing to
fail instead of silently falling back. The fully qualified group must exist
and be resolvable by `Client01`.

> **Write down:** Why would the same GPO behave differently when linked to
> another OU?

<details>
<summary>Model answer</summary>

A GPO is applied according to scope, inheritance, link state, security
filtering, and the location of the computer object. The settings inside the GPO
can remain identical while a different link targets different computers—or no
computers at all. The GPO defines desired configuration; its links determine
where that configuration is considered.

</details>

## 7. Apply policy and prove the first backup

**Why:** A correct design on the server is not evidence that the client received
and processed it.

**Predict:** Which proves more—the GPO link or a client event showing that AD was
updated?

Apply computer policy and ask Windows LAPS to process immediately:

```powershell
$policyRunStart = Get-Date
Invoke-Command Client01 {
    gpupdate.exe /target:computer /force
    Invoke-LapsPolicyProcessing
}
```

Read-only client checks:

```powershell
Invoke-Command -ComputerName Client01 -ScriptBlock {
    param($Since)

    Get-ItemProperty `
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS' |
        Select-Object BackupDirectory, PasswordAgeDays, PasswordComplexity,
            PasswordLength, ADPasswordEncryptionEnabled,
            ADPasswordEncryptionPrincipal

    gpresult.exe /scope computer /r

    Get-WinEvent -FilterHashtable @{
        LogName = 'Microsoft-Windows-LAPS/Operational'
        StartTime = $Since
    } -ErrorAction SilentlyContinue |
        Where-Object Id -in 10003, 10004, 10005, 10018, 10020, 10021 |
        Select-Object TimeCreated, Id, LevelDisplayName, Message
} -ArgumentList $policyRunStart
```

**Expected:**

- the six effective registry values match the GPO;
- `gpresult` lists `MSLab03 - Windows LAPS`;
- event `10021` describes AD policy;
- event `10018` says AD was updated with a new password; and
- event `10004` marks a successful processing cycle.

Now prove that AD contains both an encrypted password and an expiration value.
The loop is bounded so it does not assume that processing completes instantly:

```powershell
$deadline = (Get-Date).AddSeconds(90)
do {
    Start-Sleep -Seconds 2
    $clientLaps = Get-ADComputer Client01 -Properties `
        'msLAPS-EncryptedPassword', 'msLAPS-PasswordExpirationTime'
    $encryptedBackupPresent = [bool]$clientLaps.'msLAPS-EncryptedPassword'
    $expirationPresent = [bool]$clientLaps.'msLAPS-PasswordExpirationTime'
} until (
    ($encryptedBackupPresent -and $expirationPresent) -or
    (Get-Date) -ge $deadline
)

$backupEvidence = [pscustomobject]@{
    EncryptedPasswordPresent = $encryptedBackupPresent
    ExpirationPresent = $expirationPresent
}
$backupEvidence
if (-not $encryptedBackupPresent -or -not $expirationPresent) {
    throw 'Client01 did not complete its first Windows LAPS backup.'
}
```

**Observe:** Both properties are `True`; the encrypted byte value and password
itself are not printed.

**Hint 1:** Event `10003` starts a cycle, `10004` ends a successful cycle, `10005`
ends a failed cycle, `10021` reports AD policy, and `10018` confirms an AD
password update.

**Hint 2:** If policy is absent, recheck the computer object's OU and GPO link. If
policy is present but backup fails, inspect self-permission, the encryption
principal, and the complete event cycle before changing anything.

> **Write down:** Which evidence proves policy scope, which proves LAPS
> processing, and which proves directory storage?

<details>
<summary>Model answer</summary>

`gpresult` and the effective LAPS registry values prove that `Client01`
received the linked GPO. Events `10003`, `10004`, and `10021` prove that the
Windows LAPS client processed an AD-backed policy successfully. Event `10018`,
together with populated `msLAPS-EncryptedPassword` and
`msLAPS-PasswordExpirationTime` attributes on the computer object, proves that
the directory received the backup.

</details>

## 8. Retrieve the password and prove authorization

**Why:** Backup is useful only when an authorized operator can recover the local
credential. Metadata alone does not prove successful decryption.

**Predict:** Does retrieving a password rotate it?

Create three disposable test identities. Their shared random test password is
held only as a `SecureString` in this PowerShell process:

```powershell
$testSecret = ConvertTo-SecureString `
    ("L3!" + [guid]::NewGuid().ToString('N')) -AsPlainText -Force

New-ADUser -Name LapsReaderLab -SamAccountName LapsReaderLab `
    -AccountPassword $testSecret -Enabled $true
New-ADUser -Name LapsResetterLab -SamAccountName LapsResetterLab `
    -AccountPassword $testSecret -Enabled $true
New-ADUser -Name LapsDeniedLab -SamAccountName LapsDeniedLab `
    -AccountPassword $testSecret -Enabled $true

Add-ADGroupMember -Identity $readers -Members LapsReaderLab
Add-ADGroupMember -Identity $resetters -Members LapsResetterLab

$readerCredential = [pscredential]::new(
    "$domainNetbios\LapsReaderLab", $testSecret
)
$resetterCredential = [pscredential]::new(
    "$domainNetbios\LapsResetterLab", $testSecret
)
$deniedCredential = [pscredential]::new(
    "$domainNetbios\LapsDeniedLab", $testSecret
)
```

Read-only membership check:

```powershell
Get-ADGroupMember $readers | Select-Object Name, SamAccountName
Get-ADGroupMember $resetters | Select-Object Name, SamAccountName
```

**Expected:** `LapsReaderLab` is only in the reader group, and
`LapsResetterLab` is only in the resetter group.

Test the reader without printing the secret:

```powershell
$readerRecord = Get-LapsADPassword -Identity Client01 `
    -Credential $readerCredential `
    -DecryptionCredential $readerCredential -AsPlainText

$readerResult = [pscustomobject]@{
    Source = [string]$readerRecord.Source
    DecryptionStatus = [string]$readerRecord.DecryptionStatus
    PasswordReturned = -not [string]::IsNullOrWhiteSpace(
        [string]$readerRecord.Password
    )
    PasswordUpdateTime = $readerRecord.PasswordUpdateTime
}
$readerResult
if ($readerRecord.DecryptionStatus -ne 'Success' -or
    -not $readerResult.PasswordReturned) {
    throw 'The delegated reader could not decrypt the password.'
}
```

**Expected:**

- `Source` is `EncryptedPassword`;
- `DecryptionStatus` is `Success`; and
- `PasswordReturned` is `True`.

> [!CAUTION]
> The following command deliberately reveals the password. It is optional and
> appropriate only inside this isolated lab.

```powershell
$readerRecord.Password
```

> [!WARNING]
> Do not copy that output outside the lab.

Now prove that the reset-only and unscoped identities do not receive a
password:

```powershell
$resetterErrors = @()
$resetterRead = Get-LapsADPassword -Identity Client01 `
    -Credential $resetterCredential `
    -DecryptionCredential $resetterCredential -AsPlainText `
    -ErrorAction SilentlyContinue -ErrorVariable +resetterErrors
$resetterResult = [pscustomobject]@{
    DecryptionStatus = [string]$resetterRead.DecryptionStatus
    PasswordReturned = -not [string]::IsNullOrWhiteSpace(
        [string]$resetterRead.Password
    )
    QueryErrorCount = @($resetterErrors).Count
}
$resetterResult
if ($resetterResult.PasswordReturned) {
    throw 'UNEXPECTED: the reset-only identity read the password.'
}
"EXPECTED DENIAL: resetter DecryptionStatus=$($resetterResult.DecryptionStatus)"

$deniedErrors = @()
$deniedRecord = Get-LapsADPassword -Identity Client01 `
    -Credential $deniedCredential `
    -DecryptionCredential $deniedCredential -AsPlainText `
    -ErrorAction SilentlyContinue -ErrorVariable +deniedErrors
$deniedResult = [pscustomobject]@{
    DecryptionStatus = [string]$deniedRecord.DecryptionStatus
    PasswordReturned = -not [string]::IsNullOrWhiteSpace(
        [string]$deniedRecord.Password
    )
    QueryErrorCount = @($deniedErrors).Count
}
$deniedResult
if ($deniedResult.PasswordReturned) {
    throw 'UNEXPECTED: the unscoped identity read the password.'
}
"EXPECTED DENIAL: unscoped DecryptionStatus=$($deniedResult.DecryptionStatus)"
```

**Expected:** Both `PasswordReturned` values are `False`. Depending on which
authorization layer denies access first, evidence can be
`DecryptionStatus = Unauthorized` or a permission error. A network, name
resolution, or missing-object error is not authorization evidence and should
be investigated.

**Hint 1:** `-Credential` controls the AD query.
`-DecryptionCredential` controls encrypted-password decryption. Both are set
to the identity under test.

**Hint 2:** Read permission and the encryption principal form two layers. A
successful result must prove `DecryptionStatus = Success` and a nonempty
password; metadata alone is not successful retrieval.

> **Write down:** Which principal can read, which can only request expiration,
> which has neither right, and what evidence proves each result?

<details>
<summary>Model answer</summary>

`LapsReaderLab` can query and decrypt the encrypted password because it is a
member of `GG-LAPS-Readers`, that group has the AD read permission, and the GPO
names it as `ADPasswordEncryptionPrincipal`. `LapsResetterLab` can change only
the expiration value through `GG-LAPS-Resetters`; its retrieval returns no
password. `LapsDeniedLab` belongs to neither group and also receives no
password. The successful reader object and the two `PasswordReturned = False`
results provide the evidence.

</details>

## 9. Trigger and observe rotation

**Why:** Rotation is a state transition. An operator expires the AD record, the
client processes policy and generates a new password, and AD receives a newer
encrypted value.

**Predict:** Which timestamp should change, and which system actually creates the
new password?

```powershell
$beforeRotation = Get-LapsADPassword -Identity Client01 `
    -Credential $readerCredential `
    -DecryptionCredential $readerCredential -AsPlainText

$resetRequest = Set-LapsADPasswordExpirationTime -Identity Client01 `
    -Credential $resetterCredential
$resetRequest

Invoke-Command Client01 { Invoke-LapsPolicyProcessing }
```

**Expected:** The reset request reports `PasswordReset`. That changes the
expiration value in AD; it does not itself generate the new password.

Poll for the client-generated replacement without printing either password:

```powershell
$deadline = (Get-Date).AddSeconds(90)
do {
    Start-Sleep -Seconds 2
    $afterRotation = Get-LapsADPassword -Identity Client01 `
        -Credential $readerCredential `
        -DecryptionCredential $readerCredential -AsPlainText
} until (
    $afterRotation.PasswordUpdateTime -gt
        $beforeRotation.PasswordUpdateTime -or
    (Get-Date) -ge $deadline
)

$rotationResult = [pscustomobject]@{
    PasswordChanged = (
        $beforeRotation.Password -cne $afterRotation.Password
    )
    Before = $beforeRotation.PasswordUpdateTime
    After = $afterRotation.PasswordUpdateTime
}
$rotationResult
if ($rotationResult.After -le $rotationResult.Before -or
    -not $rotationResult.PasswordChanged) {
    throw 'Rotation did not complete. Inspect the Windows LAPS event cycle.'
}
```

Read-only event check:

```powershell
Invoke-Command Client01 {
    Get-WinEvent -LogName 'Microsoft-Windows-LAPS/Operational' -MaxEvents 10 |
        Where-Object Id -in 10003, 10004, 10005, 10018, 10020, 10021 |
        Select-Object TimeCreated, Id, LevelDisplayName, Message
}
```

**Expected:** `PasswordChanged` is `True`, `After` is newer than `Before`, and a
new event `10018` records the AD update.

**Hint 1:** `Set-LapsADPasswordExpirationTime` requests rotation through AD.
`Invoke-LapsPolicyProcessing` causes the client to honor the request now.

**Hint 2:** Bounded polling observes the transition without assuming it completes
in exactly five seconds.

> **Write down:** Which identity requested rotation, which computer generated
> the new password, and where was the encrypted result stored?

<details>
<summary>Model answer</summary>

`LapsResetterLab` requested rotation by setting the expiration time on the
`Client01` computer object. During its next LAPS processing cycle, `Client01`
generated and applied the new local password, encrypted it for
`CORP\GG-LAPS-Readers`, and stored the encrypted result and new expiration
metadata on its AD computer object. The resetter never generated or learned the
password.

</details>

## 10. Operate Windows LAPS like help desk

**Role:** An authorized support technician handling one workstation recovery
request.

**Why:** The preceding exercises exposed the implementation and authorization
boundaries. In everyday on-premises support, an authorized technician normally
opens the computer object in Active Directory Users and Computers and uses its
LAPS properties page. They do not rebuild the schema, inspect raw ACLs, or run
the entire deployment workflow for each ticket.

> [!IMPORTANT]
> Keep the Management PowerShell session open. Open the `Management` desktop
> through Hyper-V by following
> [Access the VM desktops with Hyper-V](README.md#access-the-vm-desktops-with-hyper-v),
> and sign in as `CORP\LabAdmin`.

### See the engineering configuration in Group Policy Management

1. On `Management`, open **Server Manager > Tools > Group Policy Management**.
2. Expand **Forest: corp.contoso.com > Domains > corp.contoso.com**.
3. Select **LAPS Workstations** and confirm that
   **MSLab03 - Windows LAPS** appears as an enabled linked GPO.
4. Expand **Group Policy Objects**, select **MSLab03 - Windows LAPS**, and open
   its **Settings** tab.

**Expected:** The GUI shows the same OU scope, enabled link, and six LAPS policy
values that you previously proved with `Get-GPInheritance`,
`Get-GPRegistryValue`, and the client policy check.

> [!NOTE]
> A help-desk technician should not normally edit this GPO. This view connects
> their operational tool to the centrally managed policy owned by an endpoint
> or identity engineering team.

### Retrieve the current password in Active Directory Users and Computers

1. Open **Server Manager > Tools > Active Directory Users and Computers**.
   You can also press **Windows+R**, enter `dsa.msc`, and select **OK**.
2. Expand **corp.contoso.com > LAPS Workstations**.
3. Right-click **Client01**, select **Properties**, and open the **LAPS** tab.
4. Confirm that the page shows:
   - account name `Administrator`;
   - a current password expiration time; and
   - password controls including **Show password** and **Copy password**.
5. Select **Show password** long enough to confirm that an authorized operator
   can retrieve it, then hide it again. Do not record it or take a screenshot.

**Expected:** The current password is available because the signed-in lab
administrator has broad rights. In production, the technician should instead
use a least-privilege identity delegated through a scoped group such as
`GG-LAPS-Readers`. An operator without both directory read permission and
encrypted-password decryption rights receives a warning rather than the
password.

> [!CAUTION]
> **Copy password** is the normal operational action when the secret must be
> entered into a local console, recovery prompt, or approved remote-support
> workflow. In this lab, do not paste it into Notepad, PowerShell, notes, a
> ticket, or chat. Clear the clipboard after the support task.

### Request rotation from the GUI

1. On the same **LAPS** tab, select **Expire now**.
2. Select **Apply**, then **OK**.

This changes the password expiration state in Active Directory. As in the
PowerShell rotation exercise, the workstation—not the GUI—generates the
replacement password. Return to the existing Management PowerShell session and
ask the client to process immediately rather than waiting for its background
cycle:

```powershell
Invoke-Command Client01 { Invoke-LapsPolicyProcessing }
```

Back in Active Directory Users and Computers, refresh `Client01`, reopen
**Properties > LAPS**, and inspect the new expiration information.

**Expected:** The LAPS page again presents a current managed password and a
future expiration time. The GUI operation and
`Set-LapsADPasswordExpirationTime` from section 9 change the same underlying
directory state.

Clear the clipboard inside the Management desktop:

```powershell
Set-Clipboard -Value ''
```

> **Write down:** Which parts of this section represent normal help-desk work,
> and which parts remain engineering or troubleshooting work?

<details>
<summary>Model answer</summary>

For one approved recovery request, help desk normally searches for the device,
opens its LAPS properties, copies the current password, uses it only for the
support task, clears it, and requests rotation when required. Editing the GPO,
extending the schema, designing OU scope, delegating ACLs, bulk reporting, and
diagnosing client processing are engineering or higher-tier support work.
PowerShell is preferable for reproducible configuration, bulk operations, and
evidence collection; the ADUC LAPS page is the ordinary single-device
operational interface.

</details>

## 11. Break scope, diagnose, and repair it

**Why:** Realistic policy failures often come from scope. You will change only OU
placement, observe the effect, and make the smallest possible repair.

### Break scope

Move `Client01` out of the linked OU and refresh computer policy:

```powershell
$computersContainer = "CN=Computers,$domainDn"
Get-ADComputer Client01 |
    Move-ADObject -TargetPath $computersContainer
Invoke-Command Client01 { gpupdate.exe /target:computer /force }
```

**Predict:** Will `gpresult` still list the Lab 03 GPO?

```powershell
Invoke-Command Client01 {
    $gpResult = @(& gpresult.exe /scope computer /r 2>&1)
    [pscustomobject]@{
        LabGpoListed = [bool](
            [string]($gpResult -join "`n") -match
                '(?im)^\s*MSLab03 - Windows LAPS\s*$'
        )
        LapsPolicyKeyPresent = Test-Path -LiteralPath `
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
    }
}
```

**Expected:** `LabGpoListed` is `False`. The managed policy key should also be
absent after Group Policy removes settings that no longer apply.

### Ask the observer

> [!IMPORTANT]
> Keep the current Management session open so its variables and in-memory test
> credentials remain available. Open a **second elevated host PowerShell
> window**, change to the repository root, and run:

```powershell
.\tools\Lab.ps1 Test 03-ad-security-baseline
```

**Expected:** The observer reports
`Learner state: BROKEN - SCOPE`. Its terminating error or nonzero result is
intentional because broken scope is not a passing state. The observer changes
nothing.

> [!NOTE]
> If you have only one terminal, type `exit`, run the host test, re-enter with
> `Lab.ps1 Session`, and reconstruct the variables needed for repair:

```powershell
$domain = Get-ADDomain
$domainDn = $domain.DistinguishedName
$domainNetbios = $domain.NetBIOSName
$lapsOu = Get-ADOrganizationalUnit -Filter "Name -eq 'LAPS Workstations'"
$readers = Get-ADGroup 'GG-LAPS-Readers'
$resetters = Get-ADGroup 'GG-LAPS-Resetters'
$readerPrincipal = "$domainNetbios\$($readers.SamAccountName)"
$resetterPrincipal = "$domainNetbios\$($resetters.SamAccountName)"
$gpoName = 'MSLab03 - Windows LAPS'
$lapsKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
```

The randomly generated test-user secret and its `PSCredential` objects cannot
be reconstructed after leaving the PowerShell process. They are not needed to
repair scope.

### Repair only scope

Back at the Management prompt:

```powershell
Get-ADComputer Client01 |
    Move-ADObject -TargetPath $lapsOu.DistinguishedName
Invoke-Command Client01 {
    gpupdate.exe /target:computer /force
    Invoke-LapsPolicyProcessing
}
```

Read-only checks:

```powershell
$clientLaps = Get-ADComputer Client01 -Properties `
    'msLAPS-EncryptedPassword', 'msLAPS-PasswordExpirationTime'
[pscustomobject]@{
    DistinguishedName = $clientLaps.DistinguishedName
    EncryptedPasswordPresent = [bool](
        $clientLaps.'msLAPS-EncryptedPassword'
    )
    ExpirationPresent = [bool](
        $clientLaps.'msLAPS-PasswordExpirationTime'
    )
}

Invoke-Command Client01 {
    $gpResult = @(& gpresult.exe /scope computer /r 2>&1)
    [pscustomobject]@{
        LabGpoListed = [bool](
            [string]($gpResult -join "`n") -match
                '(?im)^\s*MSLab03 - Windows LAPS\s*$'
        )
        LapsPolicyKeyPresent = Test-Path -LiteralPath `
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS'
    }
}
```

**Expected:**

- the computer DN again contains `OU=LAPS Workstations`;
- both AD backup indicators are `True`;
- `LabGpoListed` is `True`; and
- `LapsPolicyKeyPresent` is `True`.

Run the observer again from the second host window, or exit the learner session
and run it from the host:

```powershell
.\tools\Lab.ps1 Test 03-ad-security-baseline
```

**Expected:** `Learner state: CORRECT`.

**Hint 1:** Diagnose the missing policy scope before touching schema, delegation,
or the GPO.

**Hint 2:** The smallest repair is to restore the intended OU placement.

> **Write down:** Which observation isolated the fault to scope, and which
> evidence proved the repair?

<details>
<summary>Model answer</summary>

The schema, OU, groups, delegations, GPO, and prior backup all remained
present, but `Client01` was outside `LAPS Workstations`; `gpresult` no longer
listed the GPO, and the observer classified the state as `BROKEN - SCOPE`.
Moving only the computer object back into the linked OU restored the GPO and
effective policy while leaving the design unchanged. The repaired DN,
`gpresult`, effective policy key, populated AD attributes, and final
`Learner state: CORRECT` result proved the repair.

</details>

## 12. Explain, leave, and reset

**In your own words, explain this chain:**

1. schema makes storage possible;
2. OU placement establishes scope;
3. computer self-permission allows backup;
4. read and reset delegations grant different operator rights;
5. the GPO tells the client what to do and who can decrypt;
6. the client generates and backs up the encrypted password; and
7. authorized operators can retrieve or expire it without receiving broader
   rights.

<details>
<summary>Model explanation</summary>

The forest schema first defines the Windows LAPS attributes. Placing
`Client01` in `LAPS Workstations` gives policy and delegated ACLs a shared
scope. SELF permission lets the computer update only its own LAPS data, while
the reader and resetter groups receive distinct operator rights. The linked GPO
instructs `Client01` to manage its built-in Administrator, back up to AD, and
encrypt for the reader group. `Client01` generates and rotates the local
password, then stores the encrypted value and expiration metadata on its
computer object. Readers can retrieve and decrypt it; resetters can request a
new rotation without reading the secret.

</details>

Before leaving, clear password-bearing variables from this PowerShell process:

```powershell
$readerRecord = $null
$beforeRotation = $null
$afterRotation = $null
$testSecret = $null
$readerCredential = $null
$resetterCredential = $null
$deniedCredential = $null
```

Type `exit` to leave `Management`. Do not run Reset from inside a VM that Reset
will stop.

From the elevated **Host** prompt, observe the completed work:

```powershell
.\tools\Lab.ps1 Test 03-ad-security-baseline
```

**Expected:** `Learner state: CORRECT`.

When you intentionally want to discard the entire exercise:

```powershell
.\tools\Lab.ps1 Reset 03-ad-security-baseline
```

Confirm the warning. Reset authenticates the recorded VM and checkpoint IDs,
stops the three VMs, restores their coordinated `Foundation` checkpoints,
starts the DC before the members, and reruns the read-only observer. It
preserves `.run\parent-disks`.

After the VMs finish starting, you can verify the clean state:

```powershell
.\tools\Lab.ps1 Test 03-ad-security-baseline
```

**Expected:** `Learner state: CLEAN START`.

## Troubleshooting map

Use evidence before making another change.

| Symptom | Likely boundary | Read-only evidence |
|---|---|---|
| The Session command returns to the host prompt | No interactive learner session | Re-run `Lab.ps1 Session`; verify the prompt begins with `[MSLab-03-ad-security-Management]` |
| `Get-ADComputer` is not recognized | Wrong computer or module context | Check `$env:COMPUTERNAME`, `whoami`, and `Get-Module -ListAvailable ActiveDirectory` |
| Schema update is denied | Forest-level authorization | Check `whoami /groups` and confirm the disposable lab administrator context |
| No LAPS policy key exists | OU or GPO scope | Check the computer DN, GPO link, and `gpresult /scope computer /r` |
| Event `10005` appears | LAPS processing failed | Read the full event cycle from `10003` through `10005` and its error code |
| Event `10021` exists but `10018` does not | Backup or encryption prerequisite | Check computer SELF permission and the exact encryption principal |
| Reader result is unauthorized | ACL, group membership, or decryptor | Check `Get-ADGroupMember`, `Find-LapsADExtendedRights`, and the GPO principal |
| Rotation timestamp does not advance | Expiration or client processing | Inspect resetter delegation, the expiration value, and the latest client events |
| Observer reports `INCOMPLETE` | Evidence disagrees across boundaries | Use the observer's missing-evidence list; do not rerun every write |
| Variables are missing after re-entry | A PowerShell process boundary was crossed | Run the reconstruction block in section 11 |

## Microsoft references

- [Get started with Windows LAPS and Active Directory](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-scenarios-windows-server-active-directory)
- [Configure Windows LAPS policy settings](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-management-policy-settings)
- [Windows LAPS schema extensions reference](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-technical-reference)
- [Use Windows LAPS event logs](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-management-event-log)
- [Use the Windows LAPS properties page in Active Directory Users and Computers](https://learn.microsoft.com/en-us/windows-server/identity/laps/laps-management-user-interface)
- [Get-LapsADPassword](https://learn.microsoft.com/en-us/powershell/module/laps/get-lapsadpassword?view=windowsserver2025-ps)
- [Set-LapsADPasswordExpirationTime](https://learn.microsoft.com/en-us/powershell/module/laps/set-lapsadpasswordexpirationtime?view=windowsserver2025-ps)
