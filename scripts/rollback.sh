#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
if [ -n "${1:-}" ]; then
  exec "$ROOT/scripts/deploy.sh" "$1"
fi
kubectl -n pitches rollout history deployment/pitches
kubectl -n pitches rollout undo deployment/pitches
kubectl -n pitches rollout status deployment/pitches --timeout=300s
kubectl -n pitches get deploy pitches -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
