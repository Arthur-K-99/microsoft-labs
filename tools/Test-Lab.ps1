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
$prefixDefinitions = @()

$allLabDirs = @(Get-ChildItem -LiteralPath $labsRoot -Directory | Where-Object { $_.Name -match '^\d{2}-' })
foreach ($candidateLab in $allLabDirs) {
    $candidateConfigPath = Join-Path $candidateLab.FullName 'LabConfig.ps1'
    if (-not (Test-Path -LiteralPath $candidateConfigPath -PathType Leaf)) { continue }
    try { $candidateConfig = & { . $candidateConfigPath; $LabConfig } } catch { continue }
    if ($candidateConfig -isnot [Collections.IDictionary] -or -not $candidateConfig.Contains('Prefix') -or
        -not $candidateConfig.Prefix) { continue }
    $candidatePrefix = [string]$candidateConfig.Prefix
    foreach ($existing in $prefixDefinitions) {
        if ($candidatePrefix.Equals($existing.Prefix, [StringComparison]::OrdinalIgnoreCase)) {
            $errors.Add("$($candidateLab.Name): Prefix '$candidatePrefix' is also used by $($existing.Lab)")
        } elseif ($candidatePrefix.StartsWith($existing.Prefix, [StringComparison]::OrdinalIgnoreCase) -or
            $existing.Prefix.StartsWith($candidatePrefix, [StringComparison]::OrdinalIgnoreCase)) {
            $errors.Add("$($candidateLab.Name): Prefix '$candidatePrefix' overlaps Prefix '$($existing.Prefix)' used by $($existing.Lab); lifecycle matching uses Prefix*")
        }
    }
    $prefixDefinitions += [PSCustomObject]@{ Lab = $candidateLab.Name; Prefix = $candidatePrefix }
}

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
    $credentialEnvironmentVariable = $null
    if ($config.Contains('CredentialEnvironmentVariable')) {
        try {
            $credentialEnvironmentVariable = Get-LabCredentialEnvironmentVariable -LabConfig $config
        } catch {
            $errors.Add("$($labDir.Name): $($_.Exception.Message)")
        }
    }
    if (($null -eq $config.AdminPassword -or [string]::IsNullOrEmpty([string]$config.AdminPassword)) -and
        -not $credentialEnvironmentVariable) {
        $errors.Add("$($labDir.Name): AdminPassword cannot be null or empty unless a safe CredentialEnvironmentVariable is declared")
    }
    if (-not $config.Prefix) {
        $errors.Add("$($labDir.Name): Prefix cannot be empty")
    } elseif ([string]$config.Prefix -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*-$') {
        $errors.Add("$($labDir.Name): Prefix must be a wildcard-free name ending in '-' and containing only letters, numbers, dots, underscores, or hyphens")
    }
    if ($config.AdminPassword -eq 'LS1setup!') {
        $warnings.Add("$($labDir.Name): uses the public template password; keep this lab isolated")
    }

    $vmNames = @($config.VMs | ForEach-Object { $_.VMName })
    $requiredParentVhds = @($config.VMs | ForEach-Object { $_.ParentVHD } | Where-Object { $_ } | Select-Object -Unique)
    if (@($vmNames | Where-Object { -not $_ }).Count) { $errors.Add("$($labDir.Name): every VM requires VMName") }
    if (@($vmNames | Group-Object | Where-Object Count -gt 1).Count) { $errors.Add("$($labDir.Name): VMName values must be unique") }
    foreach ($vm in $config.VMs) {
        if ($vm.VMName -and [string]$vm.VMName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
            $errors.Add("$($labDir.Name): VMName '$($vm.VMName)' contains unsafe characters")
        }
        if (-not $vm.ParentVHD) { $errors.Add("$($labDir.Name)/$($vm.VMName): ParentVHD is required") }
        elseif ([IO.Path]::GetFileName([string]$vm.ParentVHD) -ne [string]$vm.ParentVHD -or
            [IO.Path]::GetExtension([string]$vm.ParentVHD) -ne '.vhdx') {
            $errors.Add("$($labDir.Name)/$($vm.VMName): ParentVHD must be a leaf .vhdx filename")
        }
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
    $parentDiskRecipes = @{}
    $providedParentDisks = @{}
    $serverMediaCount = 0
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
        $mediaRole = if ($media.PSObject.Properties.Name -contains 'role') { [string]$media.role } else { '' }
        $mediaType = if ($media.PSObject.Properties.Name -contains 'type') { [string]$media.type } else { '' }
        if ($mediaRole) {
            if ($mediaRole -notin 'server', 'client', 'support') {
                $errors.Add("$($labDir.Name)/$($media.id): role must be server, client, or support")
            }
            if ($mediaRole -eq 'server') { $serverMediaCount++ }
            if ($mediaRole -eq 'server' -and $mediaType -ne 'iso') {
                $errors.Add("$($labDir.Name)/$($media.id): server media must have type 'iso'")
            }
        }
        $providedParents = @(if ($media.PSObject.Properties.Name -contains 'providesParentDisks') {
            @($media.providesParentDisks)
        })
        if ($providedParents.Count -and $mediaRole -ne 'server') {
            $errors.Add("$($labDir.Name)/$($media.id): providesParentDisks is valid only for server media")
        }
        if ($mediaRole -eq 'server' -and -not $providedParents.Count) {
            $errors.Add("$($labDir.Name)/$($media.id): server media requires providesParentDisks")
        }
        foreach ($providedParent in $providedParents) {
            $providedName = [string]$providedParent
            if (-not $providedName -or [IO.Path]::GetFileName($providedName) -ne $providedName -or
                [IO.Path]::GetExtension($providedName) -ne '.vhdx') {
                $errors.Add("$($labDir.Name)/$($media.id): providesParentDisks entries must be leaf .vhdx names")
                continue
            }
            if ($providedParentDisks.ContainsKey($providedName)) {
                $errors.Add("$($labDir.Name): duplicate provided parent disk '$providedName'")
            } else {
                $providedParentDisks[$providedName] = $media.id
            }
        }
        if (-not $media.sha256) {
            $message = "$($labDir.Name)/$($media.id): SHA-256 is pending"
            if ($Strict) { $errors.Add($message) } else { $warnings.Add($message) }
        } elseif ($media.sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            $errors.Add("$($labDir.Name)/$($media.id): invalid SHA-256")
        }
        $expectedByteLength = $null
        if ($media.PSObject.Properties.Name -contains 'byteLength') {
            $parsedByteLength = 0L
            if (-not [long]::TryParse([string]$media.byteLength, [ref]$parsedByteLength) -or
                $parsedByteLength -lt 0) {
                $errors.Add("$($labDir.Name)/$($media.id): byteLength must be a nonnegative integer")
            } else {
                $expectedByteLength = $parsedByteLength
            }
        }

        if ($MediaRoot) {
            $file = Join-Path $MediaRoot $media.fileName
            if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
                $errors.Add("$($labDir.Name)/$($media.id): media not found at $file")
            } else {
                if ($null -ne $expectedByteLength -and
                    (Get-Item -LiteralPath $file).Length -ne $expectedByteLength) {
                    $errors.Add("$($labDir.Name)/$($media.id): byte-length mismatch")
                }
                if ($media.sha256) {
                    Write-Host "$($labDir.Name)/$($media.id): verifying SHA-256 for $($media.fileName)..." -ForegroundColor DarkGray
                    $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
                    if ($actual -ne $media.sha256) { $errors.Add("$($labDir.Name)/$($media.id): checksum mismatch") }
                }
            }
        }

        $recipe = if ($media.PSObject.Properties.Name -contains 'parentDisk') { $media.parentDisk } else { $null }
        if ($recipe) {
            if ($mediaType -ne 'iso') {
                $errors.Add("$($labDir.Name)/$($media.id): parentDisk recipes require media type 'iso'")
            }
            $recipeFileName = if ($recipe.PSObject.Properties.Name -contains 'fileName') { [string]$recipe.fileName } else { '' }
            $recipeImageName = if ($recipe.PSObject.Properties.Name -contains 'imageName') { [string]$recipe.imageName } else { '' }
            $recipeSizeValue = if ($recipe.PSObject.Properties.Name -contains 'sizeGB') { $recipe.sizeGB } else { $null }
            if (-not $recipeFileName -or -not $recipeImageName) {
                $errors.Add("$($labDir.Name)/$($media.id): parentDisk requires fileName and imageName")
                continue
            }
            if ([IO.Path]::GetFileName($recipeFileName) -ne $recipeFileName -or
                [IO.Path]::GetExtension($recipeFileName) -ne '.vhdx') {
                $errors.Add("$($labDir.Name)/$($media.id): parentDisk.fileName must be a leaf .vhdx name")
            }
            $sizeGB = 0
            if ($recipe.PSObject.Properties.Name -contains 'sizeGB' -and
                (-not [int]::TryParse([string]$recipeSizeValue, [ref]$sizeGB) -or $sizeGB -lt 1 -or $sizeGB -gt 2040)) {
                $errors.Add("$($labDir.Name)/$($media.id): parentDisk.sizeGB must be an integer from 1 through 2040")
            }
            if ($parentDiskRecipes.ContainsKey($recipeFileName)) {
                $errors.Add("$($labDir.Name): duplicate parent-disk recipe '$recipeFileName'")
            } else {
                $parentDiskRecipes[$recipeFileName] = $media.id
            }
            if ($requiredParentVhds -notcontains $recipeFileName) {
                $errors.Add("$($labDir.Name)/$($media.id): parent disk '$recipeFileName' is not referenced by LabConfig.ps1")
            }
        }
    }

    if (@($manifest.media).Count -and $serverMediaCount -ne 1) {
        $errors.Add("$($labDir.Name): media.json must identify exactly one entry with role 'server'")
    }
    foreach ($recipeName in $parentDiskRecipes.Keys) {
        if ($providedParentDisks.ContainsKey([string]$recipeName)) {
            $errors.Add("$($labDir.Name): parent disk '$recipeName' is declared by both parentDisk and providesParentDisks")
        }
    }
    foreach ($requiredParent in $requiredParentVhds) {
        if (-not $parentDiskRecipes.ContainsKey([string]$requiredParent) -and
            -not $providedParentDisks.ContainsKey([string]$requiredParent)) {
            $errors.Add("$($labDir.Name): ParentVHD '$requiredParent' has no media.json parentDisk recipe or server providesParentDisks declaration")
        }
    }
}

foreach ($warning in $warnings) { Write-Warning $warning }
if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }
Write-Host ("Validated {0} lab(s)." -f $labDirs.Count) -ForegroundColor Green
