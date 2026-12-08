#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
ZONE="${1:-us-east-1b}"
LOGF="/tmp/zone-drill-$(date +%s).log"

kubectl get nodes -L topology.kubernetes.io/zone
kubectl -n pitches get pods -o wide
start_probe "$LOGF"
sleep 10

NODES=$(kubectl get nodes -l "topology.kubernetes.io/zone=$ZONE" -o name)
log "taking zone $ZONE out: $NODES"
T0=$(date +%s)
for n in $NODES; do
  kubectl cordon "$n"
  kubectl drain "$n" --ignore-daemonsets --delete-emptydir-data --timeout=180s
done
kubectl -n pitches rollout status deployment/pitches --timeout=180s
log "zone $ZONE drained in $(( $(date +%s) - T0 )) s; serving from the other zone for 60 s"
sleep 60
kubectl -n pitches get pods -o wide
stop_probe "$LOGF"

log "bringing the zone back"
for n in $NODES; do kubectl uncordon "$n"; done
kubectl get nodes -L topology.kubernetes.io/zone
echo "Pods do not move back by themselves; to rebalance: kubectl -n pitches rollout restart deploy/pitches"
