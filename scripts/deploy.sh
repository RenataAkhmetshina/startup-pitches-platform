#!/usr/bin/env bash
# Deploys everything in k8s/ to the cluster with image tag $1 (git SHA). Used by CI on every
# merge to main and by hand. Fails (and rolls back) if the new pods do not become Ready.
#   scripts/deploy.sh <git-sha>
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
TAG="${1:?usage: deploy.sh <image-tag>}"
cd "$ROOT" || exit 1

REPO_URL=$(aws ecr describe-repositories --repository-names "$PREFIX/pitches-app" \
  --query 'repositories[0].repositoryUri' --output text)
IMAGE="$REPO_URL:$TAG"
aws ecr describe-images --repository-name "$PREFIX/pitches-app" --image-ids imageTag="$TAG" >/dev/null \
  || { log "image $IMAGE not found in ECR"; exit 1; }

log "1/5 namespaces + Traefik config"
kubectl apply -f k8s/system/traefik-config.yaml
kubectl apply -f k8s/app/00-namespace.yaml -f k8s/monitoring/00-namespaces.yaml

log "2/5 secrets: SSM Parameter Store -> Kubernetes Secrets (values never printed)"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT; chmod 700 "$TMP"
# ECR pull secret, refreshed on every deploy (token valid 12 h). The server also refreshes it
# every 6 h (ecr-pull-secret.timer); doing it here means a fresh cluster never starts without it.
REGISTRY="${REPO_URL%%/*}"
AUTH=$(printf 'AWS:%s' "$(aws ecr get-login-password)" | base64 -w0) REG="$REGISTRY" \
  jq -n '{auths: {(env.REG): {auth: env.AUTH}}}' > "$TMP/dockerconfig.json"
kubectl -n pitches create secret generic ecr-pull --type=kubernetes.io/dockerconfigjson \
  --from-file=.dockerconfigjson="$TMP/dockerconfig.json" --dry-run=client -o yaml | kubectl apply -f -
printf '%s' "$(ssm_get db/app_rw_password)" > "$TMP/db_password"
printf '%s' "$(ssm_get app/secret_key)" > "$TMP/secret_key"
printf '%s' "$(ssm_get grafana/admin_password)" > "$TMP/admin_password"
kubectl -n pitches create secret generic app-secrets \
  --from-file="$TMP/db_password" --from-file="$TMP/secret_key" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n monitoring create secret generic grafana-admin \
  --from-file="$TMP/admin_password" --dry-run=client -o yaml | kubectl apply -f -
rm -rf "$TMP"

# DB endpoint lives in its own ConfigMap so a deploy never undoes a failover.
if ! kubectl -n pitches get configmap pitches-db >/dev/null 2>&1; then
  kubectl -n pitches create configmap pitches-db \
    --from-literal=DB_URL="postgresql+psycopg://app_rw:\${DB_PASSWORD}@$DB_PRIMARY_IP:5432/pitches?sslmode=require&connect_timeout=3"
fi

log "3/5 config, service, ingress, HPA, PDB, network policy"
for f in k8s/app/*.yaml; do
  case "$f" in *20-deployment.yaml|*00-namespace.yaml) continue ;; esac
  kubectl apply -f "$f"
done

log "4/5 deployment -> $IMAGE"
sed -e "s|IMAGE_PLACEHOLDER|$IMAGE|" \
    -e "s|GIT_SHA_PLACEHOLDER|$TAG|" \
    -e "s|VERSION_PLACEHOLDER|${TAG:0:7}|" \
    -e "s|CHANGE_CAUSE_PLACEHOLDER|deploy $TAG $(date -u +%FT%TZ)|" \
    k8s/app/20-deployment.yaml | kubectl apply -f -
if ! kubectl -n pitches rollout status deployment/pitches --timeout=300s; then
  log "readiness probes did not pass -> rolling back"
  kubectl -n pitches rollout undo deployment/pitches
  kubectl -n pitches rollout status deployment/pitches --timeout=180s || true
  exit 1
fi

log "5/5 monitoring + logging"
kubectl -n monitoring create configmap grafana-dashboards --from-file=k8s/monitoring/dashboards/ \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/monitoring/

kubectl -n pitches get deploy,pods -o wide
kubectl -n pitches rollout history deployment/pitches | tail -5
log "deployed $IMAGE"
