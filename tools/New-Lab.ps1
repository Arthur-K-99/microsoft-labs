<#
.SYNOPSIS
    Scaffold a new lab from labs\_template.

.DESCRIPTION
    Copies labs\_template to labs\<Name> and replaces the __LABNAME__ token in
    every file with the lab name.

.PARAMETER Name
    The lab folder name. Convention: NN-short-name (e.g. 02-storage-spaces).

.EXAMPLE
    tools\New-Lab.ps1 -Name 02-storage-spaces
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

$RepoRoot = Split-Path -Parent $PSScriptRoot
$template = Join-Path $RepoRoot 'labs\_template'
$labsRoot = Join-Path $RepoRoot 'labs'

Assert-LabName -Name $Name
$dest = Assert-SafeChildPath -Root $labsRoot -Path (Join-Path $labsRoot $Name) -Description 'Lab destination'

if (-not (Test-Path $template)) { throw "Template not found at $template" }
if (Test-Path $dest)           { throw "Lab '$Name' already exists at $dest" }

Copy-Item -Path $template -Destination $dest -Recurse

Get-ChildItem -LiteralPath $dest -Recurse -File |
    Where-Object { $_.Extension -in '.md', '.ps1', '.psd1', '.psm1', '.json', '.txt', '.yml', '.yaml' } |
    ForEach-Object {
    $content = Read-Utf8Text -Path $_.FullName
    Write-Utf8Text -Path $_.FullName -Content $content.Replace('__LABNAME__', $Name)
}

Write-Host "Created lab '$Name' at labs\$Name" -ForegroundColor Green
Write-Host "Next: edit LabConfig.ps1 and media.json, then run:" -ForegroundColor Cyan
Write-Host "  .\tools\Lab.ps1 Status $Name"
Write-Host "  .\tools\Lab.ps1 Up $Name -MediaRoot .\ISOs"
Write-Host "After deployment, follow labs\$Name\LEARN.md one exercise at a time."
