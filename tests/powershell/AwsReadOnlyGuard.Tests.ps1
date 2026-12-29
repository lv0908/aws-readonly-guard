# Pester 5 tests for the PowerShell version of awsread. A stub stands in for
# the AWS CLI, so no AWS account or network is needed.

BeforeDiscovery {
    $repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
    $script:Cases = foreach ($line in Get-Content (Join-Path $repo 'tests/cases.tsv')) {
        if ($line -eq '' -or $line.StartsWith('#')) { continue }
        $expected, $argText = $line -split "`t", 2
        @{ Expected = $expected; ArgText = $argText }
    }
}

Describe 'AwsReadOnlyGuard' {
    BeforeAll {
        $script:Repo = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
        Import-Module (Join-Path $script:Repo 'powershell/AwsReadOnlyGuard') -Force
        $script:RulesFile = Join-Path $script:Repo 'rules/awsread.rules'
        $script:Rules = @(Get-AwsReadRule -Path $script:RulesFile -LocalPath '')
    }

    BeforeEach {
        $env:AWSREAD_AWS_BIN = Join-Path $script:Repo 'tests/stub/aws.ps1'
        $env:AWSREAD_LOG_FILE = Join-Path $TestDrive 'history.log'
        $env:AWSREAD_LOCAL_RULES = Join-Path $TestDrive 'no-local.rules'
        $env:AWSREAD_ALIAS_FILE = Join-Path $TestDrive 'no-alias'
        $env:STUB_CALLS = Join-Path $TestDrive 'calls'
        foreach ($name in 'AWSREAD_EXPECT_ACCOUNT', 'AWSREAD_RULES', 'STUB_ACCOUNT', 'STUB_EXIT', 'AWS_PROFILE') {
            Remove-Item "env:$name" -ErrorAction SilentlyContinue
        }
        foreach ($f in $env:AWSREAD_LOG_FILE, $env:AWSREAD_LOCAL_RULES, $env:AWSREAD_ALIAS_FILE, $env:STUB_CALLS) {
            Remove-Item $f -ErrorAction SilentlyContinue
        }
    }

    Describe 'Shared cases (tests/cases.tsv)' {
        It '<Expected>: aws <ArgText>' -ForEach $script:Cases {
            $argv = @($ArgText -split ' ')
            $result = Test-AwsReadCommand -Arguments $argv -Rules $script:Rules
            $result.Allowed | Should -Be ($Expected -eq 'allow')
        }
    }

    Describe 'Get-AwsCommandInfo' {
        It 'skips global options to find the service and operation' {
            $info = Get-AwsCommandInfo -Arguments '--profile', 'dev', '--region=eu-west-1', 'ecs', 'list-services', '--cluster', 'web'
            $info.Service | Should -Be 'ecs'
            $info.Operation | Should -Be 'list-services'
            $info.Profile | Should -Be 'dev'
            $info.AccountArgs | Should -Be @('--profile', 'dev', '--region=eu-west-1')
        }

        It 'uses "-" when there is no service' {
            $info = Get-AwsCommandInfo -Arguments @('--version')
            $info.Service | Should -Be '-'
            $info.Operation | Should -Be '-'
        }
    }

    Describe 'Invoke-AwsRead' {
        It 'runs an allowed command with the same arguments and exit code' {
            $env:STUB_EXIT = '254'
            $out = Invoke-AwsRead --profile dev ecs describe-services --cluster web --services api
            $LASTEXITCODE | Should -Be 254
            $out | Should -Be 'STUB-AWS --profile dev ecs describe-services --cluster web --services api'
        }

        It 'never passes a blocked command to aws and sets exit code 3' {
            $messages = Invoke-AwsRead secretsmanager get-secret-value --secret-id db 6>&1
            $LASTEXITCODE | Should -Be 3
            ($messages -join "`n") | Should -BeLike '*BLOCKED secretsmanager get-secret-value*Returns the secret value in plain text.*'
            Test-Path $env:STUB_CALLS | Should -BeFalse
        }

        It 'blocks a command with no matching rule' {
            $messages = Invoke-AwsRead ec2 delete-vpc --vpc-id vpc-1 6>&1
            $LASTEXITCODE | Should -Be 3
            ($messages -join "`n") | Should -BeLike '*no rule matched (default deny)*'
        }

        It '--explain returns the decision and runs nothing' {
            $r = Invoke-AwsRead --explain ssm get-parameter --name /app/db --with-decryption
            $LASTEXITCODE | Should -Be 0
            $r.Decision | Should -Be 'BLOCKED'
            $r.Rule | Should -BeLike 'deny ssm get-parameter --with-decryption (awsread.rules:*)'
            Test-Path $env:STUB_CALLS | Should -BeFalse
        }

        It 'runs the command when the account matches' {
            $env:STUB_ACCOUNT = '111122223333'
            $out = Invoke-AwsRead --expect-account 111122223333 --profile prod ecs list-clusters
            $LASTEXITCODE | Should -Be 0
            $out | Should -Be 'STUB-AWS --profile prod ecs list-clusters'
            Get-Content $env:STUB_CALLS | Should -Contain '--profile prod sts get-caller-identity --query Account --output text'
        }

        It 'blocks the command when the account differs' {
            $env:STUB_ACCOUNT = '999999999999'
            $messages = Invoke-AwsRead --expect-account 111122223333 ecs list-clusters 6>&1
            $LASTEXITCODE | Should -Be 4
            ($messages -join "`n") | Should -BeLike '*Profile account:  999999999999*'
            Get-Content $env:STUB_CALLS | Should -Not -Contain 'ecs list-clusters'
        }

        It 'reads AWSREAD_EXPECT_ACCOUNT' {
            $env:AWSREAD_EXPECT_ACCOUNT = '111122223333'
            $env:STUB_ACCOUNT = '999999999999'
            $null = Invoke-AwsRead ecs list-clusters 6>&1
            $LASTEXITCODE | Should -Be 4
        }

        It 'treats a bad account ID as a usage error' {
            $null = Invoke-AwsRead --expect-account 123 ecs list-clusters 6>&1
            $LASTEXITCODE | Should -Be 2
        }

        It 'logs each command with a timestamp and hides secret values' {
            $null = Invoke-AwsRead --profile dev ecs list-clusters
            $null = Invoke-AwsRead secretsmanager put-secret-value --secret-id db --secret-string hunter2 6>&1
            $log = @(Get-Content $env:AWSREAD_LOG_FILE)
            $log.Count | Should -Be 2
            $log[0] | Should -Match "^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z`tALLOWED`texit=0`tprofile=dev`taws --profile dev ecs list-clusters$"
            $log[1] | Should -Match "`tBLOCKED`t.*--secret-id db --secret-string \*\*\*$"
            $log[1] | Should -Not -BeLike '*hunter2*'
        }

        It '--no-log writes no log' {
            $null = Invoke-AwsRead --no-log ecs list-clusters
            Test-Path $env:AWSREAD_LOG_FILE | Should -BeFalse
        }

        It 'blocks a CLI alias with the same name as the service' {
            Set-Content -Path $env:AWSREAD_ALIAS_FILE -Value "[toplevel]`nec2 = !f() { echo hi; }; f"
            $messages = Invoke-AwsRead ec2 describe-instances 6>&1
            $LASTEXITCODE | Should -Be 3
            ($messages -join "`n") | Should -BeLike '*is an AWS CLI alias*'
        }

        It 'blocks a CLI alias for an operation' {
            Set-Content -Path $env:AWSREAD_ALIAS_FILE -Value "[command ecs]`nlist-everything =`n  delete-cluster --cluster web"
            $messages = Invoke-AwsRead ecs list-everything 6>&1
            $LASTEXITCODE | Should -Be 3
            ($messages -join "`n") | Should -BeLike "*'ecs list-everything' is an AWS CLI alias*"
        }

        It 'checks local rules first, so they can allow a blocked command' {
            Set-Content -Path $env:AWSREAD_LOCAL_RULES -Value 'allow cloudformation get-template - I review templates.'
            $r = Invoke-AwsRead --explain cloudformation get-template --stack-name web
            $r.Decision | Should -Be 'ALLOWED'
            $r.Rule | Should -BeLike '*(no-local.rules:1)'
        }

        It 'checks local rules first, so they can block a command' {
            Set-Content -Path $env:AWSREAD_LOCAL_RULES -Value 'deny s3 ls - Not on this machine.'
            $null = Invoke-AwsRead s3 ls 6>&1
            $LASTEXITCODE | Should -Be 3
        }

        It 'reports a bad rules file with its line number' {
            $bad = Join-Path $TestDrive 'bad.rules'
            Set-Content -Path $bad -Value 'allow ec2'
            $messages = Invoke-AwsRead --rules $bad ec2 describe-instances 6>&1
            $LASTEXITCODE | Should -Be 2
            ($messages -join "`n") | Should -BeLike "*bad rule at ${bad}:1*"
        }

        It 'sets AWS_CLI_AUTO_PROMPT=off for aws and restores it afterwards' {
            $fake = Join-Path $TestDrive 'aws-prompt.ps1'
            Set-Content -Path $fake -Value 'Write-Output "prompt=$env:AWS_CLI_AUTO_PROMPT"'
            $env:AWSREAD_AWS_BIN = $fake
            $env:AWS_CLI_AUTO_PROMPT = 'on'
            try {
                Invoke-AwsRead ecs list-clusters | Should -Be 'prompt=off'
                $env:AWS_CLI_AUTO_PROMPT | Should -Be 'on'
            } finally {
                Remove-Item env:AWS_CLI_AUTO_PROMPT -ErrorAction SilentlyContinue
            }
        }

        It 'reports a missing AWS CLI' {
            $env:AWSREAD_AWS_BIN = Join-Path $TestDrive 'no-such-aws'
            $messages = Invoke-AwsRead ecs list-clusters 6>&1
            $LASTEXITCODE | Should -Be 127
            ($messages -join "`n") | Should -BeLike "*can't find the AWS CLI*"
        }

        It 'shows usage for --help, and for no arguments with exit code 2' {
            (Invoke-AwsRead --help) -join "`n" | Should -BeLike '*Usage: awsread*'
            $null = Invoke-AwsRead
            $LASTEXITCODE | Should -Be 2
        }

        It '--list-rules returns every rule' {
            $count = @(Get-Content $script:RulesFile | Where-Object { $_ -notmatch '^\s*(#|$)' }).Count
            @(Invoke-AwsRead --list-rules).Count | Should -Be $count
        }

        It 'is available as the awsread alias' {
            (Get-Alias awsread).Definition | Should -Be 'Invoke-AwsRead'
        }
    }

    Describe 'awsread.ps1 script' {
        It 'exits with the awsread exit code' {
            # Run the script in the same edition of PowerShell as the tests.
            if ($PSVersionTable.PSEdition -eq 'Desktop') {
                $pwshPath = Join-Path $PSHOME 'powershell.exe'
            } else {
                $pwshPath = @(Get-ChildItem -Path $PSHOME -Filter 'pwsh*' -File |
                    Where-Object { $_.Name -in 'pwsh', 'pwsh.exe' } | Select-Object -ExpandProperty FullName)[0]
                if (-not $pwshPath) { $pwshPath = (Get-Command pwsh).Source }
            }
            & $pwshPath -NoProfile -File (Join-Path $script:Repo 'powershell/awsread.ps1') ec2 terminate-instances --instance-ids i-1 *> $null
            $LASTEXITCODE | Should -Be 3
        }
    }

    Describe 'install.ps1' {
        It 'installs a module that finds its own copy of the rules' {
            $dest = Join-Path $TestDrive 'Modules'
            $null = & (Join-Path $script:Repo 'install.ps1') -Destination $dest
            $installed = Get-ChildItem -Path (Join-Path $dest 'AwsReadOnlyGuard') -Directory | Select-Object -First 1
            Test-Path (Join-Path $installed.FullName 'awsread.rules') | Should -BeTrue
            $manifestPath = Join-Path $installed.FullName 'AwsReadOnlyGuard.psd1'
            $module = Import-Module $manifestPath -Force -PassThru
            try {
                (& $module { (Get-AwsReadDefaultPath).Rules }) | Should -Be (Join-Path $installed.FullName 'awsread.rules')
            } finally {
                Remove-Module $module.Name -Force
                Import-Module (Join-Path $script:Repo 'powershell/AwsReadOnlyGuard') -Force
            }
        }
    }
}
