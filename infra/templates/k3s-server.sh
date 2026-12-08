# ---------- k3s-server.sh: control-plane node ----------
# Exported by the wrapper: PREFIX, REGION, SSM_PREFIX, SERVER_IP, K3S_CHANNEL, ECR_REGISTRY

hostnamectl set-hostname "$PREFIX-k3s-server"

# join token from SSM -> root-only file (never in user data / git)
install -d -m 0700 /etc/rancher/k3s
write_secret k3s/token /etc/rancher/k3s/cluster-token root

cat > /etc/rancher/k3s/config.yaml <<EOF
token-file: /etc/rancher/k3s/cluster-token
node-name: $PREFIX-k3s-server
node-ip: $SERVER_IP
advertise-address: $SERVER_IP
tls-san:
  - $SERVER_IP
  - 127.0.0.1
write-kubeconfig-mode: "0600"
secrets-encryption: true
disable:
  - servicelb          # the AWS ALB is the load balancer; Traefik is exposed as NodePort 30080
node-label:
  - topology.kubernetes.io/zone=$AZ
  - topology.kubernetes.io/region=$REGION
EOF

# graceful node shutdown: kubelet *config-file* settings (not CLI flags), so they go into a
# k3s kubelet drop-in instead of kubelet-arg
install -d -m 0755 /var/lib/rancher/k3s/agent/etc/kubelet.conf.d
cat > /var/lib/rancher/k3s/agent/etc/kubelet.conf.d/10-graceful-shutdown.conf <<'EOF'
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
shutdownGracePeriod: 30s
shutdownGracePeriodCriticalPods: 10s
EOF

retry 5 bash -c "curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL='$K3S_CHANNEL' INSTALL_K3S_EXEC=server sh -"

export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
retry 30 kubectl get --raw /readyz

# admin kubeconfig -> SSM SecureString (used by CI and by me through an SSM port-forward)
aws ssm put-parameter --name "$SSM_PREFIX/k3s/kubeconfig" --type SecureString --overwrite \
  --value "file:///etc/rancher/k3s/k3s.yaml" >/dev/null

# ---- ECR image-pull secret, rebuilt at boot and every 6 h with the node role ----
cat > /usr/local/bin/ecr-pull-secret.sh <<'EOF'
#!/bin/bash
# Creates/refreshes the ecr-pull secret in the app namespace. The ECR token is valid 12 h.
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
source /etc/pitches/k3s.env
kubectl get ns pitches >/dev/null 2>&1 || kubectl create ns pitches
umask 077
TMP=$(mktemp -d)
AUTH=$(printf 'AWS:%s' "$(aws ecr get-login-password)" | base64 -w0) REG="$ECR_REGISTRY" \
  jq -n '{auths: {(env.REG): {auth: env.AUTH}}}' > "$TMP/config.json"
kubectl -n pitches create secret generic ecr-pull --type=kubernetes.io/dockerconfigjson \
  --from-file=.dockerconfigjson="$TMP/config.json" --dry-run=client -o yaml | kubectl apply -f -
rm -rf "$TMP"
EOF

# ---- remove Node objects of agents whose EC2 instance was terminated (ASG replaced it) ----
cat > /usr/local/bin/k3s-node-gc.sh <<'EOF'
#!/bin/bash
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
source /etc/pitches/k3s.env
kubectl get nodes --no-headers | awk '$2 !~ /^Ready/ {print $1}' | while read -r node; do
  iid="${node#agent-}"
  [ "$iid" = "$node" ] && continue
  state=$(aws ec2 describe-instances --instance-ids "$iid" \
    --query 'Reservations[0].Instances[0].State.Name' --output text 2>/dev/null || echo terminated)
  case "$state" in
    terminated|shutting-down) echo "deleting node $node ($state)"; kubectl delete node "$node" ;;
  esac
done
EOF
chmod 0755 /usr/local/bin/ecr-pull-secret.sh /usr/local/bin/k3s-node-gc.sh

install -d -m 0755 /etc/pitches
cat > /etc/pitches/k3s.env <<EOF
AWS_DEFAULT_REGION=$REGION
ECR_REGISTRY=$ECR_REGISTRY
EOF

for unit in ecr-pull-secret:6h k3s-node-gc:5min; do
  name="${unit%%:*}"; every="${unit##*:}"
  cat > "/etc/systemd/system/$name.service" <<EOF
[Unit]
Description=$PREFIX $name
After=k3s.service
Requires=k3s.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/$name.sh
EOF
  cat > "/etc/systemd/system/$name.timer" <<EOF
[Unit]
Description=$PREFIX $name every $every
[Timer]
OnBootSec=1min
OnUnitActiveSec=$every
[Install]
WantedBy=timers.target
EOF
done
systemctl daemon-reload
systemctl enable --now ecr-pull-secret.timer k3s-node-gc.timer
systemctl start ecr-pull-secret.service || true

# ---- CloudWatch agent: memory + disk of the node ----
install_cloudwatch_agent
cat > /opt/aws/amazon-cloudwatch-agent/etc/pitches.json <<'EOF'
{
  "agent": { "metrics_collection_interval": 60 },
  "metrics": {
    "namespace": "CWAgent",
    "append_dimensions": { "InstanceId": "${aws:InstanceId}" },
    "metrics_collected": {
      "mem": { "measurement": ["mem_used_percent"] },
      "disk": { "measurement": ["used_percent"], "resources": ["/"], "drop_device": true }
    }
  }
}
EOF
start_cloudwatch_agent /opt/aws/amazon-cloudwatch-agent/etc/pitches.json
echo "k3s server ready"
