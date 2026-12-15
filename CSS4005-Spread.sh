#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
check_account
[[ "$P" == ci-bekkhan-tleuov-4307 && "$account" == 816079798533 ]] || exit 1
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG" >/dev/null
[[ "$(kubectl config current-context)" == "arn:aws:eks:us-east-1:$account:cluster/$P" ]] || exit 1
stamp=$(date -u +%Y%m%dT%H%M%SZ)
dir="docs/evidence/$P-pod-$stamp"
mkdir -p "$dir"
echo "$P   $stamp   us-east-1" | tee "$dir/header.txt"
save(){
 local file="$dir/$1.txt"; shift
 if "$@" >"$file" 2>"private/last-collector-error.log"; then :
 else echo "Check failed: $file"; echo "unavailable" >> "$file"; fi
}
url=$(platform .url)
repo=Bekhan9/ci-bekkhan-tleuov-4307-alumni-mentors
save ci-steps gh run view 49307064580 -R "$repo" --json jobs --jq '.jobs[]|{job:.name,result:.conclusion,failed:[.steps[]|select(.conclusion=="failure")|.name]}'
cat "$dir/ci-steps.txt"
echo "$P | CURRENT"
kubectl get nodes -L topology.kubernetes.io/zone | tee "$dir/workers.txt"
kubectl -n mentors get pods -l app=mentors -o wide | tee "$dir/start.txt"
zones(){
 local nodes pods
 nodes=$(kubectl get nodes -o json | jq -c '[.items[]|select(.spec.unschedulable!=true and any(.status.conditions[];.type=="Ready" and .status=="True"))|{key:.metadata.name,value:.metadata.labels["topology.kubernetes.io/zone"]}]|from_entries') || return 1
 pods=$(kubectl -n mentors get pods -l app=mentors -o json) || return 1
 jq -e --argjson n "$nodes" '[.items[] | select(.metadata.deletionTimestamp==null and any(.status.conditions[];.type=="Ready" and .status=="True")) | $n[.spec.nodeName]]|sort==["us-east-1a","us-east-1b"]' <<<"$pods" >/dev/null
}
kubectl -n mentors rollout status deployment/mentors --timeout=90s
if ! zones; then
 kubectl get nodes -o json | jq -e '[.items[]|select(.spec.unschedulable!=true and any(.status.conditions[];.type=="Ready" and .status=="True"))|.metadata.labels["topology.kubernetes.io/zone"]]|unique==["us-east-1a","us-east-1b"]' >/dev/null || { echo 'Check worker zones'; exit 1; }
 dep=$(kubectl -n mentors get deploy mentors -o json)
 jq -e '.spec.replicas==2 and .status.readyReplicas==2 and .spec.strategy.rollingUpdate.maxUnavailable==0 and .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels.app=="mentors"' <<<"$dep" >/dev/null || { echo 'Check deployment'; exit 1; }
 jq '.spec.template.spec.topologySpreadConstraints' <<<"$dep" > "$dir/old-spread.json"
 patch=$(jq -nc --arg rev "$(date -u +%FT%TZ)" '[
 {"op":"test","path":"/spec/template/spec/topologySpreadConstraints/0/topologyKey","value":"topology.kubernetes.io/zone"},
 {"op":"add","path":"/spec/template/spec/topologySpreadConstraints/0/whenUnsatisfiable","value":"DoNotSchedule"},
 {"op":"add","path":"/spec/template/spec/topologySpreadConstraints/0/matchLabelKeys","value":["pod-template-hash"]},
 {"op":"add","path":"/spec/template/spec/topologySpreadConstraints/0/nodeTaintsPolicy","value":"Honor"},
 {"op":"add","path":"/spec/template/spec/topologySpreadConstraints/0/maxSkew","value":1},
 {"op":"add","path":"/spec/template/metadata/labels/mentor-rebalance","value":($rev|gsub(":";"-"))}]')
 kubectl -n mentors patch deployment mentors --type=json -p "$patch" --dry-run=server >/dev/null
 kubectl -n mentors patch deployment mentors --type=json -p "$patch"
 kubectl -n mentors rollout status deployment/mentors --timeout=5m
fi
zones || { echo 'STOP: no two-zone placement'; exit 1; }
kubectl -n mentors get pods -o wide | tee "$dir/spread.txt"
opts=(-fsS --max-time 10)
if [[ -s private/cert.pem ]]; then
 pin=$(openssl x509 -in private/cert.pem -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | openssl base64)
 opts+=(-k --pinnedpubkey "sha256//$pin")
fi
podtest(){
 local snap victim start new code watcher i
 [[ "$url" == "https://$P-alb-"*.us-east-1.elb.amazonaws.com ]] || return 1
 kubectl -n mentors rollout status deployment/mentors --timeout=45s || return 1
 pods(){ kubectl -n mentors get pods -l app=mentors -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp==null and .status.phase=="Running" and any(.status.conditions[]; .type=="Ready" and .status=="True") and any(.metadata.ownerReferences[]; .kind=="ReplicaSet" and (.name|startswith("mentors-")))) | {name:.metadata.name,node:.spec.nodeName,ip:.status.podIP}]'; }
 snap=$(pods) || return 1
 jq -e 'length==2 and (map(.node)|unique|length)==2' <<<"$snap" >/dev/null || { echo "Need two ready pods on different workers"; return 1; }
 victim=$(jq -er '.[0].name' <<<"$snap") || return 1
 curl "${opts[@]}" "$url/readyz" | jq -e '.ready==true' >/dev/null || return 1
 echo "$P | BEFORE"
 jq -r '.[]|[.name,.ip,.node]|@tsv' <<<"$snap"
 echo "Удалить один Pod $victim для проверки восстановления? Введи POD или нажми Enter для пропуска."
 read -r answer </dev/tty || return 1
 [[ "$answer" == POD ]] || { echo "Skipped"; return 0; }
 zones && [[ "$(pods)" == "$snap" ]] || { echo 'Pod list changed. Skipped.'; return 1; }
 probe(){
  while true; do
   code=$(curl "${opts[@]}" --max-time 4 -o /dev/null -w "%{http_code}" "$url/api/items" 2>/dev/null) || code=${code:-000}
   echo "$(date -u +%FT%TZ) $code"
   [[ ! -e "$dir/probe-stop" ]] || break
   sleep 1
  done
 }
 probe > "$dir/http.txt" &
 watcher=$!
 trap 'kill "$watcher" 2>/dev/null || true' EXIT
 sleep 3
 start=$(date +%s)
 kubectl -n mentors delete pod "$victim" --wait=false || { kill "$watcher" 2>/dev/null || true; trap - EXIT; return 1; }
 for ((i=0;i<60;i++)); do
  sleep 2
  new=$(pods) || continue
  if jq -e --arg v "$victim" --argjson old "$snap" 'length==2 and all(.name!=$v) and ((map(.name)-($old|map(.name)))|length==1)' <<<"$new" >/dev/null; then break; fi
 done
 duration=$(($(date +%s)-start))
 sleep 6
 touch "$dir/probe-stop"
 wait "$watcher" || true
 trap - EXIT
 echo "$P | AFTER"
 jq -r '.[]|[.name,.ip,.node]|@tsv' <<<"$new"
 awk '{if ($2=="200") ok++} END{printf "HTTPS probes: %d total, %d HTTP 200, %d other\n",NR,ok,NR-ok}' "$dir/http.txt"
 ((i<60)) || { echo 'Replacement not confirmed'; return 1; }
 if zones; then echo "ZONES OK: us-east-1a + us-east-1b"; else echo "Check zones again"; fi
 echo "New pod Ready observed after $duration s (includes polling)."
}
podtest 2>&1 | tee "$dir/healing.txt" || echo 'Pod drill incomplete. Check output.'

python3 - "$dir" "$P" <<'PY'
import sys,zipfile,pathlib,re
d=pathlib.Path(sys.argv[1]); p=sys.argv[2]
target=pathlib.Path.home()/'Desktop'/('CSS4005-Pod-'+d.name.split('-pod-')[-1]+'.zip')
folders=[d]
with zipfile.ZipFile(target,'x',zipfile.ZIP_DEFLATED) as z:
 for folder in folders:
  for f in folder.iterdir():
   if not f.is_file() or f.is_symlink() or f.stat().st_size>1500000: continue
   if folder!=d and f.name not in ('times.txt','plan.txt','k6.txt','scaling.txt','final.txt','peak.json','rebuild.txt','targets.json','after.txt','before.txt','history.txt','monitoring.txt'):continue
   text=f.read_text(errors='replace')
   if re.search('BEGIN .*PRIVATE KEY|AKIA[A-Z0-9]{16}|ASIA[A-Z0-9]{16}|postgresql[^ ]*://|gh[pousr]_[A-Za-z0-9]{20,}',text): continue
   z.writestr(folder.name+'/'+f.name,text)
print('ZIP:',target)
PY
