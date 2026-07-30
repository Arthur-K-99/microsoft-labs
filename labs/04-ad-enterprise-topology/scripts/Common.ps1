#Requires -Version 5.1

function Assert-Lab04RunPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunPath)

    if (-not (Test-Path -LiteralPath $RunPath -PathType Container)) {
        throw "Lab run path is not a directory: $RunPath"
    }
    $resolved = (Resolve-Path -LiteralPath $RunPath).Path
    if ([IO.Path]::GetFileName($resolved) -ne '04-ad-enterprise-topology') {
        throw "RunPath must end in 04-ad-enterprise-topology: $resolved"
    }
    foreach ($required in 'LabConfig.ps1', 'LabContent') {
        if (-not (Test-Path -LiteralPath (Join-Path $resolved $required))) {
            throw "RunPath is missing required lab artifact '$required': $resolved"
        }
    }
    return $resolved
}

function Get-Lab04RuntimeCredentialPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunPath)

    $path = [Environment]::GetEnvironmentVariable(
        'MICROSOFT_LABS_CREDENTIAL_PATH',
        [EnvironmentVariableTarget]::Process
    )
    if (-not $path) { $path = Join-Path $RunPath '.lab-credential.clixml' }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "The protected lab credential is unavailable. Run Prepare or Up first: $path"
    }
    return (Resolve-Path -LiteralPath $path).Path
}

function Get-Lab04DomainCredential {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RunPath,
        [string]$DomainNetbiosName = 'CORP',
        [string]$UserName = 'LabAdmin'
    )

    $stored = Import-Clixml -LiteralPath (
        Get-Lab04RuntimeCredentialPath -RunPath $RunPath
    )
    if ($stored -isnot [Management.Automation.PSCredential] -or
        $stored.UserName -ine $UserName) {
        throw 'The protected lab credential is invalid or belongs to another identity.'
    }
    return New-Object Management.Automation.PSCredential(
        "$DomainNetbiosName\$UserName",
        $stored.Password
    )
}

function Get-Lab04Definition {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunPath)

    $credentialPath = Get-Lab04RuntimeCredentialPath -RunPath $RunPath
    $prior = [Environment]::GetEnvironmentVariable(
        'MICROSOFT_LABS_CREDENTIAL_PATH',
        [EnvironmentVariableTarget]::Process
    )
    try {
        [Environment]::SetEnvironmentVariable(
            'MICROSOFT_LABS_CREDENTIAL_PATH',
            $credentialPath,
            [EnvironmentVariableTarget]::Process
        )
        return & {
            param($Path)
            . $Path
            $LabConfig
        } (Join-Path $RunPath 'LabConfig.ps1')
    } finally {
        [Environment]::SetEnvironmentVariable(
            'MICROSOFT_LABS_CREDENTIAL_PATH',
            $prior,
            [EnvironmentVariableTarget]::Process
        )
    }
}

function Get-Lab04ExpectedVMs {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RunPath)

    $definition = Get-Lab04Definition -RunPath $RunPath
    $names = @(([string]$definition.Prefix) + 'DC')
    foreach ($vm in @($definition.VMs)) {
        $names += ([string]$definition.Prefix) + [string]$vm.VMName
    }
    return $names
}

function New-Lab04VmSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VMName,
        [Parameter(Mandatory)][Management.Automation.PSCredential]$Credential,
        [ValidateRange(1, 120)][int]$Attempts = 60,
        [ValidateRange(1, 30)][int]$DelaySeconds = 5
    )

    $lastError = $null
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            return New-PSSession -VMName $VMName -Credential $Credential -ErrorAction Stop
        } catch {
            $lastError = $_
            if ($attempt -lt $Attempts) { Start-Sleep -Seconds $DelaySeconds }
        }
    }
    throw "PowerShell Direct did not become ready for '$VMName': $($lastError.Exception.Message)"
}

function Assert-Lab04AdministratorSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Session,
        [Parameter(Mandatory)][string]$ExpectedIdentity
    )

    $authorization = Invoke-Command -Session $Session -ErrorAction Stop -ScriptBlock {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        [PSCustomObject]@{
            Identity = $identity.Name
            IsAdministrator = $principal.IsInRole(
                [Security.Principal.WindowsBuiltInRole]::Administrator
            )
        }
    }
    if ($authorization.Identity -ine $ExpectedIdentity -or
        -not [bool]$authorization.IsAdministrator) {
        throw "Expected an elevated $ExpectedIdentity session; got $($authorization.Identity)."
    }
}

function Write-Lab04Json {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$InputObject,
        [Parameter(Mandatory)][string]$Path,
        [ValidateRange(2, 20)][int]$Depth = 8
    )

    $json = $InputObject | ConvertTo-Json -Depth $Depth
    [IO.File]::WriteAllText(
        $Path,
        $json + [Environment]::NewLine,
        (New-Object Text.UTF8Encoding($false))
    )
}
