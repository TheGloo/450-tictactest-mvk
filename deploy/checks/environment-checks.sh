#!/usr/bin/env bash
# Environment checks after every deployment: does the environment meet the requirements
# of its column in the environment matrix (docs/environments.md, 2 and II.5)? Read-only;
# the AWS calls only describe resources.
#
# Usage: deploy/checks/environment-checks.sh <staging|prod> <report-dir>
# Needs AWS credentials and INSTANCE_ID, FRONTEND_BUCKET, ARTIFACT_BUCKET, FRONTEND_URL,
# WEB_CONSOLE_URL of the environment.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

env=$1
CHECKS_TITLE="Umgebungsprüfungen $env"
host=$(sed -E 's#^https?://([^/:]+).*#\1#' <<< "$WEB_CONSOLE_URL")

instance_tag() {
  aws ec2 describe-tags --filters "Name=resource-id,Values=$INSTANCE_ID" "Name=key,Values=$1" \
    --query 'Tags[0].Value' --output text
}

buckets_named_after_environment() {
  [[ $FRONTEND_BUCKET == tictactest-$env-frontend-* && $ARTIFACT_BUCKET == tictactest-$env-artifacts-* ]] \
    && echo "$FRONTEND_BUCKET, $ARTIFACT_BUCKET" \
    || { echo "$FRONTEND_BUCKET, $ARTIFACT_BUCKET passen nicht zu $env"; return 1; }
}

# staging shows "STAGING", prod shows nothing (the difference comes from config.js only)
environment_marker() {
  local expected actual
  expected=$([[ $env == prod ]] && echo null || echo "\"$env\"")
  actual=$(curl -fsS --max-time 10 "${FRONTEND_URL}config.js" | sed -n 's/.*environment: *\([^,]*\),.*/\1/p')
  expect_equal "$expected" "$actual"
}

only_port_80_open() {
  local groups ports
  groups=$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].SecurityGroups[].GroupId' --output text)
  # shellcheck disable=SC2086 # several group ids
  ports=$(aws ec2 describe-security-groups --group-ids $groups \
    --query 'SecurityGroups[].IpPermissions[].[FromPort,ToPort]' --output text | sort -u | tr '\t\n' '- ')
  expect_equal "80-80 " "$ports"
}

ssh_closed_from_outside() {
  if timeout 5 bash -c "exec 3<>/dev/tcp/$host/22" 2>/dev/null; then
    echo "Port 22 auf $host ist offen"; return 1
  fi
  echo "Port 22 auf $host nicht erreichbar"
}

no_server_version() {
  local server
  server=$(curl -fsSI --max-time 10 "${WEB_CONSOLE_URL}version" | tr -d '\r' | sed -n 's/^[Ss]erver: *//p')
  [[ $server =~ [0-9] ]] && { echo "Server: $server"; return 1; }
  echo "Server: ${server:-(keiner)}"
}

termination_protection() {
  expect_equal True "$(aws ec2 describe-instance-attribute --instance-id "$INSTANCE_ID" \
    --attribute disableApiTermination --query 'DisableApiTermination.Value' --output text)"
}

frontend_versioning() {
  expect_equal Enabled "$(aws s3api get-bucket-versioning --bucket "$FRONTEND_BUCKET" --query Status --output text)"
}

checks_begin environment "$2"
check "Instanz gehört zu $env (Tag Environment)" expect_equal "$env" "$(instance_tag Environment)"
check "Buckets tragen den Namen der Umgebung" buckets_named_after_environment
check "Umgebung im Frontend erkennbar (config.js environment)" environment_marker
check "Security Group: nur Port 80 eingehend" only_port_80_open
check "Kein SSH-Zugang von aussen" ssh_closed_from_outside
check "nginx verrät keine Version" no_server_version
if [[ $env == prod ]]; then
  check "prod: Termination Protection aktiv" termination_protection
  check "prod: Frontend-Dateien versioniert (wiederherstellbar)" frontend_versioning
fi
checks_end
