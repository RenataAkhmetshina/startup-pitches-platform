#!/usr/bin/env bash
# DB failover drill (RTO 30 min, RPO 1 h):
#   1. write a marker item  2. stop the primary VM  3. promote the replica
#   4. point the app to the replica  5. measure downtime + check the marker survived.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
ALB="https://$(alb_dns)"
PRIMARY_ID=$(instance_id_by_name "$PREFIX-db-primary")
REPLICA_ID=$(instance_id_by_name "$PREFIX-db-replica")
LOGF="/tmp/failover-probe-$(date +%s).log"

log "replication state before the drill:"
run_on "$PRIMARY_ID" "sudo -u postgres psql -xc 'select client_addr, state, sync_state, replay_lag from pg_stat_replication'"

MARKER_ID=$(curl -sk -X POST "$ALB/api/items" -H 'content-type: application/json' \
  -d "{\"title\":\"failover-marker $(date -u +%FT%TZ)\",\"description\":\"written just before the primary died\"}" | jq -r .id)
log "marker item id=$MARKER_ID"
sleep 2 # streaming replication normally ships it in < 1 s

start_probe "$LOGF"
T0=$(date +%s)
log "T0: stopping the primary $PRIMARY_ID (simulated failure)"
aws ec2 stop-instances --instance-ids "$PRIMARY_ID" >/dev/null

log "promoting the replica $REPLICA_ID"
run_on "$REPLICA_ID" "sudo -u postgres psql -tAc 'select pg_promote(true, 60)'"
T_PROMOTE=$(date +%s)

log "switching the app to $DB_REPLICA_IP"
kubectl -n pitches patch configmap pitches-db --type merge -p \
  "{\"data\":{\"DB_URL\":\"postgresql+psycopg://app_rw:\${DB_PASSWORD}@$DB_REPLICA_IP:5432/pitches?sslmode=require&connect_timeout=3\"}}"
kubectl -n pitches rollout restart deployment/pitches
kubectl -n pitches rollout status deployment/pitches --timeout=300s

until curl -skf -X POST "$ALB/api/items" -H 'content-type: application/json' -d '{"title":"after-failover write"}' >/dev/null; do
  sleep 1
done
T1=$(date +%s)
stop_probe "$LOGF"

CODE=$(curl -sk -o /dev/null -w '%{http_code}' "$ALB/api/items/$MARKER_ID")
echo "================ FAILOVER RESULT ================"
echo "primary stopped at        : $(date -d "@$T0" -u +%T) UTC"
echo "replica promoted after    : $((T_PROMOTE - T0)) s"
echo "writes possible again after: $((T1 - T0)) s   (RTO target: 30 min = 1800 s)"
echo "marker item $MARKER_ID after failover: HTTP $CODE  (200 = no data loss, RPO target 1 h)"
echo "probe log: $LOGF"
echo "================================================="
echo "NOTE: the old primary is stopped and now stale. To get back to primary(a)+replica(b):"
echo "  see docs/RUNBOOK.md 'After the failover drill'."
