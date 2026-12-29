@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # awsread prints its "blocked" messages to the host on purpose, so they
        # never mix with the aws output in the pipeline.
        'PSAvoidUsingWriteHost',
        # Invoke-AwsRead sets $global:LASTEXITCODE so callers can check the
        # result like any native command. That is the only global it touches.
        'PSAvoidGlobalVars'
    )
}
