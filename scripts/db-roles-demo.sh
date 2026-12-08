#!/usr/bin/env bash
# Evidence for §7: roles, denied actions for limited roles, credcheck password policy, replication.
# Passwords are read on the DB server from SSM and never printed.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
DB_ID=$(instance_id_by_name "$PREFIX-db-primary")
read -r -d '' REMOTE <<'SCRIPT' || true
P=/ci-renata-akhmetshina-8475/db
pw() { aws ssm get-parameter --with-decryption --region us-east-1 --name "$P/$1" --query Parameter.Value --output text; }
C="host=10.25.20.10 dbname=pitches sslmode=require"
echo "== roles"; sudo -u postgres psql -d pitches -c '\du'
echo "== app_rw: CREATE TABLE (expected: permission denied)"
PGPASSWORD=$(pw app_rw_password) psql "$C user=app_rw" -c 'CREATE TABLE hacker(id int);' 2>&1
echo "== app_rw: DROP TABLE (expected: must be owner)"
PGPASSWORD=$(pw app_rw_password) psql "$C user=app_rw" -c 'DROP TABLE items;' 2>&1
echo "== app_rw: SELECT (expected: works)"
PGPASSWORD=$(pw app_rw_password) psql "$C user=app_rw" -c 'SELECT count(*) FROM items;' 2>&1
echo "== app_ro: INSERT (expected: permission denied)"
PGPASSWORD=$(pw app_ro_password) psql "$C user=app_ro" -c "INSERT INTO items(title) VALUES ('x');" 2>&1
echo "== credcheck: weak passwords (expected: rejected)"
sudo -u postgres psql -c "ALTER ROLE app_ro PASSWORD 'Short1!';" 2>&1
sudo -u postgres psql -c "ALTER ROLE app_ro PASSWORD 'Abcdefgh12345';" 2>&1
echo "== replication"
sudo -u postgres psql -xc 'select client_addr, state, sync_state, replay_lag from pg_stat_replication'
SCRIPT
run_on "$DB_ID" "$REMOTE"
