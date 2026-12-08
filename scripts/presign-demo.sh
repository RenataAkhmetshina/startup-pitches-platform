#!/usr/bin/env bash
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
ALB="https://$(alb_dns)"
ID=$(curl -sk -X POST "$ALB/api/items" -H 'content-type: application/json' \
  -d '{"title":"NovaGrid","description":"Pitch deck: P2P energy trading for apartment blocks"}' | jq -r .id)
echo "%PDF-1.4 demo pitch deck for item $ID" > /tmp/deck.pdf
curl -sk -X POST "$ALB/api/items/$ID/attachment" -F "file=@/tmp/deck.pdf;type=application/pdf" | jq .
URL=$(curl -sk "$ALB/api/items/$ID/attachment-url" | jq -r .url)
EXP=$(curl -sk "$ALB/api/items/$ID/attachment-url" | jq -r .expires_in)
echo "presigned URL (expires in $EXP s): ${URL%%\?*}?X-Amz-...(signature)"
echo "now        -> HTTP $(curl -s -o /dev/null -w '%{http_code}' "$URL")"
log "waiting $((EXP + 10)) s for the URL to expire..."
sleep $((EXP + 10))
echo "after $((EXP + 10)) s -> HTTP $(curl -s -o /dev/null -w '%{http_code}' "$URL") (403 = expired)"
curl -s "$URL" | grep -o '<Message>[^<]*' || true
