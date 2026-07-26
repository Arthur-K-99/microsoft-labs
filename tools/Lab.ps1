<#
.SYNOPSIS
    Friendly front door for the Microsoft Labs lifecycle.

.DESCRIPTION
    Inspects, prepares, deploys, tests, opens learner sessions, resets,
    tears down, and purges one lab while keeping all everyday commands at the
    repository root. Cleanup removes
    Hyper-V resources but retains the prepared run for quick redeployment.
    Purge is the explicit from-scratch reset: deployed labs require Cleanup
    first, and Purge then deletes the disposable run folder without rebuilding
    it. A linked shared parent-disk store is preserved. Purge, including its
    -WhatIf safety preview, requires elevated PowerShell so Hyper-V can be
    checked before any deletion is offered.

    Up runs preparation first, so current lab-owned scripts and tests are
    restaged before deployment or a trusted incremental configuration resume.
    A failed configuration hook should normally be corrected in source and
    resumed with Up -Incremental, not repaired manually inside a guest.
    Test performs source/media validation and then runs the lab-owned runtime
    acceptance hook when one exists.

.PARAMETER Action
    Lifecycle operation to perform. Recover safely removes temporary Hyper-V
    resources from an interrupted DC hydration. Use Cleanup before Purge
    whenever deployment records, VM artifacts, or matching Hyper-V resources
    exist.

.PARAMETER Name
    Lab folder name under labs\ (for example, 02-win11-domain-client).

.PARAMETER Credential
    Optional advanced override for Prepare or Up when a lab declares
    CredentialEnvironmentVariable. By default, the runner generates a strong
    random credential, stores it as current-user DPAPI CLIXML in the disposable
    run directory, and silently reuses it.

.PARAMETER Incremental
    Resume only a lifecycle-verified existing deployment. With Up, preparation
    first restages current LabContent. This is the normal recovery for a
    configuration-hook failure after VM deployment; it is not permission to
    adopt manually changed or unverified VMs.

.PARAMETER DeleteIsolatedParentDisks
    Permit Purge to delete ParentDisks when it is a normal run-local directory
    instead of a link to the shared store. This switch never bypasses the
    deployment-safety checks or the default confirmation. Use -WhatIf to
    preview, or -Confirm:$false for an intentional noninteractive purge.

.EXAMPLE
    .\tools\Lab.ps1 Status 02-win11-domain-client
.EXAMPLE
    .\tools\Lab.ps1 Up 02-win11-domain-client -MediaRoot .\ISOs
.EXAMPLE
    .\tools\Lab.ps1 Up 03-ad-security-baseline -MediaRoot .\ISOs -Incremental
.EXAMPLE
    .\tools\Lab.ps1 Session 03-ad-security-baseline
.EXAMPLE
    .\tools\Lab.ps1 Reset 03-ad-security-baseline
.EXAMPLE
    .\tools\Lab.ps1 Cleanup 02-win11-domain-client
.EXAMPLE
    .\tools\Lab.ps1 Recover 03-ad-security-baseline
.EXAMPLE
    .\tools\Lab.ps1 Purge 02-win11-domain-client
.EXAMPLE
    .\tools\Lab.ps1 Purge 02-win11-domain-client -WhatIf
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory, Position = 0)]
    [ValidateSet('Status', 'Prepare', 'Deploy', 'Up', 'Test', 'Session', 'Reset', 'Cleanup', 'Recover', 'Purge')]
    [string]$Action,
    [Parameter(Mandatory, Position = 1)]
    [ValidateScript({ $_ -cmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$' })]
    [string]$Name,
    [string]$MediaRoot,
    [Management.Automation.PSCredential]$Credential,
    [switch]$Refresh,
    [switch]$Incremental,
    [switch]$DeleteIsolatedParentDisks,
    [switch]$PassThru
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Common.ps1')

$repoRoot = Split-Path -Parent $PSScriptRoot
$mediaRootWasSpecified = $PSBoundParameters.ContainsKey('MediaRoot')
if (-not $MediaRoot) { $MediaRoot = Join-Path $repoRoot 'ISOs' }
if ($Refresh -and $Action -notin @('Prepare', 'Up')) { throw '-Refresh is valid only with Prepare or Up.' }
if ($Incremental -and $Action -notin @('Deploy', 'Up')) { throw '-Incremental is valid only with Deploy or Up.' }
if ($DeleteIsolatedParentDisks -and $Action -ne 'Purge') {
    throw '-DeleteIsolatedParentDisks is valid only with Purge.'
}
if ($PassThru -and $Action -ne 'Status') { throw '-PassThru is valid only with Status.' }
if ($PSBoundParameters.ContainsKey('Credential') -and $Action -notin @('Prepare', 'Up')) {
    throw '-Credential is valid only with Prepare or Up.'
}
if ($mediaRootWasSpecified -and $Action -notin @('Prepare', 'Up', 'Test')) {
    throw '-MediaRoot is valid only with Prepare, Up, or Test.'
}

function Show-LabStatus {
    param([Parameter(Mandatory)]$Status)

    $readyText = if ($Status.LifecycleReady) { 'yes' } else { 'no' }
    $deployedText = switch ($Status.DeploymentVerificationState) {
        'LiveVerified'      { 'yes (live verified)' }
        'RecordedUnverified' { 'recorded (live unverified)' }
        'PartialOrStale'    {
            if ($Status.StagedDeploymentAuthenticated -and
                $Status.LiveVMQuerySuccessful -and $Status.LiveVMsComplete) {
                'yes (live; authenticated staged scripts, source changed)'
            } else {
                'partial or stale'
            }
        }
        default             { 'no' }
    }
    Write-Host "Lab:       $($Status.Name)" -ForegroundColor Cyan
    Write-Host "Built:     $($Status.RunExists)"
    Write-Host "Prepared:  $readyText"
    Write-Host "Deployed:  $deployedText"
    Write-Host "Config:    $(if ($Status.ConfigInSync) { 'in sync' } else { 'changed or unavailable' })"
    if ($Status.CredentialRequired) {
        $credentialText = if ($Status.CredentialReady) {
            'protected and readable'
        } elseif ($Status.DCHydrationStarted -and -not $Status.HydratedDCArchiveExists) {
            if ($Status.DCHydrationRecoveryComplete) {
                'partial hydration recovered; Purge required'
            } else {
                'invalid in interrupted hydration; Recover and Purge required'
            }
        } elseif ($Status.DCHydrationStarted) {
            'missing or invalid after hydration started; Cleanup and Purge required'
        } else {
            'will be generated on Prepare'
        }
        Write-Host "Credential: $credentialText"
    }
    if ($Status.MissingParentDisks.Count) {
        Write-Host "Missing:   $($Status.MissingParentDisks -join ', ')" -ForegroundColor Yellow
    }
    if ($Status.VMStates -and $Status.VMStates.Count) {
        Write-Host "VMs:" -ForegroundColor Cyan
        $Status.VMStates | ForEach-Object { Write-Host ("  {0}: {1}" -f $_.Name, $_.State) }
    }
    Write-Host "Next:      $($Status.NextAction)" -ForegroundColor Cyan
}

function Assert-CleanupRuntimeSafe {
    param(
        [Parameter(Mandatory)][string]$LabName,
        [Parameter(Mandatory)][string]$RunDirectory
    )

    $runtimeConfigPath = Join-Path $RunDirectory 'LabConfig.ps1'
    $cleanupScriptPath = Join-Path $RunDirectory 'Cleanup.ps1'
    $sharedScriptPath = Join-Path $RunDirectory '0_Shared.ps1'
    foreach ($requiredPath in $runtimeConfigPath, $cleanupScriptPath, $sharedScriptPath) {
        if (-not (Test-Path -LiteralPath $requiredPath -PathType Leaf)) {
            throw "Cleanup safety check requires the prepared runtime artifact: $requiredPath"
        }
    }

    $runtimeText = Read-Utf8Text -Path $runtimeConfigPath
    if (-not (Test-LabRuntimeOverrides -ConfigText $runtimeText)) {
        throw "Runtime configuration is not lifecycle-managed. Run Status and recover or review this run before cleanup: $runtimeConfigPath"
    }

    $runtimeConfigHash = (Get-FileHash -LiteralPath $runtimeConfigPath -Algorithm SHA256).Hash
    $runtimeStateTrusted = $false
    $preparationStatePath = Join-Path $RunDirectory '.lab-state.json'
    if (Test-Path -LiteralPath $preparationStatePath -PathType Leaf) {
        try {
            $preparationState = Read-Utf8Text -Path $preparationStatePath | ConvertFrom-Json
            $stateProperties = @($preparationState.PSObject.Properties.Name)
            $runtimeStateTrusted =
                $stateProperties -contains 'schemaVersion' -and $preparationState.schemaVersion -eq 1 -and
                $stateProperties -contains 'lab' -and $preparationState.lab -eq $LabName -and
                $stateProperties -contains 'runtimeConfigSha256' -and
                $preparationState.runtimeConfigSha256 -eq $runtimeConfigHash
        } catch { $runtimeStateTrusted = $false }
    }

    $runtimeMatchesSource = $false
    $overrideMarker = '# BEGIN microsoft-labs runtime overrides'
    $markerIndex = $runtimeText.IndexOf($overrideMarker, [StringComparison]::Ordinal)
    $sourceConfigPath = Join-Path $repoRoot "labs\$LabName\LabConfig.ps1"
    if ($markerIndex -ge 0 -and (Test-Path -LiteralPath $sourceConfigPath -PathType Leaf)) {
        $runtimeBase = $runtimeText.Substring(0, $markerIndex).TrimEnd("`r", "`n")
        $sourceBase = (Read-Utf8Text -Path $sourceConfigPath).TrimEnd("`r", "`n")
        $runtimeMatchesSource = $runtimeBase -ceq $sourceBase
    }
    if (-not $runtimeStateTrusted -and -not $runtimeMatchesSource) {
        throw "Runtime LabConfig.ps1 is authenticated by neither lifecycle state nor the current source. Restore/review the preparation state before cleanup: $runtimeConfigPath"
    }

    $runtimeDefinition = & { param($Path) . $Path; $LabConfig } $runtimeConfigPath
    if ($runtimeDefinition -isnot [Collections.IDictionary] -or -not $runtimeDefinition.Contains('Prefix')) {
        throw "Runtime LabConfig.ps1 does not define a usable Prefix: $runtimeConfigPath"
    }
    $runtimePrefix = [string]$runtimeDefinition.Prefix
    if ($runtimePrefix -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*-$') {
        throw "Runtime Prefix '$runtimePrefix' is unsafe for cleanup."
    }

    # The run config can legitimately be older than the checked-in source when
    # Cleanup is the recovery step. Ensure that old prefix cannot select any
    # other lab before allowing MSLab's Prefix* cleanup behavior.
    $labsRoot = Join-Path $repoRoot 'labs'
    foreach ($otherLab in @(Get-ChildItem -LiteralPath $labsRoot -Directory | Where-Object {
        $_.Name -match '^\d{2}-' -and $_.Name -ne $LabName
    })) {
        $otherConfigPath = Join-Path $otherLab.FullName 'LabConfig.ps1'
        if (-not (Test-Path -LiteralPath $otherConfigPath -PathType Leaf)) { continue }
        $otherDefinition = & { param($Path) . $Path; $LabConfig } $otherConfigPath
        if ($otherDefinition -isnot [Collections.IDictionary] -or -not $otherDefinition.Contains('Prefix')) { continue }
        $otherPrefix = [string]$otherDefinition.Prefix
        if ($runtimePrefix.StartsWith($otherPrefix, [StringComparison]::OrdinalIgnoreCase) -or
            $otherPrefix.StartsWith($runtimePrefix, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Runtime Prefix '$runtimePrefix' overlaps '$otherPrefix' from $($otherLab.Name); cleanup cannot safely select this lab."
        }
    }

    Assert-PinnedMSLabScriptSet -RepoRoot $repoRoot -ToolsRoot $PSScriptRoot -RunDirectory $RunDirectory -ScriptMap ([ordered]@{
        'Cleanup.ps1' = 'Cleanup.ps1'
        '0_Shared.ps1' = '0_Shared.ps1'
    })
}

function Test-PathInsideDirectory {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Directory
    )

    if (-not $Path) { return $false }
    try {
        $pathFull = [IO.Path]::GetFullPath($Path)
        $directoryFull = [IO.Path]::GetFullPath($Directory).TrimEnd('\', '/')
    } catch {
        return $false
    }
    return $pathFull -eq $directoryFull -or
        $pathFull.StartsWith($directoryFull + [IO.Path]::DirectorySeparatorChar,
            [StringComparison]::OrdinalIgnoreCase)
}

function Get-LabPurgePrefixes {
    param([Parameter(Mandatory)]$Status)

    $prefixes = [Collections.Generic.List[string]]::new()
    $sourcePrefix = [string]$Status.Prefix
    if ($sourcePrefix -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*-$') {
        throw "Source Prefix '$sourcePrefix' is unsafe for purge verification."
    }
    $prefixes.Add($sourcePrefix)

    if (Test-Path -LiteralPath $Status.RunConfigPath -PathType Leaf) {
        $runtimeAuthenticated = Test-LabRuntimeConfigAuthenticated -Name $Status.Name `
                -RuntimeConfigPath $Status.RunConfigPath -SourceConfigPath $Status.SourceConfigPath `
                -StatePath $Status.PreparationStatePath
        if (-not $runtimeAuthenticated) {
            # A newly assembled but not-yet-prepared run is an exact source
            # copy and has neither runtime overrides nor lifecycle state yet.
            $runtimeAuthenticated =
                (Get-FileHash -LiteralPath $Status.RunConfigPath -Algorithm SHA256).Hash -eq
                (Get-FileHash -LiteralPath $Status.SourceConfigPath -Algorithm SHA256).Hash
        }
        if (-not $runtimeAuthenticated) {
            throw "Runtime LabConfig.ps1 is not authenticated; refusing to infer its Hyper-V prefix before purge: $($Status.RunConfigPath)"
        }
        $runtimeDefinition = & { param($Path) . $Path; $LabConfig } $Status.RunConfigPath
        if ($runtimeDefinition -isnot [Collections.IDictionary] -or
            -not $runtimeDefinition.Contains('Prefix')) {
            throw "Runtime LabConfig.ps1 does not define a usable Prefix: $($Status.RunConfigPath)"
        }
        $runtimePrefix = [string]$runtimeDefinition.Prefix
        if ($runtimePrefix -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]*-$') {
            throw "Runtime Prefix '$runtimePrefix' is unsafe for purge verification."
        }
        if (-not $prefixes.Contains($runtimePrefix)) { $prefixes.Add($runtimePrefix) }
    }

    return @($prefixes)
}

function Get-LabParentDiskDisposition {
    param([Parameter(Mandatory)][string]$RunDirectory)

    $entries = @(Get-ChildItem -LiteralPath $RunDirectory -Force -ErrorAction Stop |
        Where-Object { $_.Name -ieq 'ParentDisks' })
    if (-not $entries.Count) {
        return [PSCustomObject]@{ Mode = 'Absent'; Path = $null; Target = $null; TargetExisted = $false }
    }
    if ($entries.Count -ne 1) { throw "Multiple ParentDisks entries exist under $RunDirectory."
    }

    $item = $entries[0]
    $isReparsePoint = ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
    $isDirectory = $item.PSIsContainer -or
        (($item.Attributes -band [IO.FileAttributes]::Directory) -ne 0)
    if (-not $isDirectory) { throw "ParentDisks is not a directory: $($item.FullName)" }
    if (-not $isReparsePoint) {
        return [PSCustomObject]@{
            Mode = 'Isolated'; Path = $item.FullName; Target = $null; TargetExisted = $false
        }
    }

    $targetProperty = $item.PSObject.Properties['Target']
    if (-not $targetProperty -or -not $targetProperty.Value) {
        throw "ParentDisks is a reparse point with no readable target: $($item.FullName)"
    }
    $target = [string]@($targetProperty.Value)[0]
    if (-not [IO.Path]::IsPathRooted($target)) { $target = Join-Path $RunDirectory $target }
    $target = [IO.Path]::GetFullPath($target)
    if (Test-PathInsideDirectory -Path $target -Directory $RunDirectory) {
        throw "ParentDisks link target must be outside the disposable run directory: $target"
    }
    return [PSCustomObject]@{
        Mode = 'Linked'
        Path = $item.FullName
        Target = $target
        TargetExisted = Test-Path -LiteralPath $target -PathType Container
    }
}

function Assert-LabPurgePreflight {
    param(
        [Parameter(Mandatory)]$Status,
        [Parameter(Mandatory)][string[]]$Prefixes
    )

    $runDirectory = [IO.Path]::GetFullPath([string]$Status.RunDirectory)
    foreach ($physicalPath in @(
        (Join-Path $repoRoot '.run'),
        (Join-Path $repoRoot '.run\labs'),
        $runDirectory
    )) {
        $item = Get-Item -LiteralPath $physicalPath -Force -ErrorAction Stop
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Purge requires a physical run path, not a reparse point: $physicalPath"
        }
    }

    $deploymentRecords = @(
        Join-Path $runDirectory '.lab-deployment.json'
        Join-Path $runDirectory '.lab-deployment-attempt.json'
    )
    $existingRecords = @($deploymentRecords | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
    $vmArtifacts = Join-Path $runDirectory 'LAB\VMs'
    $artifactItems = @(if (Test-Path -LiteralPath $vmArtifacts -PathType Container) {
        Get-ChildItem -LiteralPath $vmArtifacts -Force -ErrorAction Stop
    })
    if ($existingRecords.Count -or $artifactItems.Count) {
        throw "Purge requires a cleanly torn-down lab. Run .\tools\Lab.ps1 Cleanup $($Status.Name), verify Status shows Deployed: no, then retry Purge."
    }
    $recoveryJournal = Join-Path $runDirectory '.lab-hydration-recovery.dpapi'
    $recoveryComplete = Join-Path $runDirectory '.lab-hydration-recovered.json'
    if ((Test-Path -LiteralPath $recoveryJournal -PathType Leaf) -and
        -not (Test-Path -LiteralPath $recoveryComplete -PathType Leaf)) {
        throw "DC hydration recovery is incomplete. Re-run .\tools\Lab.ps1 Recover $($Status.Name) before Purge."
    }

    Assert-Administrator -Operation 'Lab purge'
    foreach ($commandName in 'Get-VM', 'Get-VMSwitch', 'Get-VMHardDiskDrive', 'Get-VHD') {
        if (-not (Get-Command -Name $commandName -ErrorAction SilentlyContinue)) {
            throw "Lab purge cannot verify Hyper-V because '$commandName' is unavailable."
        }
    }

    $hydrationSwitchNames = @(Get-LabHydrationSwitchNames -RunDirectory $runDirectory)
    try {
        $allVMs = @(Get-VM -ErrorAction Stop)
        $matchingVMs = @($allVMs | Where-Object {
            $vm = $_
            @($Prefixes | Where-Object {
                $vm.Name.StartsWith($_, [StringComparison]::OrdinalIgnoreCase)
            }).Count -gt 0
        })
        $pathBackedVMs = [Collections.Generic.List[object]]::new()
        foreach ($vm in $allVMs) {
            $usesRunPath = $false
            foreach ($propertyName in 'Path', 'ConfigurationLocation',
                'SnapshotFileLocation', 'SmartPagingFilePath', 'GuestStatePath') {
                $property = $vm.PSObject.Properties[$propertyName]
                if ($property -and (Test-PathInsideDirectory -Path ([string]$property.Value) -Directory $runDirectory)) {
                    $usesRunPath = $true
                }
            }
            foreach ($drive in @(Get-VMHardDiskDrive -VM $vm -ErrorAction Stop)) {
                $diskPath = [string]$drive.Path
                $visitedDiskPaths = @()
                while ($diskPath) {
                    if ($visitedDiskPaths -contains $diskPath) {
                        throw "VHD parent chain contains a cycle at '$diskPath'."
                    }
                    $visitedDiskPaths += $diskPath
                    if (Test-PathInsideDirectory -Path $diskPath -Directory $runDirectory) {
                        $usesRunPath = $true
                    }
                    $vhd = Get-VHD -Path $diskPath -ErrorAction Stop
                    $diskPath = [string]$vhd.ParentPath
                }
            }
            if ($usesRunPath) { $pathBackedVMs.Add($vm) }
        }
        $matchingSwitches = @(Get-VMSwitch -ErrorAction Stop | Where-Object {
            $virtualSwitch = $_
            $hydrationSwitchNames -contains $virtualSwitch.Name -or
            @($Prefixes | Where-Object {
                $virtualSwitch.Name.StartsWith($_, [StringComparison]::OrdinalIgnoreCase)
            }).Count -gt 0
        })
    } catch {
        throw "Lab purge could not complete its Hyper-V safety query: $($_.Exception.Message)"
    }

    $blockedVMNames = @(@($matchingVMs) + @($pathBackedVMs) |
        ForEach-Object { $_.Name } | Sort-Object -Unique)
    if ($blockedVMNames.Count -or $matchingSwitches.Count) {
        $resourceSummary = @(
            if ($blockedVMNames.Count) { "VM(s): $($blockedVMNames -join ', ')" }
            if ($matchingSwitches.Count) { "switch(es): $(@($matchingSwitches.Name) -join ', ')" }
        ) -join '; '
        throw "Purge found remaining Hyper-V resources ($resourceSummary). Run Cleanup and investigate before deleting the run folder."
    }
}

switch ($Action) {
    'Status' {
        $status = & (Join-Path $PSScriptRoot 'Get-LabStatus.ps1') -Name $Name
        Show-LabStatus -Status $status
        if ($PassThru) { $status }
    }
    'Prepare' {
        & (Join-Path $PSScriptRoot 'Prepare-Lab.ps1') -Name $Name -MediaRoot $MediaRoot `
            -Credential $Credential -Refresh:$Refresh -WhatIf:$WhatIfPreference
    }
    'Deploy' {
        & (Join-Path $PSScriptRoot 'Deploy-Lab.ps1') -Name $Name -Incremental:$Incremental -WhatIf:$WhatIfPreference
    }
    'Up' {
        & (Join-Path $PSScriptRoot 'Prepare-Lab.ps1') -Name $Name -MediaRoot $MediaRoot `
            -Credential $Credential -Refresh:$Refresh -WhatIf:$WhatIfPreference
        if ($WhatIfPreference) {
            Write-Host "What if: deployment would follow successful preparation for '$Name'."
            return
        }
        & (Join-Path $PSScriptRoot 'Deploy-Lab.ps1') -Name $Name -Incremental:$Incremental
    }
    'Test' {
        if (Test-Path -LiteralPath $MediaRoot -PathType Container) {
            & (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name -MediaRoot $MediaRoot -Strict
        } elseif ($mediaRootWasSpecified) {
            throw "MediaRoot is not a directory: $MediaRoot"
        } else {
            & (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name
        }

        $testSourceConfig = Join-Path $repoRoot "labs\$Name\LabConfig.ps1"
        $testDefinition = & { param($Path) . $Path; $LabConfig } $testSourceConfig
        $testRunDirectory = Join-Path $repoRoot ".run\labs\$Name"
        $testCredentialEnvironment = Get-LabCredentialEnvironment -LabConfig $testDefinition `
            -RunDirectory $testRunDirectory -RequireCredential

        $acceptanceTest = Join-Path $repoRoot "labs\$Name\tests\Test-Lab.ps1"
        if (Test-Path -LiteralPath $acceptanceTest -PathType Leaf) {
            Assert-Administrator -Operation 'Lab acceptance testing'
            Invoke-WindowsPowerShellFile -Path $acceptanceTest -ArgumentList @(
                '-RunPath', (Join-Path $repoRoot ".run\labs\$Name")
            ) -EnvironmentVariables $testCredentialEnvironment
        }
    }
    'Session' {
        $sessionStatus = & (Join-Path $PSScriptRoot 'Get-LabStatus.ps1') -Name $Name
        if (-not $sessionStatus.StagedDeploymentAuthenticated -or
            -not $sessionStatus.LiveVMQuerySuccessful -or
            -not $sessionStatus.LiveVMsComplete) {
            throw "Lab '$Name' does not have an authenticated staged deployment and matching live VMs. Run Status and follow its next action."
        }
        $sessionRunDirectory = Join-Path $repoRoot ".run\labs\$Name"
        $sessionDefinition = & {
            param($Path)
            . $Path
            $LabConfig
        } (Join-Path $repoRoot "labs\$Name\LabConfig.ps1")
        $sessionEnvironment = Get-LabCredentialEnvironment -LabConfig $sessionDefinition `
            -RunDirectory $sessionRunDirectory -RequireCredential
        $sessionScript = Join-Path $sessionRunDirectory 'LabContent\scripts\Enter-LearnerSession.ps1'
        if (-not (Test-Path -LiteralPath $sessionScript -PathType Leaf)) {
            throw "Lab '$Name' does not provide a staged learner-session workflow."
        }
        Assert-Administrator -Operation 'Lab learner session'
        # Enter-PSSession must run in this console. Starting it through
        # powershell.exe -File gives the child no interactive host to hand back
        # to the learner, so it immediately returns to the parent prompt.
        $invokeSession = {
            & $sessionScript -RunPath $sessionRunDirectory
        }.GetNewClosure()
        Invoke-WithEnvironmentVariables -EnvironmentVariables $sessionEnvironment `
            -ScriptBlock $invokeSession
    }
    'Reset' {
        $resetStatus = & (Join-Path $PSScriptRoot 'Get-LabStatus.ps1') -Name $Name
        if (-not $resetStatus.StagedDeploymentAuthenticated -or
            -not $resetStatus.LiveVMQuerySuccessful -or
            -not $resetStatus.LiveVMsComplete) {
            throw "Lab '$Name' does not have an authenticated staged deployment and matching live VMs. Run Status and follow its next action."
        }
        $resetRunDirectory = Join-Path $repoRoot ".run\labs\$Name"
        $resetDefinition = & {
            param($Path)
            . $Path
            $LabConfig
        } (Join-Path $repoRoot "labs\$Name\LabConfig.ps1")
        $resetEnvironment = Get-LabCredentialEnvironment -LabConfig $resetDefinition `
            -RunDirectory $resetRunDirectory -RequireCredential
        $resetScript = Join-Path $resetRunDirectory 'LabContent\scripts\Reset-Foundation.ps1'
        if (-not (Test-Path -LiteralPath $resetScript -PathType Leaf)) {
            throw "Lab '$Name' does not provide a staged Foundation reset."
        }
        if (-not $PSCmdlet.ShouldProcess(
                $Name,
                'Discard learner changes and restore the Foundation checkpoints'
            )) {
            return
        }
        Assert-Administrator -Operation 'Lab Foundation reset'
        $invokeReset = {
            & $resetScript -RunPath $resetRunDirectory -Confirm:$false
        }.GetNewClosure()
        Invoke-WithEnvironmentVariables -EnvironmentVariables $resetEnvironment `
            -ScriptBlock $invokeReset
    }
    'Cleanup' {
        & (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name
        $runDir = Join-Path $repoRoot ".run\labs\$Name"
        Assert-CleanupRuntimeSafe -LabName $Name -RunDirectory $runDir
        $cleanupScript = Join-Path $runDir 'Cleanup.ps1'
        $cleanupRuntimeConfig = Join-Path $runDir 'LabConfig.ps1'
        $cleanupDefinition = & { param($Path) . $Path; $LabConfig } $cleanupRuntimeConfig
        $cleanupCredentialEnvironment = @{}
        try {
            $cleanupCredentialEnvironment = Get-LabCredentialEnvironment -LabConfig $cleanupDefinition `
                -RunDirectory $runDir -RequireCredential
        } catch {
            # Cleanup only needs the authenticated runtime prefix. Keep the
            # recovery path available when a DPAPI file is lost or belongs to
            # a different Windows account, so the run can still be purged.
            Write-Warning "The protected credential is unavailable; cleanup will continue without exposing a credential path. $($_.Exception.Message)"
        }
        if (-not $PSCmdlet.ShouldProcess($Name, 'Run interactive MSLab cleanup for VMs and switches')) { return }
        Assert-Administrator -Operation 'Lab cleanup'
        Write-Host "MSLab will list the matching VMs and ask for confirmation." -ForegroundColor Yellow
        Invoke-WindowsPowerShellFile -Path $cleanupScript -EnvironmentVariables $cleanupCredentialEnvironment
        $vmArtifacts = Join-Path $runDir 'LAB\VMs'
        $LabConfig = Invoke-WithEnvironmentVariables -EnvironmentVariables $cleanupCredentialEnvironment -ScriptBlock {
            param($Path)
            . $Path
            $LabConfig
        } -ArgumentList @($cleanupRuntimeConfig)
        $remainingVMs = @(Get-VM -ErrorAction Stop | Where-Object { $_.Name -like ($LabConfig.Prefix + '*') })
        $remainingSwitches = @(Get-VMSwitch -ErrorAction Stop | Where-Object { $_.Name -like ($LabConfig.Prefix + '*') })
        $remainingArtifacts = @(if (Test-Path -LiteralPath $vmArtifacts -PathType Container) {
            Get-ChildItem -LiteralPath $vmArtifacts -Force -ErrorAction SilentlyContinue
        })
        if ($remainingVMs.Count -or $remainingSwitches.Count -or $remainingArtifacts.Count) {
            throw "Cleanup returned with remaining lab state: $($remainingVMs.Count) VM(s), $($remainingSwitches.Count) switch(es), and $($remainingArtifacts.Count) artifact item(s)."
        }
        Remove-Item -LiteralPath (Join-Path $runDir '.lab-deployment.json') -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath (Join-Path $runDir '.lab-deployment-attempt.json') -Force -ErrorAction SilentlyContinue
        Write-Host "Lab '$Name' cleanup verified." -ForegroundColor Green
    }
    'Recover' {
        $recoveryArguments = @{
            Name = $Name
            WhatIf = $WhatIfPreference
        }
        if ($PSBoundParameters.ContainsKey('Confirm')) {
            $recoveryArguments.Confirm = [bool]$PSBoundParameters['Confirm']
        }
        $requestedWhatIfPreference = $WhatIfPreference
        try {
            # The child receives its own explicit -WhatIf value. Clear the
            # parent preference so read-only status commands do not inherit a
            # second nested WhatIf scope and suppress Get-FileHash internals.
            $WhatIfPreference = $false
            & (Join-Path $PSScriptRoot 'Recover-LabHydration.ps1') @recoveryArguments
        } finally {
            $WhatIfPreference = $requestedWhatIfPreference
        }
    }
    'Purge' {
        & (Join-Path $PSScriptRoot 'Test-Lab.ps1') -Name $Name
        $status = & (Join-Path $PSScriptRoot 'Get-LabStatus.ps1') -Name $Name
        if (-not $status.RunExists) {
            Write-Host "Lab '$Name' is already purged; no run folder exists." -ForegroundColor Green
            return
        }

        $prefixes = @(Get-LabPurgePrefixes -Status $status)
        $parentDisks = Get-LabParentDiskDisposition -RunDirectory $status.RunDirectory
        if ($parentDisks.Mode -eq 'Isolated' -and -not $DeleteIsolatedParentDisks) {
            throw "ParentDisks is a run-local directory and would be deleted. Retry with -DeleteIsolatedParentDisks to explicitly permit that data loss: $($parentDisks.Path)"
        }
        Assert-LabPurgePreflight -Status $status -Prefixes $prefixes

        $preservation = if ($parentDisks.Mode -eq 'Linked') {
            "The linked parent-disk target will be preserved: $($parentDisks.Target)"
        } elseif ($parentDisks.Mode -eq 'Isolated') {
            'The isolated ParentDisks directory will also be permanently deleted.'
        } else {
            'No ParentDisks entry is present.'
        }
        $operation = "Permanently delete the disposable run folder. $preservation"
        if (-not $PSCmdlet.ShouldProcess($status.RunDirectory, $operation)) { return }
        if (-not $PSBoundParameters.ContainsKey('Confirm') -and
            -not $PSCmdlet.ShouldContinue(
                "Delete '$($status.RunDirectory)'?`n$preservation`nThe lab must be prepared again before deployment.",
                "Purge lab '$Name'"
            )) { return }

        # Confirmation can remain open indefinitely. Repeat every mutable
        # preflight immediately before isolating and deleting the directory.
        $finalStatus = & (Join-Path $PSScriptRoot 'Get-LabStatus.ps1') -Name $Name
        if (-not $finalStatus.RunExists -or
            [IO.Path]::GetFullPath([string]$finalStatus.RunDirectory) -ne
                [IO.Path]::GetFullPath([string]$status.RunDirectory)) {
            throw "Lab run state changed during purge confirmation; inspect Status and retry."
        }
        $finalPrefixes = @(Get-LabPurgePrefixes -Status $finalStatus)
        $finalParentDisks = Get-LabParentDiskDisposition -RunDirectory $finalStatus.RunDirectory
        if ($finalParentDisks.Mode -ne $parentDisks.Mode -or
            [string]$finalParentDisks.Target -ne [string]$parentDisks.Target) {
            throw "ParentDisks changed during purge confirmation; inspect the run folder and retry."
        }
        if ($finalParentDisks.Mode -eq 'Isolated' -and -not $DeleteIsolatedParentDisks) {
            throw 'ParentDisks became isolated during purge confirmation; explicit deletion consent is required.'
        }
        Assert-LabPurgePreflight -Status $finalStatus -Prefixes $finalPrefixes

        $runsRoot = Join-Path $repoRoot '.run\labs'
        Remove-LabRunDirectory -RunsRoot $runsRoot -Name $Name | Out-Null
        if ($parentDisks.Mode -eq 'Linked' -and $parentDisks.TargetExisted -and
            -not (Test-Path -LiteralPath $parentDisks.Target -PathType Container)) {
            throw "The run folder was deleted, but the linked parent-disk target is no longer available: $($parentDisks.Target)"
        }
        Write-Host "Lab '$Name' purged; its run folder is gone." -ForegroundColor Green
        if ($parentDisks.Mode -eq 'Linked') {
            Write-Host "Preserved parent disks: $($parentDisks.Target)"
        }
        Write-Host "Next: .\tools\Lab.ps1 Prepare $Name -MediaRoot .\ISOs" -ForegroundColor Cyan
    }
}
