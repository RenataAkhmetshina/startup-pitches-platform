#!/usr/bin/env bash
# Empties a versioned S3 bucket (all object versions + delete markers) and deletes it.
# Called by `terraform destroy` (infra/modules/storage) because the bucket is created with the CLI.
#   scripts/s3-delete-bucket.sh <bucket>
# Batches go through a temp file (file://), not the command line: thousands of keys
# (ALB / flow logs) are too long for one argument.
set -euo pipefail
B="${1:?usage: s3-delete-bucket.sh <bucket>}"
aws s3api head-bucket --bucket "$B" 2>/dev/null || { echo "bucket $B does not exist"; exit 0; }
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
total=0
while :; do
  aws s3api list-object-versions --bucket "$B" --max-items 1000 --output json \
    --query '{Objects: [Versions[], DeleteMarkers[]][][].{Key: Key, VersionId: VersionId}}' \
    | jq '{Objects: ((.Objects // [])[:1000]), Quiet: true}' > "$tmp"
  n=$(jq '.Objects | length' "$tmp")
  [ "$n" -gt 0 ] || break
  aws s3api delete-objects --bucket "$B" --delete "file://$tmp" >/dev/null
  total=$((total + n)); echo "deleted $total object versions..."
done
aws s3api delete-bucket --bucket "$B"
echo "deleted bucket $B"
