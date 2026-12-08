#!/usr/bin/env bash
set -euo pipefail
CRED="${AWS_SHARED_CREDENTIALS_FILE:-$HOME/.aws/credentials}"
get() { awk -F' *= *' -v k="$1" '/^\[default\]/{s=1;next} /^\[/{s=0} s && $1==k {print $2}' "$CRED"; }
for pair in AWS_ACCESS_KEY_ID:aws_access_key_id AWS_SECRET_ACCESS_KEY:aws_secret_access_key AWS_SESSION_TOKEN:aws_session_token; do
  secret="${pair%%:*}"; key="${pair##*:}"
  value=$(get "$key")
  [ -n "$value" ] || { echo "missing $key in $CRED"; exit 1; }
  printf '%s' "$value" | gh secret set "$secret"
  echo "updated $secret"
done
