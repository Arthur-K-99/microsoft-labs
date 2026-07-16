<#
.SYNOPSIS
    Create a Windows parent VHDX from an exact image in an ISO.

.DESCRIPTION
    Mounts a Windows installation ISO, resolves ImageName exactly from
    sources\install.wim, and invokes Convert-WindowsImage with that image's
    numeric index. The disk is built beside the destination as a partial VHDX
    and renamed into place only after conversion succeeds.

.PARAMETER IsoPath
    Path to the Windows installation ISO.

.PARAMETER ImageName
    Exact image name from sources\install.wim (for example,
    "Windows 11 Enterprise").

.PARAMETER VhdPath
    Destination path for the parent VHDX.

.PARAMETER ConvertWindowsImagePath
    Path to the Convert-WindowsImage.ps1 helper downloaded by MSLab.

.PARAMETER ConvertWindowsImageSha256
    Expected SHA-256 of Convert-WindowsImage.ps1.

.PARAMETER SizeGB
    Maximum dynamic VHDX size in gigabytes. Defaults to 127.
#>
#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$IsoPath,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ImageName,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$VhdPath,

    [Parameter(Mandatory)]
    [ValidateNotNullOrEmpty()]
    [string]$ConvertWindowsImagePath,

    [Parameter(Mandatory)]
    [ValidatePattern('^[a-fA-F0-9]{64}$')]
    [string]$ConvertWindowsImageSha256,

    [ValidateRange(1, 65536)]
    [int]$SizeGB = 127
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $IsoPath -PathType Leaf)) {
    throw "ISO not found: $IsoPath"
}
if (-not (Test-Path -LiteralPath $ConvertWindowsImagePath -PathType Leaf)) {
    throw "Convert-WindowsImage helper not found: $ConvertWindowsImagePath"
}

$isoFullPath = (Resolve-Path -LiteralPath $IsoPath).Path
$convertFullPath = (Resolve-Path -LiteralPath $ConvertWindowsImagePath).Path
$actualConverterSha256 = (Get-FileHash -LiteralPath $convertFullPath -Algorithm SHA256).Hash
if ($actualConverterSha256 -ne $ConvertWindowsImageSha256) {
    throw "Convert-WindowsImage helper checksum mismatch. Expected $($ConvertWindowsImageSha256.ToLowerInvariant()), got $($actualConverterSha256.ToLowerInvariant()): $convertFullPath"
}
$vhdFullPath = [IO.Path]::GetFullPath($VhdPath)

if ([IO.Path]::GetExtension($vhdFullPath) -ine '.vhdx') {
    throw "VhdPath must have a .vhdx extension: $vhdFullPath"
}

if (Test-Path -LiteralPath $vhdFullPath -PathType Leaf) {
    if ((Get-Item -LiteralPath $vhdFullPath).Length -gt 0) {
        Write-Host "Parent disk already exists; skipping: $vhdFullPath" -ForegroundColor Green
        return
    }
}

$destinationDirectory = Split-Path -Parent $vhdFullPath
$partialName = '{0}.partial.vhdx' -f [IO.Path]::GetFileNameWithoutExtension($vhdFullPath)
$partialPath = Join-Path $destinationDirectory $partialName
$mountedImage = $null
$mountedByThisInvocation = $false

if (-not $PSCmdlet.ShouldProcess($vhdFullPath, "Create '$ImageName' parent disk from '$isoFullPath'")) {
    return
}

try {
    if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
        New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
    }

    if (Test-Path -LiteralPath $vhdFullPath) {
        Remove-Item -LiteralPath $vhdFullPath -Force
    }
    if (Test-Path -LiteralPath $partialPath) {
        Remove-Item -LiteralPath $partialPath -Force
    }

    $mountedImage = Get-DiskImage -ImagePath $isoFullPath -ErrorAction SilentlyContinue
    if (-not $mountedImage -or -not $mountedImage.Attached) {
        $mountedImage = Mount-DiskImage -ImagePath $isoFullPath -PassThru
        $mountedByThisInvocation = $true
    }
    $volume = Get-Volume -DiskImage $mountedImage | Where-Object DriveLetter | Select-Object -First 1
    if (-not $volume) {
        throw "Mounted ISO has no accessible volume: $isoFullPath"
    }

    $installWim = '{0}:\sources\install.wim' -f $volume.DriveLetter
    if (-not (Test-Path -LiteralPath $installWim -PathType Leaf)) {
        throw "ISO does not contain sources\install.wim: $isoFullPath"
    }

    $matchingImages = @(Get-WindowsImage -ImagePath $installWim |
        Where-Object { $_.ImageName -eq $ImageName })
    if ($matchingImages.Count -eq 0) {
        $available = @(Get-WindowsImage -ImagePath $installWim |
            ForEach-Object { $_.ImageName }) -join ', '
        throw "Image '$ImageName' was not found exactly in install.wim. Available images: $available"
    }
    if ($matchingImages.Count -gt 1) {
        throw "Image name '$ImageName' is not unique in install.wim."
    }

    $imageIndex = [int]$matchingImages[0].ImageIndex
    . $convertFullPath
    if (-not (Get-Command Convert-WindowsImage -CommandType Function -ErrorAction SilentlyContinue)) {
        throw "Convert-WindowsImage.ps1 did not define the Convert-WindowsImage function: $convertFullPath"
    }

    Convert-WindowsImage `
        -SourcePath $installWim `
        -Edition ([string]$imageIndex) `
        -VHDPath $partialPath `
        -SizeBytes ([uint64]$SizeGB * 1GB) `
        -VHDFormat VHDX `
        -DiskLayout UEFI

    if (-not (Test-Path -LiteralPath $partialPath -PathType Leaf) -or
        (Get-Item -LiteralPath $partialPath).Length -eq 0) {
        throw "Convert-WindowsImage did not create a nonempty VHDX: $partialPath"
    }

    # A same-directory move is an atomic rename on the destination volume.
    [IO.File]::Move($partialPath, $vhdFullPath)
    Write-Host "Created parent disk: $vhdFullPath" -ForegroundColor Green
}
catch {
    if (Test-Path -LiteralPath $partialPath) {
        Remove-Item -LiteralPath $partialPath -Force -ErrorAction SilentlyContinue
    }
    throw
}
finally {
    if ($mountedImage -and $mountedByThisInvocation) {
        Dismount-DiskImage -ImagePath $isoFullPath -ErrorAction SilentlyContinue | Out-Null
    }
}
