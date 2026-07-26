#Requires -Version 5.1
Set-StrictMode -Version Latest

function Assert-LabName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if ($Name -cnotmatch '^\d{2}-[a-z0-9]+(?:-[a-z0-9]+)*$') {
        throw "Invalid lab name '$Name'. Expected NN-short-name using lowercase letters, numbers, and hyphens."
    }
}

function Assert-SafeChildPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Path,
        [string]$Description = 'Path'
    )

    $rootFull = [IO.Path]::GetFullPath($Root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $pathFull = [IO.Path]::GetFullPath($Path)
    $prefix = $rootFull + [IO.Path]::DirectorySeparatorChar

    if (-not $pathFull.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "$Description '$pathFull' must be inside '$rootFull'."
    }

    return $pathFull
}

function Remove-FileSystemEntryWithoutFollowingLinks {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $isReparsePoint = ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0
    $isDirectory = $item.PSIsContainer -or
        (($item.Attributes -band [IO.FileAttributes]::Directory) -ne 0)

    if ($isReparsePoint) {
        # Never recurse through a junction or symbolic link. Windows PowerShell
        # 5.1 can also throw a NullReferenceException when Remove-Item targets a
        # directory junction, whereas the .NET calls remove only the link entry.
        if ($isDirectory) {
            [IO.Directory]::Delete($item.FullName)
        } else {
            [IO.File]::Delete($item.FullName)
        }
        return
    }

    if (-not $isDirectory) {
        Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
        return
    }

    foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force -ErrorAction Stop)) {
        Remove-FileSystemEntryWithoutFollowingLinks -Path $child.FullName
    }
    Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
}

function Remove-LabRunDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RunsRoot,
        [Parameter(Mandatory)][string]$Name
    )

    Assert-LabName -Name $Name
    $runDirectory = Assert-SafeChildPath -Root $RunsRoot -Path (Join-Path $RunsRoot $Name) `
        -Description 'Lab run directory'
    if (-not (Test-Path -LiteralPath $runDirectory)) { return $false }

    $runItem = Get-Item -LiteralPath $runDirectory -Force -ErrorAction Stop
    if (-not $runItem.PSIsContainer -and
        ($runItem.Attributes -band [IO.FileAttributes]::Directory) -eq 0) {
        throw "Lab run path is not a directory: $runDirectory"
    }

    $tombstoneName = '.purging-{0}-{1}' -f $Name, [Guid]::NewGuid().ToString('N')
    $tombstone = Assert-SafeChildPath -Root $RunsRoot -Path (Join-Path $RunsRoot $tombstoneName) `
        -Description 'Lab purge tombstone'
    Move-Item -LiteralPath $runDirectory -Destination $tombstone -ErrorAction Stop

    try {
        Remove-FileSystemEntryWithoutFollowingLinks -Path $tombstone
    } catch {
        throw "Lab run was isolated at '$tombstone' but could not be completely deleted: $($_.Exception.Message)"
    }
    if ((Test-Path -LiteralPath $runDirectory) -or (Test-Path -LiteralPath $tombstone)) {
        throw "Lab run directory still exists after purge: $runDirectory"
    }
    return $true
}

function Test-IsAdministrator {
    [CmdletBinding()]
    param()

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Administrator {
    [CmdletBinding()]
    param([string]$Operation = 'This operation')

    if (-not (Test-IsAdministrator)) {
        throw "$Operation requires an elevated PowerShell session. Reopen PowerShell with Run as administrator and retry the same command."
    }
}

function Get-LabCredentialEnvironmentVariable {
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$LabConfig)

    if (-not $LabConfig.Contains('CredentialEnvironmentVariable')) { return $null }

    $name = [string]$LabConfig.CredentialEnvironmentVariable
    if ($name -cne 'MICROSOFT_LABS_CREDENTIAL_PATH') {
        throw "CredentialEnvironmentVariable must be exactly 'MICROSOFT_LABS_CREDENTIAL_PATH'."
    }
    return $name
}

function Get-LabCredentialPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunDirectory)

    return Join-Path $RunDirectory '.lab-credential.clixml'
}

function Get-LabHydrationSwitchNames {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunDirectory)

    $names = [Collections.Generic.List[string]]::new()
    foreach ($log in @(Get-ChildItem -LiteralPath $RunDirectory `
        -Filter 'CreateParentDisks*.log' -File -ErrorAction SilentlyContinue)) {
        $text = Read-Utf8Text -Path $log.FullName
        foreach ($match in [regex]::Matches(
            $text,
            '(?i)\bDC_HydrationSwitch_[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b'
        )) {
            if (-not $names.Contains($match.Value)) { $names.Add($match.Value) }
        }
    }
    return @($names | Sort-Object)
}

function Assert-LabRuntimeCredential {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][Management.Automation.PSCredential]$Credential,
        [Parameter(Mandatory)][string]$ExpectedUserName
    )

    if ([string]::IsNullOrWhiteSpace($ExpectedUserName)) {
        throw 'The expected runtime credential user name cannot be empty.'
    }
    if ([string]::IsNullOrWhiteSpace($Credential.UserName) -or $null -eq $Credential.Password) {
        throw 'The runtime credential must contain a user name and password.'
    }
    if (-not $Credential.UserName.Equals($ExpectedUserName, [StringComparison]::OrdinalIgnoreCase)) {
        throw "The runtime credential user name must be '$ExpectedUserName'."
    }

    $upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'
    $lower = 'abcdefghijklmnopqrstuvwxyz'
    $digits = '0123456789'
    $symbols = '!@#%^*-_=+'
    $allowed = $upper + $lower + $digits + $symbols
    $passwordPointer = [IntPtr]::Zero
    try {
        $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Credential.Password)
        $passwordByteLength = [Runtime.InteropServices.Marshal]::ReadInt32($passwordPointer, -4)
        $passwordLength = [int]($passwordByteLength / 2)
        $hasUpper = $false
        $hasLower = $false
        $hasDigit = $false
        $hasSymbol = $false
        $hasUnsafeCharacter = $false

        for ($index = 0; $index -lt $passwordLength; $index++) {
            $characterValue = [int][Runtime.InteropServices.Marshal]::ReadInt16(
                $passwordPointer,
                $index * 2
            ) -band 0xFFFF
            $character = [char]$characterValue
            if ($upper.IndexOf($character) -ge 0) { $hasUpper = $true }
            if ($lower.IndexOf($character) -ge 0) { $hasLower = $true }
            if ($digits.IndexOf($character) -ge 0) { $hasDigit = $true }
            if ($symbols.IndexOf($character) -ge 0) { $hasSymbol = $true }
            if ($allowed.IndexOf($character) -lt 0) { $hasUnsafeCharacter = $true }
        }

        $containsHydrationAccountName = $false
        $hydrationAccountNames = @(
            $ExpectedUserName,
            'Administrator',
            'SQL_SA',
            'SQL_Agent',
            'VMM_SA'
        ) | Sort-Object -Unique
        foreach ($accountName in $hydrationAccountNames) {
            if ($accountName.Length -le $passwordLength) {
                for ($start = 0; $start -le $passwordLength - $accountName.Length; $start++) {
                    $matches = $true
                    for ($offset = 0; $offset -lt $accountName.Length; $offset++) {
                        $passwordCharacterValue =
                            [int][Runtime.InteropServices.Marshal]::ReadInt16(
                                $passwordPointer,
                                ($start + $offset) * 2
                            ) -band 0xFFFF
                        $passwordCharacter = [char]$passwordCharacterValue
                        if ([char]::ToUpperInvariant($passwordCharacter) -ne
                            [char]::ToUpperInvariant($accountName[$offset])) {
                            $matches = $false
                            break
                        }
                    }
                    if ($matches) {
                        $containsHydrationAccountName = $true
                        break
                    }
                }
            }
            if ($containsHydrationAccountName) { break }
        }

        if ($passwordLength -lt 20 -or $passwordLength -gt 127 -or
            -not $hasUpper -or -not $hasLower -or -not $hasDigit -or
            -not $hasSymbol -or $hasUnsafeCharacter -or $containsHydrationAccountName) {
            throw ('The runtime credential password must be 20-127 characters, contain ' +
                'uppercase, lowercase, digit, and symbol characters, use only letters, ' +
                'digits, and !@#%^*-_=+, and not contain an account name used during ' +
                'hydration. Omit -Credential to let the tool generate one.')
        }
    } finally {
        if ($passwordPointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer)
        }
    }
}

function Get-LabCryptographicRandomIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [Security.Cryptography.RandomNumberGenerator]$RandomNumberGenerator,
        [Parameter(Mandatory)][ValidateRange(1, 255)][int]$UpperBound
    )

    $buffer = New-Object byte[] 1
    $limit = 256 - (256 % $UpperBound)
    do {
        $RandomNumberGenerator.GetBytes($buffer)
    } while ($buffer[0] -ge $limit)
    return [int]($buffer[0] % $UpperBound)
}

function New-LabRuntimeCredential {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$UserName,
        [ValidateRange(20, 127)][int]$Length = 32
    )

    if ([string]::IsNullOrWhiteSpace($UserName)) {
        throw 'The runtime credential user name cannot be empty.'
    }

    $sets = @(
        'ABCDEFGHJKLMNPQRSTUVWXYZ',
        'abcdefghijkmnopqrstuvwxyz',
        '23456789',
        '!@#%^*-_=+'
    )
    $all = $sets -join ''
    $randomNumberGenerator = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        for ($attempt = 1; $attempt -le 10; $attempt++) {
            $characters = New-Object Collections.Generic.List[char]
            $securePassword = New-Object Security.SecureString
            $accepted = $false
            try {
                foreach ($set in $sets) {
                    $characters.Add($set[
                        (Get-LabCryptographicRandomIndex `
                            -RandomNumberGenerator $randomNumberGenerator `
                            -UpperBound $set.Length)
                    ])
                }
                while ($characters.Count -lt $Length) {
                    $characters.Add($all[
                        (Get-LabCryptographicRandomIndex `
                            -RandomNumberGenerator $randomNumberGenerator `
                            -UpperBound $all.Length)
                    ])
                }
                for ($index = $characters.Count - 1; $index -gt 0; $index--) {
                    $swapIndex = Get-LabCryptographicRandomIndex `
                        -RandomNumberGenerator $randomNumberGenerator `
                        -UpperBound ($index + 1)
                    $temporary = $characters[$index]
                    $characters[$index] = $characters[$swapIndex]
                    $characters[$swapIndex] = $temporary
                }
                foreach ($character in $characters) {
                    $securePassword.AppendChar($character)
                }
                $securePassword.MakeReadOnly()
                $credential = New-Object Management.Automation.PSCredential(
                    $UserName,
                    $securePassword
                )
                Assert-LabRuntimeCredential -Credential $credential -ExpectedUserName $UserName
                $accepted = $true
                return $credential
            } catch {
                if ($attempt -eq 10) {
                    throw "Unable to generate a valid runtime credential: $($_.Exception.Message)"
                }
            } finally {
                for ($index = 0; $index -lt $characters.Count; $index++) {
                    $characters[$index] = [char]0
                }
                $characters.Clear()
                if (-not $accepted) { $securePassword.Dispose() }
            }
        }
    } finally {
        $randomNumberGenerator.Dispose()
    }
}

function Import-LabCredentialFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$ExpectedUserName
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "The lab credential file is missing: $Path"
    }
    try {
        $credential = Import-Clixml -LiteralPath $Path -ErrorAction Stop
    } catch {
        throw "The lab credential file is unreadable by the current Windows account: $Path. $($_.Exception.Message)"
    }
    if ($credential -isnot [Management.Automation.PSCredential] -or
        [string]::IsNullOrWhiteSpace($credential.UserName) -or $null -eq $credential.Password) {
        throw "The lab credential file does not contain a usable PSCredential: $Path"
    }
    $policyUserName = if ($PSBoundParameters.ContainsKey('ExpectedUserName')) {
        $ExpectedUserName
    } else {
        $credential.UserName
    }
    Assert-LabRuntimeCredential -Credential $credential -ExpectedUserName $policyUserName
    return $credential
}

function Test-LabCredentialEqual {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][Management.Automation.PSCredential]$Left,
        [Parameter(Mandatory)][Management.Automation.PSCredential]$Right
    )

    if ([string]::IsNullOrWhiteSpace($Left.UserName) -or
        [string]::IsNullOrWhiteSpace($Right.UserName) -or
        $null -eq $Left.Password -or $null -eq $Right.Password) { return $false }
    if (-not $Left.UserName.Equals($Right.UserName, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $leftPointer = [IntPtr]::Zero
    $rightPointer = [IntPtr]::Zero
    try {
        $leftPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Left.Password)
        $rightPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Right.Password)
        $leftByteLength = [Runtime.InteropServices.Marshal]::ReadInt32($leftPointer, -4)
        $rightByteLength = [Runtime.InteropServices.Marshal]::ReadInt32($rightPointer, -4)
        if ($leftByteLength -ne $rightByteLength) { return $false }
        for ($offset = 0; $offset -lt $leftByteLength; $offset += 2) {
            if ([Runtime.InteropServices.Marshal]::ReadInt16($leftPointer, $offset) -ne
                [Runtime.InteropServices.Marshal]::ReadInt16($rightPointer, $offset)) { return $false }
        }
        return $true
    } finally {
        if ($leftPointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($leftPointer)
        }
        if ($rightPointer -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($rightPointer)
        }
    }
}

function Set-LabCredentialFileAcl {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent().User
    if ($null -eq $currentUser) { throw 'The current Windows security identifier is unavailable.' }

    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($existingRule in @($acl.Access)) {
        [void]$acl.RemoveAccessRuleAll($existingRule)
    }
    $rule = New-Object Security.AccessControl.FileSystemAccessRule(
        $currentUser,
        [Security.AccessControl.FileSystemRights]::FullControl,
        [Security.AccessControl.InheritanceFlags]::None,
        [Security.AccessControl.PropagationFlags]::None,
        [Security.AccessControl.AccessControlType]::Allow
    )
    [void]$acl.AddAccessRule($rule)
    $file = New-Object IO.FileInfo($Path)
    $file.SetAccessControl($acl)
}

function Export-LabCredentialFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][Management.Automation.PSCredential]$Credential,
        [Parameter(Mandatory)][string]$Path,
        [string]$ExpectedUserName
    )

    $policyUserName = if ($PSBoundParameters.ContainsKey('ExpectedUserName')) {
        $ExpectedUserName
    } else {
        $Credential.UserName
    }
    Assert-LabRuntimeCredential -Credential $Credential -ExpectedUserName $policyUserName
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        throw "The lab run directory does not exist: $parent"
    }

    $temporaryPath = Join-Path $parent ('.credential-{0}.clixml' -f [Guid]::NewGuid().ToString('N'))
    try {
        $Credential | Export-Clixml -LiteralPath $temporaryPath -ErrorAction Stop
        Set-LabCredentialFileAcl -Path $temporaryPath
        $roundTrip = Import-LabCredentialFile -Path $temporaryPath `
            -ExpectedUserName $policyUserName
        if (-not (Test-LabCredentialEqual -Left $Credential -Right $roundTrip)) {
            throw 'The protected lab credential did not round-trip correctly.'
        }
        Move-Item -LiteralPath $temporaryPath -Destination $Path -Force -ErrorAction Stop
        Set-LabCredentialFileAcl -Path $Path
    } finally {
        Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
    }
    return $Path
}

function Get-LabCredentialEnvironment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$LabConfig,
        [Parameter(Mandatory)][string]$RunDirectory,
        [switch]$RequireCredential
    )

    $name = Get-LabCredentialEnvironmentVariable -LabConfig $LabConfig
    $environmentVariables = @{}
    if (-not $name) { return $environmentVariables }

    $path = Get-LabCredentialPath -RunDirectory $RunDirectory
    if ($RequireCredential) {
        if (-not $LabConfig.Contains('DomainAdminName') -or
            [string]::IsNullOrWhiteSpace([string]$LabConfig.DomainAdminName)) {
            throw 'A credential-channel lab must declare DomainAdminName.'
        }
        Import-LabCredentialFile -Path $path `
            -ExpectedUserName ([string]$LabConfig.DomainAdminName) | Out-Null
    }
    $environmentVariables[$name] = $path
    return $environmentVariables
}

function Invoke-WithEnvironmentVariables {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][Collections.IDictionary]$EnvironmentVariables,
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @()
    )

    $original = @()
    $processEnvironment = [Environment]::GetEnvironmentVariables('Process')
    foreach ($entry in $EnvironmentVariables.GetEnumerator()) {
        $name = [string]$entry.Key
        if ($name -cnotmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
            throw "Unsafe process environment variable name: '$name'."
        }
        if ($null -eq $entry.Value) { throw "Process environment variable '$name' cannot be null." }

        $existingName = @($processEnvironment.Keys | Where-Object {
            ([string]$_).Equals($name, [StringComparison]::OrdinalIgnoreCase)
        } | Select-Object -First 1)
        $wasPresent = $existingName.Count -eq 1
        $previousValue = if ($wasPresent) { [string]$processEnvironment[$existingName[0]] } else { $null }
        $original += [PSCustomObject]@{
            Name = $name
            WasPresent = $wasPresent
            Value = $previousValue
        }
    }

    try {
        foreach ($entry in $EnvironmentVariables.GetEnumerator()) {
            [Environment]::SetEnvironmentVariable([string]$entry.Key, [string]$entry.Value, 'Process')
        }
        & $ScriptBlock @ArgumentList
    } finally {
        foreach ($entry in $original) {
            $restoreValue = if ($entry.WasPresent) { [string]$entry.Value } else { $null }
            [Environment]::SetEnvironmentVariable([string]$entry.Name, $restoreValue, 'Process')
        }
    }
}

function Invoke-WindowsPowerShellFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$ArgumentList = @(),
        [Collections.IDictionary]$EnvironmentVariables = @{}
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "PowerShell script not found: $Path"
    }

    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $invokeChild = {
        & $powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $Path @ArgumentList
        if ($LASTEXITCODE -ne 0) {
            throw "PowerShell script failed with exit code $LASTEXITCODE`: $Path"
        }
    }.GetNewClosure()
    if ($EnvironmentVariables.Count) {
        Invoke-WithEnvironmentVariables -EnvironmentVariables $EnvironmentVariables -ScriptBlock $invokeChild
    } else {
        & $invokeChild
    }
}

function ConvertTo-SingleQuotedPowerShellLiteral {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Value)

    return "'" + $Value.Replace("'", "''") + "'"
}

function Test-LabRuntimeOverrides {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigText)

    $begin = '# BEGIN microsoft-labs runtime overrides'
    $end = '# END microsoft-labs runtime overrides'
    $beginIndex = $ConfigText.IndexOf($begin, [StringComparison]::Ordinal)
    $endIndex = $ConfigText.IndexOf($end, [StringComparison]::Ordinal)
    if ($beginIndex -lt 0 -or $endIndex -le $beginIndex -or
        $ConfigText.LastIndexOf($begin, [StringComparison]::Ordinal) -ne $beginIndex -or
        $ConfigText.LastIndexOf($end, [StringComparison]::Ordinal) -ne $endIndex) { return $false }
    if ($ConfigText.Substring($endIndex + $end.Length).Trim()) { return $false }

    $overlay = $ConfigText.Substring($beginIndex, ($endIndex + $end.Length) - $beginIndex)
    $lines = @($overlay -split "`r?`n")
    if ($lines.Count -ne 7) { return $false }
    if ($lines[0] -cne $begin -or
        $lines[1] -cnotmatch "^\`$LabConfig\.ServerISOFolder = '(?:[^']|'')+'$" -or
        $lines[2] -cne '$LabConfig.AutoCleanUp = $true' -or
        $lines[3] -cne '$LabConfig.AutoClosePSWindows = $true' -or
        $lines[4] -cne "if (-not `$LabConfig.ContainsKey('TelemetryLevel')) { `$LabConfig.TelemetryLevel = 'None' }" -or
        $lines[5] -cne "if (-not `$LabConfig.ContainsKey('AutoStartAfterDeploy')) { `$LabConfig.AutoStartAfterDeploy = 'All' }" -or
        $lines[6] -cne $end) { return $false }
    return $true
}

function Test-LabRuntimeConfigAuthenticated {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$RuntimeConfigPath,
        [Parameter(Mandatory)][string]$SourceConfigPath,
        [Parameter(Mandatory)][string]$StatePath
    )

    if (-not (Test-Path -LiteralPath $RuntimeConfigPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $SourceConfigPath -PathType Leaf)) { return $false }
    $runtimeText = Read-Utf8Text -Path $RuntimeConfigPath
    if (-not (Test-LabRuntimeOverrides -ConfigText $runtimeText)) { return $false }

    $marker = '# BEGIN microsoft-labs runtime overrides'
    $markerIndex = $runtimeText.IndexOf($marker, [StringComparison]::Ordinal)
    if ($markerIndex -ge 0) {
        $runtimeBase = $runtimeText.Substring(0, $markerIndex).TrimEnd("`r", "`n")
        $sourceBase = (Read-Utf8Text -Path $SourceConfigPath).TrimEnd("`r", "`n")
        if ($runtimeBase -ceq $sourceBase) { return $true }
    }

    if (-not (Test-Path -LiteralPath $StatePath -PathType Leaf)) { return $false }
    try {
        $state = Read-Utf8Text -Path $StatePath | ConvertFrom-Json
        $properties = @($state.PSObject.Properties.Name)
        return $properties -contains 'schemaVersion' -and $state.schemaVersion -eq 1 -and
            $properties -contains 'lab' -and $state.lab -eq $Name -and
            $properties -contains 'runtimeConfigSha256' -and
            $state.runtimeConfigSha256 -eq (Get-FileHash -LiteralPath $RuntimeConfigPath -Algorithm SHA256).Hash
    } catch {
        return $false
    }
}

function Get-LabHydrationFingerprint {
    [CmdletBinding()]
    param([Parameter(Mandatory)][Collections.IDictionary]$LabConfig)

    # VM definitions and runner-only consent/lifecycle values do not affect the
    # reusable hydrated DC. Everything else is treated conservatively.
    $excludedKeys = @(
        'VMs', 'ServerISOFolder', 'AutoCleanUp',
        'AutoClosePSWindows', 'AutoStartAfterDeploy', 'TelemetryLevel',
        'TelemetryLevelSource', 'TelemetryNickName'
    )
    $hydrationConfig = [ordered]@{}
    foreach ($key in @($LabConfig.Keys | Sort-Object)) {
        if ([string]$key -notin $excludedKeys) { $hydrationConfig[[string]$key] = $LabConfig[$key] }
    }
    return ($hydrationConfig | ConvertTo-Json -Depth 30 -Compress)
}

function Get-DirectoryContentSha256 {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $null }

    $root = [IO.Path]::GetFullPath($Path).TrimEnd(
        [IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $records = @(
        Get-ChildItem -LiteralPath $root -File -Recurse -Force |
            Sort-Object FullName |
            ForEach-Object {
                $relativePath = $_.FullName.Substring($root.Length).TrimStart('\', '/')
                $relativePath = $relativePath.Replace('\', '/')
                '{0}|{1}' -f $relativePath,
                    (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            }
    )
    $canonical = [string]::Join("`n", $records)
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($canonical)
        return ([BitConverter]::ToString($sha256.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha256.Dispose()
    }
}

function Get-AuthenticatedLabSupportMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][string]$RunDirectory
    )

    $supportDirectory = Join-Path $RunDirectory 'LabSupport'
    $records = @(
        foreach ($media in @($Manifest.media)) {
            $role = if ($media.PSObject.Properties.Name -contains 'role') { [string]$media.role } else { '' }
            if ($role -ne 'support') { continue }

            $fileName = [string]$media.fileName
            if (-not $fileName -or [IO.Path]::GetFileName($fileName) -ne $fileName) {
                throw "Support-media fileName must be a leaf name: '$fileName'."
            }
            $path = Join-Path $supportDirectory $fileName
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                throw "Staged support media is missing: $path"
            }

            $item = Get-Item -LiteralPath $path -ErrorAction Stop
            if ($media.PSObject.Properties.Name -contains 'byteLength') {
                $expectedLength = 0L
                if (-not [long]::TryParse([string]$media.byteLength, [ref]$expectedLength) -or
                    $expectedLength -lt 0) {
                    throw "Support-media byteLength is invalid for '$fileName'."
                }
                if ($item.Length -ne $expectedLength) {
                    throw "Staged support-media byte length mismatch for '$fileName'. Expected $expectedLength, got $($item.Length)."
                }
            }

            $expectedSha256 = [string]$media.sha256
            if ($expectedSha256 -notmatch '^[a-fA-F0-9]{64}$') {
                throw "Support-media SHA-256 is invalid for '$fileName'."
            }
            $actualSha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actualSha256 -ne $expectedSha256) {
                throw "Staged support-media checksum mismatch for '$fileName'."
            }
            [PSCustomObject][ordered]@{
                fileName = $fileName
                sha256 = $actualSha256
            }
        }
    )
    return $records
}

function Sync-LabSupportMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][string]$MediaRoot,
        [Parameter(Mandatory)][string]$RunDirectory
    )

    $supportDirectory = Join-Path $RunDirectory 'LabSupport'
    if (Test-Path -LiteralPath $supportDirectory) {
        Remove-FileSystemEntryWithoutFollowingLinks -Path $supportDirectory
    }
    New-Item -ItemType Directory -Path $supportDirectory -Force | Out-Null

    foreach ($media in @($Manifest.media)) {
        $role = if ($media.PSObject.Properties.Name -contains 'role') { [string]$media.role } else { '' }
        if ($role -ne 'support') { continue }

        $fileName = [string]$media.fileName
        if (-not $fileName -or [IO.Path]::GetFileName($fileName) -ne $fileName) {
            throw "Support-media fileName must be a leaf name: '$fileName'."
        }
        $sourcePath = Join-Path $MediaRoot $fileName
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            throw "Support media not found: $sourcePath"
        }
        if ($media.PSObject.Properties.Name -contains 'byteLength') {
            $expectedLength = 0L
            if (-not [long]::TryParse([string]$media.byteLength, [ref]$expectedLength) -or
                $expectedLength -lt 0) {
                throw "Support-media byteLength is invalid for '$fileName'."
            }
            $sourceLength = (Get-Item -LiteralPath $sourcePath -ErrorAction Stop).Length
            if ($sourceLength -ne $expectedLength) {
                throw "Support-media byte length mismatch for '$fileName'. Expected $expectedLength, got $sourceLength."
            }
        }
        Copy-Item -LiteralPath $sourcePath -Destination (Join-Path $supportDirectory $fileName) -Force
    }

    return @(Get-AuthenticatedLabSupportMedia -Manifest $Manifest -RunDirectory $RunDirectory)
}

function Assert-PinnedMSLabScriptSet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$ToolsRoot,
        [Parameter(Mandatory)][string]$RunDirectory,
        [Parameter(Mandatory)][Collections.IDictionary]$ScriptMap
    )

    $version = Read-ManifestValue -Path (Join-Path $ToolsRoot 'mslab.version')
    $checksum = Read-ManifestValue -Path (Join-Path $ToolsRoot 'mslab.sha256')
    $dependencyRoot = Join-Path $RepoRoot ".run\mslab\$version"
    $markerPath = Join-Path $dependencyRoot '.archive.sha256'
    $pinnedScripts = Join-Path $dependencyRoot 'Scripts'
    if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf) -or
        (Read-ManifestValue -Path $markerPath) -ne $checksum) {
        throw "The cached MSLab dependency does not match the repository pin: $dependencyRoot"
    }

    foreach ($runtimeName in $ScriptMap.Keys) {
        $pinnedName = [string]$ScriptMap[$runtimeName]
        $runtimePath = Join-Path $RunDirectory ([string]$runtimeName)
        $pinnedPath = Join-Path $pinnedScripts $pinnedName
        if (-not (Test-Path -LiteralPath $runtimePath -PathType Leaf) -or
            -not (Test-Path -LiteralPath $pinnedPath -PathType Leaf) -or
            (Get-FileHash -LiteralPath $runtimePath -Algorithm SHA256).Hash -ne
                (Get-FileHash -LiteralPath $pinnedPath -Algorithm SHA256).Hash) {
            throw "Runtime MSLab script '$runtimeName' does not match pinned '$pinnedName'. Refresh or rebuild the run before executing it: $runtimePath"
        }
    }
}

function Assert-FileSha256 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedSha256,
        [string]$Description = 'File'
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "$Description not found: $Path"
    }
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
    if ($actual -ne $ExpectedSha256) {
        throw "$Description checksum mismatch at $Path. Expected $($ExpectedSha256.ToLowerInvariant()), got $($actual.ToLowerInvariant())."
    }
}

function Read-Utf8Text {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $utf8 = New-Object Text.UTF8Encoding($false, $true)
    return [IO.File]::ReadAllText($Path, $utf8)
}

function Write-Utf8Text {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content
    )

    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Test-LabDeploymentTranscript {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][string]$StartedAtUtc,
        [AllowNull()][string]$ExpectedSha256
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }

    try {
        $transcript = Read-Utf8Text -Path $Path
    } catch {
        return $false
    }
    if ($transcript -notmatch 'Script finished at .+ and took .+ Minutes' -or
        $transcript -notmatch 'PowerShell transcript end') {
        return $false
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
        if ($ExpectedSha256 -notmatch '^[a-fA-F0-9]{64}$') { return $false }
        try {
            return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $ExpectedSha256
        } catch {
            return $false
        }
    }

    if ([string]::IsNullOrWhiteSpace($StartedAtUtc)) { return $false }
    try {
        $started = [DateTimeOffset]::Parse(
            $StartedAtUtc,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind
        )
    } catch {
        return $false
    }
    return (Get-Item -LiteralPath $Path).LastWriteTimeUtc -ge $started.UtcDateTime
}

function Read-ManifestValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Manifest file not found: $Path"
    }

    $value = (Read-Utf8Text -Path $Path) -split "`r?`n" |
        Where-Object { $_.Trim() -and $_ -notmatch '^\s*#' } |
        Select-Object -First 1

    if (-not $value) { throw "Manifest file contains no value: $Path" }
    return $value.Trim()
}
