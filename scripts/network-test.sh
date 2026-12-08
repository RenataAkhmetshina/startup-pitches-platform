#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
NAT_ID=$(instance_id_by_name "$PREFIX-nat")
SERVER_ID=$(instance_id_by_name "$PREFIX-k3s-server")
PRIMARY_ID=$(instance_id_by_name "$PREFIX-db-primary")
TEST="timeout 3 bash -c '</dev/tcp/$DB_PRIMARY_IP/5432' && echo 'OPEN 5432' || echo 'BLOCKED 5432 (timeout/refused)'"

echo "== 1. from the PUBLIC tier (NAT instance in $PREFIX-public-a) -> expected BLOCKED"
run_on "$NAT_ID" "$TEST" || true
echo "== 2. from the APP tier (k3s server in $PREFIX-app-a) -> expected OPEN"
run_on "$SERVER_ID" "$TEST" || true
echo "== 3. from the INTERNET: the DB has no public IP at all"
aws ec2 describe-instances --instance-ids "$PRIMARY_ID" \
  --query 'Reservations[0].Instances[0].{PrivateIp:PrivateIpAddress,PublicIp:PublicIpAddress,Subnet:SubnetId}' --output table
echo "== 4. ALB DNS on 5432 from this laptop -> expected timeout"
timeout 5 bash -c "</dev/tcp/$(alb_dns)/5432" && echo OPEN || echo "BLOCKED (only 80/443 open on the ALB)"
echo "== 5. listening sockets on the DB server (ss -tulpn)"
run_on "$PRIMARY_ID" "ss -tulpn" || true
