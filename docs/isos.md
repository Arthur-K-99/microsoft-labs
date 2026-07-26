# ISOs, updates, and support media

ISOs and update packages are **never committed** — they are large and licensed.
Each lab's `media.json` is the machine-readable manifest. This page explains
where to obtain and store the media.

Media acquisition and verification are foundation tasks and may be automated.
Installing or configuring the product being taught remains learner-owned under
the [learning model](learning-model.md).

## Where MSLab uses them

The lifecycle runner resolves exact filenames from `media.json` under the
supplied `-MediaRoot`, verifies their hashes, passes the Server ISO directly to
MSLab, and stages entries with `"role": "support"` under the ignored run
folder. The manual `2_CreateParentDisks.ps1` path still opens a file browser.

The `ISOs\` folder at the repo root is a convenient local source directory and
is ignored in its entirety. An external folder on a fast drive is also
supported, e.g.:

```
C:\LabSources\         <- anywhere outside the repo is fine; this is just a suggestion
```

## Where to get them

- **Windows Server evaluation ISOs:** Microsoft Evaluation Center —
  <https://www.microsoft.com/evalcenter/>
- **Licensed media:** Volume Licensing Service Center / Microsoft 365 admin, or
  Visual Studio (MSDN) subscriptions.
- **Cumulative updates (MSU):** Microsoft Update Catalog —
  <https://www.catalog.update.microsoft.com/>

- **Microsoft security baselines:** Security Compliance Toolkit -
  <https://www.microsoft.com/download/details.aspx?id=55319>

## Media manifests

Record the exact media in `labs\<lab>\media.json`. A complete entry includes the
filename, product, edition, language, architecture, exact build/servicing level,
and SHA-256. Compute the hash from the media you actually used:

```powershell
Get-FileHash -Algorithm SHA256 C:\LabSources\<file.iso>
```

Paste the lowercase hash into `sha256`, then verify it at any time:

```powershell
tools\Test-Lab.ps1 -Name 01-hello-lab -MediaRoot C:\LabSources -Strict
```

`-Strict` fails when a checksum is missing. A filename alone is not a
byte-for-byte pin.

Every runnable lab identifies exactly one entry with `"role": "server"` and
lists the MSLab VHDX names it supplies in `providesParentDisks`. This makes a
mistyped `ParentVHD` fail before DC hydration begins.
Client media that must produce a reusable VHDX adds a noninteractive recipe:

```json
{
  "role": "client",
  "fileName": "windows-client.iso",
  "sha256": "<64 lowercase hex characters>",
  "parentDisk": {
    "fileName": "WinClient_G2.vhdx",
    "imageName": "Windows 11 Enterprise",
    "sizeGB": 127
  }
}
```

`imageName` must exactly match an image in `sources\install.wim`, and the VHDX
filename must be referenced by a VM's `ParentVHD` in `LabConfig.ps1`.

Non-ISO inputs such as Security Compliance Toolkit archives use
`"role": "support"`. Record the official URL, exact filename, byte length, and
SHA-256. When a publisher does not provide a checksum, record when and from
where the checksum was calculated, then explicitly review and re-pin the file
if the publisher replaces it in place.

## Summary

| Use | OS / edition | ISO build | File name | SHA-256 |
|-----|--------------|-----------|-----------|---------|
| Shared server parent disks / `01-hello-lab` | Windows Server 2025 | 26100, June 2026 media | `en-us_windows_server_2025_updated_june_2026_x64_dvd_a2d68429.iso` | `a12d94c66b92a3563a45e1edbc99861da5a46069bf0e6748d9000a47835d9be9` |
| `02-win11-domain-client` / `03-ad-security-baseline` | Windows 11 Business editions, version 25H2, x64, en-US | 25H2 | `en-us_windows_11_business_editions_version_25h2_x64_dvd_41c521e7.iso` | `2b65df49334b64e9341dc404e9c527bf1b2a9a105e95314a347fd29ac9900581` |

> Keep this table as a human-readable index, but treat each lab's `media.json`
> and its SHA-256 as the source of truth.
