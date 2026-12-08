#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
TARGET_ID=$(instance_id_by_name "$PREFIX-db-${1:-primary}")
log "running restore test on $TARGET_ID"
# shellcheck disable=SC2016
run_on "$TARGET_ID" '
set -euo pipefail
set -a; . /etc/pitches/db.env; set +a
START=$(date +%s%3N)
LATEST=$(aws s3 ls "s3://$BUCKET/backups/postgres/" | sort | tail -1 | awk "{print \$4}")
aws s3 cp "s3://$BUCKET/backups/postgres/$LATEST" /var/lib/postgresql/restore.dump --only-show-errors
chown postgres: /var/lib/postgresql/restore.dump
sudo -u postgres dropdb --if-exists pitches_restore_test
sudo -u postgres createdb -O admin pitches_restore_test
sudo -u postgres pg_restore -d pitches_restore_test --no-owner --role=admin /var/lib/postgresql/restore.dump
END=$(date +%s%3N)
RESTORED=$(sudo -u postgres psql -d pitches_restore_test -tAc "select count(*) from items")
LIVE=$(sudo -u postgres psql -d pitches -tAc "select count(*) from items")
NEWEST=$(sudo -u postgres psql -d pitches_restore_test -tAc "select max(created_at) from items")
rm -f /var/lib/postgresql/restore.dump
echo "================ RESTORE RESULT ================"
echo "backup file      : $LATEST"
echo "rows restored    : $RESTORED (live database now: $LIVE)"
echo "newest restored  : $NEWEST"
echo "restore duration : $(( (END - START) / 1000 )).$(( (END - START) % 1000 )) s   (RTO target 1800 s)"
echo "================================================"
'
