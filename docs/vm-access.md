# Access lab VMs

Every lab should provide two distinct ways to work:

| Method | Best for | Password handling |
|---|---|---|
| `Lab.ps1 Session <lab>` | Guided PowerShell exercises | Uses a protected credential without displaying or copying it |
| Hyper-V Virtual Machine Connection (`VMConnect`) | Windows desktop, graphical consoles, and direct guest inspection | Requires an interactive guest sign-in |

Prefer `Session` when a lab provides it. Use VMConnect when the lesson needs a
GUI or you want to inspect a VM desktop. VMConnect reaches the virtual console
and does not require the host to have a network route to the guest.

## Open a VM desktop

1. Open **Hyper-V Manager as administrator**.
2. Find the VM names listed in the lab's `README.md`.
3. Select a VM and choose **Connect**.
4. Use the qualified sign-in name documented by that lab, such as
   `CORP\LabAdmin`.

Do not assume that a built-in local Administrator account is ready to use.
Some labs deliberately disable it or make enabling and managing it part of the
exercise.

## Paste a generated password at the Windows sign-in screen

Ordinary `Ctrl+V` may not work at a VMConnect sign-in screen. For a lab that
uses the repository's generated credential channel, open an elevated host
PowerShell prompt as the same Windows user who prepared the lab, change to the
repository root, and copy the password without displaying it:

```powershell
$labName = '<lab-name>'
$credential = Import-Clixml -LiteralPath ".\.run\labs\$labName\.lab-credential.clixml"
$credential.GetNetworkCredential().Password | Set-Clipboard
```

Then use VMConnect:

1. If VMConnect is in **Enhanced Session Mode**, switch to
   **Basic Session Mode** from its toolbar or **View** menu.
2. Select **Other user** and enter the lab's documented sign-in name.
3. Click the password field.
4. Select **Clipboard > Type clipboard text**.
5. Sign in.
6. Immediately clear the host clipboard:

   ```powershell
   Set-Clipboard -Value ''
   $credential = $null
   ```

**Type clipboard text** is the reliable Basic Session Mode path for the
pre-logon screen. The menu option is not shown while VMConnect is using
Enhanced Session Mode. Enhanced sessions provide richer clipboard and device
redirection after connection, but switching to Basic mode avoids depending on
that redirection during sign-in.

Never paste the password into a terminal, editor, issue, chat, or screenshot.
Do not manually change a generated guest password: lifecycle actions such as
`Session`, `Test`, deployment resume, and `Reset` may depend on the protected
credential matching the deployed environment.

## Generated and fixed lab credentials

The lab README is authoritative:

- New credential-channel labs store a randomly generated password as
  current-user DPAPI-protected CLIXML in
  `.run\labs\<lab>\.lab-credential.clixml`.
- Older introductory labs may use an explicitly documented disposable
  password.
- A credential protected by DPAPI can be opened only by the Windows user and
  host that created it.

If a protected credential is missing or unreadable after hydration, do not
invent a replacement inside the guests. Run `Lab.ps1 Status <lab>` and follow
its recovery guidance.

## RDP and private lab networks

VMConnect is not the same as ordinary network RDP. MSLab commonly places its
management network on a private Hyper-V switch, so the host might not be able
to run `mstsc` directly to a VM even when Remote Desktop is enabled.

When a lesson needs RDP:

1. Enter the designated management VM with VMConnect.
2. Follow the lab guide to enable only the required guest access.
3. Start `mstsc` from the management VM to the target's lab hostname.

RDP enablement, firewall rules, and local sign-in rights are lab state. A lab
must say whether automation prepares them or the learner configures them.

## Requirements for future lab documentation

Every lab README must identify:

- the exact Hyper-V VM names or naming pattern;
- the interactive sign-in account and whether it is domain or local;
- whether the credential is generated or fixed;
- whether `Lab.ps1 Session` is available;
- whether GUI access is required or optional; and
- any initial account, RDP, or network restrictions relevant to sign-in.

Link to this guide instead of assuming that normal clipboard paste works in
VMConnect.
