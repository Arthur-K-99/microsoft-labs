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
    [Parameter(Mandatory)][string]$Name
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$template = Join-Path $RepoRoot 'labs\_template'
$dest     = Join-Path $RepoRoot "labs\$Name"

if (-not (Test-Path $template)) { throw "Template not found at $template" }
if (Test-Path $dest)           { throw "Lab '$Name' already exists at $dest" }

Copy-Item -Path $template -Destination $dest -Recurse

Get-ChildItem -Path $dest -Recurse -File | ForEach-Object {
    $content = Get-Content -Raw -Path $_.FullName
    $content.Replace('__LABNAME__', $Name) | Set-Content -Path $_.FullName -Encoding UTF8 -NoNewline
}

Write-Host "Created lab '$Name' at labs\$Name" -ForegroundColor Green
Write-Host "Next: edit labs\$Name\LabConfig.ps1, then run  tools\Build-Lab.ps1 -Name $Name"
