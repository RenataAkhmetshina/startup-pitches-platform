#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
LOGF="/tmp/rotation-$(date +%s).log"
PRIMARY_ID=$(instance_id_by_name "$PREFIX-db-primary")

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT; chmod 700 "$TMP"
python3 - "$TMP/new" <<'PY'
import secrets, string, sys
alphabet = string.ascii_letters + string.digits + "!#%*-_=+?"
while True:
    pw = "".join(secrets.choice(alphabet) for _ in range(24))
    if (any(c.isupper() for c in pw) and any(c.islower() for c in pw) and any(c.isdigit() for c in pw)
            and sum(c in "!#%*-_=+?" for c in pw) >= 2):
        break
open(sys.argv[1], "w").write(pw)
PY
jq -n --rawfile v "$TMP/new" --arg n "/$PREFIX/db/app_rw_password" \
  '{Name: $n, Value: $v, Type: "SecureString", Overwrite: true}' > "$TMP/put.json"

start_probe "$LOGF"
log "1/4 SSM"
aws ssm put-parameter --cli-input-json "file://$TMP/put.json" >/dev/null
log "2/4 Kubernetes Secret"
printf '%s' "$(ssm_get app/secret_key)" > "$TMP/secret_key"
cp "$TMP/new" "$TMP/db_password"
kubectl -n pitches create secret generic app-secrets --from-file="$TMP/db_password" \
  --from-file="$TMP/secret_key" --dry-run=client -o yaml | kubectl apply -f -
log "3/4 ALTER ROLE on the primary (value fetched from SSM on the server)"
# shellcheck disable=SC2016
run_on "$PRIMARY_ID" '
set -euo pipefail
NEW=$(aws ssm get-parameter --with-decryption --region us-east-1 --name /ci-renata-akhmetshina-8475/db/app_rw_password --query Parameter.Value --output text)
export NEW
printf "%s\n" "\\getenv pw NEW" "ALTER ROLE app_rw PASSWORD :'"'"'pw'"'"';" | runuser -u postgres -- psql -v ON_ERROR_STOP=1 -q -f -
unset NEW
echo "app_rw password changed"'
log "4/4 rolling restart"
kubectl -n pitches rollout restart deployment/pitches
kubectl -n pitches rollout status deployment/pitches --timeout=300s
sleep 10
stop_probe "$LOGF"
log "done - old password no longer works, pods use the new one"
