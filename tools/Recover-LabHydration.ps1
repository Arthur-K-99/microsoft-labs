<#
.SYNOPSIS
    Remove Hyper-V resources left by an interrupted MSLab DC hydration.

.DESCRIPTION
    Recovers only the temporary VM named DC when its configuration and every
    attached disk are inside the selected lab run. A temporary hydration switch
    is removed only when it is private, attached to that verified VM, and unused
    by every other VM. A transcript-only switch is never removed automatically.
    Run Purge after successful recovery.

.PARAMETER Name
    Lab folder name under labs\.
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })]
    [string]$Name
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

function Test-RecoveryPathInsideRun {
    param(
        [string]$Path,
        [Parameter(Mandatory)][string]$RunDirectory
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        $pathFull = [IO.Path]::GetFullPath($Path)
        $runFull = [IO.Path]::GetFullPath($RunDirectory).TrimEnd('\', '/')
    } catch {
        return $false
    }
    if (-not $pathFull.StartsWith(
        $runFull + [IO.Path]::DirectorySeparatorChar,
        [StringComparison]::OrdinalIgnoreCase
    )) {
        return $false
    }

    $current = $pathFull
    while ($current.StartsWith(
        $runFull + [IO.Path]::DirectorySeparatorChar,
        [StringComparison]::OrdinalIgnoreCase
    ) -or $current.Equals($runFull, [StringComparison]::OrdinalIgnoreCase)) {
        if (Test-Path -LiteralPath $current) {
            $item = Get-Item -LiteralPath $current -Force -ErrorAction Stop
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                return $false
            }
        }
        if ($current.Equals($runFull, [StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
        $parent = Split-Path -Parent $current
        if (-not $parent -or $parent -eq $current) { return $false }
        $current = $parent
    }
    return $false
}

function Get-RecoveryVMConfigurationPaths {
    param([Parameter(Mandatory)]$VM)

    foreach ($propertyName in 'Path', 'ConfigurationLocation',
        'SnapshotFileLocation', 'SmartPagingFilePath', 'GuestStatePath') {
        $property = $VM.PSObject.Properties[$propertyName]
        if ($property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            [string]$property.Value
        }
    }
}

function Assert-RecoveryVMStorageOwned {
    param(
        [Parameter(Mandatory)]$VM,
        [Parameter(Mandatory)][string]$RunDirectory
    )

    $configurationPaths = @(Get-RecoveryVMConfigurationPaths -VM $VM)
    if (-not $configurationPaths.Count -or
        @($configurationPaths | Where-Object {
            -not (Test-RecoveryPathInsideRun -Path $_ -RunDirectory $RunDirectory)
        }).Count) {
        throw "Temporary VM 'DC' has unverified or outside configuration paths; refusing recovery."
    }
    $outsideDrives = @(Get-VMHardDiskDrive -VM $VM -ErrorAction Stop |
        Where-Object {
            -not (Test-RecoveryPathInsideRun -Path ([string]$_.Path) `
                -RunDirectory $RunDirectory)
        })
    if ($outsideDrives.Count) {
        throw "Temporary VM 'DC' has a disk outside the selected run; refusing mixed-ownership recovery."
    }
}

function Test-RecoveryIdEqual {
    param(
        [string]$Left,
        [string]$Right
    )

    return -not [string]::IsNullOrWhiteSpace($Left) -and
        -not [string]::IsNullOrWhiteSpace($Right) -and
        $Left.Equals($Right, [StringComparison]::OrdinalIgnoreCase)
}

function Get-RecoveryJournalEntropy {
    param(
        [Parameter(Mandatory)][string]$LabName,
        [Parameter(Mandatory)][string]$RunDirectory,
        [Parameter(Mandatory)][string]$RuntimeConfigSha256
    )

    return [Text.Encoding]::UTF8.GetBytes(
        "microsoft-labs|dc-hydration-recovery|v1|$LabName|$RunDirectory|$RuntimeConfigSha256"
    )
}

function Import-RecoveryJournal {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$LabName,
        [Parameter(Mandatory)][string]$RunDirectory,
        [Parameter(Mandatory)][string]$RuntimeConfigSha256
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $journalItem = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (($journalItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "The DC hydration recovery journal cannot be a reparse point: $Path"
    }
    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $protectedBytes = $null
    $plainBytes = $null
    $entropy = $null
    try {
        $protectedBytes = [Convert]::FromBase64String(
            (Read-Utf8Text -Path $Path).Trim()
        )
        $entropy = Get-RecoveryJournalEntropy -LabName $LabName `
            -RunDirectory $RunDirectory -RuntimeConfigSha256 $RuntimeConfigSha256
        $plainBytes = [Security.Cryptography.ProtectedData]::Unprotect(
            $protectedBytes,
            $entropy,
            [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        $journal = [Text.Encoding]::UTF8.GetString($plainBytes) | ConvertFrom-Json
    } catch {
        throw "The DC hydration recovery journal is unreadable or was modified: $Path. $($_.Exception.Message)"
    } finally {
        if ($plainBytes) { [Array]::Clear($plainBytes, 0, $plainBytes.Length) }
        if ($entropy) { [Array]::Clear($entropy, 0, $entropy.Length) }
    }

    $properties = @($journal.PSObject.Properties.Name)
    $temporaryVMGuid = [Guid]::Empty
    if ($properties -notcontains 'schemaVersion' -or $journal.schemaVersion -ne 1 -or
        $properties -notcontains 'lab' -or [string]$journal.lab -cne $LabName -or
        $properties -notcontains 'runDirectory' -or
        [string]$journal.runDirectory -cne $RunDirectory -or
        $properties -notcontains 'runtimeConfigSha256' -or
        [string]$journal.runtimeConfigSha256 -cne $RuntimeConfigSha256 -or
        $properties -notcontains 'temporaryVMId' -or
        -not [Guid]::TryParse([string]$journal.temporaryVMId, [ref]$temporaryVMGuid) -or
        $temporaryVMGuid -eq [Guid]::Empty -or
        $properties -notcontains 'switches') {
        throw "The DC hydration recovery journal is invalid: $Path"
    }

    $validatedSwitches = [Collections.Generic.List[object]]::new()
    $seenSwitchNames = [Collections.Generic.List[string]]::new()
    $seenSwitchIds = [Collections.Generic.List[string]]::new()
    foreach ($switchRecord in @($journal.switches)) {
        $switchProperties = @($switchRecord.PSObject.Properties.Name)
        $switchName = [string]$switchRecord.name
        $switchId = [string]$switchRecord.id
        $switchGuid = [Guid]::Empty
        if ($switchProperties -notcontains 'name' -or
            $switchName -notmatch
                '(?i)^DC_HydrationSwitch_[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$' -or
            $switchProperties -notcontains 'id' -or
            -not [Guid]::TryParse($switchId, [ref]$switchGuid) -or
            $switchGuid -eq [Guid]::Empty -or
            $seenSwitchNames.Contains($switchName) -or
            $seenSwitchIds.Contains($switchId)) {
            throw "The DC hydration recovery journal contains an invalid switch record: $Path"
        }
        $seenSwitchNames.Add($switchName)
        $seenSwitchIds.Add($switchId)
        $validatedSwitches.Add([PSCustomObject]@{
            Name = $switchName
            Id = $switchId
        })
    }

    return [PSCustomObject]@{
        TemporaryVMId = [string]$temporaryVMGuid
        Switches = @($validatedSwitches)
    }
}

function Export-RecoveryJournal {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$LabName,
        [Parameter(Mandatory)][string]$RunDirectory,
        [Parameter(Mandatory)][string]$RuntimeConfigSha256,
        [Parameter(Mandatory)][string]$TemporaryVMId,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Switches
    )

    Add-Type -AssemblyName System.Security -ErrorAction Stop
    $journal = [ordered]@{
        schemaVersion = 1
        lab = $LabName
        runDirectory = $RunDirectory
        runtimeConfigSha256 = $RuntimeConfigSha256
        createdAtUtc = [DateTime]::UtcNow.ToString('o')
        temporaryVMId = $TemporaryVMId
        switches = @($Switches | ForEach-Object {
            [ordered]@{ name = [string]$_.Name; id = [string]$_.Id }
        })
    }
    $plainBytes = $null
    $protectedBytes = $null
    $entropy = $null
    $temporaryPath = Join-Path (Split-Path -Parent $Path) (
        '.hydration-recovery-{0}.tmp' -f [Guid]::NewGuid().ToString('N')
    )
    try {
        $plainBytes = [Text.Encoding]::UTF8.GetBytes(
            ($journal | ConvertTo-Json -Depth 4 -Compress)
        )
        $entropy = Get-RecoveryJournalEntropy -LabName $LabName `
            -RunDirectory $RunDirectory -RuntimeConfigSha256 $RuntimeConfigSha256
        $protectedBytes = [Security.Cryptography.ProtectedData]::Protect(
            $plainBytes,
            $entropy,
            [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        Write-Utf8Text -Path $temporaryPath -Content (
            [Convert]::ToBase64String($protectedBytes) + [Environment]::NewLine
        )
        Set-LabCredentialFileAcl -Path $temporaryPath
        if (Test-Path -LiteralPath $Path) {
            $existingItem = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
            if (($existingItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "The DC hydration recovery journal cannot be replaced through a reparse point: $Path"
            }
        }
        Move-Item -LiteralPath $temporaryPath -Destination $Path -Force -ErrorAction Stop
        Set-LabCredentialFileAcl -Path $Path
        $roundTrip = Import-RecoveryJournal -Path $Path -LabName $LabName `
            -RunDirectory $RunDirectory -RuntimeConfigSha256 $RuntimeConfigSha256
        if (-not (Test-RecoveryIdEqual -Left ([string]$roundTrip.TemporaryVMId) `
                -Right $TemporaryVMId) -or
            @($roundTrip.Switches).Count -ne @($Switches).Count) {
            throw 'The protected DC hydration recovery journal did not round-trip correctly.'
        }
        foreach ($switchRecord in @($Switches)) {
            $matchingRecord = @($roundTrip.Switches | Where-Object {
                ([string]$_.Name).Equals(
                    [string]$switchRecord.Name,
                    [StringComparison]::OrdinalIgnoreCase
                ) -and
                (Test-RecoveryIdEqual -Left ([string]$_.Id) `
                    -Right ([string]$switchRecord.Id))
            })
            if ($matchingRecord.Count -ne 1) {
                throw 'The protected DC hydration recovery journal changed a switch identity.'
            }
        }
    } finally {
        if ($plainBytes) { [Array]::Clear($plainBytes, 0, $plainBytes.Length) }
        if ($protectedBytes) {
            [Array]::Clear($protectedBytes, 0, $protectedBytes.Length)
        }
        if ($entropy) { [Array]::Clear($entropy, 0, $entropy.Length) }
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$runsRoot = Join-Path $repoRoot '.run\labs'
$runDirectory = Assert-SafeChildPath -Root $runsRoot `
    -Path (Join-Path $runsRoot $Name) -Description 'Lab run directory'
$recoveryJournalPath = Join-Path $runDirectory '.lab-hydration-recovery.dpapi'

$requestedWhatIfPreference = $WhatIfPreference
try {
    $WhatIfPreference = $false
    & (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name
    $status = & (Join-Path $PSScriptRoot 'Get-LabStatus.ps1') -Name $Name
} finally {
    $WhatIfPreference = $requestedWhatIfPreference
}
if (-not $status.RunExists) {
    throw "Lab '$Name' has no run directory to recover."
}
foreach ($physicalPath in (Join-Path $repoRoot '.run'), $runsRoot, $runDirectory) {
    $item = Get-Item -LiteralPath $physicalPath -Force -ErrorAction Stop
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "DC hydration recovery requires a physical run path, not a reparse point: $physicalPath"
    }
}
if ($status.HydratedDCArchiveExists) {
    throw "Lab '$Name' has a completed DC hydration archive; partial-hydration recovery is not applicable."
}
if (-not $status.DCHydrationStarted) {
    throw "Lab '$Name' has no evidence of an interrupted DC hydration."
}
if (-not $status.RunConfigExists -or -not $status.ConfigInSync -or
    -not $status.RuntimeOverridesValid -or -not $status.RuntimeConfigAuthenticated) {
    throw "The partial run cannot be authenticated against the selected lab; refusing Hyper-V recovery."
}
$journalRunDirectory = [IO.Path]::GetFullPath($runDirectory).TrimEnd('\', '/')
$runtimeConfigPath = Join-Path $runDirectory 'LabConfig.ps1'
$runtimeConfigSha256 = (Get-FileHash -LiteralPath $runtimeConfigPath `
    -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()

if (-not $PSCmdlet.ShouldProcess(
    $Name,
    'Remove verified temporary DC hydration VM and switches'
)) {
    return
}

Assert-Administrator -Operation 'DC hydration recovery'
foreach ($commandName in 'Get-VM', 'Get-VMHardDiskDrive', 'Get-VMNetworkAdapter',
    'Get-VMSwitch', 'Stop-VM', 'Remove-VM', 'Remove-VMSwitch') {
    if (-not (Get-Command -Name $commandName -ErrorAction SilentlyContinue)) {
        throw "DC hydration recovery requires the Hyper-V command '$commandName'."
    }
}

$recoveryJournal = Import-RecoveryJournal -Path $recoveryJournalPath -LabName $Name `
    -RunDirectory $journalRunDirectory -RuntimeConfigSha256 $runtimeConfigSha256
$journalSwitchRecords = @(
    if ($recoveryJournal) { $recoveryJournal.Switches }
)
$loggedSwitchNames = [Collections.Generic.List[string]]::new()
foreach ($switchName in @(Get-LabHydrationSwitchNames -RunDirectory $runDirectory)) {
    if (-not $loggedSwitchNames.Contains($switchName)) {
        $loggedSwitchNames.Add($switchName)
    }
}

$allVMs = @(Get-VM -ErrorAction Stop)
if ($recoveryJournal) {
    $journaledVMs = @($allVMs | Where-Object {
        Test-RecoveryIdEqual -Left ([string]$_.Id) `
            -Right ([string]$recoveryJournal.TemporaryVMId)
    })
    if ($journaledVMs.Count -gt 1 -or
        ($journaledVMs.Count -eq 1 -and [string]$journaledVMs[0].Name -cne 'DC')) {
        throw "The VM recorded in the protected recovery journal changed identity; refusing recovery."
    }
}
$temporaryVMs = @($allVMs | Where-Object { $_.Name -eq 'DC' })
if ($temporaryVMs.Count -gt 1) {
    throw "More than one Hyper-V VM named 'DC' was returned; refusing ambiguous recovery."
}

$temporaryVM = $null
$temporaryVMId = $null
$temporaryVMOwned = $false
$corroboratedSwitchNames = [Collections.Generic.List[string]]::new()
if ($temporaryVMs.Count -eq 1) {
    $temporaryVM = $temporaryVMs[0]
    $configurationPaths = @(Get-RecoveryVMConfigurationPaths -VM $temporaryVM)
    $insideConfigurationPaths = @($configurationPaths | Where-Object {
        Test-RecoveryPathInsideRun -Path $_ -RunDirectory $runDirectory
    })

    if ($insideConfigurationPaths.Count -gt 0) {
        if ($insideConfigurationPaths.Count -ne $configurationPaths.Count) {
            throw "Temporary VM 'DC' has configuration paths outside the selected run; refusing mixed-ownership recovery."
        }
        $drives = @(Get-VMHardDiskDrive -VM $temporaryVM -ErrorAction Stop)
        $outsideDrives = @($drives | Where-Object {
            -not (Test-RecoveryPathInsideRun -Path ([string]$_.Path) `
                -RunDirectory $runDirectory)
        })
        if ($outsideDrives.Count) {
            throw "Temporary VM 'DC' has a disk outside the selected run; refusing mixed-ownership recovery."
        }

        $temporaryVMId = [string]$temporaryVM.Id
        if ([string]::IsNullOrWhiteSpace($temporaryVMId)) {
            throw "Temporary VM 'DC' has no stable Hyper-V identity; refusing recovery."
        }
        if ($recoveryJournal -and
            -not (Test-RecoveryIdEqual -Left $temporaryVMId `
                -Right ([string]$recoveryJournal.TemporaryVMId))) {
            throw "The run-owned temporary VM does not match the protected recovery journal; refusing recovery."
        }
        $temporaryVMOwned = $true
        foreach ($adapter in @(Get-VMNetworkAdapter -VM $temporaryVM -ErrorAction Stop)) {
            $switchName = [string]$adapter.SwitchName
            if ($switchName -match
                '(?i)^DC_HydrationSwitch_[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$' -and
                -not $corroboratedSwitchNames.Contains($switchName)) {
                $corroboratedSwitchNames.Add($switchName)
            }
        }
    } else {
        Write-Warning "A VM named 'DC' exists outside '$runDirectory'; it was left untouched."
    }
}

$allSwitches = @(Get-VMSwitch -ErrorAction Stop)
$provenSwitchNames = [Collections.Generic.List[string]]::new()
foreach ($switchName in @($corroboratedSwitchNames) +
    @($journalSwitchRecords | ForEach-Object { [string]$_.Name })) {
    if (-not $provenSwitchNames.Contains($switchName)) {
        $provenSwitchNames.Add($switchName)
    }
}
foreach ($switchName in $loggedSwitchNames) {
    $loggedMatches = @($allSwitches | Where-Object {
        ([string]$_.Name).Equals($switchName, [StringComparison]::OrdinalIgnoreCase)
    })
    if ($loggedMatches.Count -and -not $provenSwitchNames.Contains($switchName)) {
        throw "Logged hydration switch '$switchName' still exists but is not attached to the verified temporary VM; remove it manually after confirming ownership."
    }
}

$switchesToRemove = [Collections.Generic.List[object]]::new()
foreach ($switchName in $corroboratedSwitchNames) {
    $virtualSwitches = @($allSwitches | Where-Object {
        ([string]$_.Name).Equals($switchName, [StringComparison]::OrdinalIgnoreCase)
    })
    if (-not $virtualSwitches.Count) { continue }
    if ($virtualSwitches.Count -ne 1) {
        throw "Hyper-V returned multiple switches named '$switchName'; refusing ambiguous recovery."
    }
    if (-not ([string]$virtualSwitches[0].SwitchType).Equals(
        'Private',
        [StringComparison]::OrdinalIgnoreCase
    )) {
        throw "Hydration switch '$switchName' is not private; refusing automatic removal."
    }
    $switchId = [string]$virtualSwitches[0].Id
    if ([string]::IsNullOrWhiteSpace($switchId)) {
        throw "Hydration switch '$switchName' has no stable Hyper-V identity; refusing removal."
    }
    $journalMatch = @($journalSwitchRecords | Where-Object {
        ([string]$_.Name).Equals($switchName, [StringComparison]::OrdinalIgnoreCase)
    })
    if ($journalMatch.Count -and
        -not (Test-RecoveryIdEqual -Left $switchId `
            -Right ([string]$journalMatch[0].Id)) ) {
        throw "Hydration switch '$switchName' does not match the protected recovery journal; refusing replacement-resource removal."
    }

    $attachedAdapters = @(
        foreach ($candidateVM in $allVMs) {
            if ($temporaryVMOwned -and
                (Test-RecoveryIdEqual -Left ([string]$candidateVM.Id) `
                    -Right $temporaryVMId)) {
                continue
            }
            Get-VMNetworkAdapter -VM $candidateVM -ErrorAction Stop |
                Where-Object {
                    ([string]$_.SwitchName).Equals(
                        $switchName,
                        [StringComparison]::OrdinalIgnoreCase
                    )
                }
        }
    )
    if ($attachedAdapters.Count) {
        throw "Temporary hydration switch '$switchName' is still used by another VM; it was not removed."
    }
    $switchesToRemove.Add([PSCustomObject]@{
        Name = $switchName
        Id = $switchId
    })
}

foreach ($journalRecord in $journalSwitchRecords) {
    if (@($switchesToRemove | Where-Object {
        ([string]$_.Name).Equals(
            [string]$journalRecord.Name,
            [StringComparison]::OrdinalIgnoreCase
        )
    }).Count) {
        continue
    }
    $journalSwitches = @($allSwitches | Where-Object {
        ([string]$_.Name).Equals(
            [string]$journalRecord.Name,
            [StringComparison]::OrdinalIgnoreCase
        )
    })
    if (-not $journalSwitches.Count) { continue }
    if ($journalSwitches.Count -ne 1 -or
        -not (Test-RecoveryIdEqual -Left ([string]$journalSwitches[0].Id) `
            -Right ([string]$journalRecord.Id)) -or
        -not ([string]$journalSwitches[0].SwitchType).Equals(
            'Private',
            [StringComparison]::OrdinalIgnoreCase
        )) {
        throw "Journaled hydration switch '$($journalRecord.Name)' changed; refusing automatic removal."
    }
    $attachedAdapters = @(
        foreach ($candidateVM in $allVMs) {
            Get-VMNetworkAdapter -VM $candidateVM -ErrorAction Stop |
                Where-Object {
                    ([string]$_.SwitchName).Equals(
                        [string]$journalRecord.Name,
                        [StringComparison]::OrdinalIgnoreCase
                    )
                }
        }
    )
    if ($attachedAdapters.Count) {
        throw "Journaled hydration switch '$($journalRecord.Name)' is attached to a VM; it was not removed."
    }
    $switchesToRemove.Add([PSCustomObject]@{
        Name = [string]$journalRecord.Name
        Id = [string]$journalRecord.Id
    })
}

$removedVM = $false
if ($temporaryVMOwned) {
    $currentVMInventory = @(Get-VM -ErrorAction Stop)
    $currentTemporaryVMs = @($currentVMInventory | Where-Object {
        Test-RecoveryIdEqual -Left ([string]$_.Id) -Right $temporaryVMId
    })
    if ($currentTemporaryVMs.Count -ne 1 -or
        [string]$currentTemporaryVMs[0].Name -cne 'DC') {
        throw "Temporary VM 'DC' changed during recovery; no Hyper-V resource was removed."
    }
    $temporaryVM = $currentTemporaryVMs[0]
    Assert-RecoveryVMStorageOwned -VM $temporaryVM -RunDirectory $runDirectory

    $currentCorroboratedSwitchNames = [Collections.Generic.List[string]]::new()
    foreach ($adapter in @(Get-VMNetworkAdapter -VM $temporaryVM -ErrorAction Stop)) {
        $switchName = [string]$adapter.SwitchName
        if ($switchName -match
            '(?i)^DC_HydrationSwitch_[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$' -and
            -not $currentCorroboratedSwitchNames.Contains($switchName)) {
            $currentCorroboratedSwitchNames.Add($switchName)
        }
    }
    if ($currentCorroboratedSwitchNames.Count -ne $corroboratedSwitchNames.Count -or
        @($corroboratedSwitchNames | Where-Object {
            -not $currentCorroboratedSwitchNames.Contains($_)
        }).Count) {
        throw "Temporary VM 'DC' network attachments changed during recovery; no Hyper-V resource was removed."
    }

    $currentSwitchInventory = @(Get-VMSwitch -ErrorAction Stop)
    foreach ($switchRecord in $switchesToRemove) {
        $matchingSwitches = @($currentSwitchInventory | Where-Object {
            ([string]$_.Name).Equals(
                [string]$switchRecord.Name,
                [StringComparison]::OrdinalIgnoreCase
            )
        })
        if ($matchingSwitches.Count -ne 1 -or
            -not (Test-RecoveryIdEqual -Left ([string]$matchingSwitches[0].Id) `
                -Right ([string]$switchRecord.Id)) -or
            -not ([string]$matchingSwitches[0].SwitchType).Equals(
                'Private',
                [StringComparison]::OrdinalIgnoreCase
            )) {
            throw "Hydration switch '$($switchRecord.Name)' changed during recovery; no Hyper-V resource was removed."
        }
        $attachedElsewhere = @(
            foreach ($candidateVM in $currentVMInventory) {
                if (Test-RecoveryIdEqual -Left ([string]$candidateVM.Id) `
                    -Right $temporaryVMId) {
                    continue
                }
                Get-VMNetworkAdapter -VM $candidateVM -ErrorAction Stop |
                    Where-Object {
                        ([string]$_.SwitchName).Equals(
                            [string]$switchRecord.Name,
                            [StringComparison]::OrdinalIgnoreCase
                        )
                    }
            }
        )
        if ($attachedElsewhere.Count) {
            throw "Temporary hydration switch '$($switchRecord.Name)' became attached to another VM; no Hyper-V resource was removed."
        }
    }

    $currentRuntimeConfigSha256 = (Get-FileHash -LiteralPath $runtimeConfigPath `
        -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    if ($currentRuntimeConfigSha256 -cne $runtimeConfigSha256) {
        throw "The authenticated runtime configuration changed during recovery; no Hyper-V resource was removed."
    }
    Export-RecoveryJournal -Path $recoveryJournalPath -LabName $Name `
        -RunDirectory $journalRunDirectory `
        -RuntimeConfigSha256 $runtimeConfigSha256 `
        -TemporaryVMId $temporaryVMId -Switches @($switchesToRemove)
    if ([string]$temporaryVM.State -ne 'Off') {
        Stop-VM -VM $temporaryVM -TurnOff -Force -Confirm:$false
    }
    Remove-VM -VM $temporaryVM -Force -Confirm:$false
    $removedVM = $true
}

$currentRuntimeConfigSha256 = (Get-FileHash -LiteralPath $runtimeConfigPath `
    -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
if ($currentRuntimeConfigSha256 -cne $runtimeConfigSha256) {
    throw "The authenticated runtime configuration changed during recovery; no hydration switch was removed."
}
$removedSwitches = [Collections.Generic.List[string]]::new()
foreach ($switchRecord in $switchesToRemove) {
    $switchName = [string]$switchRecord.Name
    $currentSwitches = @(Get-VMSwitch -ErrorAction Stop | Where-Object {
        ([string]$_.Name).Equals($switchName, [StringComparison]::OrdinalIgnoreCase)
    })
    if (-not $currentSwitches.Count) { continue }
    if ($currentSwitches.Count -ne 1 -or
        -not (Test-RecoveryIdEqual -Left ([string]$currentSwitches[0].Id) `
            -Right ([string]$switchRecord.Id)) -or
        -not ([string]$currentSwitches[0].SwitchType).Equals(
            'Private',
            [StringComparison]::OrdinalIgnoreCase
        )) {
        throw "Hydration switch '$switchName' changed during recovery; it was not removed."
    }
    $attachedAdapters = @(
        foreach ($candidateVM in @(Get-VM -ErrorAction Stop)) {
            Get-VMNetworkAdapter -VM $candidateVM -ErrorAction Stop |
                Where-Object {
                    ([string]$_.SwitchName).Equals(
                        $switchName,
                        [StringComparison]::OrdinalIgnoreCase
                    )
                }
        }
    )
    if ($attachedAdapters.Count) {
        throw "Temporary hydration switch '$switchName' became attached during recovery; it was not removed."
    }

    Remove-VMSwitch -VMSwitch $currentSwitches[0] -Force -Confirm:$false
    $removedSwitches.Add($switchName)
}

$remainingRunVMs = @(
    foreach ($candidateVM in @(Get-VM -ErrorAction Stop)) {
        $candidatePaths = @(Get-RecoveryVMConfigurationPaths -VM $candidateVM)
        $candidatePaths += @(Get-VMHardDiskDrive -VM $candidateVM -ErrorAction Stop |
            ForEach-Object { [string]$_.Path })
        if (@($candidatePaths | Where-Object {
            Test-RecoveryPathInsideRun -Path $_ -RunDirectory $runDirectory
        }).Count) {
            $candidateVM
        }
    }
)
$allKnownSwitchNames = [Collections.Generic.List[string]]::new()
foreach ($switchName in @($loggedSwitchNames) + @($provenSwitchNames)) {
    if (-not $allKnownSwitchNames.Contains($switchName)) {
        $allKnownSwitchNames.Add($switchName)
    }
}
$remainingHydrationSwitches = @(
    Get-VMSwitch -ErrorAction Stop | Where-Object {
        $candidateSwitch = $_
        @($allKnownSwitchNames | Where-Object {
            ([string]$candidateSwitch.Name).Equals(
                $_,
                [StringComparison]::OrdinalIgnoreCase
            )
        }).Count -gt 0
    }
)
if ($remainingRunVMs.Count -or $remainingHydrationSwitches.Count) {
    throw "Partial hydration resources remain after recovery; the run was not marked recoverable."
}

$recoveryState = [ordered]@{
    schemaVersion = 1
    lab = $Name
    recoveredAtUtc = [DateTime]::UtcNow.ToString('o')
    removedTemporaryVM = $removedVM
    removedSwitches = @($removedSwitches)
}
if (Test-Path -LiteralPath $recoveryJournalPath) {
    $journalItem = Get-Item -LiteralPath $recoveryJournalPath -Force -ErrorAction Stop
    if (($journalItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "The completed recovery journal became a reparse point and was not removed: $recoveryJournalPath"
    }
    Remove-Item -LiteralPath $recoveryJournalPath -Force -ErrorAction Stop
}
if (Test-Path -LiteralPath $recoveryJournalPath) {
    throw "The completed recovery journal could not be removed: $recoveryJournalPath"
}
Write-Utf8Text -Path (Join-Path $runDirectory '.lab-hydration-recovered.json') `
    -Content (($recoveryState | ConvertTo-Json -Depth 3) + [Environment]::NewLine)

Write-Host "Interrupted DC hydration resources for '$Name' are cleared." -ForegroundColor Green
Write-Host "Next: .\tools\Lab.ps1 Purge $Name" -ForegroundColor Cyan
