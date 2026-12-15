#!/bin/bash
set -euo pipefail
script="$0"
[[ "$script" == /* ]] || script="$PWD/$script"
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
die(){ echo "$*" >&2; exit 1; }
check_account
[[ "$P" == ci-bekkhan-tleuov-4307 && "$(platform .cluster)" == "$P" ]] || die "Wrong cluster"
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG" >/dev/null
[[ "$(kubectl config current-context)" == "arn:aws:eks:us-east-1:$account:cluster/$P" ]] || die "Wrong context"
run="docs/evidence/$P-$(date -u +%Y%m%dT%H%M%SZ)-${1:-setup}"
mkdir -p "$run"
url=$(platform .url)
[[ "$url" == "https://$P-alb-"*.us-east-1.elb.amazonaws.com ]] || die "Unexpected ALB"
opts=(-fsS --max-time 10)
tls=no
if [[ -s private/cert.pem ]]; then
 pin=$(openssl x509 -in private/cert.pem -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | openssl base64)
 opts+=(-k --pinnedpubkey "sha256//$pin")
 tls=yes
fi
health(){
 tg=$(aws elbv2 describe-target-groups --names "$P-app" --query 'TargetGroups[0].TargetGroupArn' --output text)
 aws elbv2 describe-target-health --target-group-arn "$tg" --query 'TargetHealthDescriptions[].[Target.Id,Target.Port,TargetHealth.State,TargetHealth.Reason]' --output json | tee "$run/targets.json"
 aws cloudwatch describe-alarms --alarm-name-prefix "$P" --query 'MetricAlarms[].[AlarmName,StateValue,Threshold,StateReason]' --output table | tee "$run/alarms.txt"
 aws cloudwatch describe-alarm-history --alarm-name "$P-unhealthy" --history-item-type StateUpdate --max-items 10 --query 'AlarmHistory[].[Timestamp,HistorySummary]' --output table | tee "$run/history.txt" || echo 'Check History in CloudWatch'
 curl "${opts[@]}" "$url/readyz" | jq -e 'select(.ready==true and .checks.db and .checks.storage)' | tee "$run/ready.json"
}
snapshot(){
 date -u
 kubectl get nodes -L topology.kubernetes.io/zone
 kubectl -n mentors get pods,hpa,svc -o wide
}
dash='http://127.0.0.1:3300/d/alumni-mentors/alumni-mentors'
case "${1:-setup}" in
setup)
 health
 snapshot | tee "$run/before.txt"
 kubectl -n mentors rollout status deployment/mentors --timeout=90s
 if [[ "$(kubectl -n mentors get pods -l app=mentors -o json | jq '[.items[]|select(.metadata.deletionTimestamp==null)|.spec.nodeName]|unique|length')" == 1 ]]; then
   echo 'Rolling update: prefer separate zones for each revision'
   kubectl -n mentors patch deployment mentors --type=json -p='[{"op":"test","path":"/spec/template/spec/topologySpreadConstraints/0/topologyKey","value":"topology.kubernetes.io/zone"},{"op":"add","path":"/spec/template/spec/topologySpreadConstraints/0/matchLabelKeys","value":["pod-template-hash"]}]'
   kubectl -n mentors rollout status deployment/mentors --timeout=5m
 fi
 snapshot | tee "$run/after.txt"
 if ! helm status cloud -n monitoring >/dev/null 2>&1; then
   helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
   helm install cloud prometheus-community/kube-prometheus-stack -n monitoring --create-namespace --wait --timeout 12m --set prometheus.prometheusSpec.retention=6h --set alertmanager.enabled=false
 fi
 kubectl apply -f kubernetes/monitor.yaml
 jq --arg p "$P" '.title=($p+" · Alumni mentors") | .time={from:"now-30m",to:"now"} | .timezone="browser" |
 .panels += [(.panels[3] | .id=8 | .title="Ready nodes" | .gridPos={x:12,y:21,w:12,h:7} | .targets[0].expr="sum(kube_node_status_condition{condition=\"Ready\",status=\"true\"})")]' kubernetes/dashboard.json > "$run/mentors.json"
 kubectl -n monitoring create configmap mentor-dashboard --from-file=mentors.json="$run/mentors.json" --dry-run=client -o yaml | kubectl label --local -f - grafana_dashboard=1 -o yaml | kubectl apply -f -
 kubectl -n monitoring get pods | tee "$run/monitoring.txt"
 bash scripts/evidence.sh > "$run/evidence.txt" || echo 'Check scripts/evidence.sh output'
 exec bash "$script" ui ;;
ui)
 secret=$(kubectl -n monitoring get secret cloud-grafana -o jsonpath='{.data.admin-password}')
 [[ -n "$secret" ]] || die 'Grafana admin secret unavailable'
 printf '%s' "$secret" | base64 -D | pbcopy
 unset secret
 echo "admin — password copied to clipboard. Keep this tab open."
 echo "$dash?from=now-30m&to=now&refresh=15s"
 exec kubectl -n monitoring port-forward svc/cloud-grafana 3300:80
 ;;
test)
 command -v k6 >/dev/null || die "brew install k6"
 health
 jq -e 'length>=2 and all(.[]; .[2]=="healthy")' "$run/targets.json" >/dev/null || die 'Check ALB targets before load'
 curl -fsS http://127.0.0.1:3300/api/health >/dev/null || die 'Start Grafana first'
 prom=$(kubectl -n monitoring get svc -o json | jq -r '[.items[]|select(any(.spec.ports[]; .port==9090))|.metadata.name]|sort_by(.=="prometheus-operated")|.[0] // empty')
 [[ -n "$prom" ]] || die 'No Prometheus service on 9090'
 kubectl -n monitoring port-forward "svc/$prom" 19090:9090 >"$run/prometheus.log" 2>&1 &
 pf=$!
 trap 'kill "$pf" 2>/dev/null || true' EXIT
 query(){ curl -fsSG --max-time 5 http://127.0.0.1:19090/api/v1/query --data-urlencode "query=$1"; }
 echo 'Waiting for Prometheus to scrape both pods...'
 for ((i=0;i<36;i++)); do
  sleep 5
  kill -0 "$pf" 2>/dev/null || { cat "$run/prometheus.log"; exit 1; }
  if query 'count(http_requests_total{namespace="mentors"})' | jq -e '.data.result[0].value[1]|tonumber>0' >/dev/null && query 'sum(up{namespace="mentors",service="mentors"})' | jq -e '.data.result[0].value[1]|tonumber>=2' >/dev/null; then break; fi
 done
 ((i<36)) || die "Missing metrics. Check kubectl -n monitoring get servicemonitor mentors"
 mark(){ echo "$(date '+%Y-%m-%d %H:%M:%S %Z')  $*" | tee -a "$run/times.txt"; }
 watchscale(){
  while :; do
   date -u +%FT%TZ
   kubectl -n mentors get hpa mentors
   kubectl get nodes -L topology.kubernetes.io/zone
   sleep 15
  done
 }
 watchscale > "$run/scaling.txt" 2>&1 &
 watcher=$!
 trap 'kill "$watcher" "$pf" 2>/dev/null || true' EXIT
 start=$(date +%s)
 python3 - "$start" <<'PYTIME' | tee "$run/plan.txt"
import datetime,sys
for delta,label in [(0,'baseline'),(120,'k6 start'),(150,'5 VUs'),(270,'30 VUs'),(450,'ramp down'),(480,'load ends'),(900,'final screenshot')]:
 print(datetime.datetime.fromtimestamp(int(sys.argv[1])+delta).strftime('%H:%M:%S'),label)
PYTIME
 mark '00:00 baseline'
 sleep 120
 mark '02:00 k6 start'
 BASE_URL="$url" DEMO_TLS="$tls" k6 run --quiet tests/load/peak.js 2>&1 | tee "$run/k6.txt"
 mark 'k6 finished, waiting for scale-in'
 sleep 420
 mark 'end'
 snapshot | tee "$run/final.txt"
 link="$dash?from=${start}000&to=$(date +%s)000"
 echo "$link" | tee "$run/grafana-url.txt"
 echo "$run"
 open "$link" || true
 query 'max_over_time(kube_horizontalpodautoscaler_status_current_replicas{namespace="mentors"}[15m])' | jq '.data.result[]|{hpa:.metric.horizontalpodautoscaler,peak:.value[1]}' | tee "$run/peak.json"
 bash scripts/evidence.sh
 ;;
*) die 'Use setup, ui or test';;
esac
