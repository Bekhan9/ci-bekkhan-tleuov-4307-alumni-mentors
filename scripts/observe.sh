#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
url=$(platform .url)
opts=(-sS --max-time 3)
if [ -f private/cert.pem ]; then
 pin=$(openssl x509 -in private/cert.pem -pubkey -noout |openssl pkey -pubin -outform der|openssl dgst -sha256 -binary|openssl base64)
 opts+=(-k --pinnedpubkey "sha256//$pin")
fi
for ((i=0;i<600;i++)); do
 printf '%s ' "$(date -u +%FT%TZ)"
 curl "${opts[@]}" -o /dev/null -w '%{http_code} %{time_total}\n' "$url/api/items" || true
 sleep 1
done |tee "docs/evidence/requests-$(date +%s).log"
