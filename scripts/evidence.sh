#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG"
url=$(platform .url)
opts=(-fsS --max-time 10)
if [ -f private/cert.pem ]; then
 pin=$(openssl x509 -in private/cert.pem -pubkey -noout |openssl pkey -pubin -outform der|openssl dgst -sha256 -binary|openssl base64)
 opts+=(-k --pinnedpubkey "sha256//$pin")
fi
{
 date -u
 kubectl get nodes -L topology.kubernetes.io/zone
 kubectl -n mentors get pod,svc,hpa -o wide
 kubectl -n mentors rollout history deploy/mentors
 for path in info readyz healthz api/items; do curl "${opts[@]}" "$url/$path"; echo; done
 for pw in 'Aa1!bbbbbbbbb' 'Aa1bbbbbbbbbbb' 'Aa1!bbbbbbbbbb'; do
 curl "${opts[@]}" -H 'Content-Type: application/json' -d "{\"password\":\"$pw\"}" "$url/api/admin/check-password"; echo
 done
 aws s3api get-bucket-versioning --bucket "$(platform .bucket)"
 aws s3api get-public-access-block --bucket "$(platform .bucket)"
 aws s3 ls "s3://$(platform .bucket)/backup/"
 aws cloudwatch describe-alarms --alarm-name-prefix "$P" --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
} | tee "docs/evidence/$P-$(date -u +%Y%m%d-%H%M%S).txt"
