<#
.SYNOPSIS
    Deploy a prepared lab without changing directories.

.DESCRIPTION
    Verifies preparation artifacts, parent disks, and configuration freshness,
    then invokes the pinned MSLab Deploy.ps1 in an isolated child process.
    A deployed lab is a no-op unless -Incremental is supplied. Incremental
    deployment is accepted only when lifecycle evidence proves that the
    existing topology is the expected deployment; it then resumes the
    lab-owned configuration hook without redeploying the VMs.

    Run Lab.ps1 Up rather than calling this script directly when source hooks
    changed, because Up restages current LabContent before this verification.
    Do not use incremental mode to adopt manually repaired guests.

.PARAMETER Incremental
    Resume the configuration hook on a lifecycle-verified existing deployment.
    Remote authentication by the hook is not itself proof that the guest token
    has the authorization required by that hook.
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })]
    [string]$Name,
    [switch]$Incremental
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
$deployScript = Join-Path $runDir 'Deploy.ps1'
$dcArchive = Join-Path $runDir 'LAB\DC\Virtual Machines.zip'
$preparationStatePath = Join-Path $runDir '.lab-state.json'
$overrideMarker = '# BEGIN microsoft-labs runtime overrides'

& (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name

$sourceDefinition = & { param($Path) . $Path; $LabConfig } $sourceConfig
$credentialEnvironment = Get-LabCredentialEnvironment -LabConfig $sourceDefinition `
    -RunDirectory $runDir -RequireCredential

foreach ($required in $sourceConfig, $manifestPath, $runtimeConfig, $deployScript, $dcArchive, $preparationStatePath) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        throw "Lab '$Name' is not prepared; required artifact is missing: $required. Run .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
    }
}
if ((Get-Item -LiteralPath $dcArchive).Length -le 0) {
    throw "Lab '$Name' is not prepared; the hydrated domain-controller archive is empty: $dcArchive. Run .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs"
}
Assert-PinnedMSLabScriptSet -RepoRoot $repoRoot -ToolsRoot $PSScriptRoot -RunDirectory $runDir -ScriptMap ([ordered]@{
    'Deploy.ps1' = '3_Deploy.ps1'
    '0_Shared.ps1' = '0_Shared.ps1'
    '0_DCHydrate.ps1' = '0_DCHydrate.ps1'
})

$runtimeText = Read-Utf8Text -Path $runtimeConfig
$markerIndex = $runtimeText.IndexOf($overrideMarker, [StringComparison]::Ordinal)
if ($markerIndex -lt 0) {
    throw "Lab '$Name' was prepared outside the lifecycle runner. Run Prepare once to validate media and add noninteractive runtime settings."
}
if (-not (Test-LabRuntimeOverrides -ConfigText $runtimeText)) {
    throw "Runtime overrides are incomplete or modified. Run Prepare again before deploying."
}
$baseRuntimeText = $runtimeText.Substring(0, $markerIndex).TrimEnd("`r", "`n")
$sourceText = (Read-Utf8Text -Path $sourceConfig).TrimEnd("`r", "`n")
if ($sourceText -cne $baseRuntimeText) {
    throw "LabConfig.ps1 changed after preparation. Cleanup and rebuild the prepared run before deploying."
}

try { $preparationState = Read-Utf8Text -Path $preparationStatePath | ConvertFrom-Json } catch {
    throw "Preparation state is unreadable: $preparationStatePath. $($_.Exception.Message)"
}
$stateProperties = @($preparationState.PSObject.Properties.Name)
foreach ($requiredProperty in 'schemaVersion', 'lab', 'sourceConfigSha256', 'mediaManifestSha256',
    'mslabVersion', 'mslabSha256', 'runtimeConfigSha256', 'deployScriptSha256', 'parentDisks',
    'preparationProvenance', 'parentRecipeMetadata') {
    if ($stateProperties -notcontains $requiredProperty) {
        throw "Preparation state is missing '$requiredProperty'. Run Prepare again before deploying."
    }
}
$currentConfigHash = (Get-FileHash -LiteralPath $sourceConfig -Algorithm SHA256).Hash
$currentManifestHash = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
$currentMSLabVersion = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.version')
$currentMSLabChecksum = Read-ManifestValue -Path (Join-Path $PSScriptRoot 'mslab.sha256')
$currentRuntimeConfigHash = (Get-FileHash -LiteralPath $runtimeConfig -Algorithm SHA256).Hash
$currentDeployScriptHash = (Get-FileHash -LiteralPath $deployScript -Algorithm SHA256).Hash
if ($preparationState.schemaVersion -ne 1 -or $preparationState.lab -ne $Name -or
    $preparationState.preparationProvenance -notin @('created', 'adopted') -or
    $preparationState.sourceConfigSha256 -ne $currentConfigHash -or
    $preparationState.mediaManifestSha256 -ne $currentManifestHash -or
    $preparationState.mslabVersion -ne $currentMSLabVersion -or
    $preparationState.mslabSha256 -ne $currentMSLabChecksum -or
    $preparationState.runtimeConfigSha256 -ne $currentRuntimeConfigHash -or
    $preparationState.deployScriptSha256 -ne $currentDeployScriptHash) {
    throw "Lab source, media manifest, or MSLab pin changed after preparation. Run Status and prepare a current run before deploying."
}

$LabConfig = Invoke-WithEnvironmentVariables -EnvironmentVariables $credentialEnvironment -ScriptBlock {
    param($Path)
    . $Path
    $LabConfig
} -ArgumentList @($runtimeConfig)
$parentDiskDir = Join-Path $runDir 'ParentDisks'
$expectedParents = @($LabConfig.VMs | ForEach-Object { $_.ParentVHD } | Where-Object { $_ } | Select-Object -Unique)
if ((@($preparationState.parentDisks | Sort-Object) -join '|') -ne
    (@($expectedParents | Sort-Object) -join '|')) {
    throw 'Preparation state does not match the parent disks required by LabConfig.ps1. Run Prepare again.'
}
$missingParents = @($expectedParents | Where-Object {
    $path = Join-Path $parentDiskDir $_
    -not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -le 0
})
if ($missingParents.Count) { throw "Required parent disks are missing: $($missingParents -join ', ')" }

$manifest = Read-Utf8Text -Path $manifestPath | ConvertFrom-Json
$supportManifestEntries = @($manifest.media | Where-Object {
    $_.PSObject.Properties.Name -contains 'role' -and $_.role -eq 'support'
})
$currentSupportMedia = @(Get-AuthenticatedLabSupportMedia -Manifest $manifest -RunDirectory $runDir)
$recordedSupportMedia = @()
if ($stateProperties -contains 'supportMedia') {
    if ($null -eq $preparationState.supportMedia) {
        throw "Preparation state has an invalid supportMedia record. Run Prepare again before deploying."
    }
    $recordedSupportMedia = @($preparationState.supportMedia)
    foreach ($record in $recordedSupportMedia) {
        if ($null -eq $record) {
            throw "Preparation state has an invalid supportMedia record. Run Prepare again before deploying."
        }
        $recordProperties = @($record.PSObject.Properties.Name)
        if ($recordProperties -notcontains 'fileName' -or $recordProperties -notcontains 'sha256' -or
            [string]$record.sha256 -notmatch '^[a-fA-F0-9]{64}$') {
            throw "Preparation state has an invalid supportMedia record. Run Prepare again before deploying."
        }
    }
} elseif ($supportManifestEntries.Count) {
    throw "Preparation state does not authenticate the staged support media. Run Prepare again before deploying."
}
$currentSupportKey = @($currentSupportMedia |
    Sort-Object { [string]$_.fileName } | ForEach-Object {
    '{0}={1}' -f $_.fileName, ([string]$_.sha256).ToLowerInvariant()
}) -join '|'
$recordedSupportKey = @($recordedSupportMedia |
    Sort-Object { [string]$_.fileName } | ForEach-Object {
    '{0}={1}' -f $_.fileName, ([string]$_.sha256).ToLowerInvariant()
}) -join '|'
if ($currentSupportKey -cne $recordedSupportKey) {
    throw "Staged support media does not match preparation state. Run Prepare again before deploying."
}
$currentRecipeMetadata = @(
    foreach ($media in @($manifest.media)) {
        $metadataNames = @()
        if ($media.PSObject.Properties.Name -contains 'providesParentDisks') {
            $metadataNames += @($media.providesParentDisks)
        }
        if ($media.PSObject.Properties.Name -contains 'parentDisk' -and $null -ne $media.parentDisk) {
            $metadataNames += [string]$media.parentDisk.fileName
        }
        foreach ($metadataName in $metadataNames) {
            $metadataPath = Join-Path (Join-Path $parentDiskDir '.metadata') ([string]$metadataName + '.json')
            if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
                throw "Parent-disk provenance record is missing: $metadataPath"
            }
            [PSCustomObject]@{
                fileName = [string]$metadataName
                sha256 = (Get-FileHash -LiteralPath $metadataPath -Algorithm SHA256).Hash
            }
        }
    }
)
$currentRecipeKey = @($currentRecipeMetadata | Sort-Object fileName | ForEach-Object {
    '{0}={1}' -f $_.fileName, $_.sha256
}) -join '|'
$recordedRecipeKey = @($preparationState.parentRecipeMetadata | Sort-Object fileName | ForEach-Object {
    '{0}={1}' -f $_.fileName, $_.sha256
}) -join '|'
if ($currentRecipeKey -ne $recordedRecipeKey) {
    throw 'Parent-disk recipe provenance changed after preparation. Run Status and Prepare before deploying.'
}

$expectedVmFolders = @($LabConfig.VMs | ForEach-Object {
    Join-Path (Join-Path $runDir 'LAB\VMs') ($LabConfig.Prefix + $_.VMName)
})
$presentVmFolders = @($expectedVmFolders | Where-Object { Test-Path -LiteralPath $_ -PathType Container })
$expectedVmNames = @($LabConfig.Prefix + 'DC') + @($LabConfig.VMs | ForEach-Object { $LabConfig.Prefix + $_.VMName })
$sourceScriptsDirectory = Join-Path $labSource 'scripts'
$stagedScriptsDirectory = Join-Path $runDir 'LabContent\scripts'
$sourceScriptContentHash = Get-DirectoryContentSha256 -Path $sourceScriptsDirectory
$stagedScriptContentHash = Get-DirectoryContentSha256 -Path $stagedScriptsDirectory
if ($sourceScriptContentHash -ne $stagedScriptContentHash) {
    throw "Lab-owned scripts changed after preparation. Run .\tools\Lab.ps1 Up $Name -MediaRoot .\ISOs -Incremental to restage them and safely resume."
}
$sourceConfigureScript = Join-Path $labSource 'scripts\Configure.ps1'
$configureScript = Join-Path $runDir 'LabContent\scripts\Configure.ps1'
$sourceConfigureScriptHash = if (Test-Path -LiteralPath $sourceConfigureScript -PathType Leaf) {
    (Get-FileHash -LiteralPath $sourceConfigureScript -Algorithm SHA256).Hash
} else { $null }
$configureScriptHash = if (Test-Path -LiteralPath $configureScript -PathType Leaf) {
    (Get-FileHash -LiteralPath $configureScript -Algorithm SHA256).Hash
} else { $null }
if ($sourceConfigureScriptHash -ne $configureScriptHash) {
    throw "The lab-owned Configure.ps1 changed after preparation. Run .\tools\Lab.ps1 Up $Name -MediaRoot .\ISOs -Incremental to restage it and safely resume."
}
$deploymentStatePath = Join-Path $runDir '.lab-deployment.json'
$deploymentAttemptPath = Join-Path $runDir '.lab-deployment-attempt.json'
$deploymentStateCurrent = $false
$deploymentResumeTrusted = $false
if (Test-Path -LiteralPath $deploymentStatePath -PathType Leaf) {
    try { $recordedDeployment = Read-Utf8Text -Path $deploymentStatePath | ConvertFrom-Json } catch {
        if (-not $Incremental) {
            throw "Deployment state is unreadable: $deploymentStatePath. Cleanup is required unless a current lifecycle deployment-attempt record exists. $($_.Exception.Message)"
        }
        Write-Warning "Ignoring unreadable deployment state during explicit incremental recovery: $deploymentStatePath"
        $recordedDeployment = $null
    }
    if ($recordedDeployment) {
        $deploymentProperties = @($recordedDeployment.PSObject.Properties.Name)
        $deploymentResumeTrusted =
            $deploymentProperties -contains 'schemaVersion' -and $recordedDeployment.schemaVersion -eq 1 -and
            $deploymentProperties -contains 'lab' -and $recordedDeployment.lab -eq $Name -and
            $deploymentProperties -contains 'sourceConfigSha256' -and $recordedDeployment.sourceConfigSha256 -eq $currentConfigHash -and
            $deploymentProperties -contains 'runtimeConfigSha256' -and $recordedDeployment.runtimeConfigSha256 -eq $currentRuntimeConfigHash -and
            $deploymentProperties -contains 'expectedVMs' -and
            (@($recordedDeployment.expectedVMs | Sort-Object) -join '|') -eq (@($expectedVmNames | Sort-Object) -join '|')
        $deploymentStateCurrent =
            $deploymentResumeTrusted -and
            $deploymentProperties -contains 'configureScriptSha256' -and $recordedDeployment.configureScriptSha256 -eq $configureScriptHash -and
            $deploymentProperties -contains 'scriptContentSha256' -and $recordedDeployment.scriptContentSha256 -eq $stagedScriptContentHash
    }
}

$deploymentAttemptBaseCurrent = $false
$recordedAttempt = $null
$attemptProperties = @()
if (Test-Path -LiteralPath $deploymentAttemptPath -PathType Leaf) {
    try { $recordedAttempt = Read-Utf8Text -Path $deploymentAttemptPath | ConvertFrom-Json } catch {
        $recordedAttempt = $null
        Write-Warning "Deployment-attempt state is unreadable and cannot authorize an incremental resume: $deploymentAttemptPath"
    }
    if ($recordedAttempt) {
        $attemptProperties = @($recordedAttempt.PSObject.Properties.Name)
        $deploymentAttemptBaseCurrent =
            $attemptProperties -contains 'schemaVersion' -and $recordedAttempt.schemaVersion -eq 1 -and
            $attemptProperties -contains 'lab' -and $recordedAttempt.lab -eq $Name -and
            $attemptProperties -contains 'sourceConfigSha256' -and $recordedAttempt.sourceConfigSha256 -eq $currentConfigHash -and
            $attemptProperties -contains 'runtimeConfigSha256' -and $recordedAttempt.runtimeConfigSha256 -eq $currentRuntimeConfigHash -and
            $attemptProperties -contains 'deployScriptSha256' -and $recordedAttempt.deployScriptSha256 -eq $currentDeployScriptHash -and
            $attemptProperties -contains 'expectedVMs' -and
            (@($recordedAttempt.expectedVMs | Sort-Object) -join '|') -eq (@($expectedVmNames | Sort-Object) -join '|')
    }
}

if (-not $WhatIfPreference) { Assert-Administrator -Operation 'Lab deployment' }
$registeredVmNames = @()
if (-not $WhatIfPreference) {
    if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
        throw 'The Hyper-V PowerShell module is unavailable.'
    }
    $registeredVmNames = @(Get-VM -ErrorAction Stop |
        Where-Object { $expectedVmNames -contains $_.Name } |
        ForEach-Object { [string]$_.Name })
}
$artifactsComplete = -not $expectedVmFolders.Count -or $presentVmFolders.Count -eq $expectedVmFolders.Count
$vmsComplete = $WhatIfPreference -or $registeredVmNames.Count -eq $expectedVmNames.Count
$deployLog = Join-Path $runDir 'Deploy.log'
$recordedDeployLogSha256 = if ($attemptProperties -contains 'deployLogSha256') {
    [string]$recordedAttempt.deployLogSha256
} else { $null }
$recordedAttemptStartedAtUtc = if ($attemptProperties -contains 'startedAtUtc') {
    [string]$recordedAttempt.startedAtUtc
} else { $null }
$deploymentAttemptInfrastructureReady =
    $deploymentAttemptBaseCurrent -and
    $artifactsComplete -and
    $vmsComplete -and
    (Test-LabDeploymentTranscript -Path $deployLog `
        -StartedAtUtc $recordedAttemptStartedAtUtc `
        -ExpectedSha256 $recordedDeployLogSha256)
$configureOnlyResume =
    $Incremental -and
    $artifactsComplete -and
    $vmsComplete -and
    ($deploymentResumeTrusted -or $deploymentAttemptInfrastructureReady)

if ($deploymentStateCurrent -and $artifactsComplete -and $vmsComplete -and -not $Incremental) {
    Write-Host "Lab '$Name' is already deployed and configured; nothing to do." -ForegroundColor Green
    Write-Host ("Use .\tools\Lab.ps1 Test {0}, or Cleanup before a clean redeployment." -f $Name) -ForegroundColor Cyan
    return
}
$hasPartialState = $presentVmFolders.Count -or $registeredVmNames.Count -or
    (Test-Path -LiteralPath $deploymentStatePath -PathType Leaf) -or
    (Test-Path -LiteralPath $deploymentAttemptPath -PathType Leaf)
if ($hasPartialState -and -not $Incremental) {
    throw "Lab '$Name' has existing deployment state. Use Cleanup for a clean deployment; use Deploy -Incremental only when Status identifies a trusted lifecycle resume."
}
if ($hasPartialState -and $Incremental -and
    -not ($deploymentResumeTrusted -or $deploymentAttemptBaseCurrent)) {
    throw "Lab '$Name' has legacy or unverified deployment artifacts with no current lifecycle resume record. Cleanup is required before deployment."
}
if ($Incremental -and $deploymentAttemptBaseCurrent -and
    $artifactsComplete -and $vmsComplete -and
    -not ($deploymentResumeTrusted -or $deploymentAttemptInfrastructureReady)) {
    throw "The existing VM deployment is complete, but its MSLab success transcript cannot be authenticated. No deployment action was taken; inspect $deployLog before choosing Cleanup."
}

$deploymentAction = if ($configureOnlyResume) {
    'Resume lab-owned configuration on the existing Hyper-V virtual machines'
} else {
    'Deploy Hyper-V lab virtual machines and switches'
}
if (-not $PSCmdlet.ShouldProcess($Name, $deploymentAction)) { return }

$attemptStartedAtUtc = if ($configureOnlyResume -and $recordedAttemptStartedAtUtc) {
    $recordedAttemptStartedAtUtc
} else {
    [DateTime]::UtcNow.ToString('o')
}
$deploymentAttempt = [ordered]@{
    schemaVersion = 1
    lab = $Name
    startedAtUtc = $attemptStartedAtUtc
    sourceConfigSha256 = $currentConfigHash.ToLowerInvariant()
    runtimeConfigSha256 = $currentRuntimeConfigHash.ToLowerInvariant()
    deployScriptSha256 = $currentDeployScriptHash.ToLowerInvariant()
    configureScriptSha256 = $configureScriptHash
    scriptContentSha256 = $stagedScriptContentHash
    expectedVMs = $expectedVmNames
}

if ($configureOnlyResume) {
    Write-Host "Existing VM deployment verified; resuming configuration for '$Name'." -ForegroundColor Cyan
    if ($deploymentAttemptInfrastructureReady) {
        if (-not (Test-LabDeploymentTranscript -Path $deployLog `
                -StartedAtUtc $recordedAttemptStartedAtUtc `
                -ExpectedSha256 $recordedDeployLogSha256)) {
            throw "The verified MSLab deployment transcript changed before configuration resumed: $deployLog"
        }
        $deploymentAttempt['infrastructureCompletedAtUtc'] =
            (Get-Item -LiteralPath $deployLog).LastWriteTimeUtc.ToString('o')
        $deploymentAttempt['deployLogSha256'] =
            (Get-FileHash -LiteralPath $deployLog -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    Write-Utf8Text -Path $deploymentAttemptPath `
        -Content (($deploymentAttempt | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
} else {
    Write-Host "Deploying '$Name' from $runDir" -ForegroundColor Cyan
    Write-Utf8Text -Path $deploymentAttemptPath `
        -Content (($deploymentAttempt | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
    if (Test-Path -LiteralPath $deployLog -PathType Leaf) {
        $archiveName = 'Deploy.{0}.log' -f [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ')
        Move-Item -LiteralPath $deployLog -Destination (Join-Path $runDir $archiveName)
    }
    Invoke-WindowsPowerShellFile -Path $deployScript -EnvironmentVariables $credentialEnvironment

    if (-not (Test-LabDeploymentTranscript -Path $deployLog `
            -StartedAtUtc $attemptStartedAtUtc -ExpectedSha256 $null)) {
        throw "MSLab did not create a fresh successful deployment transcript: $deployLog"
    }
}

$missingVmFolders = @($expectedVmFolders | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Container) })
if ($missingVmFolders.Count) {
    throw "Deployment returned without creating expected VM artifacts: $($missingVmFolders -join ', ')"
}

$currentRegisteredVMNames = @(Get-VM -ErrorAction Stop | ForEach-Object { [string]$_.Name })
$missingRegisteredVMs = @($expectedVmNames | Where-Object {
    $currentRegisteredVMNames -notcontains $_
})
if ($missingRegisteredVMs.Count) {
    throw "Deployment returned without registering expected Hyper-V VMs: $($missingRegisteredVMs -join ', ')"
}

if (-not $configureOnlyResume) {
    $deploymentAttempt['infrastructureCompletedAtUtc'] = [DateTime]::UtcNow.ToString('o')
    $deploymentAttempt['deployLogSha256'] =
        (Get-FileHash -LiteralPath $deployLog -Algorithm SHA256).Hash.ToLowerInvariant()
    Write-Utf8Text -Path $deploymentAttemptPath `
        -Content (($deploymentAttempt | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
}

if (Test-Path -LiteralPath $configureScript -PathType Leaf) {
    Write-Host "Running lab-owned configuration hook..." -ForegroundColor Cyan
    Invoke-WindowsPowerShellFile -Path $configureScript -ArgumentList @('-RunPath', $runDir) `
        -EnvironmentVariables $credentialEnvironment
}

$deploymentState = [ordered]@{
    schemaVersion = 1
    lab = $Name
    deployedAtUtc = [DateTime]::UtcNow.ToString('o')
    sourceConfigSha256 = (Get-FileHash -LiteralPath $sourceConfig -Algorithm SHA256).Hash.ToLowerInvariant()
    runtimeConfigSha256 = (Get-FileHash -LiteralPath $runtimeConfig -Algorithm SHA256).Hash.ToLowerInvariant()
    configureScriptSha256 = $configureScriptHash
    scriptContentSha256 = $stagedScriptContentHash
    expectedVMs = $expectedVmNames
}
Write-Utf8Text -Path $deploymentStatePath `
    -Content (($deploymentState | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
Remove-Item -LiteralPath $deploymentAttemptPath -Force -ErrorAction SilentlyContinue

Write-Host "Lab '$Name' deployed successfully." -ForegroundColor Green
Write-Host ("Next: .\tools\Lab.ps1 Test {0}" -f $Name) -ForegroundColor Cyan
