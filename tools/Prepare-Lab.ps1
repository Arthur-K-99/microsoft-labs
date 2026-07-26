<#
.SYNOPSIS
    Validate and prepare a lab through resumable MSLab checkpoints.

.DESCRIPTION
    Validates the lab and its media, assembles the run folder, downloads MSLab
    prerequisites, creates manifest-declared client parent disks, and hydrates
    the reusable domain controller. Existing completed artifacts are reused.
    Every preparation restages current lab-owned content under LabContent
    without replacing completed parent-disk or domain-controller checkpoints.
    This makes Up -Incremental the safe path after correcting a configuration
    hook in source.

.PARAMETER Name
    Lab folder name under labs\.

.PARAMETER MediaRoot
    Directory containing the exact files declared by the lab's media.json.

.PARAMETER Credential
    Optional advanced override for a credential-channel lab. When omitted, the
    first preparation generates a strong random credential automatically. The
    credential is protected for the current Windows user inside the disposable
    run directory, reused on later runs, and never displayed.

.PARAMETER Refresh
    Refresh pinned MSLab scripts and LabContent before preparation. A prepared
    run with a changed LabConfig must be rebuilt rather than refreshed.
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })]
    [string]$Name,
    [Parameter(Mandatory)][string]$MediaRoot,
    [Management.Automation.PSCredential]$Credential,
    [switch]$Refresh
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot
$labsRoot = Join-Path $repoRoot 'labs'
$runsRoot = Join-Path $repoRoot '.run\labs'
$labSource = Assert-SafeChildPath -Root $labsRoot -Path (Join-Path $labsRoot $Name) -Description 'Lab source'
$runDir = Assert-SafeChildPath -Root $runsRoot -Path (Join-Path $runsRoot $Name) -Description 'Lab run directory'
$sourceConfig = Join-Path $labSource 'LabConfig.ps1'
$manifestPath = Join-Path $labSource 'media.json'
$runtimeConfig = Join-Path $runDir 'LabConfig.ps1'
$statePath = Join-Path $runDir '.lab-state.json'
$credentialPath = Get-LabCredentialPath -RunDirectory $runDir
$dcArchive = Join-Path $runDir 'LAB\DC\Virtual Machines.zip'
$dcArtifactDirectory = Join-Path $runDir 'LAB\DC'
$dcHydrationRecoveryPath = Join-Path $runDir '.lab-hydration-recovered.json'
$overrideMarker = '# BEGIN microsoft-labs runtime overrides'

if (-not (Test-Path -LiteralPath $labSource -PathType Container)) { throw "Lab not found: $Name" }
if (-not (Test-Path -LiteralPath $MediaRoot -PathType Container)) { throw "MediaRoot is not a directory: $MediaRoot" }
$MediaRoot = (Resolve-Path -LiteralPath $MediaRoot).Path
if (-not $WhatIfPreference) { Assert-Administrator -Operation 'Lab preparation' }

Write-Host "Validating '$Name' and its media..." -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name -MediaRoot $MediaRoot -Strict

$sourceDefinition = & { param($Path) . $Path; $LabConfig } $sourceConfig
$credentialEnvironmentVariable = Get-LabCredentialEnvironmentVariable -LabConfig $sourceDefinition
$credentialEnvironment = @{}
$credentialToStore = $null
$generateCredential = $false
$storedCredential = $null
$dcHydrated = (Test-Path -LiteralPath $dcArchive -PathType Leaf) -and
    (Get-Item -LiteralPath $dcArchive).Length -gt 0
$dcArtifactDirectoryHasContent = $false
if (Test-Path -LiteralPath $dcArtifactDirectory -PathType Container) {
    $dcArtifactDirectoryHasContent = @(
        Get-ChildItem -LiteralPath $dcArtifactDirectory -Force -ErrorAction Stop |
            Select-Object -First 1
    ).Count -gt 0
}
$dcHydrationLogExists = @(
    Get-ChildItem -LiteralPath $runDir -Filter 'CreateParentDisks*.log' -File `
        -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -gt 0 }
).Count -gt 0
$dcHydrationTempExists = (Test-Path -LiteralPath (Join-Path $runDir 'Temp\config\DC.mof') -PathType Leaf) -or
    (Test-Path -LiteralPath (Join-Path $runDir 'Temp\Unattend.xml') -PathType Leaf)
$dcHydrationStarted = $dcHydrated -or $dcArtifactDirectoryHasContent -or
    $dcHydrationLogExists -or $dcHydrationTempExists

if ($dcHydrationStarted -and -not $dcHydrated) {
    if (Test-Path -LiteralPath $dcHydrationRecoveryPath -PathType Leaf) {
        throw "Interrupted DC hydration recovery is complete. Run .\tools\Lab.ps1 Purge $Name before preparing again."
    }
    throw ("An interrupted DC hydration was detected. Do not retry preparation against " +
        "the partial DC. Run .\tools\Lab.ps1 Recover $Name, then " +
        ".\tools\Lab.ps1 Purge $Name before preparing again.")
}

if ($credentialEnvironmentVariable) {
    if (-not $sourceDefinition.Contains('DomainAdminName') -or
        [string]::IsNullOrWhiteSpace([string]$sourceDefinition.DomainAdminName)) {
        throw "Credential-channel lab '$Name' must declare DomainAdminName."
    }
    $expectedCredentialUserName = [string]$sourceDefinition.DomainAdminName
    if ($Credential) {
        Assert-LabRuntimeCredential -Credential $Credential `
            -ExpectedUserName $expectedCredentialUserName
        # Keep the stored identity canonical even when an explicitly supplied
        # user name differs only by case.
        $Credential = New-Object Management.Automation.PSCredential(
            $expectedCredentialUserName,
            $Credential.Password
        )
    }

    if (Test-Path -LiteralPath $credentialPath -PathType Leaf) {
        try {
            $storedCredential = Import-LabCredentialFile -Path $credentialPath `
                -ExpectedUserName $expectedCredentialUserName
        } catch {
            if ($dcHydrationStarted) {
                throw "The protected lab credential is missing, unreadable, or invalid after DC hydration started. Cleanup the deployed lab, then run .\tools\Lab.ps1 Purge $Name before preparing again. $($_.Exception.Message)"
            }
        }
    } elseif ($dcHydrationStarted) {
        throw "The protected lab credential is missing after DC hydration started. Cleanup the deployed lab, then run .\tools\Lab.ps1 Purge $Name before preparing again."
    }

    if ($storedCredential -and $Credential -and
        -not (Test-LabCredentialEqual -Left $storedCredential -Right $Credential)) {
        if ($dcHydrationStarted) {
            throw "-Credential differs from the credential in use after DC hydration started. Cleanup the deployed lab, then run .\tools\Lab.ps1 Purge $Name before preparing with a different credential."
        }
        $credentialToStore = $Credential
    } elseif (-not $storedCredential) {
        if ($Credential) {
            $credentialToStore = $Credential
        } else {
            $generateCredential = $true
        }
    }
} elseif ($Credential) {
    throw "Lab '$Name' does not declare CredentialEnvironmentVariable; -Credential would not be used."
}

if (-not $PSCmdlet.ShouldProcess($Name, 'Prepare lab run, parent disks, and hydrated domain controller')) {
    return
}

function Get-BaseRuntimeConfigText {
    param([Parameter(Mandatory)][string]$Path)

    $text = Read-Utf8Text -Path $Path
    $markerIndex = $text.IndexOf($overrideMarker, [StringComparison]::Ordinal)
    if ($markerIndex -ge 0) { $text = $text.Substring(0, $markerIndex) }
    return $text.TrimEnd("`r", "`n")
}

function Set-RuntimeOverrides {
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$ServerIsoPath
    )

    $base = Get-BaseRuntimeConfigText -Path $ConfigPath
    $isoLiteral = ConvertTo-SingleQuotedPowerShellLiteral -Value $ServerIsoPath
    $overlay = @"

$overrideMarker
`$LabConfig.ServerISOFolder = $isoLiteral
`$LabConfig.AutoCleanUp = `$true
`$LabConfig.AutoClosePSWindows = `$true
if (-not `$LabConfig.ContainsKey('TelemetryLevel')) { `$LabConfig.TelemetryLevel = 'None' }
if (-not `$LabConfig.ContainsKey('AutoStartAfterDeploy')) { `$LabConfig.AutoStartAfterDeploy = 'All' }
# END microsoft-labs runtime overrides
"@
    Write-Utf8Text -Path $ConfigPath -Content ($base + $overlay + [Environment]::NewLine)
    if (-not (Test-LabRuntimeOverrides -ConfigText (Read-Utf8Text -Path $ConfigPath))) {
        throw "Generated runtime overrides failed validation: $ConfigPath"
    }
}

function Invoke-MSLabCheckpoint {
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$LogPath,
        [Parameter(Mandatory)][string]$Label
    )

    if (Test-Path -LiteralPath $LogPath -PathType Leaf) {
        $archiveName = '{0}.{1}{2}' -f [IO.Path]::GetFileNameWithoutExtension($LogPath),
            [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'), [IO.Path]::GetExtension($LogPath)
        Move-Item -LiteralPath $LogPath -Destination (Join-Path (Split-Path -Parent $LogPath) $archiveName)
    }
    Invoke-WindowsPowerShellFile -Path $ScriptPath -EnvironmentVariables $credentialEnvironment
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        throw "$Label did not create a fresh transcript: $LogPath"
    }
    $transcript = Read-Utf8Text -Path $LogPath
    if ($transcript -notmatch 'Script finished at .+ and took .+ Minutes' -or
        $transcript -notmatch 'PowerShell transcript end') {
        throw "$Label transcript does not contain a successful completion marker: $LogPath"
    }
}

$runExists = Test-Path -LiteralPath $runDir -PathType Container
if ($runExists -and (Test-Path -LiteralPath $runtimeConfig -PathType Leaf)) {
    $sourceText = (Read-Utf8Text -Path $sourceConfig).TrimEnd("`r", "`n")
    $runtimeText = Get-BaseRuntimeConfigText -Path $runtimeConfig
    $configChanged = $sourceText -cne $runtimeText
    $preparedDcArchive = Join-Path $runDir 'LAB\DC\Virtual Machines.zip'
    $alreadyPrepared = (Test-Path -LiteralPath (Join-Path $runDir 'Deploy.ps1') -PathType Leaf) -and
        (Test-Path -LiteralPath $preparedDcArchive -PathType Leaf) -and
        (Get-Item -LiteralPath $preparedDcArchive).Length -gt 0
    if ($configChanged -and $alreadyPrepared) {
        if (-not (Test-LabRuntimeConfigAuthenticated -Name $Name -RuntimeConfigPath $runtimeConfig `
                -SourceConfigPath $sourceConfig -StatePath $statePath)) {
            throw "The stale runtime LabConfig.ps1 is not authenticated by lifecycle state and will not be executed. Review/restore $statePath, or cleanup the known run before purging and preparing again."
        }
        $sourceHydrationDefinition = & { param($Path) . $Path; $LabConfig } $sourceConfig
        $runtimeDefinition = & { param($Path) . $Path; $LabConfig } $runtimeConfig
        $hydrationChanged = (Get-LabHydrationFingerprint -LabConfig $sourceHydrationDefinition) -cne
            (Get-LabHydrationFingerprint -LabConfig $runtimeDefinition)
        if ($hydrationChanged) {
            throw "DC-hydration settings changed. Cleanup the deployed lab, then run .\tools\Lab.ps1 Purge $Name before preparing again. Shared parent disks will be preserved."
        }
        $deployedVmDir = Join-Path $runDir 'LAB\VMs'
        if ((Test-Path -LiteralPath $deployedVmDir -PathType Container) -and
            @(Get-ChildItem -LiteralPath $deployedVmDir -Force).Count) {
            throw "Only member-VM settings changed, but the old topology is still deployed. Run .\tools\Lab.ps1 Cleanup $Name, then Prepare with -Refresh."
        }
        if (-not $Refresh) {
            throw "Only member-VM settings changed. Re-run Prepare with -Refresh to reuse the hydrated DC."
        }
    }
    if ($configChanged -and -not $Refresh) {
        throw "The run folder has an older LabConfig.ps1. Re-run with -Refresh to update an unprepared run."
    }
    if ($alreadyPrepared) {
        $currentDeployScript = Join-Path $runDir 'Deploy.ps1'
        $currentDeployHash = (Get-FileHash -LiteralPath $currentDeployScript -Algorithm SHA256).Hash.ToLowerInvariant()
        $currentMSLabVersion = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.version')

        if (Test-Path -LiteralPath $statePath -PathType Leaf) {
            try { $recordedState = Read-Utf8Text -Path $statePath | ConvertFrom-Json } catch {
                throw "Preparation state is unreadable: $statePath. $($_.Exception.Message)"
            }
            $stateProperties = @($recordedState.PSObject.Properties.Name)
            $currentManifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
            $currentMSLabChecksum = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.sha256')
            if ($stateProperties -notcontains 'schemaVersion' -or $recordedState.schemaVersion -ne 1 -or
                $stateProperties -notcontains 'lab' -or $recordedState.lab -ne $Name -or
                $stateProperties -notcontains 'mediaManifestSha256' -or
                $stateProperties -notcontains 'mslabVersion' -or
                $stateProperties -notcontains 'mslabSha256' -or
                $stateProperties -notcontains 'parentRecipeMetadata' -or
                $stateProperties -notcontains 'preparationProvenance' -or
                $recordedState.preparationProvenance -notin @('created', 'adopted') -or
                $stateProperties -notcontains 'deployScriptSha256' -or
                $recordedState.deployScriptSha256 -ne $currentDeployHash -or
                $recordedState.mediaManifestSha256 -ne $currentManifestHash -or
                $recordedState.mslabVersion -ne $currentMSLabVersion -or
                $recordedState.mslabSha256 -ne $currentMSLabChecksum) {
                throw 'Preparation inputs or generated scripts changed after the DC/parent artifacts were created. Cleanup the lab if deployed, purge this run, and prepare it again.'
            }
        } else {
            # A prepared run that predates lifecycle state can be adopted only
            # when its stage-3 script is exactly the one from the pinned MSLab.
            $pinnedDeployScript = Join-Path $repoRoot ".run\mslab\$currentMSLabVersion\Scripts\3_Deploy.ps1"
            if (-not (Test-Path -LiteralPath $pinnedDeployScript -PathType Leaf)) {
                & (Join-Path $PSScriptRoot 'Get-MSLab.ps1') | Out-Null
            }
            if (-not (Test-Path -LiteralPath $pinnedDeployScript -PathType Leaf)) {
                throw "Pinned MSLab deploy script was not found after dependency restore: $pinnedDeployScript"
            }
            $pinnedDeployHash = (Get-FileHash -LiteralPath $pinnedDeployScript -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($currentDeployHash -ne $pinnedDeployHash) {
                throw 'The existing Deploy.ps1 cannot be traced to the pinned MSLab release. Cleanup the lab if deployed, purge this run, and prepare it again.'
            }
        }
    }
}

if (-not $runExists) {
    & (Join-Path $PSScriptRoot 'Build-Lab.ps1') -Name $Name
} elseif ($Refresh) {
    & (Join-Path $PSScriptRoot 'Build-Lab.ps1') -Name $Name -Refresh
}

if ($credentialEnvironmentVariable) {
    if ($generateCredential) {
        $credentialToStore = New-LabRuntimeCredential -UserName $expectedCredentialUserName
    }
    if ($credentialToStore) {
        Export-LabCredentialFile -Credential $credentialToStore -Path $credentialPath `
            -ExpectedUserName $expectedCredentialUserName | Out-Null
        if ($generateCredential) {
            Write-Host "Generated and protected a lab-only credential for '$expectedCredentialUserName'." `
                -ForegroundColor Cyan
        }
    }
    $credentialEnvironment = Get-LabCredentialEnvironment -LabConfig $sourceDefinition `
        -RunDirectory $runDir -RequireCredential
}

if (-not (Test-Path -LiteralPath $runtimeConfig -PathType Leaf)) {
    throw "Build did not create the expected runtime config: $runtimeConfig"
}

# Lab-owned hooks evolve independently from the VM topology. Refresh their
# generated staging area on every preparation without touching MSLab state.
$labContent = Join-Path $runDir 'LabContent'
if (Test-Path -LiteralPath $labContent) { Remove-Item -LiteralPath $labContent -Recurse -Force }
New-Item -ItemType Directory -Path $labContent -Force | Out-Null
Get-ChildItem -LiteralPath $labSource -Force | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $labContent -Recurse -Force
}

$manifest = Read-Utf8Text -Path $manifestPath | ConvertFrom-Json
$supportMediaRecords = @(Sync-LabSupportMedia -Manifest $manifest -MediaRoot $MediaRoot `
    -RunDirectory $runDir)
$serverMedia = @($manifest.media | Where-Object {
    $_.PSObject.Properties.Name -contains 'role' -and $_.role -eq 'server'
})
if ($serverMedia.Count -ne 1) { throw "media.json must identify exactly one server ISO for '$Name'." }
$serverIso = Join-Path $MediaRoot $serverMedia[0].fileName
if (-not (Test-Path -LiteralPath $serverIso -PathType Leaf)) { throw "Server ISO not found: $serverIso" }
$serverIso = (Resolve-Path -LiteralPath $serverIso).Path
Set-RuntimeOverrides -ConfigPath $runtimeConfig -ServerIsoPath $serverIso

$deployScript = Join-Path $runDir 'Deploy.ps1'
$dcArchiveReady = (Test-Path -LiteralPath $dcArchive -PathType Leaf) -and
    (Get-Item -LiteralPath $dcArchive).Length -gt 0
$needsServerPreparation = -not ((Test-Path -LiteralPath $deployScript -PathType Leaf) -and
    $dcArchiveReady)

$recipes = @($manifest.media | Where-Object {
    $_.PSObject.Properties.Name -contains 'parentDisk' -and $null -ne $_.parentDisk
})
$parentDiskDir = Join-Path $runDir 'ParentDisks'
$parentMetadataDir = Join-Path $parentDiskDir '.metadata'
$missingRecipes = @()
$adoptedRecipes = @()

function Get-ParentRecipeRecord {
    param(
        [Parameter(Mandatory)]$Media,
        [Parameter(Mandatory)][ValidateSet('created', 'adopted')][string]$Provenance,
        [string]$VhdFileName
    )

    if ($VhdFileName) {
        $recordVhdName = $VhdFileName
        $imageName = 'MSLab server media'
        $sizeGB = 0
        $provider = 'mslab-server'
    } else {
        $recipe = $Media.parentDisk
        $recordVhdName = [string]$recipe.fileName
        $imageName = [string]$recipe.imageName
        $sizeGB = if ($recipe.PSObject.Properties.Name -contains 'sizeGB') { [int]$recipe.sizeGB } else { 127 }
        $provider = 'windows-image'
    }
    return [ordered]@{
        schemaVersion = 1
        vhdFileName = $recordVhdName
        mediaFileName = [string]$Media.fileName
        mediaSha256 = ([string]$Media.sha256).ToLowerInvariant()
        imageName = $imageName
        sizeGB = $sizeGB
        provider = $provider
        provenance = $Provenance
        recordedAtUtc = [DateTime]::UtcNow.ToString('o')
    }
}

function Assert-ParentRecipeRecord {
    param(
        [Parameter(Mandatory)]$Media,
        [Parameter(Mandatory)]$Record,
        [Parameter(Mandatory)][string]$RecordPath,
        [string]$VhdFileName
    )

    $expected = Get-ParentRecipeRecord -Media $Media -Provenance 'created' -VhdFileName $VhdFileName
    $properties = @($Record.PSObject.Properties.Name)
    foreach ($property in 'schemaVersion', 'vhdFileName', 'mediaFileName', 'mediaSha256', 'imageName', 'sizeGB', 'provider', 'provenance') {
        if ($properties -notcontains $property) { throw "Parent-disk provenance is missing '$property': $RecordPath" }
    }
    if ($Record.schemaVersion -ne 1 -or
        $Record.vhdFileName -ne $expected.vhdFileName -or
        $Record.mediaFileName -ne $expected.mediaFileName -or
        $Record.mediaSha256 -ne $expected.mediaSha256 -or
        $Record.imageName -ne $expected.imageName -or
        [int]$Record.sizeGB -ne $expected.sizeGB -or
        $Record.provider -ne $expected.provider -or
        $Record.provenance -notin @('created', 'adopted')) {
        throw "Shared parent disk '$($expected.vhdFileName)' was created for a different media recipe. Use a new parentDisk.fileName or explicitly replace the disk and its provenance record: $RecordPath"
    }
}

$serverProvidedParents = @($serverMedia[0].providesParentDisks)
$missingServerParents = @()
$adoptedServerParents = @()
foreach ($serverParent in $serverProvidedParents) {
    $serverParentName = [string]$serverParent
    $targetPath = Join-Path $parentDiskDir $serverParentName
    $metadataPath = Join-Path $parentMetadataDir ($serverParentName + '.json')
    $targetReady = (Test-Path -LiteralPath $targetPath -PathType Leaf) -and
        (Get-Item -LiteralPath $targetPath).Length -gt 0
    if (-not $targetReady) {
        $missingServerParents += $serverParentName
        continue
    }
    if (Test-Path -LiteralPath $metadataPath -PathType Leaf) {
        try { $record = Read-Utf8Text -Path $metadataPath | ConvertFrom-Json } catch {
            throw "Parent-disk provenance is unreadable: $metadataPath. $($_.Exception.Message)"
        }
        Assert-ParentRecipeRecord -Media $serverMedia[0] -Record $record -RecordPath $metadataPath `
            -VhdFileName $serverParentName
    } else {
        $adoptedServerParents += $serverParentName
    }
}
$needsServerPreparation = $needsServerPreparation -or $missingServerParents.Count

foreach ($media in $recipes) {
    $targetPath = Join-Path $parentDiskDir $media.parentDisk.fileName
    $metadataPath = Join-Path $parentMetadataDir ($media.parentDisk.fileName + '.json')
    $targetReady = (Test-Path -LiteralPath $targetPath -PathType Leaf) -and
        (Get-Item -LiteralPath $targetPath).Length -gt 0
    if (-not $targetReady) {
        $missingRecipes += $media
        continue
    }
    if (Test-Path -LiteralPath $metadataPath -PathType Leaf) {
        try { $record = Read-Utf8Text -Path $metadataPath | ConvertFrom-Json } catch {
            throw "Parent-disk provenance is unreadable: $metadataPath. $($_.Exception.Message)"
        }
        Assert-ParentRecipeRecord -Media $media -Record $record -RecordPath $metadataPath
    } else {
        $adoptedRecipes += $media
    }
}
$converter = Join-Path $runDir 'Temp\Convert-WindowsImage.ps1'
$converterChecksum = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'convert-windows-image.sha256')
$needsPrerequisites = $needsServerPreparation -or ($missingRecipes.Count -and
    -not (Test-Path -LiteralPath $converter -PathType Leaf))

if ($needsPrerequisites) {
    $prereqScript = Join-Path $runDir '1_Prereq.ps1'
    if (-not (Test-Path -LiteralPath $prereqScript -PathType Leaf)) {
        & (Join-Path $PSScriptRoot 'Build-Lab.ps1') -Name $Name -Refresh
        Set-RuntimeOverrides -ConfigPath $runtimeConfig -ServerIsoPath $serverIso
    }
    Assert-PinnedMSLabScriptSet -RepoRoot $repoRoot -ToolsRoot $PSScriptRoot -RunDirectory $runDir -ScriptMap ([ordered]@{
        '1_Prereq.ps1' = '1_Prereq.ps1'
        '0_Shared.ps1' = '0_Shared.ps1'
    })
    Write-Host "`nCheckpoint 1/3: MSLab prerequisites" -ForegroundColor Cyan
    Invoke-MSLabCheckpoint -ScriptPath (Join-Path $runDir '1_Prereq.ps1') `
        -LogPath (Join-Path $runDir 'Prereq.log') -Label 'MSLab prerequisite stage'
}

if ($missingRecipes.Count) {
    if (-not (Test-Path -LiteralPath $converter -PathType Leaf)) {
        throw "Prerequisite stage did not provide Convert-WindowsImage.ps1 at $converter"
    }
    Assert-FileSha256 -Path $converter -ExpectedSha256 $converterChecksum `
        -Description 'Convert-WindowsImage helper'
    Write-Host "`nCheckpoint 2/3: manifest-declared parent disks" -ForegroundColor Cyan
    foreach ($media in $missingRecipes) {
        $recipe = $media.parentDisk
        $isoPath = Join-Path $MediaRoot $media.fileName
        $sizeGB = if ($recipe.PSObject.Properties.Name -contains 'sizeGB') { [int]$recipe.sizeGB } else { 127 }
        & (Join-Path $PSScriptRoot 'New-WindowsParentDisk.ps1') `
            -IsoPath $isoPath `
            -ImageName ([string]$recipe.imageName) `
            -VhdPath (Join-Path $parentDiskDir $recipe.fileName) `
            -ConvertWindowsImagePath $converter `
            -ConvertWindowsImageSha256 $converterChecksum `
            -SizeGB $sizeGB
        New-Item -ItemType Directory -Path $parentMetadataDir -Force | Out-Null
        $record = Get-ParentRecipeRecord -Media $media -Provenance 'created'
        Write-Utf8Text -Path (Join-Path $parentMetadataDir ($recipe.fileName + '.json')) `
            -Content (($record | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
    }
} else {
    Write-Host "`nCheckpoint 2/3: all manifest-declared parent disks already exist." -ForegroundColor Green
}

foreach ($media in $adoptedRecipes) {
    New-Item -ItemType Directory -Path $parentMetadataDir -Force | Out-Null
    $record = Get-ParentRecipeRecord -Media $media -Provenance 'adopted'
    $metadataPath = Join-Path $parentMetadataDir ($media.parentDisk.fileName + '.json')
    Write-Utf8Text -Path $metadataPath -Content (($record | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
    Write-Warning "Adopted existing parent disk without historical recipe metadata: $($media.parentDisk.fileName)"
}

$ranServerPreparation = $false
if ($needsServerPreparation) {
    $serverStage = Join-Path $runDir '2_CreateParentDisks.ps1'
    if (-not (Test-Path -LiteralPath $serverStage -PathType Leaf)) {
        throw "MSLab server preparation stage is missing: $serverStage"
    }
    Assert-PinnedMSLabScriptSet -RepoRoot $repoRoot -ToolsRoot $PSScriptRoot -RunDirectory $runDir -ScriptMap ([ordered]@{
        '2_CreateParentDisks.ps1' = '2_CreateParentDisks.ps1'
        '0_Shared.ps1' = '0_Shared.ps1'
        '0_DCHydrate.ps1' = '0_DCHydrate.ps1'
    })
    Assert-FileSha256 -Path $converter -ExpectedSha256 $converterChecksum `
        -Description 'Convert-WindowsImage helper'
    Write-Host "`nCheckpoint 3/3: server parent disks and domain-controller hydration" -ForegroundColor Cyan
    Invoke-MSLabCheckpoint -ScriptPath $serverStage `
        -LogPath (Join-Path $runDir 'CreateParentDisks.log') -Label 'MSLab server/DC preparation stage'
    $ranServerPreparation = $true
} else {
    Write-Host "`nCheckpoint 3/3: hydrated domain controller already exists." -ForegroundColor Green
}

if (-not (Test-Path -LiteralPath $dcArchive -PathType Leaf) -or
    (Get-Item -LiteralPath $dcArchive).Length -le 0) {
    throw "MSLab did not produce a usable hydrated domain-controller archive: $dcArchive"
}

foreach ($serverParentName in @($missingServerParents) + @($adoptedServerParents)) {
    $serverParentPath = Join-Path $parentDiskDir $serverParentName
    if (-not (Test-Path -LiteralPath $serverParentPath -PathType Leaf) -or
        (Get-Item -LiteralPath $serverParentPath).Length -le 0) {
        throw "MSLab did not produce the declared Server parent disk: $serverParentPath"
    }
    $serverProvenance = if ($missingServerParents -contains $serverParentName) { 'created' } else { 'adopted' }
    New-Item -ItemType Directory -Path $parentMetadataDir -Force | Out-Null
    $record = Get-ParentRecipeRecord -Media $serverMedia[0] -Provenance $serverProvenance `
        -VhdFileName $serverParentName
    $metadataPath = Join-Path $parentMetadataDir ($serverParentName + '.json')
    Write-Utf8Text -Path $metadataPath -Content (($record | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
    if ($serverProvenance -eq 'adopted') {
        Write-Warning "Adopted existing Server parent without historical recipe metadata: $serverParentName"
    }
}

if (-not (Test-Path -LiteralPath $deployScript -PathType Leaf)) {
    throw "Preparation did not produce Deploy.ps1: $deployScript"
}
Assert-PinnedMSLabScriptSet -RepoRoot $repoRoot -ToolsRoot $PSScriptRoot -RunDirectory $runDir -ScriptMap ([ordered]@{
    'Deploy.ps1' = '3_Deploy.ps1'
    '0_Shared.ps1' = '0_Shared.ps1'
    '0_DCHydrate.ps1' = '0_DCHydrate.ps1'
})
if (-not (Test-Path -LiteralPath $dcArchive -PathType Leaf)) {
    throw "Preparation did not produce the hydrated domain-controller archive: $dcArchive"
}

$LabConfig = Invoke-WithEnvironmentVariables -EnvironmentVariables $credentialEnvironment -ScriptBlock {
    param($Path)
    . $Path
    $LabConfig
} -ArgumentList @($runtimeConfig)
$expectedParents = @($LabConfig.VMs | ForEach-Object { $_.ParentVHD } | Where-Object { $_ } | Select-Object -Unique)
$missingParents = @($expectedParents | Where-Object {
    $path = Join-Path $parentDiskDir $_
    -not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -le 0
})
if ($missingParents.Count) {
    throw "Required parent disks are still missing: $($missingParents -join ', ')"
}

$parentRecipeMetadata = @(
    foreach ($serverParentName in $serverProvidedParents) {
        $metadataPath = Join-Path $parentMetadataDir ([string]$serverParentName + '.json')
        if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            throw "Parent-disk provenance record is missing: $metadataPath"
        }
        [ordered]@{
            fileName = [string]$serverParentName
            sha256 = (Get-FileHash -LiteralPath $metadataPath -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
    foreach ($media in $recipes) {
        $metadataPath = Join-Path $parentMetadataDir ($media.parentDisk.fileName + '.json')
        if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
            throw "Parent-disk provenance record is missing: $metadataPath"
        }
        [ordered]@{
            fileName = [string]$media.parentDisk.fileName
            sha256 = (Get-FileHash -LiteralPath $metadataPath -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
)

$previousState = $null
if (Test-Path -LiteralPath $statePath -PathType Leaf) {
    try { $previousState = Read-Utf8Text -Path $statePath | ConvertFrom-Json } catch { $previousState = $null }
}
$provenance = if ($ranServerPreparation) { 'created' } elseif ($previousState -and
    $previousState.PSObject.Properties.Name -contains 'preparationProvenance') {
    [string]$previousState.preparationProvenance
} else { 'adopted' }
$state = [ordered]@{
    schemaVersion = 1
    lab = $Name
    preparedAtUtc = [DateTime]::UtcNow.ToString('o')
    preparationProvenance = $provenance
    sourceConfigSha256 = (Get-FileHash -LiteralPath $sourceConfig -Algorithm SHA256).Hash.ToLowerInvariant()
    mediaManifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
    mslabVersion = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.version')
    mslabSha256 = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.sha256')
    runtimeConfigSha256 = (Get-FileHash -LiteralPath $runtimeConfig -Algorithm SHA256).Hash.ToLowerInvariant()
    deployScriptSha256 = (Get-FileHash -LiteralPath $deployScript -Algorithm SHA256).Hash.ToLowerInvariant()
    parentDisks = $expectedParents
    parentRecipeMetadata = $parentRecipeMetadata
    supportMedia = $supportMediaRecords
}
Write-Utf8Text -Path $statePath -Content (($state | ConvertTo-Json -Depth 5) + [Environment]::NewLine)

if ($provenance -eq 'adopted') {
    Write-Warning 'Existing preparation artifacts were adopted because they predate lifecycle state tracking.'
}
Write-Host "`nLab '$Name' is prepared." -ForegroundColor Green
$vmArtifactDirectory = Join-Path $runDir 'LAB\VMs'
$hasDeploymentState = (Test-Path -LiteralPath (Join-Path $runDir '.lab-deployment.json') -PathType Leaf) -or
    ((Test-Path -LiteralPath $vmArtifactDirectory -PathType Container) -and
        @(Get-ChildItem -LiteralPath $vmArtifactDirectory -Force -ErrorAction SilentlyContinue).Count)
if ($hasDeploymentState) {
    $hasResumeRecord = (Test-Path -LiteralPath (Join-Path $runDir '.lab-deployment.json') -PathType Leaf) -or
        (Test-Path -LiteralPath (Join-Path $runDir '.lab-deployment-attempt.json') -PathType Leaf)
    if ($hasResumeRecord) {
        Write-Host ("Next: .\tools\Lab.ps1 Status {0}; it will choose a trusted incremental resume or clean redeployment." -f $Name) -ForegroundColor Cyan
    } else {
        Write-Host ("Next: .\tools\Lab.ps1 Cleanup {0}; then .\tools\Lab.ps1 Deploy {0}. Existing artifacts have no lifecycle resume record." -f $Name) -ForegroundColor Cyan
    }
} else {
    Write-Host ("Next: .\tools\Lab.ps1 Deploy {0}" -f $Name) -ForegroundColor Cyan
}
