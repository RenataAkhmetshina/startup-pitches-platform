#!/usr/bin/env bash
# Self-healing demo: 1) kill a pod  2) terminate a k3s agent VM. The ALB keeps serving,
# Kubernetes recreates the pod and the Auto Scaling Group replaces the VM.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
LOGF="/tmp/self-heal-$(date +%s).log"
ASG="$PREFIX-k3s-agents"
start_probe "$LOGF"

POD=$(kubectl -n pitches get pods -l app=pitches -o jsonpath='{.items[0].metadata.name}')
log "1) deleting pod $POD"
kubectl -n pitches delete pod "$POD" --wait=false
sleep 20
kubectl -n pitches get pods -o wide

IID=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].Instances[0].InstanceId' --output text)
log "2) terminating agent $IID (ASG keeps desired capacity)"
aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$IID" \
  --no-should-decrement-desired-capacity >/dev/null
T0=$(date +%s)
until [ "$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query "length(AutoScalingGroups[0].Instances[?LifecycleState=='InService' && InstanceId!='$IID'])" \
  --output text)" -ge 2 ]; do
  sleep 10
done
log "ASG has a replacement InService after $(( $(date +%s) - T0 )) s"
until kubectl get nodes --no-headers | awk '$2=="Ready"' | grep -q -v "agent-$IID"; do sleep 5; done
sleep 60
kubectl get nodes -L topology.kubernetes.io/zone
kubectl -n pitches get pods -o wide
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 3 \
  --query 'Activities[].[StartTime,StatusCode,Description]' --output table
stop_probe "$LOGF"
