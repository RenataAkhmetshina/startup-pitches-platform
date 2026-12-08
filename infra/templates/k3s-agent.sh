NODE_NAME="agent-$INSTANCE_ID"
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
kubelet-arg:
  - shutdown-grace-period=30s
  - shutdown-grace-period-critical-pods=10s
EOF

# the server may still be booting
retry 60 nc -z -w 3 "$SERVER_IP" 6443
retry 5 bash -c "curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL='$K3S_CHANNEL' INSTALL_K3S_EXEC=agent sh -"

# CloudWatch agent: memory + disk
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
