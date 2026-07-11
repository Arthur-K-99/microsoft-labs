<#
.SYNOPSIS
    Validate lab definitions and optionally verify their installation media.

.PARAMETER Name
    Validate one lab. When omitted, validates every numbered lab under labs\.

.PARAMETER MediaRoot
    Directory containing ISO/update files named by each lab's media.json.

.PARAMETER Strict
    Treat missing media checksums as errors instead of warnings.
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })][string]$Name,
    [string]$MediaRoot,
    [switch]$Strict
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot
$labsRoot = Join-Path $repoRoot 'labs'
$errors = New-Object Collections.Generic.List[string]
$warnings = New-Object Collections.Generic.List[string]
$prefixOwners = @{}

if ($Name) {
    Assert-LabName -Name $Name
    $labDirs = @(Get-Item -LiteralPath (Assert-SafeChildPath -Root $labsRoot -Path (Join-Path $labsRoot $Name) -Description 'Lab source') -ErrorAction Stop)
} else {
    $labDirs = @(Get-ChildItem -LiteralPath $labsRoot -Directory | Where-Object { $_.Name -match '^\d{2}-' })
}

foreach ($labDir in $labDirs) {
    try { Assert-LabName -Name $labDir.Name } catch { $errors.Add($_.Exception.Message); continue }

    $configPath = Join-Path $labDir.FullName 'LabConfig.ps1'
    if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
        $errors.Add("$($labDir.Name): missing LabConfig.ps1")
        continue
    }

    $tokens = $null
    $parseErrors = $null
    [Management.Automation.Language.Parser]::ParseFile($configPath, [ref]$tokens, [ref]$parseErrors) | Out-Null
    foreach ($parseError in $parseErrors) { $errors.Add("$($labDir.Name): $($parseError.Message)") }
    if ($parseErrors.Count) { continue }

    try { $config = & { . $configPath; $LabConfig } } catch {
        $errors.Add("$($labDir.Name): LabConfig failed to load: $($_.Exception.Message)")
        continue
    }
    if ($config -isnot [Collections.IDictionary]) {
        $errors.Add("$($labDir.Name): LabConfig.ps1 must produce a LabConfig hashtable")
        continue
    }
    $missingRequired = $false
    foreach ($required in 'DomainAdminName', 'AdminPassword', 'DomainName', 'Prefix', 'VMs') {
        if (-not $config.Contains($required)) {
            $errors.Add("$($labDir.Name): LabConfig is missing '$required'")
            $missingRequired = $true
        }
    }
    if ($missingRequired) { continue }
    if (-not $config.Prefix) {
        $errors.Add("$($labDir.Name): Prefix cannot be empty")
    } else {
        if ($prefixOwners.ContainsKey($config.Prefix)) {
            $errors.Add("$($labDir.Name): Prefix '$($config.Prefix)' is also used by $($prefixOwners[$config.Prefix])")
        } else {
            $prefixOwners[$config.Prefix] = $labDir.Name
        }
    }
    if ($config.AdminPassword -eq 'LS1setup!') {
        $warnings.Add("$($labDir.Name): uses the public template password; keep this lab isolated")
    }

    $vmNames = @($config.VMs | ForEach-Object { $_.VMName })
    if (@($vmNames | Where-Object { -not $_ }).Count) { $errors.Add("$($labDir.Name): every VM requires VMName") }
    if (@($vmNames | Group-Object | Where-Object Count -gt 1).Count) { $errors.Add("$($labDir.Name): VMName values must be unique") }
    foreach ($vm in $config.VMs) {
        if (-not $vm.ParentVHD) { $errors.Add("$($labDir.Name)/$($vm.VMName): ParentVHD is required") }
    }

    $mediaPath = Join-Path $labDir.FullName 'media.json'
    if (-not (Test-Path -LiteralPath $mediaPath -PathType Leaf)) {
        $errors.Add("$($labDir.Name): missing media.json")
        continue
    }

    try { $manifest = Read-Utf8Text -Path $mediaPath | ConvertFrom-Json } catch {
        $errors.Add("$($labDir.Name): invalid media.json: $($_.Exception.Message)")
        continue
    }
    if ($manifest.schemaVersion -ne 1) { $errors.Add("$($labDir.Name): unsupported media schema version") }
    if ($manifest.lab -ne $labDir.Name) { $errors.Add("$($labDir.Name): media.json lab must match its directory name") }

    $mediaIds = @{}
    foreach ($media in @($manifest.media)) {
        if (-not $media.id -or -not $media.fileName) {
            $errors.Add("$($labDir.Name): every media entry requires id and fileName")
            continue
        }
        if ($mediaIds.ContainsKey($media.id)) {
            $errors.Add("$($labDir.Name): duplicate media id '$($media.id)'")
        } else {
            $mediaIds[$media.id] = $true
        }
        if ([IO.Path]::GetFileName($media.fileName) -ne $media.fileName) {
            $errors.Add("$($labDir.Name)/$($media.id): fileName must not contain a path")
            continue
        }
        if (-not $media.sha256) {
            $message = "$($labDir.Name)/$($media.id): SHA-256 is pending"
            if ($Strict) { $errors.Add($message) } else { $warnings.Add($message) }
        } elseif ($media.sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            $errors.Add("$($labDir.Name)/$($media.id): invalid SHA-256")
        }

        if ($MediaRoot) {
            $file = Join-Path $MediaRoot $media.fileName
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
                $errors.Add("$($labDir.Name)/$($media.id): media not found at $file")
            } elseif ($media.sha256) {
                $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
                if ($actual -ne $media.sha256) { $errors.Add("$($labDir.Name)/$($media.id): checksum mismatch") }
            }
        }
    }
}

foreach ($warning in $warnings) { Write-Warning $warning }
if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
Write-Host ("Validated {0} lab(s)." -f $labDirs.Count) -ForegroundColor Green
