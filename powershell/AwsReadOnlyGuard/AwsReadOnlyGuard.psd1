@{
    RootModule           = 'AwsReadOnlyGuard.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = 'bfc53cce-8684-4f0e-bf9f-ceba2b76dcde'
    Author               = 'lv0908'
    Copyright            = '(c) 2026 lv0908. MIT License.'
    Description          = 'Runs AWS CLI commands only if they are read-only. Blocks writes and reads that return secrets or credentials.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @('Invoke-AwsRead', 'Test-AwsReadCommand', 'Get-AwsReadRule', 'Get-AwsCommandInfo', 'Get-AwsReadDefaultPath')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @('awsread')
    PrivateData          = @{
        PSData = @{
            Tags       = @('AWS', 'AWSCLI', 'ReadOnly', 'Security', 'DevOps', 'SRE')
            LicenseUri = 'https://github.com/lv0908/aws-readonly-guard/blob/main/LICENSE'
            ProjectUri = 'https://github.com/lv0908/aws-readonly-guard'
        }
    }
}
