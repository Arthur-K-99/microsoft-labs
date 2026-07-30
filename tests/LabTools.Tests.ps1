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

    It 'stores lab credentials as protected CLIXML with a scoped environment channel' {
        $run = Join-Path $TestDrive 'credential-run'
        New-Item -ItemType Directory -Path $run -Force | Out-Null
        $plainText = 'Credential-fixture-value-42!'
        $secure = ConvertTo-SecureString $plainText -AsPlainText -Force
        $credential = New-Object Management.Automation.PSCredential('LabAdmin', $secure)
        $credentialPath = Get-LabCredentialPath -RunDirectory $run

        Export-LabCredentialFile -Credential $credential -Path $credentialPath | Out-Null
        $imported = Import-LabCredentialFile -Path $credentialPath
        Assert-True (Test-LabCredentialEqual -Left $credential -Right $imported) 'Protected credential did not round-trip'
        Assert-True ((Read-Utf8Text -Path $credentialPath) -notmatch [regex]::Escape($plainText)) 'Credential file contained the plaintext password'
        Assert-True ((Get-Acl -LiteralPath $credentialPath).AreAccessRulesProtected) 'Credential file inherited broad access rules'

        $definition = @{
            CredentialEnvironmentVariable = 'MICROSOFT_LABS_CREDENTIAL_PATH'
            DomainAdminName = 'LabAdmin'
        }
        $environment = Get-LabCredentialEnvironment -LabConfig $definition -RunDirectory $run -RequireCredential
        $name = 'MICROSOFT_LABS_CREDENTIAL_PATH'
        $priorValue = [Environment]::GetEnvironmentVariable($name, 'Process')
        try {
            [Environment]::SetEnvironmentVariable($name, 'sentinel-before-test', 'Process')
            $childPath = Join-Path $run 'read-credential.ps1'
            $childOutput = Join-Path $run 'child-result.txt'
            Write-Utf8Text -Path $childPath -Content @'
param([Parameter(Mandatory)][string]$OutputPath)
$credential = Import-Clixml -LiteralPath $env:MICROSOFT_LABS_CREDENTIAL_PATH
if ($credential -isnot [Management.Automation.PSCredential]) { exit 2 }
[IO.File]::WriteAllText($OutputPath, $env:MICROSOFT_LABS_CREDENTIAL_PATH + '|' + $credential.UserName)
'@
            Invoke-WindowsPowerShellFile -Path $childPath -ArgumentList @('-OutputPath', $childOutput) `
                -EnvironmentVariables $environment
            Assert-True ((Read-Utf8Text -Path $childOutput) -eq ($credentialPath + '|LabAdmin')) 'Windows PowerShell child could not read the protected credential channel'
            Assert-True ($env:MICROSOFT_LABS_CREDENTIAL_PATH -eq 'sentinel-before-test') 'Credential environment variable was not restored after the child process'

            Assert-Throws {
                Invoke-WithEnvironmentVariables -EnvironmentVariables $environment -ScriptBlock {
                    Assert-True ($env:MICROSOFT_LABS_CREDENTIAL_PATH -eq $credentialPath) 'Credential path was not visible inside the scoped invocation'
                    Import-LabCredentialFile -Path $env:MICROSOFT_LABS_CREDENTIAL_PATH | Out-Null
                    throw 'exercise finally restoration'
                }
            } 'Scoped invocation did not propagate its child failure'
            Assert-True ($env:MICROSOFT_LABS_CREDENTIAL_PATH -eq 'sentinel-before-test') 'Credential environment variable was not restored after failure'
        } finally {
            [Environment]::SetEnvironmentVariable($name, $priorValue, 'Process')
        }

        Assert-Throws {
            Get-LabCredentialEnvironmentVariable -LabConfig @{ CredentialEnvironmentVariable = 'PATH' }
        } 'An unsafe credential environment variable declaration was accepted'
    }

    It 'generates unique strong runtime credentials and rejects unsafe overrides' {
        $first = New-LabRuntimeCredential -UserName 'LabAdmin'
        $second = New-LabRuntimeCredential -UserName 'LabAdmin'
        $maximumLength = New-LabRuntimeCredential -UserName 'LabAdmin' -Length 127

        Assert-True ($first -is [Management.Automation.PSCredential]) 'Generator did not return a PSCredential'
        Assert-True ($first.UserName -ceq 'LabAdmin') 'Generator returned the wrong user name'
        Assert-LabRuntimeCredential -Credential $first -ExpectedUserName 'LabAdmin'
        Assert-LabRuntimeCredential -Credential $second -ExpectedUserName 'LabAdmin'
        Assert-LabRuntimeCredential -Credential $maximumLength -ExpectedUserName 'LabAdmin'
        Assert-True ($maximumLength.Password.Length -eq 127) 'Generator rejected or changed the supported maximum length'
        Assert-True (-not (Test-LabCredentialEqual -Left $first -Right $second)) 'Two generated credentials were identical'
        $caseVariant = New-Object Management.Automation.PSCredential('labadmin', $first.Password)
        Assert-True (Test-LabCredentialEqual -Left $first -Right $caseVariant) 'Credential identity comparison was case-sensitive'

        $passwordPointer = [IntPtr]::Zero
        $plainText = $null
        try {
            $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($first.Password)
            $plainText = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)
            Assert-True ($plainText.Length -eq 32) 'Generated password did not use the default length'
            Assert-True ($plainText -cmatch '[A-Z]') 'Generated password lacked uppercase'
            Assert-True ($plainText -cmatch '[a-z]') 'Generated password lacked lowercase'
            Assert-True ($plainText -match '[0-9]') 'Generated password lacked a digit'
            Assert-True ($plainText -match '[!@#%\^\*\-_=+]') 'Generated password lacked a safe symbol'
            Assert-True ($plainText -notmatch '[^A-Za-z0-9!@#%\^\*\-_=+]') 'Generated password used an unsafe character'
            Assert-True ($plainText.IndexOf('LabAdmin', [StringComparison]::OrdinalIgnoreCase) -lt 0) 'Generated password contained the account name'
        } finally {
            $plainText = $null
            if ($passwordPointer -ne [IntPtr]::Zero) {
                [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer)
            }
        }

        foreach ($invalidPassword in @(
            'Aa1!tiny',
            'lowercasefixturepasswordvalue42!',
            'UPPERCASEFIXTUREPASSWORDVALUE42!',
            'UppercaseFixturePasswordValue!NoDigits',
            'UppercaseFixturePasswordValue42NoSymbol',
            'UppercaseFixturePasswordValue42!&',
            ('UppercaseFixturePasswordValue42!' + [char]0x00E9),
            'Secure-LabAdmin-Fixture-42!Z',
            'Administrator-For-Lab-42!Xz',
            ('A' + ('a' * 125) + '1!')
        )) {
            $invalid = New-Object Management.Automation.PSCredential(
                'LabAdmin',
                (ConvertTo-SecureString $invalidPassword -AsPlainText -Force)
            )
            $validationError = $null
            try {
                Assert-LabRuntimeCredential -Credential $invalid -ExpectedUserName 'LabAdmin'
            } catch {
                $validationError = $_.Exception.Message
            }
            Assert-True ($validationError -match 'Omit -Credential') "Unsafe password policy case was accepted"
            Assert-True ($validationError -notmatch [regex]::Escape($invalidPassword)) 'Validation error exposed a password'
        }

        $wrongIdentity = New-Object Management.Automation.PSCredential(
            'SomeoneElse',
            (ConvertTo-SecureString 'Strong-Fixture-Password-42!Xz' -AsPlainText -Force)
        )
        Assert-Throws {
            Assert-LabRuntimeCredential -Credential $wrongIdentity -ExpectedUserName 'LabAdmin'
        } 'A credential for the wrong identity was accepted'
    }

    It 'stages and authenticates manifest-declared support media' {
        $mediaRoot = Join-Path $TestDrive 'support-source'
        $run = Join-Path $TestDrive 'support-run'
        New-Item -ItemType Directory -Path $mediaRoot, $run -Force | Out-Null
        $fileNames = @(
            'Windows 11 v25H2 Security Baseline.zip',
            'Windows Server 2025 Security Baseline - 2602.zip'
        )
        $supportEntries = @(
            foreach ($fileName in $fileNames) {
                $sourcePath = Join-Path $mediaRoot $fileName
                Write-Utf8Text -Path $sourcePath -Content "pinned-support-payload-$fileName"
                $sourceItem = Get-Item -LiteralPath $sourcePath
                [PSCustomObject]@{
                    id = [IO.Path]::GetFileNameWithoutExtension($fileName)
                    role = 'support'
                    fileName = $fileName
                    byteLength = $sourceItem.Length
                    sha256 = (Get-FileHash -LiteralPath $sourcePath -Algorithm SHA256).Hash
                }
            }
        )
        $manifest = [PSCustomObject]@{
            media = $supportEntries
        }

        $records = @(Sync-LabSupportMedia -Manifest $manifest -MediaRoot $mediaRoot -RunDirectory $run)
        Assert-True ($records.Count -eq 2) 'Support media was not recorded after staging'
        Assert-True (
            @($records | Where-Object {
                $_ -isnot [Management.Automation.PSCustomObject]
            }).Count -eq 0
        ) 'Authenticated support-media records did not use a stable object shape'
        $recordedDocument = ($records | ConvertTo-Json -Depth 3) | ConvertFrom-Json
        $recordedRoundTrip = @($recordedDocument | ForEach-Object { $_ })
        $currentKey = @($records | Sort-Object { [string]$_.fileName } |
            ForEach-Object { "$($_.fileName)=$($_.sha256)" }) -join '|'
        $recordedKey = @($recordedRoundTrip |
            Sort-Object { [string]$_.fileName } |
            ForEach-Object { "$($_.fileName)=$($_.sha256)" }) -join '|'
        Assert-True ($currentKey -ceq $recordedKey) 'Support-media records changed order or identity after state serialization'

        $stagedPath = Join-Path $run "LabSupport\$($fileNames[0])"
        Assert-True (Test-Path -LiteralPath $stagedPath -PathType Leaf) 'Support media was not copied into LabSupport'

        $stalePath = Join-Path $run 'LabSupport\expanded\stale.txt'
        New-Item -ItemType Directory -Path (Split-Path -Parent $stalePath) -Force | Out-Null
        Write-Utf8Text -Path $stalePath -Content 'stale'
        Sync-LabSupportMedia -Manifest $manifest -MediaRoot $mediaRoot -RunDirectory $run | Out-Null
        Assert-True (-not (Test-Path -LiteralPath $stalePath)) 'Support-media refresh preserved stale generated content'

        Write-Utf8Text -Path $stagedPath -Content 'tampered'
        Assert-Throws {
            Get-AuthenticatedLabSupportMedia -Manifest $manifest -RunDirectory $run
        } 'Tampered staged support media was authenticated'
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
        $learn = Read-Utf8Text -Path (Join-Path $fixture 'labs\02-utf8-test\LEARN.md')
        Assert-True ($readme -match '02-utf8-test') 'Lab token was not replaced'
        Assert-True ($learn -match '02-utf8-test') 'Lab LEARN token was not replaced'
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

        $recoveryJournal = Join-Path $run '.lab-hydration-recovery.dpapi'
        Write-Utf8Text -Path $recoveryJournal -Content 'incomplete recovery fixture'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Purge '08-lifecycle-purge' -WhatIf
        } 'Lifecycle Purge discarded an in-progress hydration recovery journal'
        Assert-True (Test-Path -LiteralPath $run) 'Recovery-journal refusal mutated the run folder'
        Remove-Item -LiteralPath $recoveryJournal -Force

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

    It 'recovers only run-owned temporary DC hydration resources' {
        $fixture = Join-Path $TestDrive 'hydration-recovery-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\11-hydration-recovery'
        $run = Join-Path $fixture '.run\labs\11-hydration-recovery'
        $vmPath = Join-Path $run 'LAB\DC\DC'
        New-Item -ItemType Directory -Path $tools, $lab, $vmPath -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Lab.ps1', 'Recover-LabHydration.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") `
                -Destination (Join-Path $tools $script)
        }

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
[PSCustomObject]@{
    RunExists = $true
    RunDirectory = $run
    HydratedDCArchiveExists = $false
    DCHydrationStarted = $true
    RunConfigExists = $true
    ConfigInSync = $true
    RuntimeOverridesValid = $true
    RuntimeConfigAuthenticated = $true
}
'@
        Write-Utf8Text -Path (Join-Path $run 'LabConfig.ps1') `
            -Content '$LabConfig = @{}'

        $global:hydrationRecoveryVmPresent = $true
        $global:hydrationRecoveryOtherVmPresent = $false
        $global:hydrationRecoveryVMQueryFails = $false
        $global:hydrationRecoverySwitchPresent = $true
        $global:hydrationRecoverySwitchName =
            'DC_HydrationSwitch_11111111-2222-3333-4444-555555555555'
        $global:hydrationRecoverySwitchId =
            'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        $global:hydrationRecoverySwitchQueryCount = 0
        $global:hydrationRecoveryReplaceSwitchOnQuery = $false
        $global:hydrationRecoverySwitchRemovalFails = $false
        $global:hydrationRecoveryRun = $run
        $global:hydrationRecoveryDiskPath =
            Join-Path $run 'LAB\DC\DC\Virtual Hard Disks\DC.vhdx'
        $global:hydrationRecoverySwitchType = 'Private'
        $global:hydrationRecoveryVM = [PSCustomObject]@{
            Id = '11111111-aaaa-bbbb-cccc-222222222222'
            Name = 'DC'
            State = 'Running'
            Path = $vmPath
            ConfigurationLocation = $vmPath
            SnapshotFileLocation = $vmPath
            SmartPagingFilePath = $vmPath
            GuestStatePath = $vmPath
        }
        $global:hydrationRecoveryOtherVM = [PSCustomObject]@{
            Id = '33333333-aaaa-bbbb-cccc-444444444444'
            Name = 'Unrelated'
            State = 'Running'
            Path = 'C:\unrelated'
            ConfigurationLocation = 'C:\unrelated'
            SnapshotFileLocation = 'C:\unrelated'
            SmartPagingFilePath = 'C:\unrelated'
            GuestStatePath = 'C:\unrelated'
        }

        function Get-VM {
            [CmdletBinding()]
            param([string]$Name)
            if ($global:hydrationRecoveryVMQueryFails) {
                throw 'simulated Hyper-V inventory failure'
            }
            $vms = @()
            if ($global:hydrationRecoveryVmPresent) {
                $vms += $global:hydrationRecoveryVM
            }
            if ($global:hydrationRecoveryOtherVmPresent) {
                $vms += $global:hydrationRecoveryOtherVM
            }
            if ($Name) {
                return @($vms | Where-Object { $_.Name -eq $Name })
            }
            return $vms
        }
        function Get-VMHardDiskDrive {
            [CmdletBinding()]
            param([Parameter(Mandatory)]$VM)
            return [PSCustomObject]@{
                Path = $global:hydrationRecoveryDiskPath
            }
        }
        function Get-VMNetworkAdapter {
            [CmdletBinding()]
            param([Parameter(Mandatory)]$VM)
            return [PSCustomObject]@{ SwitchName = $global:hydrationRecoverySwitchName }
        }
        function Get-VMSwitch {
            [CmdletBinding()]
            param([string]$Name)
            $global:hydrationRecoverySwitchQueryCount++
            if ($global:hydrationRecoverySwitchPresent -and
                (-not $Name -or $Name -eq $global:hydrationRecoverySwitchName)) {
                $switchId = if ($global:hydrationRecoveryReplaceSwitchOnQuery -and
                    $global:hydrationRecoverySwitchQueryCount -ge 2) {
                    'ffffffff-bbbb-cccc-dddd-eeeeeeeeeeee'
                } else {
                    $global:hydrationRecoverySwitchId
                }
                return [PSCustomObject]@{
                    Id = $switchId
                    Name = $global:hydrationRecoverySwitchName
                    SwitchType = $global:hydrationRecoverySwitchType
                }
            }
            return @()
        }
        function Stop-VM {
            param($VM, [switch]$TurnOff, [switch]$Force, [switch]$Confirm)
            $global:hydrationRecoveryVM.State = 'Off'
        }
        function Remove-VM {
            param($VM, [switch]$Force, [switch]$Confirm)
            $global:hydrationRecoveryVmPresent = $false
        }
        function Remove-VMSwitch {
            param($VMSwitch, [switch]$Force, [switch]$Confirm)
            if ($global:hydrationRecoverySwitchRemovalFails) {
                $global:hydrationRecoverySwitchRemovalFails = $false
                throw 'simulated transient switch removal failure'
            }
            $global:hydrationRecoverySwitchPresent = $false
        }

        Write-Utf8Text -Path (Join-Path $run 'CreateParentDisks.log') -Content (
            "Created $($global:hydrationRecoverySwitchName)"
        )

        & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -WhatIf
        Assert-True $global:hydrationRecoveryVmPresent 'Recover -WhatIf removed the temporary VM'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover -WhatIf removed the temporary switch'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover -WhatIf wrote recovery state'

        & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        Assert-True (-not $global:hydrationRecoveryVmPresent) 'Owned temporary VM was not removed'
        Assert-True (-not $global:hydrationRecoverySwitchPresent) 'Owned temporary switch was not removed'
        Assert-True (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json')) 'Successful recovery was not recorded'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovery.dpapi'))) 'Successful recovery retained its in-progress journal'

        Remove-Item -LiteralPath (Join-Path $run '.lab-hydration-recovered.json') -Force
        $global:hydrationRecoveryVmPresent = $true
        $global:hydrationRecoverySwitchPresent = $true
        $global:hydrationRecoveryVM.State = 'Running'
        $global:hydrationRecoverySwitchRemovalFails = $true
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover did not surface a transient switch removal failure'
        Assert-True (-not $global:hydrationRecoveryVmPresent) 'Interrupted recovery did not remove the verified VM'
        Assert-True $global:hydrationRecoverySwitchPresent 'Interrupted recovery unexpectedly removed the switch'
        Assert-True (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovery.dpapi')) 'Interrupted recovery did not retain its protected journal'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Interrupted recovery was marked complete'

        & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        Assert-True (-not $global:hydrationRecoverySwitchPresent) 'Recovery retry did not remove the journaled switch'
        Assert-True (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json')) 'Recovery retry was not marked complete'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovery.dpapi'))) 'Recovery retry retained its journal'

        Remove-Item -LiteralPath (Join-Path $run '.lab-hydration-recovered.json') -Force
        $global:hydrationRecoveryVmPresent = $true
        $global:hydrationRecoverySwitchPresent = $true
        $global:hydrationRecoveryVM.State = 'Running'
        $global:hydrationRecoveryVM.Path = $vmPath
        $global:hydrationRecoveryVM.ConfigurationLocation = 'C:\unrelated'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover accepted mixed VM configuration ownership'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed a mixed-location VM'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a switch after mixed VM ownership'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped a mixed-location VM'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded mixed-location refusal as success'

        $global:hydrationRecoveryVM.ConfigurationLocation = $vmPath
        $global:hydrationRecoveryDiskPath = 'C:\unrelated\DC.vhdx'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover accepted an attached disk outside the run'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed a VM with an outside disk'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a switch after outside-disk refusal'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped a VM with an outside disk'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded outside-disk refusal as success'

        $global:hydrationRecoveryDiskPath =
            Join-Path $run 'LAB\DC\DC\Virtual Hard Disks\DC.vhdx'
        $global:hydrationRecoveryVM.GuestStatePath = 'C:\unrelated\DC.vmgs'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover accepted guest-state storage outside the run'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed a VM with outside guest-state storage'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a switch after outside guest-state refusal'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped a VM with outside guest-state storage'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded guest-state refusal as success'

        $externalState = Join-Path $fixture 'external-state'
        $linkedState = Join-Path $run 'LAB\DC\linked-state'
        New-Item -ItemType Directory -Path $externalState -Force | Out-Null
        New-Item -ItemType Junction -Path $linkedState -Target $externalState | Out-Null
        $global:hydrationRecoveryVM.GuestStatePath = Join-Path $linkedState 'DC.vmgs'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover followed a reparse point inside the run'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed a VM through a reparse-backed path'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a switch after reparse-path refusal'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped a VM through a reparse-backed path'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded reparse-path refusal as success'

        $global:hydrationRecoveryVM.GuestStatePath = $vmPath
        $global:hydrationRecoverySwitchType = 'Internal'
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover accepted a non-private hydration switch'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed a VM before rejecting a non-private switch'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a non-private switch'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped a VM before rejecting a non-private switch'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded non-private-switch refusal as success'

        $global:hydrationRecoverySwitchType = 'Private'
        $global:hydrationRecoveryOtherVmPresent = $true
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover accepted a hydration switch shared with another VM'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed the temporary VM from a shared switch'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a switch used by another VM'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped the temporary VM on a shared switch'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded shared-switch refusal as success'

        $global:hydrationRecoveryOtherVmPresent = $false
        $global:hydrationRecoverySwitchQueryCount = 0
        $global:hydrationRecoveryReplaceSwitchOnQuery = $true
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover deleted a same-name replacement switch'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed the VM after switch identity changed'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a same-name replacement switch'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped the VM after switch identity changed'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded switch-identity refusal as success'

        $global:hydrationRecoveryReplaceSwitchOnQuery = $false
        $global:hydrationRecoveryVmPresent = $false
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover trusted a transcript-only orphan switch'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a transcript-only switch'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover recorded transcript-only refusal as success'

        $global:hydrationRecoveryVmPresent = $true
        $global:hydrationRecoveryVMQueryFails = $true
        Assert-Throws {
            & (Join-Path $tools 'Lab.ps1') Recover '11-hydration-recovery' -Confirm:$false
        } 'Recover treated a Hyper-V provider failure as an empty inventory'
        Assert-True $global:hydrationRecoveryVmPresent 'Recover removed a VM after an inventory failure'
        Assert-True $global:hydrationRecoverySwitchPresent 'Recover removed a switch after an inventory failure'
        Assert-True ($global:hydrationRecoveryVM.State -eq 'Running') 'Recover stopped a VM after an inventory failure'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-hydration-recovered.json'))) 'Recover wrote state after an inventory failure'

        Remove-Variable -Scope Global -Name hydrationRecoveryVmPresent,
            hydrationRecoveryOtherVmPresent, hydrationRecoveryVMQueryFails,
            hydrationRecoverySwitchPresent, hydrationRecoverySwitchName,
            hydrationRecoverySwitchId, hydrationRecoverySwitchQueryCount,
            hydrationRecoveryReplaceSwitchOnQuery,
            hydrationRecoverySwitchRemovalFails,
            hydrationRecoverySwitchType, hydrationRecoveryRun,
            hydrationRecoveryDiskPath, hydrationRecoveryVM,
            hydrationRecoveryOtherVM -ErrorAction SilentlyContinue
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

    It 'allows a null AdminPassword only for the protected credential channel' {
        $fixture = Join-Path $TestDrive 'credential-validation-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\09-credential-validation'
        New-Item -ItemType Directory -Path $tools, $lab -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Common.ps1') -Destination (Join-Path $tools 'Common.ps1')
        Copy-Item -LiteralPath (Join-Path $repoRoot 'tools\Test-Lab.ps1') -Destination (Join-Path $tools 'Test-Lab.ps1')

        $config = @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = $null
    CredentialEnvironmentVariable = 'MICROSOFT_LABS_CREDENTIAL_PATH'
    DomainName = 'example.test'
    Prefix = 'Credential-'
    VMs = @(@{ VMName = 'Member'; ParentVHD = 'Server_G2.vhdx' })
}
'@
        $configPath = Join-Path $lab 'LabConfig.ps1'
        Write-Utf8Text -Path $configPath -Content $config
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '09-credential-validation'
            media = @([ordered]@{
                id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
                sha256 = 'a' * 64; providesParentDisks = @('Server_G2.vhdx')
            })
        }
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 5)

        & (Join-Path $tools 'Test-Lab.ps1') -Name '09-credential-validation'

        Write-Utf8Text -Path $configPath -Content ($config -replace "(?m)^    CredentialEnvironmentVariable = .+\r?\n", '')
        Assert-Throws {
            & (Join-Path $tools 'Test-Lab.ps1') -Name '09-credential-validation'
        } 'A null AdminPassword without a credential declaration was accepted'

        Write-Utf8Text -Path $configPath -Content $config.Replace('MICROSOFT_LABS_CREDENTIAL_PATH', 'PATH')
        Assert-Throws {
            & (Join-Path $tools 'Test-Lab.ps1') -Name '09-credential-validation'
        } 'A null AdminPassword with an unsafe credential declaration was accepted'
    }

    It 'auto-generates the first credential and preserves hydrated credential identity' {
        $fixture = Join-Path $TestDrive 'credential-prepare-repo'
        $tools = Join-Path $fixture 'tools'
        $lab = Join-Path $fixture 'labs\10-credential-prepare'
        $mediaRoot = Join-Path $fixture 'media'
        $run = Join-Path $fixture '.run\labs\10-credential-prepare'
        New-Item -ItemType Directory -Path $tools, $lab, $mediaRoot -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Test-Lab.ps1', 'Prepare-Lab.ps1',
            'Deploy-Lab.ps1', 'Get-LabStatus.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }
        foreach ($manifestFile in 'mslab.version', 'mslab.sha256') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$manifestFile") `
                -Destination (Join-Path $tools $manifestFile)
        }
        $fixtureCommon = Join-Path $tools 'Common.ps1'
        $commonText = Read-Utf8Text -Path $fixtureCommon
        $commonText = $commonText.Replace('if (-not (Test-IsAdministrator)) {', 'if ($false) {')
        Write-Utf8Text -Path $fixtureCommon -Content $commonText
        Write-Utf8Text -Path (Join-Path $tools 'Build-Lab.ps1') -Content @'
[CmdletBinding()]
param([string]$Name, [switch]$Refresh)
$repoRoot = Split-Path -Parent $PSScriptRoot
$run = Join-Path $repoRoot ".run\labs\$Name"
New-Item -ItemType Directory -Path $run -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot "labs\$Name\LabConfig.ps1") `
    -Destination (Join-Path $run 'LabConfig.ps1') -Force
'@
        $fixturePrepare = Join-Path $tools 'Prepare-Lab.ps1'
        $prepareText = Read-Utf8Text -Path $fixturePrepare
        $prepareNeedle = "        -RunDirectory `$runDir -RequireCredential`n}"
        if ($prepareText.IndexOf($prepareNeedle, [StringComparison]::Ordinal) -lt 0) {
            throw 'Credential fixture could not locate the post-generation boundary.'
        }
        $prepareText = $prepareText.Replace(
            $prepareNeedle,
            "        -RunDirectory `$runDir -RequireCredential`n    return`n}"
        )
        Write-Utf8Text -Path $fixturePrepare -Content $prepareText

        Write-Utf8Text -Path (Join-Path $lab 'LabConfig.ps1') -Content @'
$LabConfig = @{
    DomainAdminName = 'LabAdmin'
    AdminPassword = $null
    CredentialEnvironmentVariable = 'MICROSOFT_LABS_CREDENTIAL_PATH'
    DomainName = 'example.test'
    Prefix = 'CredentialPrepare-'
    VMs = @(@{ VMName = 'Member'; ParentVHD = 'Server_G2.vhdx' })
}
'@
        $isoPath = Join-Path $mediaRoot 'server.iso'
        Write-Utf8Text -Path $isoPath -Content 'server-media'
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '10-credential-prepare'
            media = @([ordered]@{
                id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
                sha256 = (Get-FileHash -LiteralPath $isoPath -Algorithm SHA256).Hash
                providesParentDisks = @('Server_G2.vhdx')
            })
        }
        Write-Utf8Text -Path (Join-Path $lab 'media.json') -Content ($manifest | ConvertTo-Json -Depth 5)

        & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' -MediaRoot $mediaRoot -WhatIf
        Assert-True (-not (Test-Path -LiteralPath $run)) 'WhatIf created a run or protected credential'
        $initialStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '10-credential-prepare'
        Assert-True ($initialStatus.NextAction -notmatch 'Get-Credential') 'Status still required a manual credential prompt'
        Assert-True ($initialStatus.NextAction -match 'Lab\.ps1 Prepare 10-credential-prepare') 'Status did not offer password-free preparation'

        & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
            -MediaRoot $mediaRoot -Confirm:$false
        $generatedCredentialPath = Get-LabCredentialPath -RunDirectory $run
        Assert-True (Test-Path -LiteralPath $generatedCredentialPath -PathType Leaf) 'Prepare did not generate a protected credential'
        $generatedCredential = Import-LabCredentialFile -Path $generatedCredentialPath `
            -ExpectedUserName 'LabAdmin'
        Assert-LabRuntimeCredential -Credential $generatedCredential -ExpectedUserName 'LabAdmin'
        $generatedCredentialHash = (Get-FileHash -LiteralPath $generatedCredentialPath -Algorithm SHA256).Hash
        & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
            -MediaRoot $mediaRoot -Confirm:$false
        Assert-True (
            (Get-FileHash -LiteralPath $generatedCredentialPath -Algorithm SHA256).Hash -eq
            $generatedCredentialHash
        ) 'Prepare replaced the protected credential on a retry'
        Remove-Item -LiteralPath $run -Recurse -Force

        $weakCredential = New-Object Management.Automation.PSCredential(
            'LabAdmin',
            (ConvertTo-SecureString 'weak-password' -AsPlainText -Force)
        )
        $weakError = $null
        try {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
                -MediaRoot $mediaRoot -Credential $weakCredential -WhatIf
        } catch {
            $weakError = $_.Exception.Message
        }
        Assert-True ($weakError -match 'Omit -Credential') 'Weak supplied credential was not rejected by policy'
        Assert-True (-not (Test-Path -LiteralPath $run)) 'Weak credential validation mutated the run'

        $deployError = $null
        try {
            & (Join-Path $tools 'Deploy-Lab.ps1') -Name '10-credential-prepare' -WhatIf
        } catch {
            $deployError = $_.Exception.Message
        }
        Assert-True ($deployError -match 'credential file is missing') 'Deploy did not fail early for the missing protected credential'

        New-Item -ItemType Directory -Path $run -Force | Out-Null
        $weakCredential | Export-Clixml -LiteralPath (Get-LabCredentialPath -RunDirectory $run)
        $weakFileHash = (Get-FileHash -LiteralPath (Get-LabCredentialPath -RunDirectory $run) -Algorithm SHA256).Hash
        & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
            -MediaRoot $mediaRoot -WhatIf
        Assert-True (
            (Get-FileHash -LiteralPath (Get-LabCredentialPath -RunDirectory $run) -Algorithm SHA256).Hash -eq
            $weakFileHash
        ) 'WhatIf replaced an invalid pre-hydration credential'

        Write-Utf8Text -Path (Join-Path $run 'CreateParentDisks.log') -Content 'partial hydration'
        $partialError = $null
        try {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
                -MediaRoot $mediaRoot -WhatIf
        } catch {
            $partialError = $_.Exception.Message
        }
        Assert-True ($partialError -match 'interrupted DC hydration') 'Partial hydration allowed an invalid credential to rotate'
        $partialStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '10-credential-prepare'
        Assert-True ($partialStatus.DCHydrationStarted) 'Status missed partial DC hydration evidence'
        Assert-True ($partialStatus.NextAction -match 'Recover.*Purge') 'Status suggested regeneration for a partial hydration'

        $validPartialCredential = New-Object Management.Automation.PSCredential(
            'LabAdmin',
            (ConvertTo-SecureString 'Fixture-Valid-Partial-Value-42!Xq' -AsPlainText -Force)
        )
        Export-LabCredentialFile -Credential $validPartialCredential `
            -Path (Get-LabCredentialPath -RunDirectory $run) | Out-Null
        $validPartialError = $null
        try {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
                -MediaRoot $mediaRoot -WhatIf
        } catch {
            $validPartialError = $_.Exception.Message
        }
        Assert-True ($validPartialError -match 'interrupted DC hydration') 'Partial hydration retried with a valid stored credential'

        $recoveryMarker = Join-Path $run '.lab-hydration-recovered.json'
        Write-Utf8Text -Path $recoveryMarker -Content (
            @{ schemaVersion = 1; lab = '10-credential-prepare' } | ConvertTo-Json
        )
        $recoveredStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '10-credential-prepare'
        Assert-True $recoveredStatus.DCHydrationRecoveryComplete 'Status ignored valid hydration recovery state'
        Assert-True ($recoveredStatus.NextAction -match 'Lab\.ps1 Purge' -and
            $recoveredStatus.NextAction -notmatch 'Recover') 'Recovered hydration did not advance to Purge'
        Remove-Item -LiteralPath $recoveryMarker -Force

        $originalCredential = New-Object Management.Automation.PSCredential(
            'LabAdmin', (ConvertTo-SecureString 'Fixture-Original-Value-42!Xq' -AsPlainText -Force))
        $differentCredential = New-Object Management.Automation.PSCredential(
            'LabAdmin', (ConvertTo-SecureString 'Fixture-Different-Value-73!Zm' -AsPlainText -Force))
        New-Item -ItemType Directory -Path (Join-Path $run 'LAB\DC') -Force | Out-Null
        Export-LabCredentialFile -Credential $originalCredential `
            -Path (Get-LabCredentialPath -RunDirectory $run) | Out-Null
        Write-Utf8Text -Path (Join-Path $run 'LAB\DC\Virtual Machines.zip') -Content 'hydrated-dc'

        $changeError = $null
        try {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' -MediaRoot $mediaRoot `
                -Credential $differentCredential -WhatIf
        } catch {
            $changeError = $_.Exception.Message
        }
        Assert-True ($changeError -match 'differs.*hydration') 'Hydrated credential change did not fail for the identity-preservation safeguard'
        & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' -MediaRoot $mediaRoot `
            -Credential $originalCredential -WhatIf

        Remove-Item -LiteralPath (Get-LabCredentialPath -RunDirectory $run) -Force
        $missingError = $null
        try {
            & (Join-Path $tools 'Prepare-Lab.ps1') -Name '10-credential-prepare' `
                -MediaRoot $mediaRoot -WhatIf
        } catch {
            $missingError = $_.Exception.Message
        }
        Assert-True ($missingError -match 'missing after DC hydration') 'Missing hydrated credential was silently regenerated'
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
            (Join-Path $lab 'scripts'), (Join-Path $run 'LabContent\scripts'),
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
        Write-Utf8Text -Path (Join-Path $lab 'scripts\Configure.ps1') -Content '# configure'
        Write-Utf8Text -Path (Join-Path $lab 'scripts\Reset-Foundation.ps1') -Content '# reset'
        Copy-Item -LiteralPath (Join-Path $lab 'scripts\Configure.ps1') `
            -Destination (Join-Path $run 'LabContent\scripts\Configure.ps1')
        Copy-Item -LiteralPath (Join-Path $lab 'scripts\Reset-Foundation.ps1') `
            -Destination (Join-Path $run 'LabContent\scripts\Reset-Foundation.ps1')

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
            configureScriptSha256 = (Get-FileHash -LiteralPath (
                Join-Path $run 'LabContent\scripts\Configure.ps1'
            ) -Algorithm SHA256).Hash
            scriptContentSha256 = Get-DirectoryContentSha256 -Path (
                Join-Path $run 'LabContent\scripts'
            )
            expectedVMs = @('Status-DC', 'Status-Client')
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-deployment.json') -Content ($deploymentState | ConvertTo-Json)

        $status = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '04-status-test'
        Assert-True $status.ConfigInSync 'Runtime overrides were treated as source config drift'
        Assert-True $status.LifecycleReady 'Complete current preparation was not reported ready'
        Assert-True $status.DeploymentRecorded 'Current deployment state and artifacts were not detected'
        Assert-True (-not $status.DeploymentVerified) 'Deployment was called live-verified without matching Hyper-V VMs'
        Assert-True ($status.DeploymentVerificationState -eq 'RecordedUnverified') 'Recorded deployment was misclassified'
        Assert-True $status.StagedDeploymentAuthenticated `
            'Recorded staged deployment scripts were not authenticated'

        $sourceResetPath = Join-Path $lab 'scripts\Reset-Foundation.ps1'
        Write-Utf8Text -Path $sourceResetPath -Content '# reset source changed'
        $sourceDriftStatus = & (Join-Path $tools 'Get-LabStatus.ps1') -Name '04-status-test'
        Assert-True (-not $sourceDriftStatus.ScriptContentInSync) `
            'Source script change was not detected'
        Assert-True $sourceDriftStatus.StagedDeploymentAuthenticated `
            'Source-only drift disabled authenticated staged recovery scripts'
        Copy-Item -LiteralPath (Join-Path $run 'LabContent\scripts\Reset-Foundation.ps1') `
            -Destination $sourceResetPath -Force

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
            (Join-Path $run 'LAB\VMs\Resume-Client'), (Join-Path $run 'LabContent\scripts'),
            (Join-Path $lab 'scripts') -Force | Out-Null
        foreach ($script in 'Common.ps1', 'Test-Lab.ps1', 'Deploy-Lab.ps1') {
            Copy-Item -LiteralPath (Join-Path $repoRoot "tools\$script") -Destination (Join-Path $tools $script)
        }
        $fixtureCommon = Join-Path $tools 'Common.ps1'
        $commonText = Read-Utf8Text -Path $fixtureCommon
        $commonText = $commonText.Replace('if (-not (Test-IsAdministrator)) {', 'if ($false) {')
        $commonText += @'

function Get-VM {
    [CmdletBinding()]
    param([string]$Name)
    $vms = @(
        [PSCustomObject]@{ Name = 'Resume-DC'; State = 'Running' },
        [PSCustomObject]@{ Name = 'Resume-Client'; State = 'Running' }
    )
    if ($PSBoundParameters.ContainsKey('Name')) {
        return @($vms | Where-Object { $_.Name -eq $Name })
    }
    return $vms
}
'@
        Write-Utf8Text -Path $fixtureCommon -Content $commonText
        $pin = '0' * 64
        Write-Utf8Text -Path (Join-Path $tools 'mslab.version') -Content "v1.2.3`n"
        Write-Utf8Text -Path (Join-Path $tools 'mslab.sha256') -Content "$pin`n"
        Write-Utf8Text -Path (Join-Path $pinnedRoot '.archive.sha256') -Content "$pin`n"
        $mslabDeploySentinel = Join-Path $run 'mslab-deploy-ran.txt'
        $sentinelLiteral = ConvertTo-SingleQuotedPowerShellLiteral -Value $mslabDeploySentinel
        foreach ($mapping in @(
            @('Deploy.ps1', '3_Deploy.ps1'),
            @('0_Shared.ps1', '0_Shared.ps1'),
            @('0_DCHydrate.ps1', '0_DCHydrate.ps1')
        )) {
            $content = if ($mapping[0] -eq 'Deploy.ps1') {
                "[IO.File]::WriteAllText($sentinelLiteral, [string]`$PID)"
            } else {
                "# fixture $($mapping[0])"
            }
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
        $configureText = @'
[CmdletBinding()]
param([Parameter(Mandatory)][string]$RunPath)
[IO.File]::WriteAllText((Join-Path $RunPath 'configure-ran.txt'), [string]$PID)
'@
        $sourceConfigure = Join-Path $lab 'scripts\Configure.ps1'
        $stagedConfigure = Join-Path $run 'LabContent\scripts\Configure.ps1'
        Write-Utf8Text -Path $sourceConfigure -Content $configureText
        Write-Utf8Text -Path $stagedConfigure -Content $configureText
        $configureScriptHash = (Get-FileHash -LiteralPath $stagedConfigure -Algorithm SHA256).Hash
        $scriptContentHash = Get-DirectoryContentSha256 -Path (Join-Path $run 'LabContent\scripts')
        $supportDirectory = Join-Path $run 'LabSupport'
        New-Item -ItemType Directory -Path $supportDirectory -Force | Out-Null
        $supportNames = @(
            'Windows 11 v25H2 Security Baseline.zip',
            'Windows Server 2025 Security Baseline - 2602.zip'
        )
        $supportDefinitions = @(
            foreach ($supportName in $supportNames) {
                $supportPath = Join-Path $supportDirectory $supportName
                Write-Utf8Text -Path $supportPath -Content "pinned-$supportName"
                [ordered]@{
                    id = [IO.Path]::GetFileNameWithoutExtension($supportName)
                    type = 'zip'
                    role = 'support'
                    fileName = $supportName
                    byteLength = (Get-Item -LiteralPath $supportPath).Length
                    sha256 = (Get-FileHash -LiteralPath $supportPath -Algorithm SHA256).Hash
                }
            }
        )
        $supportStateRecords = @($supportDefinitions | ForEach-Object {
            [ordered]@{
                fileName = [string]$_.fileName
                sha256 = [string]$_.sha256
            }
        })
        $manifestMedia = @([ordered]@{
            id = 'server'; type = 'iso'; role = 'server'; fileName = 'server.iso'
            sha256 = 'a' * 64; providesParentDisks = @('Server_G2.vhdx')
        }) + $supportDefinitions
        $manifest = [ordered]@{
            schemaVersion = 1
            lab = '07-deployment-resume'
            media = $manifestMedia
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
            supportMedia = $supportStateRecords
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-state.json') -Content ($state | ConvertTo-Json -Depth 5)

        Assert-Throws {
            & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -WhatIf
        } 'Incremental deployment trusted legacy artifacts without a lifecycle resume record'

        $expectedVMs = @('Resume-DC', 'Resume-Client')
        $attempt = [ordered]@{
            schemaVersion = 1
            lab = '07-deployment-resume'
            startedAtUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
            sourceConfigSha256 = $state.sourceConfigSha256
            runtimeConfigSha256 = $state.runtimeConfigSha256
            deployScriptSha256 = $state.deployScriptSha256
            # The first configuration hook failed, then its source was fixed
            # and safely restaged. Infrastructure identity remains current,
            # but the attempt intentionally carries the old hook hashes.
            configureScriptSha256 = 'f' * 64
            scriptContentSha256 = 'e' * 64
            expectedVMs = $expectedVMs
        }
        Write-Utf8Text -Path (Join-Path $run '.lab-deployment-attempt.json') -Content ($attempt | ConvertTo-Json -Depth 5)
        Write-Utf8Text -Path (Join-Path $run 'Deploy.log') -Content 'PowerShell transcript end'
        Assert-Throws {
            & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -Confirm:$false
        } 'Incremental resume trusted an incomplete MSLab deployment transcript'
        Assert-True (-not (Test-Path -LiteralPath $mslabDeploySentinel)) 'Incomplete resume evidence caused MSLab to be rerun'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run 'configure-ran.txt'))) 'Incomplete resume evidence ran the configuration hook'

        Write-Utf8Text -Path (Join-Path $run 'Deploy.log') -Content @'
Script finished at 07/24/2026 18:47:42 and took 7.584910895 Minutes
PowerShell transcript end
'@
        & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -WhatIf

        Write-Utf8Text -Path (Join-Path $supportDirectory $supportNames[0]) `
            -Content 'tampered baseline'
        Assert-Throws {
            & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -WhatIf
        } 'Deploy trusted staged support media that no longer matched the manifest and preparation state'

        Write-Utf8Text -Path (Join-Path $supportDirectory $supportNames[0]) `
            -Content "pinned-$($supportNames[0])"
        & (Join-Path $tools 'Deploy-Lab.ps1') -Name '07-deployment-resume' -Incremental -Confirm:$false
        Assert-True (-not (Test-Path -LiteralPath $mslabDeploySentinel)) 'Incremental resume reran MSLab after all expected VMs already existed'
        Assert-True (Test-Path -LiteralPath (Join-Path $run 'configure-ran.txt')) 'Incremental resume did not run the configuration hook'
        Assert-True (Test-Path -LiteralPath (Join-Path $run '.lab-deployment.json')) 'Incremental resume did not write completed deployment state'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $run '.lab-deployment-attempt.json'))) 'Incremental resume retained its attempt record after success'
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
        foreach ($sourceRootName in 'tools', 'labs', 'tests') {
            $sourceRoot = Join-Path $repoRoot $sourceRootName
            Get-ChildItem -LiteralPath $sourceRoot -Filter '*.ps1' -File -Recurse |
                ForEach-Object {
                    $tokens = $null
                    $errors = $null
                    [Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$errors) | Out-Null
                    if ($errors.Count) { $failures += "$($_.FullName): $($errors.Message -join ', ')" }
                }
        }
        Assert-True ($failures.Count -eq 0) ($failures -join [Environment]::NewLine)
    }

    It 'defines the three-VM Lab 03 learning foundation' {
        $configPath = Join-Path $repoRoot 'labs\03-windows-laps\LabConfig.ps1'
        $config = & {
            param($Path)
            . $Path
            $LabConfig
        } $configPath

        $vmNames = @($config.VMs | ForEach-Object { [string]$_.VMName })
        Assert-True ($vmNames.Count -eq 2) 'Lab 03 must declare only two members plus MSLab''s implicit DC'
        Assert-True ((@($vmNames) -join '|') -ceq 'Management|Client01') `
            'Lab 03 member topology must be Management and Client01'

        $management = @($config.VMs | Where-Object VMName -eq 'Management')[0]
        $client = @($config.VMs | Where-Object VMName -eq 'Client01')[0]
        Assert-True ($management.ParentVHD -eq 'Win2025_G2.vhdx') `
            'Management must use Desktop Experience for native administration tools'
        Assert-True ($management.MGMTNICs -eq 1 -and $client.MGMTNICs -eq 1) `
            'Lab 03 members must use one management NIC'
        Assert-True ([bool]$client.vTPM -and $client.SecureBoot -eq 'Windows') `
            'Client01 must retain vTPM and Windows Secure Boot'
        Assert-True ($config.CredentialEnvironmentVariable -eq
            'MICROSOFT_LABS_CREDENTIAL_PATH' -and -not $config.AdminPassword) `
            'Lab 03 must use the protected generated-credential channel'

        $manifest = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\03-windows-laps\media.json'
        ) | ConvertFrom-Json
        Assert-True (@($manifest.media).Count -eq 2) `
            'Lab 03 should require only Server and Windows 11 installation media'
        Assert-True (@($manifest.media | Where-Object role -eq 'support').Count -eq 0) `
            'Lab 03 retained lesson-owned SCT support media'
    }

    It 'keeps Lab 03 foundation automation outside the Windows LAPS lesson' {
        $scriptsRoot = Join-Path $repoRoot 'labs\03-windows-laps\scripts'
        $forbiddenCommands = @(
            'Update-LapsADSchema',
            'New-ADOrganizationalUnit',
            'New-ADGroup',
            'New-GPO',
            'New-GPLink',
            'Set-GPRegistryValue',
            'Set-LapsADComputerSelfPermission',
            'Set-LapsADReadPasswordPermission',
            'Set-LapsADResetPasswordPermission',
            'Set-LapsADPasswordExpirationTime',
            'Get-LapsADPassword',
            'Reset-LapsPassword',
            'Invoke-LapsPolicyProcessing',
            'Import-GPO',
            'Set-NetFirewallProfile'
        )
        $violations = @()
        foreach ($path in @(Get-ChildItem -LiteralPath $scriptsRoot -Filter '*.ps1' -File -Recurse)) {
            $tokens = $null
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile(
                $path.FullName,
                [ref]$tokens,
                [ref]$errors
            )
            Assert-True ($errors.Count -eq 0) "$($path.FullName) did not parse"
            $violations += @($ast.FindAll({
                param($node)
                $node -is [Management.Automation.Language.CommandAst] -and
                    $node.GetCommandName() -in $forbiddenCommands
            }, $true) | ForEach-Object {
                "$($path.Name): $($_.GetCommandName())"
            })
        }
        Assert-True ($violations.Count -eq 0) (
            'Lab 03 automation performs learner-owned work: ' +
            ($violations -join ', ')
        )

        $allScriptText = @(
            Get-ChildItem -LiteralPath $scriptsRoot -Filter '*.ps1' -File -Recurse |
                ForEach-Object { Read-Utf8Text -Path $_.FullName }
        ) -join "`n"
        Assert-True ($allScriptText -notmatch
            'MSLab03 - (?:Workstation|Server|Domain|Privileged)|wecutil\.exe|auditpol\.exe') `
            'Lab 03 retained tiering, WEF, audit, or baseline automation'
    }

    It 'keeps the Lab 03 runtime test observational' {
        $testPath = Join-Path $repoRoot 'labs\03-windows-laps\tests\Test-Lab.ps1'
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile(
            $testPath,
            [ref]$tokens,
            [ref]$errors
        )
        Assert-True ($errors.Count -eq 0) 'Lab 03 observational test did not parse'
        $forbidden = @(
            'Start-VM',
            'Stop-VM',
            'Checkpoint-VM',
            'Restore-VMSnapshot',
            'Install-WindowsFeature',
            'Update-LapsADSchema',
            'Enable-LocalUser -Name Administrator',
            'Set-LapsADComputerSelfPermission',
            'Set-LapsADReadPasswordPermission',
            'Set-LapsADResetPasswordPermission',
            'Set-LapsADPasswordExpirationTime',
            'Reset-LapsPassword',
            'Invoke-LapsPolicyProcessing',
            'Invoke-GPUpdate',
            'gpupdate.exe',
            'Repair-ComputerSecureChannel',
            'Reset-ComputerMachinePassword'
        )
        $mutations = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -in $forbidden
        }, $true))
        Assert-True ($mutations.Count -eq 0) `
            'Lab 03 tests contain a remediation, policy-processing, or reset command'

        $source = Read-Utf8Text -Path $testPath
        foreach ($observation in
            'DhcpScopes',
            'DnsZoneReady',
            'SecureChannel',
            'SysvolReady',
            'LapsSchemaAttributes',
            'LapsOuCount',
            'LapsGroupCount',
            'LapsGpoCount',
            'LapsGpoLinked',
            'LapsGpoPolicyValues',
            'LapsDelegationPresent',
            'LapsDelegationIdentities',
            'LapsExtendedRightHolders',
            'LapsPolicyValues',
            'LapsGpoApplied',
            'LapsEventIds',
            'ClientInLapsOu',
            'ClientLapsProperties') {
            Assert-True ($source -cmatch [regex]::Escape($observation)) `
                "Lab 03 test does not observe $observation"
        }
        foreach ($classification in
            'Learner state: CLEAN START',
            'Learner state: CORRECT',
            'Learner state: BROKEN - SCOPE',
            'Learner state: INCOMPLETE') {
            Assert-True ($source -cmatch [regex]::Escape($classification)) `
                "Lab 03 test does not classify '$classification'"
        }
        Assert-True ($source -notmatch 'Get-LapsADPassword') `
            'Lab 03 observation retrieves a learner-owned LAPS password'
    }

    It 'provides authenticated learner session and Foundation reset actions' {
        $labToolPath = Join-Path $repoRoot 'tools\Lab.ps1'
        $labTool = Read-Utf8Text -Path $labToolPath
        $sessionPath = Join-Path $repoRoot `
            'labs\03-windows-laps\scripts\Enter-LearnerSession.ps1'
        $resetPath = Join-Path $repoRoot `
            'labs\03-windows-laps\scripts\Reset-Foundation.ps1'
        $configurePath = Join-Path $repoRoot `
            'labs\03-windows-laps\scripts\Configure.ps1'
        $session = Read-Utf8Text -Path $sessionPath
        $reset = Read-Utf8Text -Path $resetPath
        $configure = Read-Utf8Text -Path $configurePath

        Assert-True ($labTool -match
            "ValidateSet\([^\)]*'Session'[^\)]*'Reset'") `
            'Lab.ps1 does not expose Session and Reset lifecycle actions'
        Assert-True ($session -match 'Enter-PSSession' -and
            $session -match 'Get-Lab03DomainCredential' -and
            $session -notmatch 'GetNetworkCredential|ConvertFrom-SecureString') `
            'The learner session does not use the protected credential safely'
        Assert-True ($labTool -match
            '& \$sessionScript -RunPath \$sessionRunDirectory' -and
            $labTool -match 'Invoke-WithEnvironmentVariables[\s\S]*-ScriptBlock \$invokeSession') `
            'Lab.ps1 does not run the interactive learner session in the current console'
        Assert-True ($configure -match "Checkpoint-VM.*SnapshotName 'Foundation'" -and
            $configure -match "CheckpointType ProductionOnly") `
            'Foundation configuration does not create production checkpoints'
        Assert-True ($configure -match
            "\(\`$prefix \+ 'DC'\)[\r\n\s]+\(\`$prefix \+ 'Management'\)[\r\n\s]+\(\`$prefix \+ 'Client01'\)") `
            'Foundation configuration does not construct three independent VM names'
        Assert-True ($reset -match 'checkpointId' -and $reset -match 'vmId' -and
            $reset -match "Get-VMSnapshot.*Name 'Foundation'" -and
            $reset -match 'Restore-VMSnapshot') `
            'Foundation reset does not authenticate and restore the named checkpoints'
        Assert-True ($labTool -match
            '& \$resetScript -RunPath \$resetRunDirectory -Confirm:\$false' -and
            $labTool -match 'Invoke-WithEnvironmentVariables[\s\S]*-ScriptBlock \$invokeReset') `
            'Lab.ps1 does not pass the reset confirmation switch as a typed PowerShell value'
        Assert-True ($labTool -match
            '\$resetStatus\.StagedDeploymentAuthenticated' -and
            $labTool -match '\$sessionStatus\.StagedDeploymentAuthenticated') `
            'Session and Reset do not permit authenticated staged recovery after source-only drift'
        Assert-True ($reset -notmatch 'parent-disks|ParentDisks|Remove-Item') `
            'Foundation reset can alter parent disks or delete files'
    }

    It 'creates the Foundation checkpoint only after clean-start assertions' {
        $configurePath = Join-Path $repoRoot `
            'labs\03-windows-laps\scripts\Configure.ps1'
        $source = Read-Utf8Text -Path $configurePath
        $checkpointOffset = $source.IndexOf('Checkpoint-VM', [StringComparison]::Ordinal)
        Assert-True ($checkpointOffset -gt 0) 'Lab 03 does not create a Foundation checkpoint'
        foreach ($assertion in
            'LapsOuCount',
            'LapsGroupCount',
            'LapsGpoCount',
            'LapsDelegationPresent',
            'ClientLapsProperties',
            'LapsPolicyValues') {
            $offset = $source.IndexOf($assertion, [StringComparison]::Ordinal)
            Assert-True ($offset -ge 0 -and $offset -lt $checkpointOffset) `
                "Foundation checkpoint precedes the clean-start $assertion assertion"
        }
        Assert-True ($source -notmatch
            'Update-LapsADSchema|New-GPO|Set-LapsAD|Get-LapsADPassword|Invoke-LapsPolicyProcessing') `
            'Foundation configuration still performs a LAPS lesson outcome'
    }

    It 'documents a sequential native-tools Windows LAPS exercise' {
        $learn = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\03-windows-laps\LEARN.md'
        )
        $readme = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\03-windows-laps\README.md'
        )
        foreach ($required in
            '## 1. Inspect the clean start',
            'Predict:',
            'Observe:',
            'Read-only check',
            'Hint 1:',
            'Hint 2:',
            'Update-LapsADSchema',
            'Set-LapsADComputerSelfPermission',
            'New-GPO',
            'Set-LapsADReadPasswordPermission',
            'Set-LapsADResetPasswordPermission',
            'EXPECTED DENIAL',
            'Invoke-LapsPolicyProcessing',
            '## 10. Operate Windows LAPS like help desk',
            'Active Directory Users and Computers',
            'Properties > LAPS',
            'Show password',
            'Copy password',
            'Expire now',
            'Break scope',
            'In your own words',
            'Lab.ps1 Reset 03-windows-laps') {
            Assert-True ($learn -cmatch [regex]::Escape($required)) `
                "Lab 03 learner guide is missing '$required'"
        }
        foreach ($required in
            'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\LAPS',
            'ADPasswordEncryptionEnabled',
            'ADPasswordEncryptionPrincipal',
            '$readerPrincipal',
            '$resetterPrincipal',
            '-DecryptionCredential $readerCredential',
            'DecryptionStatus',
            'PasswordReturned',
            'Learner state: BROKEN - SCOPE') {
            Assert-True ($learn -cmatch [regex]::Escape($required)) `
                "Lab 03 learner guide is missing correctness guard '$required'"
        }
        Assert-True ($learn -notmatch
            'AllowedPrincipals\s+\$(?:readers|resetters)\.SamAccountName') `
            'Lab 03 learner guide uses an unqualified LAPS permission principal'
        Assert-True ($learn -notmatch
            'Get-Acl\s+-LiteralPath\s+["'']AD:\\') `
            'Lab 03 learner guide uses an invalid literal AD provider path'
        Assert-True ($learn -notmatch 'Export-Clixml|Import-Clixml|GetNetworkCredential') `
            'The learner guide asks the learner to extract or manipulate the lab password'
        $foundationCollector = Read-Utf8Text -Path (
            Join-Path $repoRoot (
                'labs\03-windows-laps\scripts\guest\Get-FoundationState.ps1'
            )
        )
        Assert-True ($foundationCollector -notmatch 'Get-Acl\s+-LiteralPath') `
            'The Lab 03 observer uses LiteralPath for an AD provider ACL'
        Assert-True ($foundationCollector -cmatch
            [regex]::Escape("Get-Acl -Path ('AD:' +")) `
            'The Lab 03 observer does not use the valid AD:<distinguished-name> ACL path'
        foreach ($required in
            '## Access the VM desktops with Hyper-V',
            'Basic Session Mode',
            'Clipboard > Type clipboard text',
            'CORP\LabAdmin',
            'Set-Clipboard') {
            Assert-True ($readme -cmatch [regex]::Escape($required)) `
                "Lab 03 README is missing GUI-access guidance '$required'"
        }
        $vmAccess = Read-Utf8Text -Path (
            Join-Path $repoRoot 'docs\vm-access.md'
        )
        foreach ($required in
            '# Access lab VMs',
            'Lab.ps1 Session <lab>',
            'Hyper-V Manager as administrator',
            'Basic Session Mode',
            'Clipboard > Type clipboard text',
            'Set-Clipboard -Value',
            'Requirements for future lab documentation') {
            Assert-True ($vmAccess -cmatch [regex]::Escape($required)) `
                "Repository VM-access guide is missing '$required'"
        }
        $templateReadme = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\_template\README.md'
        )
        Assert-True ($templateReadme -cmatch
            [regex]::Escape('../../docs/vm-access.md')) `
            'The lab template does not link to the repository VM-access guide'
        $learningModel = Read-Utf8Text -Path (
            Join-Path $repoRoot 'docs\learning-model.md'
        )
        foreach ($required in
            '## Engineering and everyday operations',
            'day-two operations',
            'real operational role',
            'interface normally used') {
            Assert-True ($learningModel -cmatch [regex]::Escape($required)) `
                "The learning model is missing operational-interface guidance '$required'"
        }
        $templateLearn = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\_template\LEARN.md'
        )
        Assert-True ($templateLearn -cmatch
            [regex]::Escape('## Operate it like an administrator')) `
            'The LEARN template does not require a day-two operational exercise'
    }

    It 'defines the four-VM Lab 04 enterprise-topology foundation' {
        $configPath = Join-Path $repoRoot `
            'labs\04-ad-enterprise-topology\LabConfig.ps1'
        $config = & {
            param($Path)
            . $Path
            $LabConfig
        } $configPath

        $vmNames = @($config.VMs | ForEach-Object { [string]$_.VMName })
        Assert-True ($vmNames.Count -eq 3) `
            'Lab 04 must declare three members plus MSLab''s implicit DC'
        Assert-True ((@($vmNames) -join '|') -ceq 'Management|DC02|RODC01') `
            'Lab 04 members must be Management, DC02, and RODC01'
        Assert-True (@($config.VMs | Where-Object {
            $_.ParentVHD -ne 'Win2025_G2.vhdx' -or $_.MGMTNICs -ne 1
        }).Count -eq 0) `
            'Lab 04 members must use one NIC and Windows Server Desktop Experience'
        Assert-True ($config.DHCPscope -eq '10.0.0.0') `
            'Lab 04 requires the documented 10.0.0.0/24 foundation network'
        Assert-True ($config.CredentialEnvironmentVariable -eq
            'MICROSOFT_LABS_CREDENTIAL_PATH' -and -not $config.AdminPassword) `
            'Lab 04 must use the protected generated-credential channel'

        $manifest = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\04-ad-enterprise-topology\media.json'
        ) | ConvertFrom-Json
        Assert-True (@($manifest.media).Count -eq 1 -and
            @($manifest.media | Where-Object role -eq 'server').Count -eq 1) `
            'Lab 04 should require only the pinned Windows Server media'
    }

    It 'keeps Lab 04 foundation automation outside the topology lesson' {
        $scriptsRoot = Join-Path $repoRoot `
            'labs\04-ad-enterprise-topology\scripts'
        $forbiddenCommands = @(
            'Install-ADDSDomainController',
            'Uninstall-ADDSDomainController',
            'New-ADReplicationSite',
            'New-ADReplicationSubnet',
            'New-ADReplicationSiteLink',
            'Set-ADReplicationSiteLink',
            'Move-ADDirectoryServer',
            'Move-ADDirectoryServerOperationMasterRole',
            'Add-KdsRootKey',
            'New-ADServiceAccount',
            'Install-ADServiceAccount',
            'New-GPO',
            'New-GPLink',
            'Set-GPRegistryValue',
            'Remove-ADDomainControllerPasswordReplicationPolicy',
            'Add-ADDomainControllerPasswordReplicationPolicy'
        )
        $violations = @()
        foreach ($path in @(Get-ChildItem -LiteralPath $scriptsRoot `
                -Filter '*.ps1' -File -Recurse)) {
            $tokens = $null
            $errors = $null
            $ast = [Management.Automation.Language.Parser]::ParseFile(
                $path.FullName,
                [ref]$tokens,
                [ref]$errors
            )
            Assert-True ($errors.Count -eq 0) "$($path.FullName) did not parse"
            $violations += @($ast.FindAll({
                param($node)
                $node -is [Management.Automation.Language.CommandAst] -and
                    $node.GetCommandName() -in $forbiddenCommands
            }, $true) | ForEach-Object {
                "$($path.Name): $($_.GetCommandName())"
            })
        }
        Assert-True ($violations.Count -eq 0) (
            'Lab 04 automation performs learner-owned work: ' +
            ($violations -join ', ')
        )

        $configure = Read-Utf8Text -Path (
            Join-Path $scriptsRoot 'Configure.ps1'
        )
        foreach ($cleanAssertion in
            'DomainControllers',
            'LabSiteCount',
            'LabSubnetCount',
            'LabSiteLinkCount',
            'KdsRootKeyCount',
            'GmsaCount',
            'TimeGpoCount') {
            Assert-True ($configure -cmatch [regex]::Escape($cleanAssertion)) `
                "Lab 04 Foundation does not assert absent $cleanAssertion"
        }
        Assert-True ($configure -match
            "Checkpoint-VM.*SnapshotName 'Foundation'") `
            'Lab 04 Foundation does not create the reset checkpoint'
    }

    It 'keeps Lab 04 tests observational and documents native operations' {
        $testPath = Join-Path $repoRoot `
            'labs\04-ad-enterprise-topology\tests\Test-Lab.ps1'
        $tokens = $null
        $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile(
            $testPath,
            [ref]$tokens,
            [ref]$errors
        )
        Assert-True ($errors.Count -eq 0) 'Lab 04 observational test did not parse'
        $forbidden = @(
            'Start-VM',
            'Stop-VM',
            'Checkpoint-VM',
            'Restore-VMSnapshot',
            'Install-WindowsFeature',
            'Install-ADDSDomainController',
            'Uninstall-ADDSDomainController',
            'New-ADReplicationSite',
            'New-ADReplicationSubnet',
            'New-ADReplicationSiteLink',
            'Move-ADDirectoryServerOperationMasterRole',
            'Add-KdsRootKey',
            'New-ADServiceAccount',
            'Install-ADServiceAccount',
            'New-GPO',
            'New-GPLink',
            'Invoke-GPUpdate',
            'gpupdate.exe',
            'Restart-Service'
        )
        $mutations = @($ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -and
                $node.GetCommandName() -in $forbidden
        }, $true))
        Assert-True ($mutations.Count -eq 0) `
            'Lab 04 tests contain learner configuration, remediation, or reset'

        $testSource = Read-Utf8Text -Path $testPath
        foreach ($classification in
            'Learner state: CLEAN START',
            'Learner state: CONFIGURED',
            'Learner state: BROKEN - REPLICATION',
            'Learner state: INCOMPLETE') {
            Assert-True ($testSource -cmatch [regex]::Escape($classification)) `
                "Lab 04 test does not classify '$classification'"
        }

        $learn = Read-Utf8Text -Path (
            Join-Path $repoRoot 'labs\04-ad-enterprise-topology\LEARN.md'
        )
        foreach ($required in
            '## 1. Confirm the starting point',
            'Active Directory Sites and Services',
            'Server Manager',
            'Group Policy Management',
            'Active Directory Administrative Center',
            'repadmin /replsummary',
            'dcdiag /e /test:Replications',
            'w32tm /monitor',
            '## 11. Operate it like an administrator',
            'Help desk:',
            'Server administrator:',
            'Identity operations:',
            'Higher-tier support:',
            '## 12. Break, diagnose, and repair replication',
            '+DISABLE_OUTBOUND_REPL',
            '-DISABLE_OUTBOUND_REPL',
            '## 13. Practice metadata cleanup',
            'Lab.ps1 Reset 04-ad-enterprise-topology',
            'Model answer') {
            Assert-True ($learn -cmatch [regex]::Escape($required)) `
                "Lab 04 learner guide is missing '$required'"
        }
        Assert-True ($learn -notmatch
            '(?im)^\s*Install-ADDSDomainController\b') `
            'Lab 04 learner guide replaces normal GUI promotion with a script'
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
