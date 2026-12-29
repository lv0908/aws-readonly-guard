# awsread.ps1 - run an AWS CLI command only if it is read-only.
# Script form of Invoke-AwsRead, for use without importing the module:
#   ./awsread.ps1 ecs list-clusters
# SPDX-License-Identifier: MIT
Import-Module (Join-Path $PSScriptRoot 'AwsReadOnlyGuard') -Force
Invoke-AwsRead @args
exit $LASTEXITCODE
