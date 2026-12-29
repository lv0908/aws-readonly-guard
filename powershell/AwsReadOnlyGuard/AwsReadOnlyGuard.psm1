# AwsReadOnlyGuard - run an AWS CLI command only if it is read-only.
#
# PowerShell version of awsread. Works with Windows PowerShell 5.1 and
# PowerShell 7 on Windows, Linux and macOS. It reads the same rule file as the
# Bash version (rules/awsread.rules). See README.md for usage.
#
# SPDX-License-Identifier: MIT

Set-StrictMode -Version 2.0

$script:AwsReadVersion = '0.1.0'

$script:ExitUsage = 2
$script:ExitBlocked = 3
$script:ExitAccount = 4
$script:ExitNoAws = 127

# AWS CLI global options that take a value.
$script:GlobalValueOptions = @('--profile', '--region', '--output', '--query', '--endpoint-url', '--color',
    '--ca-bundle', '--cli-read-timeout', '--cli-connect-timeout', '--cli-binary-format')
# Global options passed on to the account check (sts get-caller-identity).
$script:AccountCheckOptions = @('--profile', '--region', '--ca-bundle', '--cli-read-timeout', '--cli-connect-timeout')
$script:AccountCheckFlags = @('--no-verify-ssl')

# Option names whose values are hidden in the log and in -explain output,
# except names and IDs, which are useful in the log.
$script:SensitiveOptionPattern = 'secret|password|passwd|token|plaintext|private-key|credential|key-material'
$script:NotSensitivePattern = '-(id|ids|name|names|arn|list|type)$'

function Test-IsWindowsHost {
    return ($env:OS -eq 'Windows_NT')
}

function Get-HomeDirectory {
    return [Environment]::GetFolderPath('UserProfile')
}

function Get-AwsReadDefaultPath {
    <#
    .SYNOPSIS
    Returns the default paths awsread uses for its rule files and log.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $rules = $env:AWSREAD_RULES
    if (-not $rules) {
        $installed = Join-Path $PSScriptRoot 'awsread.rules'
        if (Test-Path -LiteralPath $installed) {
            $rules = $installed
        } else {
            $rules = Join-Path (Join-Path (Join-Path $PSScriptRoot '..') '..') (Join-Path 'rules' 'awsread.rules')
        }
    }

    $localRules = $env:AWSREAD_LOCAL_RULES
    $log = $env:AWSREAD_LOG_FILE
    if (Test-IsWindowsHost) {
        if (-not $localRules) { $localRules = Join-Path (Join-Path $env:APPDATA 'awsread') 'local.rules' }
        if (-not $log) { $log = Join-Path (Join-Path $env:LOCALAPPDATA 'awsread') 'history.log' }
    } else {
        $configHome = $env:XDG_CONFIG_HOME
        if (-not $configHome) { $configHome = Join-Path (Get-HomeDirectory) '.config' }
        $stateHome = $env:XDG_STATE_HOME
        if (-not $stateHome) { $stateHome = Join-Path (Join-Path (Get-HomeDirectory) '.local') 'state' }
        if (-not $localRules) { $localRules = Join-Path (Join-Path $configHome 'awsread') 'local.rules' }
        if (-not $log) { $log = Join-Path (Join-Path $stateHome 'awsread') 'history.log' }
    }

    [pscustomobject]@{
        Rules      = $rules
        LocalRules = $localRules
        LogFile    = $log
    }
}

function Read-AwsReadRuleFile {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "awsread: can't read rules file: $Path"
    }
    $name = Split-Path -Leaf $Path
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $Path).ProviderPath)) {
        $lineNumber++
        $text = $line.Trim()
        if ($text -eq '' -or $text.StartsWith('#')) { continue }
        $parts = $text -split '\s+', 5
        if ($parts.Count -lt 4 -or ($parts[0] -ne 'allow' -and $parts[0] -ne 'deny')) {
            throw "awsread: bad rule at ${Path}:${lineNumber}: $line"
        }
        $reason = ''
        if ($parts.Count -eq 5) { $reason = $parts[4] }
        [pscustomobject]@{
            Action    = $parts[0].ToLowerInvariant()
            Service   = $parts[1].ToLowerInvariant()
            Operation = $parts[2].ToLowerInvariant()
            Condition = $parts[3].ToLowerInvariant()
            Reason    = $reason
            Source    = "${name}:${lineNumber}"
        }
    }
}

function Get-AwsReadRule {
    <#
    .SYNOPSIS
    Reads the awsread rules in the order they are checked.

    .DESCRIPTION
    Local rules are read first, then the main rule file. The first rule that
    matches a command decides; a command that matches no rule is blocked.

    .PARAMETER Path
    The main rule file. Defaults to the rule file that ships with awsread.

    .PARAMETER LocalPath
    A file of your own rules, read before the main file. Skipped if it does not exist.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [string]$Path,
        [string]$LocalPath
    )

    $defaults = Get-AwsReadDefaultPath
    if (-not $Path) { $Path = $defaults.Rules }
    if (-not $PSBoundParameters.ContainsKey('LocalPath')) { $LocalPath = $defaults.LocalRules }

    if ($LocalPath -and (Test-Path -LiteralPath $LocalPath -PathType Leaf)) {
        Read-AwsReadRuleFile -Path $LocalPath
    }
    Read-AwsReadRuleFile -Path $Path
}

function Get-AwsCommandInfo {
    <#
    .SYNOPSIS
    Finds the service, operation and profile in an AWS CLI argument list.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Arguments
    )

    $service = '-'
    $operation = '-'
    $awsProfile = $env:AWS_PROFILE
    $hasCliInput = $false
    $accountArgs = New-Object System.Collections.Generic.List[string]
    $stage = 'service'

    for ($i = 0; $i -lt $Arguments.Count; $i++) {
        $a = $Arguments[$i]
        if ($a -match '^--cli-input-(json|yaml)(=|$)') { $hasCliInput = $true }
        if ($stage -eq 'rest') { continue }

        if ($a -like '--*=*') {
            $name = $a.Substring(0, $a.IndexOf('='))
            if ($name -eq '--profile') { $awsProfile = $a.Substring($a.IndexOf('=') + 1) }
            if ($script:AccountCheckOptions -contains $name) { $accountArgs.Add($a) }
        } elseif ($a -like '--*') {
            if (($script:GlobalValueOptions -contains $a) -and ($i + 1 -lt $Arguments.Count)) {
                if ($a -eq '--profile') { $awsProfile = $Arguments[$i + 1] }
                if ($script:AccountCheckOptions -contains $a) {
                    $accountArgs.Add($a)
                    $accountArgs.Add($Arguments[$i + 1])
                }
                $i++
            } elseif ($script:AccountCheckFlags -contains $a) {
                $accountArgs.Add($a)
            }
        } elseif ($stage -eq 'service') {
            $service = $a.ToLowerInvariant()
            $stage = 'operation'
        } else {
            $operation = $a.ToLowerInvariant()
            $stage = 'rest'
        }
    }

    [pscustomobject]@{
        Service     = $service
        Operation   = $operation
        Profile     = $awsProfile
        HasCliInput = $hasCliInput
        AccountArgs = $accountArgs.ToArray()
    }
}

function Test-ArgumentMeetsCondition {
    # True if one argument meets a condition such as "--with-decryption".
    # Abbreviated options (--with-decr) count too, since the CLI may accept them.
    param([string]$Condition, [string[]]$Arguments)

    foreach ($arg in $Arguments) {
        $value = $arg.ToLowerInvariant()
        if ($Condition.StartsWith('--')) {
            if ($value.Length -gt 2 -and $value.StartsWith('--')) {
                $eq = $value.IndexOf('=')
                if ($eq -ge 0) { $value = $value.Substring(0, $eq) }
                if ($Condition.StartsWith($value)) { return $true }
            }
        } else {
            if ($value -eq $Condition -or $value.EndsWith('=' + $Condition)) { return $true }
        }
    }
    return $false
}

function Test-RuleCondition {
    param([pscustomobject]$Rule, [string[]]$Arguments, [bool]$HasCliInput)

    if ($Rule.Condition -eq '-') { return $true }
    # The check can't see inside --cli-input-json/--cli-input-yaml, so a deny
    # rule's condition is treated as met (fail closed).
    if ($Rule.Action -eq 'deny' -and $HasCliInput) { return $true }
    if ($Rule.Condition.StartsWith('!')) {
        return (-not (Test-ArgumentMeetsCondition -Condition $Rule.Condition.Substring(1) -Arguments $Arguments))
    }
    return (Test-ArgumentMeetsCondition -Condition $Rule.Condition -Arguments $Arguments)
}

function Get-AwsCliAliasMatch {
    # Returns the alias file path if the service or operation is an AWS CLI alias.
    param([string]$Service, [string]$Operation)

    $files = @()
    if ($env:AWSREAD_ALIAS_FILE) {
        $files += $env:AWSREAD_ALIAS_FILE
    } else {
        if ($env:AWS_CONFIG_FILE) {
            $files += Join-Path (Join-Path (Split-Path -Parent $env:AWS_CONFIG_FILE) 'cli') 'alias'
        }
        $files += Join-Path (Join-Path (Join-Path (Get-HomeDirectory) '.aws') 'cli') 'alias'
    }

    foreach ($file in $files) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        $section = ''
        foreach ($line in [System.IO.File]::ReadAllLines((Resolve-Path -LiteralPath $file).ProviderPath)) {
            if ($line -match '^\[\s*(.+?)\s*\]\s*$') {
                $section = ($Matches[1] -replace '\s+', ' ').ToLowerInvariant()
                continue
            }
            if ($line -match '^[\s#;]' -or $line -eq '' -or $line -notmatch '=') { continue }
            $key = $line.Substring(0, $line.IndexOf('=')).Trim().ToLowerInvariant()
            if ($section -eq 'toplevel' -and $key -eq $Service) {
                return [pscustomobject]@{ File = $file; Name = $Service }
            }
            if ($section -eq "command $Service" -and $key -eq $Operation) {
                return [pscustomobject]@{ File = $file; Name = "$Service $Operation" }
            }
        }
    }
    return $null
}

function Test-AwsReadCommand {
    <#
    .SYNOPSIS
    Decides whether an AWS CLI command is allowed, without running it.

    .PARAMETER Arguments
    The arguments you would pass to aws, for example: ec2, describe-instances.

    .PARAMETER Rules
    Rules from Get-AwsReadRule. Defaults to the built-in and local rules.

    .EXAMPLE
    Test-AwsReadCommand -Arguments 'secretsmanager', 'get-secret-value', '--secret-id', 'db'
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Arguments,
        [object[]]$Rules
    )

    if (-not $Rules) { $Rules = @(Get-AwsReadRule) }
    $info = Get-AwsCommandInfo -Arguments $Arguments

    $decision = 'deny'
    $reason = 'Not on the read-only allow list.'
    $ruleText = 'no rule matched (default deny)'

    foreach ($rule in $Rules) {
        if (($info.Service -like $rule.Service) -and ($info.Operation -like $rule.Operation) -and
            (Test-RuleCondition -Rule $rule -Arguments $Arguments -HasCliInput $info.HasCliInput)) {
            $decision = $rule.Action
            $reason = $rule.Reason
            $ruleText = "$($rule.Action) $($rule.Service) $($rule.Operation) $($rule.Condition) ($($rule.Source))"
            break
        }
    }

    if ($decision -eq 'allow') {
        $alias = Get-AwsCliAliasMatch -Service $info.Service -Operation $info.Operation
        if ($alias) {
            $decision = 'deny'
            $reason = "'$($alias.Name)' is an AWS CLI alias, so the real command can't be checked."
            $ruleText = "alias in $($alias.File)"
        }
    }

    [pscustomobject]@{
        Allowed     = ($decision -eq 'allow')
        Service     = $info.Service
        Operation   = $info.Operation
        Profile     = $info.Profile
        Rule        = $ruleText
        Reason      = $reason
        AccountArgs = $info.AccountArgs
    }
}

function ConvertTo-DisplayArgument {
    param([string]$Value)
    if ($Value -eq '') { return "''" }
    if ($Value -match '[^A-Za-z0-9_./:=,@+%-]') { return "'" + ($Value -replace "'", "''") + "'" }
    return $Value
}

function Test-SensitiveOption {
    param([string]$Name)
    return ($Name -match $script:SensitiveOptionPattern -and $Name -notmatch $script:NotSensitivePattern)
}

function Format-AwsReadCommand {
    # "aws <args>" with sensitive option values replaced by ***.
    param([string[]]$Arguments)

    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('aws')
    $redactNext = $false
    foreach ($a in $Arguments) {
        if ($redactNext) {
            $out.Add('***')
            $redactNext = $false
            continue
        }
        if ($a -like '--*=*') {
            $name = $a.Substring(0, $a.IndexOf('='))
            if (Test-SensitiveOption -Name $name) {
                $out.Add("$name=***")
                continue
            }
        } elseif ($a -like '--*') {
            if (Test-SensitiveOption -Name $a) { $redactNext = $true }
        }
        $out.Add((ConvertTo-DisplayArgument -Value $a))
    }
    return ($out -join ' ')
}

function Write-AwsReadLog {
    param([string]$Path, [string]$Status, [int]$Code, [string]$AwsProfile, [string]$Command)

    if (-not $Path) { return }
    try {
        # .NET file calls don't follow the PowerShell location, so use a full path.
        $Path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if (-not $AwsProfile) { $AwsProfile = '-' }
        $stamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [Globalization.CultureInfo]::InvariantCulture)
        $line = "$stamp`t$Status`texit=$Code`tprofile=$AwsProfile`t$Command"
        [System.IO.File]::AppendAllText($Path, $line + "`n")
    } catch {
        Write-Warning "awsread: can't write log file ${Path}: $($_.Exception.Message)"
    }
}

function Write-AwsReadMessage {
    param([string[]]$Lines)
    foreach ($l in $Lines) { Write-Host $l -ForegroundColor Yellow }
}

function Show-AwsReadUsage {
    @'
Usage: awsread [awsread options] [aws global options] <service> <operation> [arguments]

Runs an AWS CLI command only if the rule list says it is read-only.
Blocked commands are never sent to AWS.

awsread options (put these first):
  --explain               Show the decision and the rule behind it. Runs nothing.
  --expect-account ID     Run only if the profile's account ID is ID.
                          (or set AWSREAD_EXPECT_ACCOUNT)
  --rules FILE            Use FILE instead of the built-in rule list.
  --log-file FILE         Write the history log to FILE.
  --no-log                Don't write the history log.
  --list-rules            Print the rules in the order they are checked.
  --awsread-version       Print the awsread version.
  -h, --help              Show this help.

Examples:
  awsread ecs list-clusters
  awsread --profile dev ecs describe-services --cluster web --services api
  awsread --explain secretsmanager get-secret-value --secret-id db
  awsread --expect-account 111122223333 --profile prod s3 ls

Exit codes ($LASTEXITCODE): 3 blocked, 4 account check failed, 2 usage or
rules error, otherwise the exit code of the aws command.
'@
}

function Invoke-AwsRead {
    <#
    .SYNOPSIS
    Runs an AWS CLI command only if it is read-only.

    .DESCRIPTION
    Pass the same arguments you would pass to aws. awsread checks them against
    its rule list first and never sends a blocked command to AWS. The alias
    awsread points to this function. Run "awsread --help" for the options.

    $LASTEXITCODE is 3 when a command is blocked, 4 when the account check
    fails, 2 for usage or rule errors, and otherwise the aws exit code.

    .EXAMPLE
    awsread ecs list-clusters

    .EXAMPLE
    awsread --explain ssm get-parameter --name /app/db --with-decryption

    .EXAMPLE
    awsread --expect-account 111122223333 --profile prod s3 ls
    #>
    # A simple function (no param block), so arguments such as --profile reach
    # the AWS CLI unchanged instead of being bound as PowerShell parameters.
    $argv = @($args | ForEach-Object { [string]$_ })

    $explain = $false
    $listRules = $false
    $logEnabled = $true
    $expectAccount = $env:AWSREAD_EXPECT_ACCOUNT
    $defaults = Get-AwsReadDefaultPath
    $rulesFile = $defaults.Rules
    $logFile = $defaults.LogFile
    $awsBin = $env:AWSREAD_AWS_BIN
    if (-not $awsBin) { $awsBin = 'aws' }

    $i = 0
    $usageError = $null
    while ($i -lt $argv.Count) {
        $a = $argv[$i]
        $hasValue = ($i + 1 -lt $argv.Count)
        if ($a -eq '--explain') { $explain = $true; $i++ }
        elseif ($a -eq '--no-log') { $logEnabled = $false; $i++ }
        elseif ($a -eq '--list-rules') { $listRules = $true; $i++ }
        elseif ($a -eq '--awsread-version') { Write-Output "awsread $script:AwsReadVersion"; $global:LASTEXITCODE = 0; return }
        elseif ($a -eq '-h' -or $a -eq '--help') { Show-AwsReadUsage; $global:LASTEXITCODE = 0; return }
        elseif ($a -like '--expect-account=*') { $expectAccount = $a.Substring($a.IndexOf('=') + 1); $i++ }
        elseif ($a -like '--rules=*') { $rulesFile = $a.Substring($a.IndexOf('=') + 1); $i++ }
        elseif ($a -like '--log-file=*') { $logFile = $a.Substring($a.IndexOf('=') + 1); $i++ }
        elseif ($a -eq '--expect-account' -or $a -eq '--rules' -or $a -eq '--log-file') {
            if (-not $hasValue) { $usageError = "awsread: $a needs a value"; break }
            switch ($a) {
                '--expect-account' { $expectAccount = $argv[$i + 1] }
                '--rules' { $rulesFile = $argv[$i + 1] }
                '--log-file' { $logFile = $argv[$i + 1] }
            }
            $i += 2
        }
        else { break }
    }

    if (-not $usageError -and $expectAccount -and $expectAccount -notmatch '^[0-9]{12}$') {
        $usageError = 'awsread: --expect-account must be a 12-digit account ID'
    }
    if ($usageError) {
        Write-AwsReadMessage -Lines $usageError
        $global:LASTEXITCODE = $script:ExitUsage
        return
    }
    if (-not $logEnabled) { $logFile = $null }

    try {
        $rules = @(Get-AwsReadRule -Path $rulesFile -LocalPath $defaults.LocalRules)
    } catch {
        Write-AwsReadMessage -Lines $_.Exception.Message
        $global:LASTEXITCODE = $script:ExitUsage
        return
    }

    if ($listRules) {
        $rules | Select-Object Action, Service, Operation, Condition, Source
        $global:LASTEXITCODE = 0
        return
    }

    $awsArgs = @()
    if ($i -lt $argv.Count) { $awsArgs = @($argv[$i..($argv.Count - 1)]) }
    if ($awsArgs.Count -eq 0) {
        Show-AwsReadUsage
        $global:LASTEXITCODE = $script:ExitUsage
        return
    }

    $result = Test-AwsReadCommand -Arguments $awsArgs -Rules $rules
    $shown = Format-AwsReadCommand -Arguments $awsArgs

    if ($explain) {
        $decisionText = 'BLOCKED'
        if ($result.Allowed) { $decisionText = 'ALLOWED' }
        $accountText = $null
        if ($expectAccount) { $accountText = "would check that the account is $expectAccount" }
        Write-AwsReadLog -Path $logFile -Status 'EXPLAIN' -Code 0 -AwsProfile $result.Profile -Command $shown
        [pscustomobject]@{
            Command   = $shown
            Service   = $result.Service
            Operation = $result.Operation
            Decision  = $decisionText
            Rule      = $result.Rule
            Reason    = $result.Reason
            Account   = $accountText
            Note      = 'Nothing was sent to AWS (--explain).'
        }
        $global:LASTEXITCODE = 0
        return
    }

    if (-not $result.Allowed) {
        Write-AwsReadMessage -Lines @(
            "awsread: BLOCKED $($result.Service) $($result.Operation)",
            "  Reason: $($result.Reason)",
            "  Rule:   $($result.Rule)",
            '  Nothing was sent to AWS. Use --explain to check a command first.')
        Write-AwsReadLog -Path $logFile -Status 'BLOCKED' -Code $script:ExitBlocked -AwsProfile $result.Profile -Command $shown
        $global:LASTEXITCODE = $script:ExitBlocked
        return
    }

    if (-not (Get-Command -Name $awsBin -ErrorAction SilentlyContinue)) {
        Write-AwsReadMessage -Lines "awsread: can't find the AWS CLI ('$awsBin'). Install it or set AWSREAD_AWS_BIN."
        $global:LASTEXITCODE = $script:ExitNoAws
        return
    }

    # The aws process must not prompt for a different command.
    $oldPrompt = $env:AWS_CLI_AUTO_PROMPT
    $env:AWS_CLI_AUTO_PROMPT = 'off'
    try {
        if ($expectAccount) {
            $accountArgs = @($result.AccountArgs) + @('sts', 'get-caller-identity', '--query', 'Account', '--output', 'text')
            $actual = ''
            try {
                $ErrorActionPreference = 'Continue'
                $actual = ((& $awsBin @accountArgs 2>$null) -join '').Trim()
            } catch {
                $actual = ''
            }
            if ($actual -ne $expectAccount) {
                $shownAccount = $actual
                if (-not $shownAccount) { $shownAccount = 'unknown (sign in first, for example: aws sso login)' }
                Write-AwsReadMessage -Lines @(
                    'awsread: BLOCKED account check failed',
                    "  Expected account: $expectAccount",
                    "  Profile account:  $shownAccount",
                    '  The command was not run.')
                Write-AwsReadLog -Path $logFile -Status 'ACCOUNT_MISMATCH' -Code $script:ExitAccount -AwsProfile $result.Profile -Command $shown
                $global:LASTEXITCODE = $script:ExitAccount
                return
            }
        }

        & $awsBin @awsArgs
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
        Write-AwsReadLog -Path $logFile -Status 'ALLOWED' -Code $code -AwsProfile $result.Profile -Command $shown
        $global:LASTEXITCODE = $code
    } finally {
        $env:AWS_CLI_AUTO_PROMPT = $oldPrompt
    }
}

Set-Alias -Name awsread -Value Invoke-AwsRead

Export-ModuleMember -Function Invoke-AwsRead, Test-AwsReadCommand, Get-AwsReadRule, Get-AwsCommandInfo, Get-AwsReadDefaultPath -Alias awsread
