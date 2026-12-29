# Changelog

## 0.1.0 - 2026-12-29

First release.

- Bash version (`bin/awsread`) for Linux, macOS and AWS CloudShell, Bash 3.2 or later.
- PowerShell module (`AwsReadOnlyGuard`, alias `awsread`) for Windows PowerShell 5.1 and PowerShell 7.
- One shared rule file (`rules/awsread.rules`): read-only verbs allowed, writes blocked by default,
  and a deny list for reads that return secrets, credentials or data.
- `--explain`, `--expect-account`, `--list-rules`, local rules and a history log.
- Blocks AWS CLI aliases that share a service or operation name, `--debug` and `--cli-auto-prompt`.
- 64 shared test cases run by both Bats and Pester, plus tests for each feature.
