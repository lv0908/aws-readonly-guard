# Stand-in for the AWS CLI in tests. Nothing here talks to AWS.
if ($env:STUB_CALLS) { Add-Content -Path $env:STUB_CALLS -Value ($args -join ' ') }
$joined = ' ' + ($args -join ' ') + ' '
if ($joined -like '* sts get-caller-identity *') {
    if ($env:STUB_ACCOUNT) { Write-Output $env:STUB_ACCOUNT } else { Write-Output '111122223333' }
    exit 0
}
Write-Output ('STUB-AWS ' + ($args -join ' '))
if ($env:STUB_EXIT) { exit [int]$env:STUB_EXIT }
exit 0
