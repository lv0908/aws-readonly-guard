<#
.SYNOPSIS
Installs the AwsReadOnlyGuard module (the awsread command) for the current user.

.DESCRIPTION
Copies the module and the shared rule file into your PowerShell module folder,
so "Import-Module AwsReadOnlyGuard" works from any folder. Works with Windows
PowerShell 5.1 and PowerShell 7.

.PARAMETER Destination
Module folder to install into. Defaults to the first folder in $env:PSModulePath,
which is your own user module folder.

.EXAMPLE
./install.ps1
#>
[CmdletBinding()]
param(
    [string]$Destination
)

$ErrorActionPreference = 'Stop'

if (-not $Destination) {
    $Destination = @($env:PSModulePath -split [IO.Path]::PathSeparator | Where-Object { $_ })[0]
}

$source = Join-Path (Join-Path $PSScriptRoot 'powershell') 'AwsReadOnlyGuard'
$manifest = Import-PowerShellDataFile -Path (Join-Path $source 'AwsReadOnlyGuard.psd1')
$target = Join-Path (Join-Path $Destination 'AwsReadOnlyGuard') $manifest.ModuleVersion

New-Item -ItemType Directory -Path $target -Force | Out-Null
Copy-Item -Path (Join-Path $source '*') -Destination $target -Force
Copy-Item -Path (Join-Path (Join-Path $PSScriptRoot 'rules') 'awsread.rules') -Destination $target -Force

Write-Output "Installed AwsReadOnlyGuard $($manifest.ModuleVersion) to $target"
Write-Output 'Run: Import-Module AwsReadOnlyGuard; awsread --help'
Write-Output 'To load it in every session, add "Import-Module AwsReadOnlyGuard" to your $PROFILE.'
