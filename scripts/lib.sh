#!/usr/bin/env bash
set -euo pipefail

PREFIX="ci-renata-akhmetshina-8475"
export AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-us-east-1}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DB_PRIMARY_IP="10.25.20.10"
DB_REPLICA_IP="10.25.21.10"
export PREFIX ROOT DB_PRIMARY_IP DB_REPLICA_IP

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

instance_id_by_name() { 
  aws ec2 describe-instances \
    --filters "Name=tag:Name,Values=$1" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text | awk '{print $1}'
}

alb_dns() {
  aws elbv2 describe-load-balancers --names "$PREFIX-alb" --query 'LoadBalancers[0].DNSName' --output text
}

ssm_get() {
  aws ssm get-parameter --with-decryption --name "/$PREFIX/$1" --query Parameter.Value --output text
}

run_on() {
  local iid=$1 script=$2 cid status
  cid=$(aws ssm send-command --instance-ids "$iid" --document-name AWS-RunShellScript \
    --comment "$PREFIX ops" --parameters "$(jq -n --arg c "$script" '{commands: [$c], executionTimeout: ["3600"]}')" \
    --query Command.CommandId --output text)
  while :; do
    sleep 3
    status=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$iid" \
      --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending|InProgress|Delayed) ;; *) break ;; esac
  done
  aws ssm get-command-invocation --command-id "$cid" --instance-id "$iid" \
    --query '[StandardOutputContent, StandardErrorContent]' --output text
  [ "$status" = Success ]
}

start_probe() {
  local url out=$1
  url="https://$(alb_dns)/api/items?limit=1"
  : > "$out"
  ( while :; do
      code=$(curl -sk -o /dev/null -m 5 -w '%{http_code}' "$url" || echo 000)
      echo "$(date +%s) $code" >> "$out"
      sleep 0.5
    done ) &
  PROBE_PID=$!
  export PROBE_PID
  log "probe started (pid $PROBE_PID) -> $out"
}

stop_probe() {
  kill "$PROBE_PID" 2>/dev/null || true
  wait "$PROBE_PID" 2>/dev/null || true
  local total failed
  total=$(wc -l < "$1")
  failed=$(awk '$2 !~ /^2/' "$1" | wc -l)
  log "probe: $total requests, $failed failed (non-2xx)"
  awk '$2 !~ /^2/' "$1" | head -20 | while read -r ts code; do
    echo "  failed at $(date -u -d "@$ts" +%T) UTC, code $code" >&2
  done
}
