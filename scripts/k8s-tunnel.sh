#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

KCFG="${KUBECONFIG_PATH:-$HOME/.kube/pitches.yaml}"
mkdir -p "$(dirname "$KCFG")"
( umask 077; ssm_get k3s/kubeconfig > "$KCFG" )
export KUBECONFIG="$KCFG"

if ! kubectl get --raw /readyz >/dev/null 2>&1; then
  SERVER_ID=$(instance_id_by_name "$PREFIX-k3s-server")
  log "opening SSM port-forward to $SERVER_ID"
  nohup aws ssm start-session --target "$SERVER_ID" --document-name AWS-StartPortForwardingSession \
    --parameters '{"portNumber":["6443"],"localPortNumber":["6443"]}' > /tmp/pitches-tunnel.log 2>&1 &
  echo $! > /tmp/pitches-tunnel.pid
  for _ in $(seq 1 30); do
    kubectl get --raw /readyz >/dev/null 2>&1 && break
    sleep 2
  done
fi
kubectl get nodes -L topology.kubernetes.io/zone >&2
echo "export KUBECONFIG=$KCFG"
