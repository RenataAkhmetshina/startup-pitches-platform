#!/usr/bin/env bash
# One-off repair for nodes created before the kubelet drop-in fix: removes the invalid
# kubelet-arg (shutdown-grace-period is not a kubelet CLI flag), adds the kubelet drop-in and
# restarts k3s. Runs on the k3s server and all agents through SSM Run Command.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

read -r -d '' REMOTE <<'SCRIPT' || true
set -e
sed -i '/^kubelet-arg:/d; /shutdown-grace-period/d' /etc/rancher/k3s/config.yaml
install -d -m 0755 /var/lib/rancher/k3s/agent/etc/kubelet.conf.d
printf '%s\n' 'apiVersion: kubelet.config.k8s.io/v1beta1' 'kind: KubeletConfiguration' \
  'shutdownGracePeriod: 30s' 'shutdownGracePeriodCriticalPods: 10s' \
  > /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/10-graceful-shutdown.conf
if [ -f /etc/systemd/system/k3s.service ]; then systemctl restart k3s; else systemctl restart k3s-agent; fi
sleep 30
hostname
systemctl is-active k3s k3s-agent 2>/dev/null || true
SCRIPT

CID=$(aws ssm send-command --document-name AWS-RunShellScript \
  --targets "Key=tag:Project,Values=$PREFIX" "Key=tag:Role,Values=k3s-server,k3s-agent" \
  --parameters "$(jq -n --arg c "$REMOTE" '{commands: [$c]}')" \
  --query Command.CommandId --output text)
log "command $CID sent to the k3s server and agents, waiting 75 s"
sleep 75
aws ssm list-command-invocations --command-id "$CID" --details \
  --query 'CommandInvocations[].[InstanceId,Status,CommandPlugins[0].Output]' --output text
