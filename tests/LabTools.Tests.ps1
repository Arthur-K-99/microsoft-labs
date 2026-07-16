Describe 'Lab tooling safety' {
    BeforeAll {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path $repoRoot 'tools\Common.ps1')

        function Assert-True([bool]$Condition, [string]$Message) {
            if (-not $Condition) { throw $Message }
        }

        function Assert-Throws([scriptblock]$Action, [string]$Message) {
            $threw = $false
            try { & $Action } catch { $threw = $true }
            if (-not $threw) { throw $Message }
        }
    }

    It 'accepts a conventional lab name' {
        Assert-LabName -Name '02-storage-spaces'
    }

    It 'rejects traversal and malformed lab names' {
        Assert-Throws { Assert-LabName -Name '..\outside' } 'Traversal name was accepted'
        Assert-Throws { Assert-LabName -Name 'storage-spaces' } 'Unnumbered name was accepted'
        Assert-Throws { Assert-LabName -Name '02-Storage' } 'Uppercase name was accepted'
    }

    It 'rejects paths outside the requested root' {
        $root = Join-Path $TestDrive 'root'
        Assert-Throws { Assert-SafeChildPath -Root $root -Path (Join-Path $root '..\outside') } 'Outside path was accepted'
    }

    It 'round-trips UTF-8 without corrupting punctuation' {
        $path = Join-Path $TestDrive 'utf8.md'
        $expected = 'tree: ' + [char]0x251C + ([string][char]0x2500 * 2) +
            '; punctuation: ' + [char]0x2014 + '; arrow: ' + [char]0x2192
        Write-Utf8Text -Path $path -Content $expected
        Assert-True ((Read-Utf8Text -Path $path) -eq $expected) 'UTF-8 content did not round-trip'
        Assert-True ([IO.File]::ReadAllBytes($path)[0] -ne 0xEF) 'Unexpected UTF-8 BOM'
    }

    It 'treats update sources, but not the host ISO path, as DC hydration inputs' {
        $base = @{
            DomainName = 'example.test'
            VMs = @()
            ServerISOFolder = 'C:\media\server-one.iso'
            ServerMSUsFolder = 'C:\media\updates-one'
        }
        $isoOnly = $base.Clone()
        $isoOnly.ServerISOFolder = 'D:\other-host\same-server.iso'
        $updatesChanged = $base.Clone()
        $updatesChanged.ServerMSUsFolder = 'C:\media\updates-two'

        Assert-True ((Get-LabHydrationFingerprint $base) -ceq
            (Get-LabHydrationFingerprint $isoOnly)) 'A host-only ISO path invalidated reusable hydration'
        Assert-True ((Get-LabHydrationFingerprint $base) -cne
            (Get-LabHydrationFingerprint $updatesChanged)) 'A changed update source reused stale hydration'
    }

    It 'fingerprints all files in a lab-owned scripts directory' {
        $scripts = Join-Path $TestDrive 'script-fingerprint'
        New-Item -ItemType Directory -Path (Join-Path $scripts 'helpers') -Force | Out-Null
        Write-Utf8Text -Path (Join-Path $scripts 'Configure.ps1') -Content '# configure'
        Write-Utf8Text -Path (Join-Path $scripts 'helpers\Policy.ps1') -Content '# policy v1'
        $firstHash = Get-DirectoryContentSha256 -Path $scripts

        Write-Utf8Text -Path (Join-Path $scripts 'helpers\Policy.ps1') -Content '# policy v2'
        $secondHash = Get-DirectoryContentSha256 -Path $scripts
        Assert-True ($firstHash -cne $secondHash) 'A changed helper script was not detected'
        Assert-True ($null -eq (Get-DirectoryContentSha256 -Path (Join-Path $TestDrive 'missing'))) 'A missing scripts directory did not return null'
    }

    It 'accepts only the exact generated runtime override block' {
        $overlay = @'
# BEGIN microsoft-labs runtime overrides
$LabConfig.ServerISOFolder = 'C:\media\server.iso'
$LabConfig.AutoCleanUp = $true
$LabConfig.AutoClosePSWindows = $true
if (-not $LabConfig.ContainsKey('TelemetryLevel')) { $LabConfig.TelemetryLevel = 'None' }
if (-not $LabConfig.ContainsKey('AutoStartAfterDeploy')) { $LabConfig.AutoStartAfterDeploy = 'All' }
# END microsoft-labs runtime overrides
'@
        Assert-True (Test-LabRuntimeOverrides -ConfigText $overlay) 'Generated runtime overrides were rejected'
        $tampered = $overlay.Replace('$LabConfig.AutoCleanUp = $true', "Write-Host 'unexpected'`n`$LabConfig.AutoCleanUp = `$true")
        Assert-True (-not (Test-LabRuntimeOverrides -ConfigText $tampered)) 'Extra executable overlay content was accepted'
    }

    It 'scaffolds a UTF-8 lab from an isolated fixture' {
        $fixture = Join-Path $TestDrive 'fixture-repo'
        New-Item -ItemType Directory -Path (Join-Path $fixture 'tools'), (Join-Path $fixture 'labs') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Common.ps1') -Destination (Join-Path $fixture 'tools\Common.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\New-Lab.ps1') -Destination (Join-Path $fixture 'tools\New-Lab.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'labs\_template') -Destination (Join-Path $fixture 'labs\_template') -Recurse

        & (Join-Path $fixture 'tools\New-Lab.ps1') -Name '02-utf8-test'
        $readme = Read-Utf8Text -Path (Join-Path $fixture 'labs\02-utf8-test\README.md')
        Assert-True ($readme -match '02-utf8-test') 'Lab token was not replaced'
        Assert-True ($readme -match [char]0x2014) 'Unicode punctuation was corrupted'
    }

    It 'seeds a shared parent-disk store with hard links' {
        $fixture = Join-Path $TestDrive 'parent-store-repo'
        $source = Join-Path $fixture 'source'
        New-Item -ItemType Directory -Path (Join-Path $fixture 'tools'), (Join-Path $fixture '.run'), $source -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Common.ps1') -Destination (Join-Path $fixture 'tools\Common.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Initialize-ParentDiskStore.ps1') -Destination (Join-Path $fixture 'tools\Initialize-ParentDiskStore.ps1')
        Write-Utf8Text -Path (Join-Path $source 'sample.vhdx') -Content 'parent-disk-content'

        & (Join-Path $fixture 'tools\Initialize-ParentDiskStore.ps1') -SourcePath $source
        $sharedFile = Join-Path $fixture '.run\parent-disks\sample.vhdx'
        Assert-True (Test-Path -LiteralPath $sharedFile) 'Shared parent disk was not created'
        Remove-Item -LiteralPath (Join-Path $source 'sample.vhdx') -Force
        Assert-True ((Read-Utf8Text -Path $sharedFile) -eq 'parent-disk-content') 'Hard link did not survive source-link deletion'
    }

    It 'preserves linked targets when deleting and rebuilding a run folder' {
        $fixture = Join-Path $TestDrive 'junction-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\02-junction-test'
        $scripts = Join-Path $fixture '.run\mslab\v1.2.3\Scripts'
        $store = Join-Path $fixture '.run\parent-disks'
        New-Item -ItemType Directory -Path $tools, $lab, (Join-Path $lab 'scripts'), $scripts, $store -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Build-Lab.ps1', 'Get-MSLab.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }
        $hash = '0' * 64
        Write-Utf8Text -Path (Join-Path $tools 'mslab.version') -Content "v1.2.3`n"
        Write-Utf8Text -Path (Join-Path $tools 'mslab.sha256') -Content "$hash`n"
        Write-Utf8Text -Path (Join-Path $fixture '.run\mslab\v1.2.3\.archive.sha256') -Content "$hash`n"
        Write-Utf8Text -Path (Join-Path $scripts '1_Prereq.ps1') -Content '# fixture'
        Write-Utf8Text -Path (Join-Path $lab 'LabConfig.ps1') -Content '$LabConfig = @{}'
        Write-Utf8Text -Path (Join-Path $lab 'scripts\Configure.ps1') -Content '# lab-owned hook'
        Write-Utf8Text -Path (Join-Path $store 'sentinel.txt') -Content 'keep'

        & (Join-Path $tools 'Build-Lab.ps1') -Name '02-junction-test'
        $junction = Get-Item -LiteralPath (Join-Path $fixture '.run\labs\02-junction-test\ParentDisks') -Force
        Assert-True (($junction.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) 'ParentDisks is not a junction'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture '.run\labs\02-junction-test\LabContent\scripts\Configure.ps1')) 'LabContent was not staged'

        $external = Join-Path $fixture 'external-link-target'
        New-Item -ItemType Directory -Path $external -Force | Out-Null
        Write-Utf8Text -Path (Join-Path $external 'sentinel.txt') -Content 'keep external target'
        New-Item -ItemType Junction `
            -Path (Join-Path $fixture '.run\labs\02-junction-test\LabContent\external-link') `
            -Target $external | Out-Null
        Remove-LabRunDirectory -RunsRoot (Join-Path $fixture '.run\labs') -Name '02-junction-test' | Out-Null
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture '.run\labs\02-junction-test'))) 'Delete-only purge left the run folder behind'
        Assert-True (Test-Path -LiteralPath (Join-Path $store 'sentinel.txt')) 'Delete-only purge traversed the shared ParentDisks junction'
        Assert-True (Test-Path -LiteralPath (Join-Path $external 'sentinel.txt')) 'Delete-only purge traversed a nested junction'

        & (Join-Path $tools 'Build-Lab.ps1') -Name '02-junction-test'
        & (Join-Path $tools 'Build-Lab.ps1') -Name '02-junction-test' -Refresh
        Write-Utf8Text -Path (Join-Path $tools 'Lab.ps1') -Content @'
[CmdletBinding()]
param(
    [string]$Action,
    [string]$Name,
    [switch]$DeleteIsolatedParentDisks
)
. (Join-Path $PSScriptRoot 'Common.ps1')
if ($Action -ne 'Purge') { throw "Unexpected fixture action: $Action" }
$repoRoot = Split-Path -Parent $PSScriptRoot
New-Item -ItemType File -Path (Join-Path $repoRoot '.purge-delegated') -Force | Out-Null
Remove-LabRunDirectory -RunsRoot (Join-Path $repoRoot '.run\labs') -Name $Name | Out-Null
'@
        & (Join-Path $tools 'Build-Lab.ps1') -Name '02-junction-test' -Purge
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture '.purge-delegated')) 'Build-Lab -Purge bypassed the lifecycle front door'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture '.run\labs\02-junction-test\LabConfig.ps1')) 'Guarded build purge did not rebuild the run'
        Assert-True (Test-Path -LiteralPath (Join-Path $store 'sentinel.txt')) 'Rebuild deleted shared parent-disk content'
    }

    It 'guards the lifecycle Purge action and leaves the run folder absent' {
        $fixture = Join-Path $TestDrive 'lifecycle-purge-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\08-lifecycle-purge'
        $runsRoot = Join-Path $fixture '.run\labs'
        $run = Join-Path $runsRoot '08-lifecycle-purge'
        $store = Join-Path $fixture '.run\parent-disks'
        New-Item -ItemType Directory -Path $tools, $lab, $run, $store -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Lab.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }

        # Keep the production elevation gate intact; the isolated fixture only
        # replaces its result so fake Hyper-V commands can exercise the guard.
        $fixtureCommon = Join-Path $tools 'Common.ps1'
        $commonText = Read-Utf8Text -Path $fixtureCommon
        $commonText = $commonText.Replace('if (-not (Test-IsAdministrator)) {', 'if ($false) {')
        Write-Utf8Text -Path $fixtureCommon -Content $commonText
        Write-Utf8Text -Path (Join-Path $tools 'Test-Lab.ps1') -Content @'
[CmdletBinding()]
param([string]$Name)
'@
        Write-Utf8Text -Path (Join-Path $tools 'Get-LabStatus.ps1') -Content @'
[CmdletBinding()]
param([string]$Name)
$repoRoot = Split-Path -Parent $PSScriptRoot
$run = Join-Path $repoRoot ".run\labs\$Name"
$source = Join-Path $repoRoot "labs\$Name\LabConfig.ps1"
[PSCustomObject]@{
    Name = $Name
    Prefix = 'Purge-'
    RunExists = Test-Path -LiteralPath $run -PathType Container
    RunDirectory = $run
    RunConfigPath = Join-Path $run 'LabConfig.ps1'
    SourceConfigPath = $source
    PreparationStatePath = Join-Path $run '.lab-state.json'
}
'@

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = 'Purge-'
    VMs = @(@{ VMName = 'Client'; ParentVHD = 'Client_G2.vhdx' })
}
'@
        $runtimeConfig = $config.TrimEnd() + @'

# BEGIN microsoft-labs runtime overrides
$LabConfig.ServerISOFolder = 'C:\media\server.iso'
$LabConfig.AutoCleanUp = $true
$LabConfig.AutoClosePSWindows = $true
if (-not $LabConfig.ContainsKey('TelemetryLevel')) { $LabConfig.TelemetryLevel = 'None' }
if (-not $LabConfig.ContainsKey('AutoStartAfterDeploy')) { $LabConfig.AutoStartAfterDeploy = 'All' }
# END microsoft-labs runtime overrides
'@
        Write-Utf8Text -Path (Join-Path $lab 'LabConfig.ps1') -Content $config
        Write-Utf8Text -Path (Join-Path $run 'LabConfig.ps1') -Content $runtimeConfig
        Write-Utf8Text -Path (Join-Path $store 'sentinel.txt') -Content 'keep shared store'
        New-Item -ItemType Junction -Path (Join-Path $run 'ParentDisks') -Target $store | Out-Null

        $global:lifecyclePurgeMode = 'None'
        $global:lifecyclePurgeVMQueryCount = 0
        $global:lifecyclePurgeRun = $run
        $global:lifecyclePurgeExternalDisk = Join-Path $fixture 'external\child.avhdx'

        function Get-VM {
            [CmdletBinding()]
            param()
            $global:lifecyclePurgeVMQueryCount++
            if ($global:lifecyclePurgeMode -eq 'PrefixVM' -or
                ($global:lifecyclePurgeMode -eq 'Race' -and $global:lifecyclePurgeVMQueryCount -ge 2)) {
                return [PSCustomObject]@{
                    Name = 'Purge-Client'; Path = 'C:\external'; ConfigurationLocation = 'C:\external'
                    SnapshotFileLocation = 'C:\external'; SmartPagingFilePath = 'C:\external'
                }
            }
            if ($global:lifecyclePurgeMode -eq 'AncestorVHD') {
                return [PSCustomObject]@{
                    Name = 'Unrelated-VM'; Path = 'C:\external'; ConfigurationLocation = 'C:\external'
                    SnapshotFileLocation = 'C:\external'; SmartPagingFilePath = 'C:\external'
                }
            }
            return @()
        }
        function Get-VMSwitch {
            [CmdletBinding()]
            param()
            if ($global:lifecyclePurgeMode -eq 'PrefixSwitch') {
                return [PSCustomObject]@{ Name = 'Purge-LabSwitch' }
            }
            return @()
        }
        function Get-VMHardDiskDrive {
            [CmdletBinding()]
            param([Parameter(Mandatory)]$VM)
            if ($global:lifecyclePurgeMode -eq 'AncestorVHD') {
                return [PSCustomObject]@{ Path = $global:lifecyclePurgeExternalDisk }
            }
            return @()
        }
        function Get-VHD {
            [CmdletBinding()]
            param([Parameter(Mandatory)][string]$Path)
            if ($Path -eq $global:lifecyclePurgeExternalDisk) {
                return [PSCustomObject]@{
                    ParentPath = Join-Path $global:lifecyclePurgeRun 'ParentDisks\base.vhdx'
                }
            }
            return [PSCustomObject]@{ ParentPath = $null }
        }

        $deploymentAttempt = Join-Path $run '.lab-deployment-attempt.json'
        Write-Utf8Text -Path $deploymentAttempt -Content '{}'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -WhatIf
        } 'Lifecycle Purge accepted deployment evidence without Cleanup'
        Assert-True (Test-Path -LiteralPath $run) 'Blocked Purge mutated the run folder'
        Remove-Item -LiteralPath $deploymentAttempt -Force

        foreach ($blockedMode in 'PrefixVM', 'PrefixSwitch', 'AncestorVHD') {
            $global:lifecyclePurgeMode = $blockedMode
            $global:lifecyclePurgeVMQueryCount = 0
            Assert-Throws {
                & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -WhatIf
            } "Lifecycle Purge accepted Hyper-V blocker mode $blockedMode"
            Assert-True (Test-Path -LiteralPath $run) "Blocked mode $blockedMode mutated the run folder"
        }

        $global:lifecyclePurgeMode = 'Race'
        $global:lifecyclePurgeVMQueryCount = 0
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -Confirm:$false
        } 'Lifecycle Purge did not recheck Hyper-V after confirmation'
        Assert-True (Test-Path -LiteralPath $run) 'Post-confirmation blocker did not preserve the run folder'

        $global:lifecyclePurgeMode = 'None'
        $global:lifecyclePurgeVMQueryCount = 0
        & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -WhatIf
        Assert-True (Test-Path -LiteralPath $run) 'Purge -WhatIf mutated the run folder'
        $global:lifecyclePurgeVMQueryCount = 0
        & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -Confirm:$false
        Assert-True (-not (Test-Path -LiteralPath $run)) 'Lifecycle Purge rebuilt or retained the run folder'
        Assert-True (Test-Path -LiteralPath (Join-Path $store 'sentinel.txt')) 'Lifecycle Purge deleted the linked shared store'

        New-Item -ItemType Directory -Path (Join-Path $run 'parentdisks') -Force | Out-Null
        Write-Utf8Text -Path (Join-Path $run 'LabConfig.ps1') -Content $runtimeConfig
        Write-Utf8Text -Path (Join-Path $run 'parentdisks\isolated.vhdx') -Content 'isolated parent'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -Confirm:$false
        } 'Lifecycle Purge deleted isolated parent disks without explicit consent'
        & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' `
            -DeleteIsolatedParentDisks -Confirm:$false
        Assert-True (-not (Test-Path -LiteralPath $run)) 'Consented isolated-parent purge left the run folder behind'

        & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -Confirm:$false
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Status '08-lifecycle-purge' -DeleteIsolatedParentDisks
        } 'Purge-only isolated-parent consent was accepted by another action'

        Remove-Variable -Scope Global -Name lifecyclePurgeMode, lifecyclePurgeVMQueryCount,
            lifecyclePurgeRun, lifecyclePurgeExternalDisk -ErrorAction SilentlyContinue
    }

    It 'validates manifest-driven client parent-disk recipes' {
        $fixture = Join-Path $TestDrive 'manifest-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\03-manifest-test'
        New-Item -ItemType Directory -Path $tools, $lab -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Common.ps1') -Destination (Join-Path $tools 'Common.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Test-Lab.ps1') -Destination (Join-Path $tools 'Test-Lab.ps1')

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = 'Recipe-'
    VMs = @(@{ VMName = 'Client'; ParentVHD = 'Client_G2.vhdx' })
}
'@
        Write-Utf8Text -Path (Join-Path $lab 'LabConfig.ps1') -Content $config
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '03-manifest-test'
            media = @(
                [ordered]@{
                    id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'; sha256 = ('a' * 64)
                    providesParentDisks = @('WinServer_G2.vhdx')
                },
                [ordered]@{
                    id = 'client'; type = 'iso'; role = 'client'; fileName = 'client.iso'; sha256 = ('b' * 64)
                    parentDisk = [ordered]@{ fileName = 'Client_G2.vhdx'; imageName = 'Windows 11 Enterprise'; sizeGB = 127 }
                }
            )
        }
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 6)
        & (Join-Path $tools 'Test-Lab.ps1') -Name '03-manifest-test'

        $manifest.media[1].parentDisk.fileName = '..\escape.vhdx'
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 6)
        Assert-Throws { & (Join-Path $tools 'Test-Lab.ps1') -Name '03-manifest-test' } 'Unsafe parent-disk filename was accepted'

        $manifest.media[1].parentDisk.fileName = 'Client_G2.vhdx'
        $manifest.media[1].parentDisk.sizeGB = 0
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 6)
        Assert-Throws { & (Join-Path $tools 'Test-Lab.ps1') -Name '03-manifest-test' } 'Zero-sized parent-disk recipe was accepted'

        $manifest.media[1].parentDisk.sizeGB = 127
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 6)
        Write-Utf8Text -Path (Join-Path $lab 'LabConfig.ps1') -Content $config.Replace("Prefix = 'Recipe-'", "Prefix = '*'")
        Assert-Throws { & (Join-Path $tools 'Test-Lab.ps1') -Name '03-manifest-test' } 'Wildcard Hyper-V prefix was accepted'
    }

    It 'rejects repo-wide prefix collisions when validating one lab' {
        $fixture = Join-Path $TestDrive 'prefix-repo'
        $tools = Join-Path $fixture 'tools'
        $labs = Join-Path $fixture 'labs'
        New-Item -ItemType Directory -Path $tools, $labs -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Common.ps1') -Destination (Join-Path $tools 'Common.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Test-Lab.ps1') -Destination (Join-Path $tools 'Test-Lab.ps1')

        $labNames = @('01-prefix-one', '02-prefix-two')
        foreach ($labName in $labNames) {
            $labPath = Join-Path $labs $labName
            New-Item -ItemType Directory -Path $labPath -Force | Out-Null
            $manifest = [ordered]@{
                schemaVersion = 1
                lab = $labName
                media = @([ordered]@{
                    id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
                    sha256 = 'a' * 64; providesParentDisks = @('Server_G2.vhdx')
                })
            }
            Write-Utf8Text -Path (Join-Path $labPath 'media.json') -Content ($manifest | ConvertTo-Json -Depth 5)
        }

        $configTemplate = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = '__PREFIX__'
    VMs = @(@{ VMName = 'Server'; ParentVHD = 'Server_G2.vhdx' })
}
'@
        $firstConfig = Join-Path $labs '01-prefix-one\LabConfig.ps1'
        $secondConfig = Join-Path $labs '02-prefix-two\LabConfig.ps1'
        Write-Utf8Text -Path $firstConfig -Content $configTemplate.Replace('__PREFIX__', 'Shared-')
        Write-Utf8Text -Path $secondConfig -Content $configTemplate.Replace('__PREFIX__', 'shared-')
        Assert-Throws {
            & (Join-Path $tools 'Test-Lab.ps1') -Name '01-prefix-one'
        } 'A case-insensitive exact Prefix collision was accepted for a selected-lab validation'

        Write-Utf8Text -Path $secondConfig -Content $configTemplate.Replace('__PREFIX__', 'sHaReD-Child-')
        Assert-Throws {
            & (Join-Path $tools 'Test-Lab.ps1') -Name '01-prefix-one'
        } 'A case-insensitive overlapping Prefix was accepted for a selected-lab validation'

        Write-Utf8Text -Path $secondConfig -Content $configTemplate.Replace('__PREFIX__', 'Independent-')
        & (Join-Path $tools 'Test-Lab.ps1') -Name '01-prefix-one'
    }

    It 'reports lifecycle readiness without treating runtime overrides as config drift' {
        $fixture = Join-Path $TestDrive 'status-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\04-status-test'
        $run = Join-Path $fixture '.run\labs\04-status-test'
        New-Item -ItemType Directory -Path $tools, $lab, (Join-Path $run 'ParentDisks'),
            (Join-Path $run 'LAB\DC'), (Join-Path $run 'LAB\VMs\Status-Client') -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Get-LabStatus.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }
        Write-Utf8Text -Path (Join-Path $tools 'mslab.version') -Content "v1.2.3`n"
        Write-Utf8Text -Path (Join-Path $tools 'mslab.sha256') -Content (('0' * 64) + "`n")

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = 'Status-'
    VMs = @(@{ VMName = 'Client'; ParentVHD = 'Client_G2.vhdx' })
}
'@
        $sourceConfig = Join-Path $lab 'LabConfig.ps1'
        $manifestPath = Join-Path $lab 'media.json'
        Write-Utf8Text -Path $sourceConfig -Content $config
        Write-Utf8Text -Path $manifestPath -Content '{"schemaVersion":1,"lab":"04-status-test","media":[]}'
        Write-Utf8Text -Path (Join-Path $run 'LabConfig.ps1') -Content ($config.TrimEnd() + @'

# BEGIN microsoft-labs runtime overrides
$LabConfig.ServerISOFolder = 'C:\media\server.iso'
$LabConfig.AutoCleanUp = $true
$LabConfig.AutoClosePSWindows = $true
if (-not $LabConfig.ContainsKey('TelemetryLevel')) { $LabConfig.TelemetryLevel = 'None' }
if (-not $LabConfig.ContainsKey('AutoStartAfterDeploy')) { $LabConfig.AutoStartAfterDeploy = 'All' }
# END microsoft-labs runtime overrides
'@)
        Write-Utf8Text -Path (Join-Path $run 'ParentDisks\Client_G2.vhdx') -Content 'parent'
        Write-Utf8Text -Path (Join-Path $run 'Deploy.ps1') -Content '# deploy'
        Write-Utf8Text -Path (Join-Path $run 'LAB\DC\Virtual Machines.zip') -Content 'dc'

        $state = [ordered]@{
            schemaVersion = 1
            lab = '04-status-test'
            sourceConfigSha256 = (Get-FileHash -LiteralPath $sourceConfig -Algorithm SHA256).Hash
            mediaManifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
            mslabVersion = 'v1.2.3'
            mslabSha256 = '0' * 64
            runtimeConfigSha256 = (Get-FileHash -LiteralPath (Join-Path $run 'LabConfig.ps1') -Algorithm SHA256).Hash
            deployScriptSha256 = (Get-FileHash -LiteralPath (Join-Path $run 'Deploy.ps1') -Algorithm SHA256).Hash
            parentDisks = @('Client_G2.vhdx')
            parentRecipeMetadata = @()
            preparationProvenance = 'created'
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-state.json') -Content ($state | ConvertTo-Json)
        $deploymentState = [ordered]@{
            schemaVersion = 1
            lab = '04-status-test'
            sourceConfigSha256 = (Get-FileHash -LiteralPath $sourceConfig -Algorithm SHA256).Hash
            runtimeConfigSha256 = (Get-FileHash -LiteralPath (Join-Path $run 'LabConfig.ps1') -Algorithm SHA256).Hash
            configureScriptSha256 = $null
            scriptContentSha256 = $null
            expectedVMs = @('Status-DC', 'Status-Client')
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-deployment.json') -Content ($deploymentState | ConvertTo-Json)

        $status = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '04-status-test'
        Assert-True $status.ConfigInSync 'Runtime overrides were treated as source config drift'
        Assert-True $status.LifecycleReady 'Complete current preparation was not reported ready'
        Assert-True $status.DeploymentRecorded 'Current deployment state and artifacts were not detected'
        Assert-True (-not $status.DeploymentVerified) 'Deployment was called live-verified without matching Hyper-V VMs'
        Assert-True ($status.DeploymentVerificationState -eq 'RecordedUnverified') 'Recorded deployment was misclassified'

        Write-Utf8Text -Path (Join-Path $run 'LAB\DC\Virtual Machines.zip') -Content ''
        $emptyDcStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '04-status-test'
        Assert-True (-not $emptyDcStatus.HydratedDCArchiveExists) 'An empty hydrated-DC archive was treated as usable'
        Assert-True (-not $emptyDcStatus.LifecycleReady) 'An empty hydrated-DC archive was reported ready'
        Write-Utf8Text -Path (Join-Path $run 'LAB\DC\Virtual Machines.zip') -Content 'dc'

        $state.mediaManifestSha256 = '0' * 64
        Write-Utf8Text -Path (Join-Path $run '.lab-state.json') -Content ($state | ConvertTo-Json)
        $staleStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '04-status-test'
        Assert-True (-not $staleStatus.LifecycleReady) 'Stale preparation provenance was reported current'
        Assert-True ($staleStatus.NextAction -match 'Lab\.ps1 Purge 04-status-test') 'Status exposed the low-level build purge instead of the lifecycle command'

        $runtimePath = Join-Path $run 'LabConfig.ps1'
        $sentinel = Join-Path $TestDrive 'runtime-config-executed.txt'
        $sentinelLiteral = ConvertTo-SingleQuotedPowerShellLiteral -Value $sentinel
        $tamperedRuntime = "New-Item -ItemType File -Path $sentinelLiteral -Force | Out-Null`n" +
            (Read-Utf8Text -Path $runtimePath)
        Write-Utf8Text -Path $runtimePath -Content $tamperedRuntime
        $untrustedStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '04-status-test'
        Assert-True (-not $untrustedStatus.RuntimeConfigAuthenticated) 'Tampered runtime config was authenticated'
        Assert-True (-not (Test-Path -LiteralPath $sentinel)) 'Read-only Status executed an unauthenticated runtime config'
    }

    It 'preflights a prepare WhatIf without mutating the run area' {
        $fixture = Join-Path $TestDrive 'prepare-plan-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\05-prepare-plan'
        $mediaRoot = Join-Path $fixture 'media'
        New-Item -ItemType Directory -Path $tools, $lab, $mediaRoot -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Test-Lab.ps1', 'Prepare-Lab.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = 'Plan-'
    VMs = @(@{ VMName = 'Management'; ParentVHD = 'WinServerCore_G2.vhdx' })
}
'@
        Write-Utf8Text -Path (Join-Path $lab 'LabConfig.ps1') -Content $config
        $isoPath = Join-Path $mediaRoot 'server.iso'
        Write-Utf8Text -Path $isoPath -Content 'small test media'
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '05-prepare-plan'
            media = @([ordered]@{
                id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
                providesParentDisks = @('WinServerCore_G2.vhdx')
                sha256 = (Get-FileHash -LiteralPath $isoPath -Algorithm SHA256).Hash.ToLowerInvariant()
            })
        }
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 5)

        & (Join-Path $tools 'Prepare-Lab.ps1') -Name '05-prepare-plan' -MediaRoot $mediaRoot -WhatIf
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $fixture '.run'))) 'Prepare -WhatIf mutated the run area'
    }

    It 'refuses to adopt a prepared run with an untrusted Deploy script' {
        $fixture = Join-Path $TestDrive 'prepare-provenance-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\06-prepare-provenance'
        $run = Join-Path $fixture '.run\labs\06-prepare-provenance'
        $mediaRoot = Join-Path $fixture 'media'
        $pinnedScripts = Join-Path $fixture '.run\mslab\v1.2.3\Scripts'
        New-Item -ItemType Directory -Path $tools, $lab, $mediaRoot, $pinnedScripts,
            (Join-Path $run 'ParentDisks'), (Join-Path $run 'LAB\DC') -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Test-Lab.ps1', 'Prepare-Lab.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }

        # Keep the production elevation gate intact; this isolated fixture only
        # replaces its result so the provenance preflight can run in CI.
        $fixtureCommon = Join-Path $tools 'Common.ps1'
        $commonText = Read-Utf8Text -Path $fixtureCommon
        $commonText = $commonText.Replace('if (-not (Test-IsAdministrator)) {', 'if ($false) {')
        Write-Utf8Text -Path $fixtureCommon -Content $commonText
        Write-Utf8Text -Path (Join-Path $tools 'mslab.version') -Content "v1.2.3`n"
        Write-Utf8Text -Path (Join-Path $tools 'mslab.sha256') -Content (('0' * 64) + "`n")

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = 'Provenance-'
    VMs = @(@{ VMName = 'Management'; ParentVHD = 'WinServerCore_G2.vhdx' })
}
'@
        $sourceConfig = Join-Path $lab 'LabConfig.ps1'
        Write-Utf8Text -Path $sourceConfig -Content $config
        Write-Utf8Text -Path (Join-Path $run 'LabConfig.ps1') -Content ($config.TrimEnd() + @'

# BEGIN microsoft-labs runtime overrides
$LabConfig.ServerISOFolder = 'C:\media\server.iso'
$LabConfig.AutoCleanUp = $true
$LabConfig.AutoClosePSWindows = $true
if (-not $LabConfig.ContainsKey('TelemetryLevel')) { $LabConfig.TelemetryLevel = 'None' }
if (-not $LabConfig.ContainsKey('AutoStartAfterDeploy')) { $LabConfig.AutoStartAfterDeploy = 'All' }
# END microsoft-labs runtime overrides
'@)
        $isoPath = Join-Path $mediaRoot 'server.iso'
        Write-Utf8Text -Path $isoPath -Content 'fixture server media'
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '06-prepare-provenance'
            media = @([ordered]@{
                id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
                sha256 = (Get-FileHash -LiteralPath $isoPath -Algorithm SHA256).Hash.ToLowerInvariant()
                providesParentDisks = @('WinServerCore_G2.vhdx')
            })
        }
        $manifestPath = Join-Path $lab 'media.json'
        Write-Utf8Text -Path $manifestPath -Content ($manifest | ConvertTo-Json -Depth 5)
        $deployPath = Join-Path $run 'Deploy.ps1'
        Write-Utf8Text -Path $deployPath -Content '# original deploy'
        Write-Utf8Text -Path (Join-Path $run 'LAB\DC\Virtual Machines.zip') -Content 'hydrated dc'
        Write-Utf8Text -Path (Join-Path $run 'ParentDisks\WinServerCore_G2.vhdx') -Content 'server parent'
        $state = [ordered]@{
            schemaVersion = 1
            lab = '06-prepare-provenance'
            preparationProvenance = 'created'
            mediaManifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
            mslabVersion = 'v1.2.3'
            mslabSha256 = '0' * 64
            deployScriptSha256 = (Get-FileHash -LiteralPath $deployPath -Algorithm SHA256).Hash
            parentRecipeMetadata = @()
        }
        $statePath = Join-Path $run '.lab-state.json'
        Write-Utf8Text -Path $statePath -Content ($state | ConvertTo-Json -Depth 5)

        Write-Utf8Text -Path $deployPath -Content '# tampered deploy'
        Assert-Throws {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '06-prepare-provenance' -MediaRoot $mediaRoot
        } 'Prepare trusted a Deploy.ps1 that no longer matched its state record'

        Remove-Item -LiteralPath $statePath -Force
        Write-Utf8Text -Path (Join-Path $pinnedScripts '3_Deploy.ps1') -Content '# pinned deploy'
        Assert-Throws {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '06-prepare-provenance' -MediaRoot $mediaRoot
        } 'Prepare adopted a legacy Deploy.ps1 that did not match pinned MSLab'
    }

    It 'allows incremental deployment only with a current lifecycle resume record' {
        $fixture = Join-Path $TestDrive 'deployment-resume-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\07-deployment-resume'
        $run = Join-Path $fixture '.run\labs\07-deployment-resume'
        $pinnedRoot = Join-Path $fixture '.run\mslab\v1.2.3'
        $pinnedScripts = Join-Path $pinnedRoot 'Scripts'
        New-Item -ItemType Directory -Path $tools, $lab, $pinnedScripts,
            (Join-Path $run 'ParentDisks\.metadata'), (Join-Path $run 'LAB\DC'),
            (Join-Path $run 'LAB\VMs\Resume-Client'), (Join-Path $run 'LabContent') -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Test-Lab.ps1', 'Deploy-Lab.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }
        $pin = '0' * 64
        Write-Utf8Text -Path (Join-Path $tools 'mslab.version') -Content "v1.2.3`n"
        Write-Utf8Text -Path (Join-Path $tools 'mslab.sha256') -Content "$pin`n"
        Write-Utf8Text -Path (Join-Path $pinnedRoot '.archive.sha256') -Content "$pin`n"
        foreach ($mapping in @(
            @('Deploy.ps1', '3_Deploy.ps1'),
            @('0_Shared.ps1', '0_Shared.ps1'),
            @('0_DCHydrate.ps1', '0_DCHydrate.ps1')
        )) {
            $content = "# fixture $($mapping[0])"
            Write-Utf8Text -Path (Join-Path $run $mapping[0]) -Content $content
            Write-Utf8Text -Path (Join-Path $pinnedScripts $mapping[1]) -Content $content
        }

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = 'test-password'
    DomainName = 'example.test'
    Prefix = 'Resume-'
    VMs = @(@{ VMName = 'Client'; ParentVHD = 'Server_G2.vhdx' })
}
'@
        $sourceConfig = Join-Path $lab 'LabConfig.ps1'
        $runtimeConfig = Join-Path $run 'LabConfig.ps1'
        Write-Utf8Text -Path $sourceConfig -Content $config
        Write-Utf8Text -Path $runtimeConfig -Content ($config.TrimEnd() + @'

# BEGIN microsoft-labs runtime overrides
$LabConfig.ServerISOFolder = 'C:\media\server.iso'
$LabConfig.AutoCleanUp = $true
$LabConfig.AutoClosePSWindows = $true
if (-not $LabConfig.ContainsKey('TelemetryLevel')) { $LabConfig.TelemetryLevel = 'None' }
if (-not $LabConfig.ContainsKey('AutoStartAfterDeploy')) { $LabConfig.AutoStartAfterDeploy = 'All' }
# END microsoft-labs runtime overrides
'@)
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '07-deployment-resume'
            media = @([ordered]@{
                id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
                sha256 = 'a' * 64; providesParentDisks = @('Server_G2.vhdx')
            })
        }
        $manifestPath = Join-Path $lab 'media.json'
        Write-Utf8Text -Path $manifestPath -Content ($manifest | ConvertTo-Json -Depth 5)
        Write-Utf8Text -Path (Join-Path $run 'ParentDisks\Server_G2.vhdx') -Content 'parent'
        $metadataPath = Join-Path $run 'ParentDisks\.metadata\Server_G2.vhdx.json'
        Write-Utf8Text -Path $metadataPath -Content '{"fixture":true}'
        Write-Utf8Text -Path (Join-Path $run 'LAB\DC\Virtual Machines.zip') -Content 'dc'
        $deployPath = Join-Path $run 'Deploy.ps1'
        $state = [ordered]@{
            schemaVersion = 1
            lab = '07-deployment-resume'
            sourceConfigSha256 = (Get-FileHash -LiteralPath $sourceConfig -Algorithm SHA256).Hash
            mediaManifestSha256 = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash
            mslabVersion = 'v1.2.3'
            mslabSha256 = $pin
            runtimeConfigSha256 = (Get-FileHash -LiteralPath $runtimeConfig -Algorithm SHA256).Hash
            deployScriptSha256 = (Get-FileHash -LiteralPath $deployPath -Algorithm SHA256).Hash
            parentDisks = @('Server_G2.vhdx')
            preparationProvenance = 'adopted'
            parentRecipeMetadata = @([ordered]@{
                fileName = 'Server_G2.vhdx'
                sha256 = (Get-FileHash -LiteralPath $metadataPath -Algorithm SHA256).Hash
            })
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-state.json') -Content ($state | ConvertTo-Json -Depth 5)

        Assert-Throws {
            & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -WhatIf
        } 'Incremental deployment trusted legacy artifacts without a lifecycle resume record'

        $expectedVMs = @('Resume-DC', 'Resume-Client')
        $attempt = [ordered]@{
            schemaVersion = 1
            lab = '07-deployment-resume'
            sourceConfigSha256 = $state.sourceConfigSha256
            runtimeConfigSha256 = $state.runtimeConfigSha256
            deployScriptSha256 = $state.deployScriptSha256
            configureScriptSha256 = $null
            scriptContentSha256 = $null
            expectedVMs = $expectedVMs
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-deployment-attempt.json') -Content ($attempt | ConvertTo-Json -Depth 5)
        & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -WhatIf
    }
}

Describe 'Repository validation' {
    BeforeAll {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path $repoRoot 'tools\Common.ps1')

        function Assert-True([bool]$Condition, [string]$Message) {
            if (-not $Condition) { throw $Message }
        }
    }

    It 'parses every PowerShell source file' {
        $failures = @()
        Get-ChildItem -LiteralPath $repoRoot -Filter '*.ps1' -File -Recurse |
            Where-Object { $_.FullName -notlike '*\.run\*' } |
            ForEach-Object {
                $tokens = $null
                $errors = $null
                [Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errors) | Out-Null
                if ($errors.Count) { $failures += "$($_.FullName): $($errors.Message -join ', ')" }
            }
        Assert-True ($failures.Count -eq 0) ($failures -join [Environment]::NewLine)
    }

    It 'has valid lab definitions and media manifests' {
        & (Join-Path $repoRoot 'tools\Test-Lab.ps1')
    }

    It 'has a valid pinned MSLab checksum' {
        $hash = Read-ManifestValue -Path (Join-Path $repoRoot 'tools\mslab.sha256')
        Assert-True ($hash -match '^[a-f0-9]{64}$') 'Pinned checksum is invalid'
        $converterHash = Read-ManifestValue -Path (Join-Path $repoRoot 'tools\convert-windows-image.sha256')
        Assert-True ($converterHash -match '^[a-f0-9]{64}$') 'Pinned Convert-WindowsImage checksum is invalid'
    }
}
