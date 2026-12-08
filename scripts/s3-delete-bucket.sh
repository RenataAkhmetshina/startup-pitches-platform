#!/usr/bin/env bash
# Empties a versioned S3 bucket (all object versions + delete markers) and deletes it.
# Called by `terraform destroy` (infra/modules/storage) because the bucket is created with the CLI.
#   scripts/s3-delete-bucket.sh <bucket>
set -euo pipefail
B="${1:?usage: s3-delete-bucket.sh <bucket>}"
aws s3api head-bucket --bucket "$B" 2>/dev/null || { echo "bucket $B does not exist"; exit 0; }
while :; do
  batch=$(aws s3api list-object-versions --bucket "$B" --max-items 1000 --output json \
    --query '{Objects: [Versions[], DeleteMarkers[]][][].{Key: Key, VersionId: VersionId}}')
  [ "$(jq '.Objects | length' <<< "$batch")" -gt 0 ] || break
  aws s3api delete-objects --bucket "$B" --delete "$batch" >/dev/null
done
aws s3api delete-bucket --bucket "$B"
echo "deleted bucket $B"
