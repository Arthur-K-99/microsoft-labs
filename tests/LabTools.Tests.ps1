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
    }
}
