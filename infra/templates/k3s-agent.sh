# ---------- k3s-agent.sh: worker node in the Auto Scaling Group ----------
# Exported by the wrapper: PREFIX, REGION, SSM_PREFIX, SERVER_IP, K3S_CHANNEL

NODE_NAME="agent-$INSTANCE_ID" # lets the server's node-gc map Node -> EC2 instance
hostnamectl set-hostname "$NODE_NAME"

install -d -m 0700 /etc/rancher/k3s
write_secret k3s/token /etc/rancher/k3s/cluster-token root

cat > /etc/rancher/k3s/config.yaml <<EOF
server: https://$SERVER_IP:6443
token-file: /etc/rancher/k3s/cluster-token
node-name: $NODE_NAME
node-label:
  - topology.kubernetes.io/zone=$AZ
  - topology.kubernetes.io/region=$REGION
  - node.kubernetes.io/instance-type=$(imds instance-type)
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

# the server may still be booting
retry 60 nc -z -w 3 "$SERVER_IP" 6443
retry 5 bash -c "curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL='$K3S_CHANNEL' INSTALL_K3S_EXEC=agent sh -"

# ---- CloudWatch agent: memory + disk, aggregated per Auto Scaling Group ----
install_cloudwatch_agent
cat > /opt/aws/amazon-cloudwatch-agent/etc/pitches.json <<'EOF'
{
  "agent": { "metrics_collection_interval": 60 },
  "metrics": {
    "namespace": "CWAgent",
    "append_dimensions": { "InstanceId": "${aws:InstanceId}", "AutoScalingGroupName": "${aws:AutoScalingGroupName}" },
    "aggregation_dimensions": [["AutoScalingGroupName"]],
    "metrics_collected": {
      "mem": { "measurement": ["mem_used_percent"] },
      "disk": { "measurement": ["used_percent"], "resources": ["/"], "drop_device": true }
    }
  }
}
EOF
start_cloudwatch_agent /opt/aws/amazon-cloudwatch-agent/etc/pitches.json
echo "k3s agent $NODE_NAME ready"
