# ISOs and updates

ISOs and update packages are **never committed** — they are large and licensed.
This file is the manifest: it records exactly which media a lab needs and where
to put it, so the lab stays reproducible.

## Where MSLab uses them

`2_CreateParentDisks.ps1` opens a **file browser dialog** so you can point it at
the ISO wherever it lives on your machine. No pre-staging required.

The only rule: keep ISOs **outside the repo** (they are large and licensed).
Anything matching `*.iso`, `*.msu`, `*.vhdx`, etc. is gitignored as a safety
net, but prefer a dedicated folder on a fast drive, e.g.:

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

## Manifest

Record the exact media each lab is validated against. Pin the build number so a
rebuild is byte-for-byte intentional.

| Lab            | OS / edition                  | ISO build                          | Cumulative update            | File name |
|----------------|-------------------------------|------------------------------------|------------------------------|-----------|
| _all / parent_ | Windows Server 2025, Core (Gen2) | 26100, June 2026 media (confirm exact revision via `winver`) | Slipstreamed into media (June 2026) | `en-us_windows_server_2025_updated_june_2026_x64_dvd_a2d68429.iso` |
| 01-hello-lab   | (uses the shared parent)      | —                                  | —                            | — |

> Update this table whenever you add a lab that needs different media. The ISO
> file name (with its `_updated_june_2026_` servicing tag) is itself the pin —
> a media refresh with a different tag is a different, intentional rebuild.
