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

function Invoke-WindowsPowerShellFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$ArgumentList = @()
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "PowerShell script not found: $Path"
    }

    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $powershell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $Path @ArgumentList
    if ($LASTEXITCODE -ne 0) {
        throw "PowerShell script failed with exit code $LASTEXITCODE`: $Path"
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
