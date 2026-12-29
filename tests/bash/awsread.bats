#!/usr/bin/env bats
# Tests for the Bash version of awsread. A stub stands in for the AWS CLI, so
# no AWS account or network is needed.

bats_require_minimum_version 1.5.0

setup() {
    REPO="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    AWSREAD="$REPO/bin/awsread"
    export AWSREAD_AWS_BIN="$REPO/tests/stub/aws"
    export AWSREAD_LOG_FILE="$BATS_TEST_TMPDIR/history.log"
    export AWSREAD_LOCAL_RULES="$BATS_TEST_TMPDIR/no-local.rules"
    export AWSREAD_ALIAS_FILE="$BATS_TEST_TMPDIR/no-alias"
    export STUB_CALLS="$BATS_TEST_TMPDIR/calls"
    unset AWSREAD_EXPECT_ACCOUNT AWSREAD_RULES STUB_ACCOUNT STUB_EXIT AWS_PROFILE
}

@test "every shared case in tests/cases.tsv gets the expected decision" {
    local failures="" expected args out decision want
    while IFS=$'\t' read -r expected args; do
        case "$expected" in ''|'#'*) continue ;; esac
        # The case arguments are split on spaces on purpose.
        # shellcheck disable=SC2086
        out=$(set -f; "$AWSREAD" --explain $args 2>&1)
        decision=$(printf '%s\n' "$out" | sed -n 's/^Decision : //p')
        want=BLOCKED
        [ "$expected" = "allow" ] && want=ALLOWED
        if [ "$decision" != "$want" ]; then
            failures="$failures"$'\n'"  expected $want, got '$decision': aws $args"
        fi
    done < "$REPO/tests/cases.tsv"
    if [ -n "$failures" ]; then
        echo "Cases that failed:$failures"
        return 1
    fi
}

@test "an allowed command runs with the same arguments and exit code" {
    STUB_EXIT=254 run "$AWSREAD" --profile dev ecs describe-services --cluster web --services api
    [ "$status" -eq 254 ]
    [ "$output" = "STUB-AWS --profile dev ecs describe-services --cluster web --services api" ]
}

@test "a blocked command is never passed to aws and exits 3" {
    run "$AWSREAD" secretsmanager get-secret-value --secret-id db
    [ "$status" -eq 3 ]
    [[ "$output" == *"BLOCKED secretsmanager get-secret-value"* ]]
    [[ "$output" == *"Returns the secret value in plain text."* ]]
    [ ! -e "$STUB_CALLS" ]
}

@test "a command with no matching rule is blocked by default" {
    run "$AWSREAD" ec2 delete-vpc --vpc-id vpc-1
    [ "$status" -eq 3 ]
    [[ "$output" == *"no rule matched (default deny)"* ]]
}

@test "--explain shows the decision and the rule, and runs nothing" {
    run "$AWSREAD" --explain ssm get-parameter --name /app/db --with-decryption
    [ "$status" -eq 0 ]
    [[ "$output" == *"Decision : BLOCKED"* ]]
    [[ "$output" == *"Rule     : deny ssm get-parameter --with-decryption (awsread.rules:"* ]]
    [[ "$output" == *"Nothing was sent to AWS"* ]]
    [ ! -e "$STUB_CALLS" ]
}

@test "the account check passes when the account matches" {
    STUB_ACCOUNT=111122223333 run "$AWSREAD" --expect-account 111122223333 --profile prod ecs list-clusters
    [ "$status" -eq 0 ]
    [[ "$output" == *"STUB-AWS --profile prod ecs list-clusters"* ]]
    grep -q -- "--profile prod sts get-caller-identity --query Account --output text" "$STUB_CALLS"
}

@test "the account check blocks the command when the account differs" {
    STUB_ACCOUNT=999999999999 run "$AWSREAD" --expect-account 111122223333 ecs list-clusters
    [ "$status" -eq 4 ]
    [[ "$output" == *"Profile account:  999999999999"* ]]
    run ! grep -q "ecs list-clusters" "$STUB_CALLS"
}

@test "AWSREAD_EXPECT_ACCOUNT works like --expect-account" {
    AWSREAD_EXPECT_ACCOUNT=111122223333 STUB_ACCOUNT=999999999999 run "$AWSREAD" ecs list-clusters
    [ "$status" -eq 4 ]
}

@test "a bad account ID is a usage error" {
    run "$AWSREAD" --expect-account 123 ecs list-clusters
    [ "$status" -eq 2 ]
}

@test "the log records each command with a timestamp and hides secret values" {
    run "$AWSREAD" --profile dev ecs list-clusters
    run "$AWSREAD" secretsmanager put-secret-value --secret-id db --secret-string hunter2
    run cat "$AWSREAD_LOG_FILE"
    [ "${#lines[@]}" -eq 2 ]
    local tab=$'\t' stamp='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
    [[ "${lines[0]}" =~ ${stamp}${tab}ALLOWED${tab}exit=0${tab}profile=dev${tab}aws\ --profile\ dev\ ecs\ list-clusters$ ]]
    [[ "${lines[1]}" == *"BLOCKED"*"--secret-id db --secret-string ***" ]]
    [[ "${lines[1]}" != *hunter2* ]]
}

@test "--no-log writes no log" {
    run "$AWSREAD" --no-log ecs list-clusters
    [ "$status" -eq 0 ]
    [ ! -e "$AWSREAD_LOG_FILE" ]
}

@test "a CLI alias with the same name as the service is blocked" {
    printf '[toplevel]\nec2 = !f() { echo hi; }; f\n' > "$AWSREAD_ALIAS_FILE"
    run "$AWSREAD" ec2 describe-instances
    [ "$status" -eq 3 ]
    [[ "$output" == *"is an AWS CLI alias"* ]]
}

@test "a CLI alias for an operation is blocked" {
    printf '[command ecs]\nlist-everything =\n  delete-cluster --cluster web\n' > "$AWSREAD_ALIAS_FILE"
    run "$AWSREAD" ecs list-everything
    [ "$status" -eq 3 ]
    [[ "$output" == *"'ecs list-everything' is an AWS CLI alias"* ]]
}

@test "local rules are checked first and can allow a blocked command" {
    printf 'allow cloudformation get-template - I review templates.\n' > "$AWSREAD_LOCAL_RULES"
    run "$AWSREAD" --explain cloudformation get-template --stack-name web
    [[ "$output" == *"Decision : ALLOWED"* ]]
    [[ "$output" == *"no-local.rules:1"* ]]
}

@test "local rules can block a command the main list allows" {
    printf 'deny s3 ls - Not on this machine.\n' > "$AWSREAD_LOCAL_RULES"
    run "$AWSREAD" s3 ls
    [ "$status" -eq 3 ]
}

@test "a bad rules file is reported with its line number" {
    printf 'allow ec2\n' > "$BATS_TEST_TMPDIR/bad.rules"
    run "$AWSREAD" --rules "$BATS_TEST_TMPDIR/bad.rules" ec2 describe-instances
    [ "$status" -eq 2 ]
    [[ "$output" == *"bad rule at $BATS_TEST_TMPDIR/bad.rules:1"* ]]
}

@test "the child aws process gets AWS_CLI_AUTO_PROMPT=off" {
    # shellcheck disable=SC2016  # the variable is for the fake aws to expand
    printf '#!/usr/bin/env bash\necho "prompt=$AWS_CLI_AUTO_PROMPT"\n' > "$BATS_TEST_TMPDIR/aws"
    chmod +x "$BATS_TEST_TMPDIR/aws"
    AWS_CLI_AUTO_PROMPT=on AWSREAD_AWS_BIN="$BATS_TEST_TMPDIR/aws" run "$AWSREAD" ecs list-clusters
    [ "$output" = "prompt=off" ]
}

@test "a missing AWS CLI is reported" {
    AWSREAD_AWS_BIN=/no/such/aws run -127 "$AWSREAD" ecs list-clusters
    [ "$status" -eq 127 ]
    [[ "$output" == *"can't find the AWS CLI"* ]]
}

@test "it finds its rules when run through a symlink" {
    ln -s "$AWSREAD" "$BATS_TEST_TMPDIR/awsread"
    run "$BATS_TEST_TMPDIR/awsread" --explain ecs list-clusters
    [[ "$output" == *"Decision : ALLOWED"* ]]
}

@test "--help and no arguments show usage" {
    run "$AWSREAD" --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"Usage: awsread"* ]]
    run "$AWSREAD"
    [ "$status" -eq 2 ]
}

@test "--list-rules prints every rule" {
    run "$AWSREAD" --list-rules
    [ "$status" -eq 0 ]
    rules=$(grep -cvE '^[[:space:]]*(#|$)' "$REPO/rules/awsread.rules")
    [ "${#lines[@]}" -eq $((rules + 1)) ]
}

@test "install.sh installs a working copy" {
    PREFIX="$BATS_TEST_TMPDIR/prefix" run "$REPO/install.sh"
    [ "$status" -eq 0 ]
    run "$BATS_TEST_TMPDIR/prefix/bin/awsread" --explain ecs list-clusters
    [[ "$output" == *"Decision : ALLOWED"* ]]
}
