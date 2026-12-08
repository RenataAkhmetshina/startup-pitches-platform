#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
cd "$ROOT/infra" || exit 1
START=$(date +%s)
terraform destroy -auto-approve
log "terraform destroy took $(( $(date +%s) - START )) s"

for s in $(aws ec2 describe-snapshots --owner-ids self --filters "Name=tag:Project,Values=$PREFIX" \
  --query 'Snapshots[].SnapshotId' --output text); do
  log "deleting snapshot $s"; aws ec2 delete-snapshot --snapshot-id "$s"
done

if [ "${1:-}" = "--all" ]; then
  B="$PREFIX-tfstate"
  log "emptying and deleting $B (all versions)"
  aws s3api list-object-versions --bucket "$B" --output json \
    --query '{Objects: [Versions[], DeleteMarkers[]][][].{Key: Key, VersionId: VersionId}}' > /tmp/del.json
  if [ "$(jq '.Objects | length' /tmp/del.json)" -gt 0 ]; then
    aws s3api delete-objects --bucket "$B" --delete file:///tmp/del.json >/dev/null
  fi
  aws s3api delete-bucket --bucket "$B"
fi

echo "================ LEFTOVERS (should be empty) ================"
aws resourcegroupstaggingapi get-resources --tag-filters "Key=Project,Values=$PREFIX" \
  --query 'ResourceTagMappingList[].ResourceARN' --output table
aws ec2 describe-instances --filters "Name=tag:Project,Values=$PREFIX" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output table
aws ec2 describe-volumes --filters "Name=tag:Project,Values=$PREFIX" --query 'Volumes[].VolumeId' --output table
aws ec2 describe-addresses --query 'Addresses[].PublicIp' --output table
echo "screenshot this output + the EC2 / VPC / S3 consoles for the report"
