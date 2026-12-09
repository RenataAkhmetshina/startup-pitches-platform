# ADR-0002: Self-hosted PostgreSQL 17 with asynchronous streaming replication, manual failover

**Status:** accepted . **Variant:** db_engine = postgresql, RPO = 1 h, RTO = 30 min

## Context
The DB must be self-hosted on VMs (no RDS), primary + replica in different zones, and meet
RPO 1 h / RTO 30 min.

## Decision
- Primary in `db-a` (10.25.20.10), hot-standby replica in `db-b` (10.25.21.10), both from launch
  templates; PGDATA on a separate encrypted gp3 EBS disk.
- Asynchronous physical streaming replication with a replication slot (`replica_1`),
  `max_slot_wal_keep_size = 2GB`.
- Backups: `pg_dump -Fc` every 30 min to S3 + hourly EBS snapshots, both kept 7 days.
- Manual (scripted) failover: `scripts/db-failover.sh` promotes the replica and switches the
  `pitches-db` ConfigMap; measured time is in the report.

## Alternatives considered
- Synchronous replication: RPO ~= 0, but every commit waits for zone b and the primary blocks
  if the replica is down - too fragile with one replica.
- Patroni/repmgr automatic failover: needs a DCS (etcd/Consul) and 3 nodes for quorum; more
  cost and complexity than RTO 30 min requires.
- PostgreSQL inside Kubernetes: forbidden by the assignment.

## Consequences
- RPO in normal operation ~= replication lag (seconds); worst case (replica broken) = last
  backup <= 30 min < 1 h. Alarms: `replica-missing`, `replication-lag-above-60s`, `no-backup-in-1h`.
- RTO ~= a few minutes (promote + rolling restart) << 30 min, but it needs a human or CI to run
  the script. After a failover the old primary must be rebuilt as a replica (RUNBOOK).
