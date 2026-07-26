<#
.SYNOPSIS
    Report the preparation and deployment status of one lab.

.DESCRIPTION
    Reads the lab's source configuration and media manifest, then inspects its
    disposable run folder without changing it. Hyper-V is queried only from an
    elevated process; unavailable or inaccessible Hyper-V state is reported in
    the returned object instead of terminating the status check. The report
    distinguishes preparation, VM deployment, lab-owned configuration, and
    runtime acceptance so a configuration-hook failure is not mistaken for a
    reason to purge reusable state.

.PARAMETER Name
    Lab folder name under labs\ (for example, 02-win11-domain-client).
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })]
    [string]$Name
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

function Get-ByteArraySha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][byte[]]$Bytes)

    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha256.ComputeHash($Bytes)
    } finally {
        $sha256.Dispose()
    }
    return ([BitConverter]::ToString($hashBytes) -replace '-', '')
}

function Test-CurrentProcessAdministrator {
    [CmdletBinding()]
    param()

    $identity = $null
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    } finally {
        if ($identity) { $identity.Dispose() }
    }
}

Assert-LabName -Name $Name

$repoRoot = Split-Path -Parent $PSScriptRoot
$labsRoot = Join-Path $repoRoot 'labs'
$runsRoot = Join-Path $repoRoot '.run\labs'
$sourceDirectory = Assert-SafeChildPath -Root $labsRoot -Path (Join-Path $labsRoot $Name) -Description 'Lab source'
$runDirectory = Assert-SafeChildPath -Root $runsRoot -Path (Join-Path $runsRoot $Name) -Description 'Lab run directory'
$sourceConfigPath = Join-Path $sourceDirectory 'LabConfig.ps1'
$mediaManifestPath = Join-Path $sourceDirectory 'media.json'
$sourceScriptsDirectory = Join-Path $sourceDirectory 'scripts'
$sourceConfigureScriptPath = Join-Path $sourceDirectory 'scripts\Configure.ps1'
$runConfigPath = Join-Path $runDirectory 'LabConfig.ps1'
$parentDisksPath = Join-Path $runDirectory 'ParentDisks'
$sharedParentDisksPath = Join-Path $repoRoot '.run\parent-disks'
$deployScriptPath = Join-Path $runDirectory 'Deploy.ps1'
$hydratedDCArchivePath = Join-Path $runDirectory 'LAB\DC\Virtual Machines.zip'
$preparationStatePath = Join-Path $runDirectory '.lab-state.json'
$deploymentStatePath = Join-Path $runDirectory '.lab-deployment.json'
$deploymentAttemptPath = Join-Path $runDirectory '.lab-deployment-attempt.json'
$deployLogPath = Join-Path $runDirectory 'Deploy.log'
$credentialPath = Get-LabCredentialPath -RunDirectory $runDirectory
$dcHydrationRecoveryPath = Join-Path $runDirectory '.lab-hydration-recovered.json'
$dcArtifactDirectory = Join-Path $runDirectory 'LAB\DC'
$vmArtifactRoot = Join-Path $runDirectory 'LAB\VMs'

if (-not (Test-Path -LiteralPath $sourceConfigPath -PathType Leaf)) {
    throw "No LabConfig.ps1 for lab '$Name' (looked in $sourceDirectory)."
}
if (-not (Test-Path -LiteralPath $mediaManifestPath -PathType Leaf)) {
    throw "No media.json for lab '$Name' (looked in $sourceDirectory)."
}

try {
    $config = & {
        param([string]$Path)
        . $Path
        $LabConfig
    } $sourceConfigPath
} catch {
    throw "LabConfig failed to load for '$Name': $($_.Exception.Message)"
}
if ($config -isnot [Collections.IDictionary]) {
    throw "$sourceConfigPath must produce a LabConfig hashtable."
}
foreach ($required in 'Prefix', 'VMs') {
    if (-not $config.Contains($required)) { throw "LabConfig for '$Name' is missing '$required'." }
}
if (-not $config.Prefix) { throw "LabConfig Prefix for '$Name' cannot be empty." }
$credentialEnvironmentVariable = Get-LabCredentialEnvironmentVariable -LabConfig $config
$credentialRequired = $null -ne $credentialEnvironmentVariable
$credentialReady = -not $credentialRequired
$credentialError = $null
if ($credentialRequired) {
    if (-not $config.Contains('DomainAdminName') -or
        [string]::IsNullOrWhiteSpace([string]$config.DomainAdminName)) {
        $credentialError = 'Credential-channel lab does not declare DomainAdminName.'
    } else {
        try {
            Import-LabCredentialFile -Path $credentialPath `
                -ExpectedUserName ([string]$config.DomainAdminName) | Out-Null
            $credentialReady = $true
        } catch {
            $credentialError = $_.Exception.Message
        }
    }
}

try {
    $mediaManifest = Read-Utf8Text -Path $mediaManifestPath | ConvertFrom-Json
} catch {
    throw "media.json failed to load for '$Name': $($_.Exception.Message)"
}
if (-not $mediaManifest.PSObject.Properties['media']) {
    throw "media.json for '$Name' is missing its media collection."
}

$prefix = [string]$config.Prefix
$vmDefinitions = @($config.VMs)
$expectedVMNames = @(
    foreach ($vm in $vmDefinitions) {
        if ($vm -isnot [Collections.IDictionary] -or -not $vm.Contains('VMName') -or -not $vm.VMName) {
            throw "Every VM in LabConfig for '$Name' requires VMName."
        }
        [string]$vm.VMName
    }
)
$expectedParentVHDs = @(
    @(
        foreach ($vm in $vmDefinitions) {
            if (-not $vm.Contains('ParentVHD') -or -not $vm.ParentVHD) {
                throw "LabConfig VM '$($vm.VMName)' for '$Name' requires ParentVHD."
            }
            [string]$vm.ParentVHD
        }
    ) | Sort-Object -Unique
)
$expectedRegisteredVMNames = @($prefix + 'DC') + @($expectedVMNames | ForEach-Object { $prefix + $_ })

$mediaEntries = @($mediaManifest.media)
$mediaFiles = @(
    foreach ($media in $mediaEntries) {
        if ($media.PSObject.Properties['fileName'] -and $media.fileName) { [string]$media.fileName }
    }
)

$runExists = Test-Path -LiteralPath $runDirectory -PathType Container
$runConfigExists = Test-Path -LiteralPath $runConfigPath -PathType Leaf
$deployScriptExists = Test-Path -LiteralPath $deployScriptPath -PathType Leaf
$hydratedDCArchiveExists = (Test-Path -LiteralPath $hydratedDCArchivePath -PathType Leaf) -and
    (Get-Item -LiteralPath $hydratedDCArchivePath).Length -gt 0
$dcArtifactDirectoryHasContent = $false
if (Test-Path -LiteralPath $dcArtifactDirectory -PathType Container) {
    $dcArtifactDirectoryHasContent = @(
        Get-ChildItem -LiteralPath $dcArtifactDirectory -Force -ErrorAction Stop |
            Select-Object -First 1
    ).Count -gt 0
}
$dcHydrationLogExists = @(
    Get-ChildItem -LiteralPath $runDirectory -Filter 'CreateParentDisks*.log' -File `
        -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -gt 0 }
).Count -gt 0
$dcHydrationTempExists =
    (Test-Path -LiteralPath (Join-Path $runDirectory 'Temp\config\DC.mof') -PathType Leaf) -or
    (Test-Path -LiteralPath (Join-Path $runDirectory 'Temp\Unattend.xml') -PathType Leaf)
$dcHydrationStarted = $hydratedDCArchiveExists -or $dcArtifactDirectoryHasContent -or
    $dcHydrationLogExists -or $dcHydrationTempExists
$dcHydrationRecoveryComplete = $false
if (Test-Path -LiteralPath $dcHydrationRecoveryPath -PathType Leaf) {
    try {
        $recoveryState = Read-Utf8Text -Path $dcHydrationRecoveryPath | ConvertFrom-Json
        $dcHydrationRecoveryComplete =
            $recoveryState.schemaVersion -eq 1 -and $recoveryState.lab -eq $Name
    } catch {
        $dcHydrationRecoveryComplete = $false
    }
}
$parentDisksDirectoryExists = Test-Path -LiteralPath $parentDisksPath -PathType Container
$parentDiskLookupPath = if ($parentDisksDirectoryExists) { $parentDisksPath } else { $sharedParentDisksPath }

$missingParentVHDs = @(
    foreach ($parentVHD in $expectedParentVHDs) {
        $parentPath = Join-Path $parentDiskLookupPath $parentVHD
        if (-not (Test-Path -LiteralPath $parentPath -PathType Leaf) -or
            (Get-Item -LiteralPath $parentPath).Length -le 0) {
            $parentVHD
        }
    }
)

$expectedDeploymentArtifactFolders = @(
    foreach ($vmName in $expectedVMNames) {
        Join-Path $vmArtifactRoot ($prefix + $vmName)
    }
)
$deploymentArtifactFolders = @()
if (Test-Path -LiteralPath $vmArtifactRoot -PathType Container) {
    $deploymentArtifactFolders = @(
        Get-ChildItem -LiteralPath $vmArtifactRoot -Directory -Force -ErrorAction Stop |
            Select-Object -ExpandProperty FullName
    )
}
$missingDeploymentArtifactFolders = @(
    foreach ($artifactPath in $expectedDeploymentArtifactFolders) {
        if (-not (Test-Path -LiteralPath $artifactPath -PathType Container)) { $artifactPath }
    }
)

$runtimeOverrideMarker = '# BEGIN microsoft-labs runtime overrides'
$utf8NoBom = New-Object Text.UTF8Encoding($false)
$sourceConfigText = (Read-Utf8Text -Path $sourceConfigPath).TrimEnd("`r", "`n")
$sourceConfigSha256 = Get-ByteArraySha256 -Bytes $utf8NoBom.GetBytes($sourceConfigText)
$sourceConfigFileSha256 = (Get-FileHash -LiteralPath $sourceConfigPath -Algorithm SHA256).Hash
$runConfigSha256 = $null
$runConfigFileSha256 = $null
$runtimeOverridesPresent = $false
$runtimeOverridesValid = $false
$runtimeConfigAuthenticated = $false
$configInSync = $false
$hydrationConfigInSync = $false
if ($runConfigExists) {
    $runConfigFileSha256 = (Get-FileHash -LiteralPath $runConfigPath -Algorithm SHA256).Hash
    $comparableRunConfigText = Read-Utf8Text -Path $runConfigPath
    $markerIndex = $comparableRunConfigText.IndexOf($runtimeOverrideMarker, [StringComparison]::Ordinal)
    if ($markerIndex -ge 0) {
        $runtimeOverridesPresent = $true
        $comparableRunConfigText = $comparableRunConfigText.Substring(0, $markerIndex)
    }
    $comparableRunConfigText = $comparableRunConfigText.TrimEnd("`r", "`n")
    $runConfigSha256 = Get-ByteArraySha256 -Bytes $utf8NoBom.GetBytes($comparableRunConfigText)
    $configInSync = $sourceConfigSha256 -eq $runConfigSha256
    $runtimeOverridesValid = Test-LabRuntimeOverrides -ConfigText (Read-Utf8Text -Path $runConfigPath)
    $runtimeConfigAuthenticated = Test-LabRuntimeConfigAuthenticated -Name $Name `
        -RuntimeConfigPath $runConfigPath -SourceConfigPath $sourceConfigPath -StatePath $preparationStatePath
    if ($runtimeConfigAuthenticated) {
        try {
            $runtimeDefinition = & { param($Path) . $Path; $LabConfig } $runConfigPath
            $hydrationConfigInSync = (Get-LabHydrationFingerprint -LabConfig $config) -ceq
                (Get-LabHydrationFingerprint -LabConfig $runtimeDefinition)
        } catch { $hydrationConfigInSync = $false }
    }
}

$preparationState = $null
$preparationStateError = $null
$preparationStateFileExists = Test-Path -LiteralPath $preparationStatePath -PathType Leaf
if ($preparationStateFileExists) {
    try { $preparationState = Read-Utf8Text -Path $preparationStatePath | ConvertFrom-Json } catch {
        $preparationStateError = $_.Exception.Message
    }
}
$currentManifestSha256 = (Get-FileHash -LiteralPath $mediaManifestPath -Algorithm SHA256).Hash
$currentMSLabVersion = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.version')
$currentMSLabChecksum = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.sha256')
$currentDeployScriptSha256 = if ($deployScriptExists) {
    (Get-FileHash -LiteralPath $deployScriptPath -Algorithm SHA256).Hash
} else { $null }
$currentParentRecipeMetadata = @(
    foreach ($media in $mediaEntries) {
        $metadataNames = @()
        if ($media.PSObject.Properties.Name -contains 'providesParentDisks') {
            $metadataNames += @($media.providesParentDisks)
        }
        if ($media.PSObject.Properties.Name -contains 'parentDisk' -and $null -ne $media.parentDisk) {
            $metadataNames += [string]$media.parentDisk.fileName
        }
        foreach ($metadataName in $metadataNames) {
        $metadataPath = Join-Path (Join-Path $parentDiskLookupPath '.metadata') ([string]$metadataName + '.json')
        [PSCustomObject]@{
            fileName = [string]$metadataName
            sha256 = if (Test-Path -LiteralPath $metadataPath -PathType Leaf) {
                (Get-FileHash -LiteralPath $metadataPath -Algorithm SHA256).Hash
            } else { $null }
        }
        }
    }
)
$currentParentRecipeMetadataKey = @($currentParentRecipeMetadata | Sort-Object fileName | ForEach-Object {
    '{0}={1}' -f $_.fileName, $_.sha256
}) -join '|'
$preparationStateCurrent = $false
$preparationStateStructurallyValid = $false
$runtimeProvenanceValid = $false
$preparationProvenance = $null
if ($preparationState) {
    $stateProperties = @($preparationState.PSObject.Properties.Name)
    $parentRecipeMetadataShapeValid = $false
    if ($stateProperties -contains 'parentRecipeMetadata' -and
        $null -ne $preparationState.parentRecipeMetadata) {
        $parentRecipeMetadataShapeValid = $true
        foreach ($metadataEntry in @($preparationState.parentRecipeMetadata)) {
            if ($null -eq $metadataEntry) {
                $parentRecipeMetadataShapeValid = $false
                break
            }
            $metadataProperties = @($metadataEntry.PSObject.Properties.Name)
            if ($metadataProperties -notcontains 'fileName' -or
                $metadataProperties -notcontains 'sha256') {
                $parentRecipeMetadataShapeValid = $false
                break
            }
        }
    }
    if ($stateProperties -contains 'preparationProvenance') {
        $preparationProvenance = [string]$preparationState.preparationProvenance
    }
    $preparationStateStructurallyValid =
        $stateProperties -contains 'schemaVersion' -and $preparationState.schemaVersion -eq 1 -and
        $stateProperties -contains 'lab' -and $preparationState.lab -eq $Name -and
        $stateProperties -contains 'sourceConfigSha256' -and
        $stateProperties -contains 'mediaManifestSha256' -and
        $stateProperties -contains 'mslabVersion' -and
        $stateProperties -contains 'mslabSha256' -and
        $stateProperties -contains 'runtimeConfigSha256' -and
        $stateProperties -contains 'deployScriptSha256' -and
        $stateProperties -contains 'parentDisks' -and $null -ne $preparationState.parentDisks -and
        $stateProperties -contains 'parentRecipeMetadata' -and
        $parentRecipeMetadataShapeValid -and
        $stateProperties -contains 'preparationProvenance' -and
        $preparationState.preparationProvenance -in @('created', 'adopted')
    $runtimeProvenanceValid =
        $stateProperties -contains 'schemaVersion' -and $preparationState.schemaVersion -eq 1 -and
        $stateProperties -contains 'lab' -and $preparationState.lab -eq $Name -and
        $stateProperties -contains 'runtimeConfigSha256' -and
        $preparationState.runtimeConfigSha256 -eq $runConfigFileSha256 -and $runtimeOverridesValid
    $preparationStateCurrent =
        $preparationStateStructurallyValid -and
        $preparationState.sourceConfigSha256 -eq $sourceConfigFileSha256 -and
        $preparationState.mediaManifestSha256 -eq $currentManifestSha256 -and
        $preparationState.mslabVersion -eq $currentMSLabVersion -and
        $preparationState.mslabSha256 -eq $currentMSLabChecksum -and
        $preparationState.runtimeConfigSha256 -eq $runConfigFileSha256 -and
        $preparationState.deployScriptSha256 -eq $currentDeployScriptSha256 -and
        (@($preparationState.parentDisks | Sort-Object) -join '|') -eq
            (@($expectedParentVHDs | Sort-Object) -join '|') -and
        (@($preparationState.parentRecipeMetadata | Sort-Object fileName | ForEach-Object {
            '{0}={1}' -f $_.fileName, $_.sha256
        }) -join '|') -eq $currentParentRecipeMetadataKey
}

$stagedConfigureScriptPath = Join-Path $runDirectory 'LabContent\scripts\Configure.ps1'
$stagedScriptsDirectory = Join-Path $runDirectory 'LabContent\scripts'
$sourceScriptContentSha256 = Get-DirectoryContentSha256 -Path $sourceScriptsDirectory
$stagedScriptContentSha256 = Get-DirectoryContentSha256 -Path $stagedScriptsDirectory
$scriptContentInSync = $sourceScriptContentSha256 -eq $stagedScriptContentSha256
$sourceConfigureScriptExists = Test-Path -LiteralPath $sourceConfigureScriptPath -PathType Leaf
$stagedConfigureScriptExists = Test-Path -LiteralPath $stagedConfigureScriptPath -PathType Leaf
$sourceConfigureScriptSha256 = if ($sourceConfigureScriptExists) {
    (Get-FileHash -LiteralPath $sourceConfigureScriptPath -Algorithm SHA256).Hash
} else { $null }
$currentConfigureScriptSha256 = if ($stagedConfigureScriptExists) {
    (Get-FileHash -LiteralPath $stagedConfigureScriptPath -Algorithm SHA256).Hash
} else { $null }
$configureScriptInSync = $sourceConfigureScriptExists -eq $stagedConfigureScriptExists -and
    (-not $sourceConfigureScriptExists -or
        $sourceConfigureScriptSha256 -eq $currentConfigureScriptSha256)
$deploymentState = $null
$deploymentStateError = $null
$deploymentStateFileExists = Test-Path -LiteralPath $deploymentStatePath -PathType Leaf
if ($deploymentStateFileExists) {
    try { $deploymentState = Read-Utf8Text -Path $deploymentStatePath | ConvertFrom-Json } catch {
        $deploymentStateError = $_.Exception.Message
    }
}
$deploymentStateCurrent = $false
$deploymentStateStructurallyValid = $false
$deploymentResumeTrusted = $false
$stagedDeploymentAuthenticated = $false
if ($deploymentState) {
    $deploymentProperties = @($deploymentState.PSObject.Properties.Name)
    $deploymentStateStructurallyValid =
        $deploymentProperties -contains 'schemaVersion' -and $deploymentState.schemaVersion -eq 1 -and
        $deploymentProperties -contains 'lab' -and $deploymentState.lab -eq $Name -and
        $deploymentProperties -contains 'sourceConfigSha256' -and
        $deploymentProperties -contains 'runtimeConfigSha256' -and
        $deploymentProperties -contains 'configureScriptSha256' -and
        $deploymentProperties -contains 'scriptContentSha256' -and
        $deploymentProperties -contains 'expectedVMs'
    $deploymentResumeTrusted =
        $deploymentStateStructurallyValid -and
        $deploymentProperties -contains 'sourceConfigSha256' -and $deploymentState.sourceConfigSha256 -eq $sourceConfigFileSha256 -and
        $deploymentProperties -contains 'runtimeConfigSha256' -and $deploymentState.runtimeConfigSha256 -eq $runConfigFileSha256 -and
        $deploymentProperties -contains 'expectedVMs' -and
        (@($deploymentState.expectedVMs | Sort-Object) -join '|') -eq (@($expectedRegisteredVMNames | Sort-Object) -join '|')
    $deploymentStateCurrent =
        $deploymentResumeTrusted -and
        $deploymentProperties -contains 'configureScriptSha256' -and $deploymentState.configureScriptSha256 -eq $currentConfigureScriptSha256 -and
        $deploymentProperties -contains 'scriptContentSha256' -and $deploymentState.scriptContentSha256 -eq $stagedScriptContentSha256 -and
        $scriptContentInSync
    # Session and Reset execute the staged scripts that were recorded when the
    # deployment completed. Keep those recovery paths available when only the
    # checked-in source has changed, while still rejecting config drift,
    # staged-script tampering, or a different expected VM set.
    $stagedDeploymentAuthenticated =
        $deploymentResumeTrusted -and
        $deploymentProperties -contains 'configureScriptSha256' -and
        $deploymentState.configureScriptSha256 -eq $currentConfigureScriptSha256 -and
        $deploymentProperties -contains 'scriptContentSha256' -and
        $deploymentState.scriptContentSha256 -eq $stagedScriptContentSha256
}

$deploymentAttempt = $null
$deploymentAttemptError = $null
$deploymentAttemptFileExists = Test-Path -LiteralPath $deploymentAttemptPath -PathType Leaf
if ($deploymentAttemptFileExists) {
    try { $deploymentAttempt = Read-Utf8Text -Path $deploymentAttemptPath | ConvertFrom-Json } catch {
        $deploymentAttemptError = $_.Exception.Message
    }
}
$deploymentAttemptCurrent = $false
$deploymentAttemptBaseCurrent = $false
$attemptProperties = @()
if ($deploymentAttempt) {
    $attemptProperties = @($deploymentAttempt.PSObject.Properties.Name)
    $deploymentAttemptBaseCurrent =
        $attemptProperties -contains 'schemaVersion' -and $deploymentAttempt.schemaVersion -eq 1 -and
        $attemptProperties -contains 'lab' -and $deploymentAttempt.lab -eq $Name -and
        $attemptProperties -contains 'sourceConfigSha256' -and $deploymentAttempt.sourceConfigSha256 -eq $sourceConfigFileSha256 -and
        $attemptProperties -contains 'runtimeConfigSha256' -and $deploymentAttempt.runtimeConfigSha256 -eq $runConfigFileSha256 -and
        $attemptProperties -contains 'deployScriptSha256' -and $deploymentAttempt.deployScriptSha256 -eq $currentDeployScriptSha256 -and
        $attemptProperties -contains 'expectedVMs' -and
        (@($deploymentAttempt.expectedVMs | Sort-Object) -join '|') -eq (@($expectedRegisteredVMNames | Sort-Object) -join '|')
    $deploymentAttemptCurrent =
        $deploymentAttemptBaseCurrent -and
        $attemptProperties -contains 'configureScriptSha256' -and $deploymentAttempt.configureScriptSha256 -eq $currentConfigureScriptSha256 -and
        $attemptProperties -contains 'scriptContentSha256' -and $deploymentAttempt.scriptContentSha256 -eq $stagedScriptContentSha256 -and
        $scriptContentInSync
}

$isAdministrator = Test-CurrentProcessAdministrator
$hyperVCommand = Get-Command -Name Get-VM -ErrorAction SilentlyContinue
$hyperVAvailable = $null -ne $hyperVCommand
$hyperVQueryAttempted = $false
$hyperVQueryError = $null
$hyperVQuerySkippedReason = $null
$matchingVMs = @()
if (-not $isAdministrator) {
    $hyperVQuerySkippedReason = 'Current process is not elevated.'
} elseif (-not $hyperVAvailable) {
    $hyperVQuerySkippedReason = 'The Hyper-V PowerShell module is unavailable.'
} else {
    $hyperVQueryAttempted = $true
    try {
        $matchingVMs = @(
            Get-VM -ErrorAction Stop |
                Where-Object { $_.Name -like ($prefix + '*') } |
                ForEach-Object {
                    [PSCustomObject]@{
                        Name   = $_.Name
                        State  = [string]$_.State
                        Status = [string]$_.Status
                        Uptime = $_.Uptime
                    }
                }
        )
    } catch {
        $hyperVQueryError = $_.Exception.Message
    }
}

$deploymentArtifactsComplete = $expectedDeploymentArtifactFolders.Count -gt 0 -and
    $missingDeploymentArtifactFolders.Count -eq 0
$liveVMsComplete = $false
if ($hyperVQueryAttempted -and -not $hyperVQueryError) {
    $matchingNames = @($matchingVMs | ForEach-Object { $_.Name })
    $liveVMsComplete = @($expectedRegisteredVMNames | Where-Object { $matchingNames -notcontains $_ }).Count -eq 0
}
$liveVMQuerySuccessful = $hyperVQueryAttempted -and -not $hyperVQueryError
$recordedDeployLogSha256 = if ($attemptProperties -contains 'deployLogSha256') {
    [string]$deploymentAttempt.deployLogSha256
} else { $null }
$recordedAttemptStartedAtUtc = if ($attemptProperties -contains 'startedAtUtc') {
    [string]$deploymentAttempt.startedAtUtc
} else { $null }
$deploymentAttemptInfrastructureReady =
    $deploymentAttemptBaseCurrent -and
    $deploymentArtifactsComplete -and
    $liveVMsComplete -and
    (Test-LabDeploymentTranscript -Path $deployLogPath `
        -StartedAtUtc $recordedAttemptStartedAtUtc `
        -ExpectedSha256 $recordedDeployLogSha256)
$deploymentRecorded = $deploymentStateCurrent -and $deploymentArtifactsComplete
$deploymentVerified = $deploymentRecorded -and $liveVMQuerySuccessful -and $liveVMsComplete
$deploymentVerificationState = if ($deploymentVerified) {
    'LiveVerified'
} elseif ($deploymentRecorded) {
    'RecordedUnverified'
} elseif ($deploymentStateFileExists -or $deploymentAttemptFileExists -or $deploymentArtifactFolders.Count) {
    'PartialOrStale'
} else {
    'NotPresent'
}

if (-not $runExists) {
    $nextAction = ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
} elseif ($dcHydrationStarted -and -not $hydratedDCArchiveExists) {
    $nextAction = if ($dcHydrationRecoveryComplete) {
        ".\tools\Lab.ps1 Purge $Name"
    } else {
        ".\tools\Lab.ps1 Recover $Name; .\tools\Lab.ps1 Purge $Name"
    }
} elseif ($credentialRequired -and -not $credentialReady) {
    if ($dcHydrationStarted) {
        $nextAction = ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Purge $Name; .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
    } else {
        $nextAction = ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
    }
} elseif ($preparationStateError -or ($preparationStateFileExists -and
        -not $preparationStateStructurallyValid)) {
    if ($configInSync -and $runtimeOverridesValid) {
        $nextAction = ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Purge $Name; .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
    } else {
        $nextAction = "Review or restore .run\labs\$Name\.lab-state.json; automatic cleanup cannot authenticate the stale runtime config"
    }
} elseif ($deploymentStateError -or ($deploymentStateFileExists -and
        -not $deploymentStateStructurallyValid)) {
    if (-not $scriptContentInSync) {
        $nextAction = if ($deploymentAttemptCurrent -or $deploymentAttemptInfrastructureReady) {
            ".\tools\Lab.ps1 Up $Name -MediaRoot .\ISOs -Incremental"
        } else {
            ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs -Refresh; .\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Deploy $Name"
        }
    } else {
        $nextAction = if ($deploymentAttemptCurrent -or $deploymentAttemptInfrastructureReady) {
            ".\tools\Lab.ps1 Deploy $Name -Incremental (or Cleanup for a clean redeployment)"
        } else {
            ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Deploy $Name"
        }
    }
} elseif (-not $configInSync) {
    if ($hydrationConfigInSync) {
        $nextAction = ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs -Refresh"
    } else {
        $nextAction = ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Purge $Name; .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
    }
} elseif (-not $scriptContentInSync) {
    if ($stagedDeploymentAuthenticated -and $liveVMQuerySuccessful -and $liveVMsComplete) {
        $nextAction = "Source changed after deployment; Session and Reset remain available. Use .\tools\Lab.ps1 Up $Name -MediaRoot .\ISOs -Incremental only when you intend to adopt the source changes."
    } elseif ($deploymentState -or $deploymentArtifactFolders.Count -or $matchingVMs.Count) {
        $nextAction = if ($deploymentResumeTrusted -or $deploymentAttemptCurrent -or
            $deploymentAttemptInfrastructureReady) {
            ".\tools\Lab.ps1 Up $Name -MediaRoot .\ISOs -Incremental"
        } else {
            ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs -Refresh; .\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Deploy $Name"
        }
    } else {
        $nextAction = ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs -Refresh"
    }
} elseif (-not $hydratedDCArchiveExists -or -not $deployScriptExists) {
    $nextAction = ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
} elseif ($missingParentVHDs.Count) {
    $nextAction = ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
} elseif ($preparationStateFileExists -and -not $preparationStateCurrent) {
    $nextAction = ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Purge $Name; then review shared-parent provenance and Prepare again"
} elseif (-not $runtimeOverridesValid -or -not $preparationState) {
    $nextAction = ".\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
} elseif ($deploymentVerified) {
    $nextAction = ".\tools\Lab.ps1 Test $Name (or Cleanup for a clean redeployment)"
} elseif ($deploymentRecorded -and -not $liveVMQuerySuccessful) {
    $nextAction = ".\tools\Lab.ps1 Status $Name from an elevated PowerShell with Hyper-V available to verify live VMs"
} elseif ($matchingVMs.Count -or $deploymentArtifactFolders.Count -or $deploymentState -or $deploymentAttemptFileExists) {
    if ($deploymentResumeTrusted -or $deploymentAttemptCurrent -or
        $deploymentAttemptInfrastructureReady) {
        $nextAction = ".\tools\Lab.ps1 Deploy $Name -Incremental (or Cleanup for a clean redeployment)"
    } else {
        $nextAction = ".\tools\Lab.ps1 Cleanup $Name; .\tools\Lab.ps1 Deploy $Name"
    }
} else {
    $nextAction = ".\tools\Lab.ps1 Deploy $Name"
}

[PSCustomObject]@{
    Name                             = $Name
    Prefix                           = $prefix
    RepoRoot                         = $repoRoot
    SourceDirectory                  = $sourceDirectory
    RunDirectory                     = $runDirectory
    SourceConfigPath                 = $sourceConfigPath
    RunConfigPath                    = $runConfigPath
    MediaManifestPath                = $mediaManifestPath
    SourceScriptsDirectory           = $sourceScriptsDirectory
    StagedScriptsDirectory           = $stagedScriptsDirectory
    SourceConfigureScriptPath        = $sourceConfigureScriptPath
    StagedConfigureScriptPath        = $stagedConfigureScriptPath
    ParentDisksPath                  = $parentDisksPath
    ParentDiskLookupPath             = $parentDiskLookupPath
    SharedParentDisksPath            = $sharedParentDisksPath
    DeployScriptPath                 = $deployScriptPath
    HydratedDCArchivePath            = $hydratedDCArchivePath
    ExpectedVMNames                  = $expectedVMNames
    ExpectedRegisteredVMNames        = $expectedRegisteredVMNames
    ExpectedParentVHDs               = $expectedParentVHDs
    MediaSchemaVersion               = $mediaManifest.schemaVersion
    MediaManifestLab                 = $mediaManifest.lab
    MediaFiles                       = $mediaFiles
    Media                            = $mediaEntries
    RunExists                        = $runExists
    RunConfigExists                  = $runConfigExists
    CredentialRequired              = $credentialRequired
    CredentialEnvironmentVariable   = $credentialEnvironmentVariable
    CredentialPath                  = $credentialPath
    CredentialReady                 = $credentialReady
    CredentialError                 = $credentialError
    DeployScriptExists               = $deployScriptExists
    HydratedDCArchiveExists          = $hydratedDCArchiveExists
    DCHydrationStarted               = $dcHydrationStarted
    DCHydrationRecoveryComplete      = $dcHydrationRecoveryComplete
    ParentDisksDirectoryExists       = $parentDisksDirectoryExists
    MissingParentVHDs                = $missingParentVHDs
    ParentDisksReady                 = $missingParentVHDs.Count -eq 0
    SourceConfigSha256               = $sourceConfigSha256
    RunConfigSha256                  = $runConfigSha256
    SourceConfigFileSha256           = $sourceConfigFileSha256
    RunConfigFileSha256              = $runConfigFileSha256
    ConfigInSync                     = $configInSync
    SourceConfigureScriptExists      = $sourceConfigureScriptExists
    StagedConfigureScriptExists      = $stagedConfigureScriptExists
    SourceConfigureScriptSha256      = $sourceConfigureScriptSha256
    StagedConfigureScriptSha256      = $currentConfigureScriptSha256
    ConfigureScriptInSync            = $configureScriptInSync
    SourceScriptContentSha256        = $sourceScriptContentSha256
    StagedScriptContentSha256        = $stagedScriptContentSha256
    ScriptContentInSync              = $scriptContentInSync
    HydrationConfigInSync            = $hydrationConfigInSync
    RuntimeOverridesPresent          = $runtimeOverridesPresent
    RuntimeOverridesValid            = $runtimeOverridesValid
    RuntimeConfigAuthenticated       = $runtimeConfigAuthenticated
    PreparationStatePath             = $preparationStatePath
    PreparationStateFileExists       = $preparationStateFileExists
    PreparationStateExists           = $null -ne $preparationState
    PreparationStateStructurallyValid = $preparationStateStructurallyValid
    PreparationStateCurrent          = $preparationStateCurrent
    PreparationStateError            = $preparationStateError
    PreparationProvenance             = $preparationProvenance
    RuntimeProvenanceValid            = $runtimeProvenanceValid
    Prepared                         = $deployScriptExists -and $hydratedDCArchiveExists -and
        $configInSync -and $scriptContentInSync
    LifecycleReady                    = $deployScriptExists -and $hydratedDCArchiveExists -and
        $missingParentVHDs.Count -eq 0 -and $configInSync -and $runtimeOverridesValid -and
        $scriptContentInSync -and $preparationStateCurrent -and $credentialReady
    DCArtifactDirectoryExists        = Test-Path -LiteralPath $dcArtifactDirectory -PathType Container
    VMArtifactRootExists             = Test-Path -LiteralPath $vmArtifactRoot -PathType Container
    ExpectedDeploymentArtifactFolders = $expectedDeploymentArtifactFolders
    DeploymentArtifactFolders        = $deploymentArtifactFolders
    MissingDeploymentArtifactFolders = $missingDeploymentArtifactFolders
    DeploymentArtifactsPresent       = $deploymentArtifactFolders.Count -gt 0
    DeploymentArtifacts              = $deploymentArtifactFolders.Count -gt 0
    DeploymentArtifactsComplete      = $deploymentArtifactsComplete
    DeploymentStatePath              = $deploymentStatePath
    DeploymentAttemptPath            = $deploymentAttemptPath
    DeploymentStateFileExists        = $deploymentStateFileExists
    DeploymentStateExists            = $null -ne $deploymentState
    DeploymentStateStructurallyValid = $deploymentStateStructurallyValid
    DeploymentStateCurrent           = $deploymentStateCurrent
    StagedDeploymentAuthenticated    = $stagedDeploymentAuthenticated
    DeploymentResumeTrusted          = $deploymentResumeTrusted
    DeploymentStateError             = $deploymentStateError
    DeploymentAttemptFileExists      = $deploymentAttemptFileExists
    DeploymentAttemptBaseCurrent     = $deploymentAttemptBaseCurrent
    DeploymentAttemptCurrent         = $deploymentAttemptCurrent
    DeploymentAttemptInfrastructureReady = $deploymentAttemptInfrastructureReady
    DeploymentAttemptError           = $deploymentAttemptError
    DeploymentRecorded               = $deploymentRecorded
    DeploymentVerificationState      = $deploymentVerificationState
    LiveVMQuerySuccessful            = $liveVMQuerySuccessful
    LiveVMsComplete                   = $liveVMsComplete
    DeploymentVerified               = $deploymentVerified
    Deployed                         = $deploymentVerified
    IsAdministrator                  = $isAdministrator
    HyperVAvailable                  = $hyperVAvailable
    HyperVQueryAttempted             = $hyperVQueryAttempted
    HyperVQuerySkippedReason         = $hyperVQuerySkippedReason
    HyperVQueryError                 = $hyperVQueryError
    MatchingVMs                      = $matchingVMs
    VMStates                         = $matchingVMs
    MatchingVMCount                  = $matchingVMs.Count
    MissingParentDisks               = $missingParentVHDs
    NextAction                       = $nextAction
}
