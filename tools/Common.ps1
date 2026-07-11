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
