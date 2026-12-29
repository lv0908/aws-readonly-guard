# aws-readonly-guard

[![CI](https://github.com/lv0908/aws-readonly-guard/actions/workflows/ci.yml/badge.svg)](https://github.com/lv0908/aws-readonly-guard/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

`awsread` runs an AWS CLI command only if it is read-only. Use it when you want
to look around an AWS account without any chance of changing it, or of printing
a secret to your screen.

```text
$ awsread ecs describe-services --cluster web --services api
{ ...normal aws output... }

$ awsread ecs update-service --cluster web --service api --desired-count 0
awsread: BLOCKED ecs update-service
  Reason: Not on the read-only allow list.
  Rule:   no rule matched (default deny)
  Nothing was sent to AWS. Use --explain to check a command first.
```

It comes in two versions that read the same rule file:

| Version | Runs on | Install |
|---|---|---|
| Bash (`bin/awsread`) | Linux, macOS (Bash 3.2+), AWS CloudShell | `./install.sh` |
| PowerShell module (`AwsReadOnlyGuard`, alias `awsread`) | Windows PowerShell 5.1, PowerShell 7 on Windows, Linux, macOS | `./install.ps1` |

## Why

Plenty of people sign in to AWS with a role that can do more than the task in
front of them needs. With IAM Identity Center it is common to have only an
administrator permission set for an account, even when all you want is to check
why a service won't start. One typo or one pasted command is then enough to
delete something, and some "read" calls print passwords and keys to your
terminal, where they end up in scrollback, screenshots and shell history.

`awsread` puts a check in front of the AWS CLI:

- **Read-only verbs only.** `describe-*`, `list-*`, `get-*`, `head-*`, `s3 ls`,
  waiters and a few search calls are allowed. Everything else is blocked by default.
- **Reads that leak secrets are blocked too.** For example
  `secretsmanager get-secret-value`, `ssm get-parameter --with-decryption`,
  `ecr get-login-password`, `sts assume-role`, `lambda get-function` (code download
  link) and `ec2 describe-instance-attribute --attribute userData`.
- **Account check.** `--expect-account 111122223333` runs
  `sts get-caller-identity` first and refuses to go on if the profile points at
  a different account.
- **Explain mode.** `--explain` shows the decision and the rule behind it
  without sending anything to AWS.
- **History log.** Every command, allowed or blocked, is written to a local log
  with a UTC timestamp. Values of options such as `--secret-string` are hidden.
- **One rule file.** [`rules/awsread.rules`](rules/awsread.rules) is plain text,
  documented line by line, and shared by both versions. A shared table of 64 test
  cases makes sure the Bash and PowerShell versions always agree.

### What it is not

`awsread` is a guard rail for your own hands, not a security boundary. Anyone
who can run `aws` directly can skip it. It complements least-privilege IAM
rather than replacing it:

- Where you can, use a read-only permission set or role, such as the AWS managed
  `ReadOnlyAccess` or `ViewOnlyAccess` policies, ideally with an explicit deny on
  `secretsmanager:GetSecretValue`, `ssm:GetParameter*` and `kms:Decrypt`.
- Use `awsread` when you can't get a narrower role, when you switch between
  accounts all day, or as a second layer so a read-only session also stays
  secret-free on screen.
- "Read-only" still means you can see whatever the API returns. If someone has
  put a password in a task definition's environment variables, `ecs
  describe-task-definition` will show it. That's a finding to fix, and the
  [ecs-health-checker](https://github.com/lv0908/ecs-health-checker) can find it.

## Install

### AWS CloudShell, Linux and macOS

Needs Bash 3.2 or later and the AWS CLI (v2 recommended). No other dependencies.

```bash
git clone https://github.com/lv0908/aws-readonly-guard.git
cd aws-readonly-guard
./install.sh                  # copies awsread to ~/.local/bin
export PATH="$HOME/.local/bin:$PATH"
awsread --help
```

You can also run it in place with `./bin/awsread`. In CloudShell your home
folder is kept between sessions, so you only install it once per region.

### Windows (PowerShell 5.1 or 7)

```powershell
git clone https://github.com/lv0908/aws-readonly-guard.git
cd aws-readonly-guard
./install.ps1                 # copies the module to your user module folder
Import-Module AwsReadOnlyGuard
awsread --help
```

Add `Import-Module AwsReadOnlyGuard` to your `$PROFILE` to load it in every
session. Without installing, you can run `./powershell/awsread.ps1 <args>`.
If scripts are blocked, run `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` first.

## Usage

```text
awsread [awsread options] [aws global options] <service> <operation> [arguments]
```

Pass exactly what you would pass to `aws`. Put the `awsread` options first.

| Option | What it does |
|---|---|
| `--explain` | Show the decision and the rule behind it. Sends nothing to AWS. |
| `--expect-account ID` | Run only if the profile's account is `ID` (12 digits). Or set `AWSREAD_EXPECT_ACCOUNT`. |
| `--rules FILE` | Use `FILE` instead of the built-in rule list. |
| `--log-file FILE` | Write the history log to `FILE`. |
| `--no-log` | Don't write the history log. |
| `--list-rules` | Print the rules in the order they are checked. |
| `--awsread-version` | Print the awsread version. |
| `-h`, `--help` | Show help. |

Exit codes: `3` blocked, `4` account check failed, `2` usage or rule file
error, `127` AWS CLI not found, otherwise the exit code of `aws`. In PowerShell
these are in `$LASTEXITCODE`.

### Examples

Sign in with IAM Identity Center and look around:

```bash
aws sso login --profile dev            # or: awsread sso login --profile dev
awsread --profile dev sts get-caller-identity
awsread --profile dev ecs list-clusters
awsread --profile dev ecs describe-services --cluster web --services api
awsread --profile dev logs filter-log-events --log-group-name /ecs/web --filter-pattern ERROR
awsread --profile dev s3 ls
```

Check a command before running it:

```text
$ awsread --explain --profile dev ssm get-parameter --name /app/db-password --with-decryption
Command  : aws --profile dev ssm get-parameter --name /app/db-password --with-decryption
Service  : ssm
Operation: get-parameter
Decision : BLOCKED
Rule     : deny ssm get-parameter --with-decryption (awsread.rules:46)
Reason   : Decrypts SecureString parameters.
Nothing was sent to AWS (--explain).
```

Without `--with-decryption` the same call is allowed: it returns only the
encrypted value of a SecureString parameter.

Make sure you are in the right account:

```text
$ awsread --expect-account 111122223333 --profile prod s3 ls
awsread: BLOCKED account check failed
  Expected account: 111122223333
  Profile account:  444455556666
  The command was not run.
```

In PowerShell, `--explain` returns an object, so you can use it in scripts:

```powershell
$check = awsread --explain secretsmanager get-secret-value --secret-id prod/db
if ($check.Decision -eq 'BLOCKED') { "Not allowed: $($check.Reason)" }

Test-AwsReadCommand -Arguments 'ec2', 'terminate-instances', '--instance-ids', 'i-123'
```

Use it in a pipeline step that should only ever read, for example a nightly
inventory report:

```yaml
- run: ./bin/awsread --expect-account "$AWS_ACCOUNT_ID" ecs list-services --cluster web
```

## The history log

Each command is written as one tab-separated line:

```text
2026-12-29T09:20:25Z  BLOCKED           exit=3  profile=-     aws secretsmanager get-secret-value --secret-id prod/db
2026-12-29T09:20:27Z  ACCOUNT_MISMATCH  exit=4  profile=prod  aws --profile prod s3 ls
2026-12-29T09:20:27Z  ALLOWED           exit=0  profile=dev   aws --profile dev ecs list-clusters
```

| Platform | Default log file |
|---|---|
| Linux, macOS, CloudShell | `~/.local/state/awsread/history.log` (or `$XDG_STATE_HOME/awsread/`) |
| Windows | `%LOCALAPPDATA%\awsread\history.log` |

Set `AWSREAD_LOG_FILE` or use `--log-file` to change it. Values of options whose
names contain `secret`, `password`, `token`, `plaintext`, `private-key`,
`credential` or `key-material` are logged as `***` (names and IDs such as
`--secret-id` are kept).

## Rules

The rule file is [`rules/awsread.rules`](rules/awsread.rules). Each line is:

```text
action  service  operation  condition  reason
deny    ssm      get-parameter  --with-decryption  Decrypts SecureString parameters.
allow   *        describe-*     -                  Describe calls return resource details without changing them.
```

- `service` and `operation` can use `*`. `-` means "none", as in `aws --version`.
- `condition` is `-` (always), `--flag` (only when that option is used),
  `!--flag` (only when it is not used), or a word that must appear as a value,
  such as `userData`.
- The first rule that matches decides. A command that matches no rule is blocked.
- Matching ignores case. Shortened options (`--with-decr`) count as the full one.

### Your own rules

Put extra rules in a local file. It is read **before** the main list, so its
rules win. For example, to allow CloudFormation templates:

```text
# ~/.config/awsread/local.rules   (Windows: %APPDATA%\awsread\local.rules)
allow  cloudformation  get-template  -  I review templates and they hold no secrets.
deny   s3              ls            -  Don't list buckets from this machine.
```

Set `AWSREAD_LOCAL_RULES` to use another path. `awsread --list-rules` shows the
final order.

### Extra checks that are not in the file

- **CLI aliases.** If `~/.aws/cli/alias` defines an alias with the same name as
  the service or operation, the command is blocked, because an alias can run
  something else entirely.
- **`--cli-input-json` / `--cli-input-yaml`.** `awsread` can't see inside the
  input, so any deny rule with a condition is treated as met. For example
  `ssm get-parameter --cli-input-json '{"WithDecryption": true}'` is blocked.
- **Auto-prompt.** `aws` is started with `AWS_CLI_AUTO_PROMPT=off`, so it can't
  switch to a different command after the check.

### Allowed

| Command | Why it is allowed |
|---|---|
| `aws --version` | Shows the AWS CLI version. |
| `help` | Shows AWS CLI help. |
| `<service> help` | Shows help for a service. |
| `configure list` | Shows which profile and region are in use; keys are masked. |
| `configure list-profiles` | Lists profile names. |
| `sso login` | Signs in through IAM Identity Center; changes no AWS resources. |
| `sso logout` | Signs out of IAM Identity Center. |
| `s3 ls` | Lists buckets and objects. |
| Any `describe-*` operation | Describe calls return resource details without changing them. |
| Any `list-*` operation | List calls return resource names and details without changing them. |
| Any `get-*` operation | Get calls read settings and state without changing them. |
| Any `head-*` operation | Head calls read object or bucket metadata. |
| `<service> wait ...` | Waiters poll describe calls until a state is reached. |
| `cloudtrail lookup-events` | Searches CloudTrail management events. |
| `logs filter-log-events` | Searches log events. |
| `logs start-query` | Starts a Logs Insights query; changes no resources. |
| `logs stop-query` | Stops a Logs Insights query you started. |
| `sts decode-authorization-message` | Explains why a request was denied. |

### Blocked on purpose

| Command | Why it is blocked |
|---|---|
| Any command with `--debug` | Debug output can print request headers that carry credentials. |
| Any command with `--cli-auto-prompt` | Auto-prompt lets you pick a different command after the check has run. |
| `configure get` | Can print stored access keys from your AWS config. |
| `configure export-credentials` | Prints your current credentials. |
| `sso get-role-credentials` | Returns temporary credentials for a role. |
| `secretsmanager get-secret-value` | Returns the secret value in plain text. |
| `secretsmanager batch-get-secret-value` | Returns secret values in plain text. |
| `ssm get-parameter` with `--with-decryption` | Decrypts SecureString parameters. |
| `ssm get-parameters` with `--with-decryption` | Decrypts SecureString parameters. |
| `ssm get-parameters-by-path` with `--with-decryption` | Decrypts SecureString parameters. |
| `ssm get-parameter-history` with `--with-decryption` | Decrypts old values of SecureString parameters. |
| `kms decrypt` | Decrypts data with a KMS key. |
| `kms generate-data-key*` | Creates data keys, including a plain text copy. |
| `sts get-session-token` | Creates new temporary credentials. |
| `sts get-federation-token` | Creates new temporary credentials. |
| `sts assume-role*` | Creates credentials for another role. |
| `iam create-access-key` | Creates a long-lived access key. |
| `iam create-login-profile` | Creates a console password. |
| `ecr get-login-password` | Returns a registry password. |
| `ecr get-login` | Returns a registry login command with a password. |
| `ecr get-authorization-token` | Returns a registry token. |
| `ecr-public get-login-password` | Returns a registry password. |
| `ecr-public get-authorization-token` | Returns a registry token. |
| `codeartifact get-authorization-token` | Returns a package repository token. |
| `eks get-token` | Returns a Kubernetes cluster token. |
| `redshift get-cluster-credentials*` | Returns database credentials. |
| `redshift-serverless get-credentials` | Returns database credentials. |
| `cognito-identity get-credentials-for-identity` | Returns temporary credentials. |
| `cognito-identity get-open-id-token*` | Returns sign-in tokens. |
| `connect get-federation-token` | Returns sign-in tokens. |
| `ec2 get-password-data` | Returns the encrypted Windows administrator password. |
| `lightsail get-instance-access-details` | Returns SSH keys or passwords for an instance. |
| `lightsail get-relational-database-master-user-password` | Returns the database master password. |
| `gamelift get-instance-access` | Returns credentials for a fleet instance. |
| `ec2 describe-instance-attribute` with `userData` | Instance user data often holds passwords and keys. |
| `ec2 get-launch-template-data` | Includes instance user data. |
| `glue get-connection` without `--hide-password` | Returns connection passwords unless --hide-password is used. |
| `glue get-connections` without `--hide-password` | Returns connection passwords unless --hide-password is used. |
| `apigateway get-api-key` with `--include-value` | Returns the API key value. |
| `apigateway get-api-keys` with `--include-values` | Returns API key values. |
| `appsync list-api-keys` | Returns API key values. |
| `lambda get-function` | Returns a download link for the function code. |
| `lambda get-layer-version*` | Returns a download link for the layer code. |
| `ecr get-download-url-for-layer` | Returns a download link for an image layer. |
| `cloudformation get-template` | Templates can contain hard-coded values. Allow it in your local rules if you need it. |
| `s3api get-object` | Downloads object contents. |
| `s3api get-object-torrent` | Downloads object contents. |
| `dynamodb get-item` | Reads table data, not just table settings. |
| `dynamodb batch-get-item` | Reads table data, not just table settings. |
| `kinesis get-records` | Reads stream data. |
| `quicksight get-*-embed-url` | Creates a sign-in link to a dashboard. |
| `s3 cp` | Copies objects (upload or download). |
| `s3 sync` | Copies objects (upload or download). |
| `s3 presign` | Creates a link that anyone can use to download an object. |
| `ssm start-session` | Opens a shell on an instance. |
| `ecs execute-command` | Opens a shell in a running container. |

Anything else, such as `create-*`, `put-*`, `update-*`, `delete-*`,
`start-*`, `run-*`, `s3 rm` or `s3 mv`, is blocked because no rule allows it.

## Development

The tests need no AWS account: a stub stands in for the `aws` binary.

```bash
bats tests/bash                                   # Bash version
shellcheck -x bin/awsread install.sh tests/stub/aws
```

```powershell
Invoke-Pester tests/powershell                   # PowerShell version (Pester 5)
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1
```

[`tests/cases.tsv`](tests/cases.tsv) holds the shared cases. Both suites read
it, so a rule change that makes the two versions disagree fails CI. GitHub
Actions runs Bats on Ubuntu and macOS (Bash 3.2), Pester on Ubuntu, macOS,
Windows PowerShell 5.1 and PowerShell 7 on Windows, plus ShellCheck and
PSScriptAnalyzer.

To add a rule: add the line to `rules/awsread.rules`, add an allow and a deny
case to `tests/cases.tsv`, and update the tables in this README.

```text
.
├── bin/awsread                         Bash version
├── powershell/AwsReadOnlyGuard/        PowerShell module
├── powershell/awsread.ps1              PowerShell script entry point
├── rules/awsread.rules                 shared rule list
├── tests/cases.tsv                     shared test cases
├── tests/bash/awsread.bats             Bats tests
├── tests/powershell/*.Tests.ps1        Pester tests
├── install.sh, install.ps1
└── .github/workflows/ci.yml
```

## License

[MIT](LICENSE)
