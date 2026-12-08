# ---------- common.sh: shared bootstrap for Ubuntu 24.04 nodes (k3s + PostgreSQL) ----------
# Plain bash (not a Terraform template). Variables such as REGION / SSM_PREFIX are exported
# by wrapper.sh.tftpl above this block.

export DEBIAN_FRONTEND=noninteractive
export AWS_DEFAULT_REGION="$REGION"

imds() {
  local token
  token=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
  curl -sS -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$1"
}

retry() { # retry <attempts> <cmd...>
  local n=$1; shift
  for ((i = 1; i <= n; i++)); do
    "$@" && return 0
    echo "retry $i/$n failed: $*"; sleep 10
  done
  return 1
}

wait_for_internet() { # private subnets reach the internet through the NAT instance
  retry 120 curl -sSf -o /dev/null --max-time 5 https://awscli.amazonaws.com/
}

# read a SecureString from SSM (decrypted with the instance role, never logged)
ssm_get() {
  aws ssm get-parameter --with-decryption --name "$SSM_PREFIX/$1" --query Parameter.Value --output text
}

# write a secret to a file readable only by its owner (mode 0400)
write_secret() { # write_secret <ssm-name> <path> <owner>
  local value
  value=$(ssm_get "$1")
  install -d -m 0700 -o "$3" -g "$3" "$(dirname "$2")"
  printf '%s' "$value" | install -m 0400 -o "$3" -g "$3" /dev/stdin "$2"
}

INSTANCE_ID=$(imds instance-id)
AZ=$(imds placement/availability-zone)
export INSTANCE_ID AZ
echo "instance $INSTANCE_ID in $AZ"

wait_for_internet

# --- base packages + automatic security updates ---
retry 5 apt-get update -q
retry 5 apt-get install -y -q unattended-upgrades jq unzip curl ca-certificates netcat-openbsd
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
systemctl enable --now unattended-upgrades

# --- AWS CLI v2 (uses the instance profile, no keys anywhere) ---
if ! command -v aws >/dev/null; then
  curl -sSfL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscliv2.zip
  unzip -q /tmp/awscliv2.zip -d /tmp && /tmp/aws/install && rm -rf /tmp/aws /tmp/awscliv2.zip
fi

# --- hardening: no SSH daemon (access = SSM Session Manager, the agent is preinstalled) ---
systemctl disable --now ssh.socket ssh.service 2>/dev/null || true
snap start amazon-ssm-agent 2>/dev/null || true

# --- CloudWatch agent: memory + disk metrics (logs are added per role) ---
install_cloudwatch_agent() {
  if [ ! -x /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl ]; then
    curl -sSfL https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb -o /tmp/cwa.deb
    dpkg -i -E /tmp/cwa.deb && rm -f /tmp/cwa.deb
  fi
}
start_cloudwatch_agent() { # start_cloudwatch_agent <config.json>
  /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -c "file:$1" -s
}
