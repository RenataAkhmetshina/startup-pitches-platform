# ---------- postgres.sh: PostgreSQL primary / streaming replica ----------
# Exported by the wrapper: DB_ROLE (primary|replica), PRIMARY_IP, MY_IP, APP_CIDRS, DB_CIDRS,
# PG_VERSION, DB_NAME, PW_MIN_LENGTH, PW_MIN_SPECIAL, RETENTION_DAYS, BACKUP_INTERVAL_MIN,
# BUCKET, LOG_GROUP, METRIC_NAMESPACE, PREFIX, REGION, SSM_PREFIX.

PGV="$PG_VERSION"
PGDATA="/var/lib/postgresql/$PGV/main"
CONF="/etc/postgresql/$PGV/main"
hostnamectl set-hostname "$PREFIX-db-$DB_ROLE"

# ---- 1. separate data disk (EBS, encrypted) mounted at /var/lib/postgresql ----
DATA_DEV=""
for _ in $(seq 1 90); do
  VOL_ID=$(aws ec2 describe-volumes \
    --filters "Name=attachment.instance-id,Values=$INSTANCE_ID" "Name=tag:Role,Values=pgdata" \
    --query 'Volumes[0].VolumeId' --output text 2>/dev/null || true)
  if [ -n "$VOL_ID" ] && [ "$VOL_ID" != "None" ]; then
    SERIAL="${VOL_ID/-/}" # NVMe serial = volume id without the dash
    DATA_DEV=$(lsblk -dpno NAME,SERIAL | awk -v s="$SERIAL" '$2==s {print $1}')
    [ -n "$DATA_DEV" ] && break
  fi
  echo "waiting for the data disk..."; sleep 5
done
[ -n "$DATA_DEV" ] || { echo "data disk not found"; exit 1; }
blkid "$DATA_DEV" >/dev/null || mkfs.ext4 -q -L pgdata "$DATA_DEV"
mkdir -p /var/lib/postgresql
UUID=$(blkid -s UUID -o value "$DATA_DEV")
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID /var/lib/postgresql ext4 defaults,nofail,noatime 0 2" >> /etc/fstab
systemctl daemon-reload
mount -a
echo "data disk $DATA_DEV ($VOL_ID) mounted"

# ---- 2. PostgreSQL from the official PGDG apt repo (+ credcheck password policy extension) ----
mkdir -p /etc/postgresql-common
echo "create_main_cluster = false" > /etc/postgresql-common/createcluster.conf
retry 5 apt-get install -y -q -o Dpkg::Options::=--force-confold postgresql-common
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y
retry 5 apt-get install -y -q -o Dpkg::Options::=--force-confold "postgresql-$PGV"
CREDCHECK=yes
apt-get install -y -q "postgresql-$PGV-credcheck" || CREDCHECK=no
chown postgres:postgres /var/lib/postgresql
# If the data disk already holds a cluster (instance replaced, disk kept), pg_createcluster
# integrates it and the one-time SQL bootstrap is skipped.
EXISTING=no
[ -f "$PGDATA/PG_VERSION" ] && EXISTING=yes
pg_createcluster "$PGV" main -- --data-checksums

# ---- 3. configuration ----
# conf.d is not always created by pg_createcluster: create it and make sure it is included
install -d -m 0755 -o postgres -g postgres "$CONF/conf.d"
grep -q "^include_dir = 'conf.d'" "$CONF/postgresql.conf" || echo "include_dir = 'conf.d'" >> "$CONF/postgresql.conf"
cat > "$CONF/conf.d/90-pitches.conf" <<EOF
# managed by the startup script ($PREFIX)
listen_addresses = 'localhost,$MY_IP'
password_encryption = 'scram-sha-256'
ssl = on
wal_level = replica
max_wal_senders = 5
max_replication_slots = 5
max_slot_wal_keep_size = '2GB'
wal_keep_size = '256MB'
hot_standby = on
hot_standby_feedback = on
shared_buffers = '128MB'
log_connections = on
log_disconnections = on
log_min_duration_statement = 500
log_line_prefix = '%m [%p] %q%u@%d '
EOF

if [ "$CREDCHECK" = yes ]; then
  cat >> "$CONF/conf.d/90-pitches.conf" <<EOF
# password policy enforced by the server (variant: min length $PW_MIN_LENGTH, symbol required)
shared_preload_libraries = 'credcheck'
credcheck.password_min_length = $PW_MIN_LENGTH
credcheck.password_min_special = $PW_MIN_SPECIAL
credcheck.password_min_upper = 1
credcheck.password_min_lower = 1
credcheck.password_min_digit = 1
credcheck.password_contain_username = on
EOF
else
  # fallback: built-in passwordcheck (PG17 supports min length; symbol rule enforced by the app checker + CI)
  cat >> "$CONF/conf.d/90-pitches.conf" <<EOF
shared_preload_libraries = 'passwordcheck'
passwordcheck.min_password_length = $PW_MIN_LENGTH
EOF
fi

{
  echo "# --- $PREFIX: app tier -> app database only, TLS + SCRAM ---"
  for c in $APP_CIDRS; do echo "hostssl $DB_NAME app_rw,app_ro $c scram-sha-256"; done
  echo "# --- $PREFIX: replication between the db subnets ---"
  for c in $DB_CIDRS; do
    echo "hostssl replication replicator $c scram-sha-256"
    echo "hostssl $DB_NAME app_ro $c scram-sha-256"
  done
} >> "$CONF/pg_hba.conf"

# ---- 4. role-specific bootstrap ----
if [ "$DB_ROLE" = primary ] && [ "$EXISTING" = yes ]; then
  echo "existing cluster found on the data disk - skipping SQL bootstrap"
  systemctl enable --now "postgresql@$PGV-main"
elif [ "$DB_ROLE" = primary ]; then
  systemctl enable --now "postgresql@$PGV-main"
  aws s3 cp "s3://$BUCKET/bootstrap/sql/" /tmp/sql/ --recursive --only-show-errors
  chmod -R a+rX /tmp/sql
  # secrets only live in this process' environment (never on the command line or in a file)
  ADMIN_PW=$(ssm_get db/admin_password)
  RW_PW=$(ssm_get db/app_rw_password)
  RO_PW=$(ssm_get db/app_ro_password)
  REPL_PW=$(ssm_get db/replication_password)
  export ADMIN_PW RW_PW RO_PW REPL_PW
  for f in /tmp/sql/*.sql; do
    echo "running $f"
    runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q -f "$f"
  done
  unset ADMIN_PW RW_PW RO_PW REPL_PW
  rm -rf /tmp/sql
else
  REPL_PW=$(ssm_get db/replication_password)
  printf '%s:5432:*:replicator:%s\n' "$PRIMARY_IP" "$REPL_PW" |
    install -m 0400 -o postgres -g postgres /dev/stdin /var/lib/postgresql/.pgpass
  unset REPL_PW
  basebackup() {
    rm -rf "$PGDATA" && install -d -m 0700 -o postgres -g postgres "$PGDATA"
    runuser -u postgres -- pg_basebackup -h "$PRIMARY_IP" -U replicator -D "$PGDATA" \
      -X stream -R -S replica_1 --no-password --checkpoint=fast
  }
  # wait until the primary has finished its own bootstrap (up to ~15 min)
  retry 90 basebackup
  systemctl enable --now "postgresql@$PGV-main"
fi

# ---- 5. backups, snapshots, metrics (systemd timers; each script checks if this node is primary) ----
install -d -m 0755 /etc/pitches
cat > /etc/pitches/db.env <<EOF
PREFIX=$PREFIX
AWS_DEFAULT_REGION=$REGION
BUCKET=$BUCKET
DB_NAME=$DB_NAME
RETENTION_DAYS=$RETENTION_DAYS
METRIC_NAMESPACE=$METRIC_NAMESPACE
INSTANCE_ID=$INSTANCE_ID
EOF

cat > /usr/local/bin/pg-is-primary <<'EOF'
#!/bin/bash
[ "$(runuser -u postgres -- psql -tAc 'select pg_is_in_recovery()')" = "f" ]
EOF

cat > /usr/local/bin/pg-backup.sh <<'EOF'
#!/bin/bash
# logical backup (pg_dump custom format) -> S3; S3 lifecycle deletes it after RETENTION_DAYS
set -euo pipefail
pg-is-primary || { echo "not primary, skipping"; exit 0; }
TS=$(date -u +%Y%m%dT%H%M%SZ)
OUT="/var/lib/postgresql/$DB_NAME-$TS.dump"
runuser -u postgres -- pg_dump -Fc -d "$DB_NAME" -f "$OUT"
aws s3 cp "$OUT" "s3://$BUCKET/backups/postgres/$DB_NAME-$TS.dump" --sse AES256 --only-show-errors
rm -f "$OUT"
aws cloudwatch put-metric-data --namespace "$METRIC_NAMESPACE" --metric-name BackupSuccess \
  --dimensions "Cluster=$PREFIX" --value 1 --unit Count
echo "backup ok: s3://$BUCKET/backups/postgres/$DB_NAME-$TS.dump"
EOF

cat > /usr/local/bin/ebs-snapshot.sh <<'EOF'
#!/bin/bash
# snapshot of the PGDATA disk + delete snapshots older than RETENTION_DAYS
set -euo pipefail
pg-is-primary || { echo "not primary, skipping"; exit 0; }
VOL=$(aws ec2 describe-volumes --filters "Name=attachment.instance-id,Values=$INSTANCE_ID" \
  "Name=tag:Role,Values=pgdata" --query 'Volumes[0].VolumeId' --output text)
runuser -u postgres -- psql -qc "CHECKPOINT"
aws ec2 create-snapshot --volume-id "$VOL" --description "$PREFIX pgdata $(date -u +%FT%TZ)" \
  --tag-specifications "ResourceType=snapshot,Tags=[{Key=Project,Value=$PREFIX},{Key=Name,Value=$PREFIX-pgdata},{Key=CreatedBy,Value=ebs-snapshot.sh},{Key=Retention,Value=${RETENTION_DAYS}d}]" \
  --query SnapshotId --output text
CUTOFF=$(date -u -d "-$RETENTION_DAYS days" +%Y-%m-%dT%H:%M:%S)
for s in $(aws ec2 describe-snapshots --owner-ids self \
  --filters "Name=tag:Project,Values=$PREFIX" "Name=tag:CreatedBy,Values=ebs-snapshot.sh" \
  --query "Snapshots[?StartTime<'$CUTOFF'].SnapshotId" --output text); do
  echo "deleting expired $s"; aws ec2 delete-snapshot --snapshot-id "$s"
done
EOF

cat > /usr/local/bin/pg-metrics.sh <<'EOF'
#!/bin/bash
# custom CloudWatch metrics: replicas, replication lag, connections (published by the primary)
set -euo pipefail
q() { runuser -u postgres -- psql -tAc "$1"; }
pg-is-primary || exit 0
REPLICAS=$(q "select count(*) from pg_stat_replication where state = 'streaming'")
LAG=$(q "select coalesce(max(extract(epoch from replay_lag)), 0)::int from pg_stat_replication")
CONNS=$(q "select count(*) from pg_stat_activity where datname = '$DB_NAME'")
aws cloudwatch put-metric-data --namespace "$METRIC_NAMESPACE" --metric-data \
  "[{\"MetricName\":\"ReplicaCount\",\"Value\":$REPLICAS,\"Unit\":\"Count\",\"Dimensions\":[{\"Name\":\"Cluster\",\"Value\":\"$PREFIX\"}]},
    {\"MetricName\":\"ReplicationLagSeconds\",\"Value\":$LAG,\"Unit\":\"Seconds\",\"Dimensions\":[{\"Name\":\"Cluster\",\"Value\":\"$PREFIX\"}]},
    {\"MetricName\":\"Connections\",\"Value\":$CONNS,\"Unit\":\"Count\",\"Dimensions\":[{\"Name\":\"Cluster\",\"Value\":\"$PREFIX\"}]}]"
EOF
chmod 0755 /usr/local/bin/pg-is-primary /usr/local/bin/pg-backup.sh /usr/local/bin/ebs-snapshot.sh /usr/local/bin/pg-metrics.sh

mk_timer() { # mk_timer <name> <OnCalendar> <script>
  cat > "/etc/systemd/system/$1.service" <<EOF
[Unit]
Description=$PREFIX $1
After=postgresql.service
[Service]
Type=oneshot
EnvironmentFile=/etc/pitches/db.env
ExecStart=$3
EOF
  cat > "/etc/systemd/system/$1.timer" <<EOF
[Unit]
Description=$PREFIX $1 schedule
[Timer]
OnCalendar=$2
Persistent=true
RandomizedDelaySec=30
[Install]
WantedBy=timers.target
EOF
}
mk_timer pg-backup "*:0/$BACKUP_INTERVAL_MIN" /usr/local/bin/pg-backup.sh  # RPO 1 h -> every 30 min
mk_timer ebs-snapshot "hourly" /usr/local/bin/ebs-snapshot.sh
mk_timer pg-metrics "minutely" /usr/local/bin/pg-metrics.sh
systemctl daemon-reload
systemctl enable --now pg-backup.timer ebs-snapshot.timer pg-metrics.timer

# ---- 6. CloudWatch agent: PostgreSQL log + memory/disk metrics ----
install_cloudwatch_agent
cat > /opt/aws/amazon-cloudwatch-agent/etc/pitches.json <<'EOF'
{
  "agent": { "metrics_collection_interval": 60 },
  "metrics": {
    "namespace": "CWAgent",
    "append_dimensions": { "InstanceId": "${aws:InstanceId}" },
    "metrics_collected": {
      "mem": { "measurement": ["mem_used_percent"] },
      "disk": { "measurement": ["used_percent"], "resources": ["/", "/var/lib/postgresql"], "drop_device": true }
    }
  },
  "logs": {
    "logs_collected": {
      "files": {
        "collect_list": [
          { "file_path": "/var/log/postgresql/postgresql-*-main.log", "log_group_name": "__LOG_GROUP__",
            "log_stream_name": "{instance_id}-postgres" },
          { "file_path": "/var/log/pitches-bootstrap.log", "log_group_name": "__LOG_GROUP__",
            "log_stream_name": "{instance_id}-bootstrap" }
        ]
      }
    }
  }
}
EOF
sed -i "s|__LOG_GROUP__|$LOG_GROUP|g" /opt/aws/amazon-cloudwatch-agent/etc/pitches.json
start_cloudwatch_agent /opt/aws/amazon-cloudwatch-agent/etc/pitches.json

# first backup + metrics right away so evidence exists immediately
if [ "$DB_ROLE" = primary ]; then
  systemctl start pg-metrics.service || true
fi
echo "postgres $DB_ROLE ready"
