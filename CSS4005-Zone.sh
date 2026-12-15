#!/bin/bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
export GH_PAGER=cat
stop(){ echo "STOP: $*" >&2; exit 1; }
ask(){ local ans; read -r -p "Введите $1 для подтверждения: " ans; [[ "$ans" == "$1" ]] || stop "Отменено"; }
check_account
repo=Bekhan9/ci-bekkhan-tleuov-4307-alumni-mentors

[[ "$P" == ci-bekkhan-tleuov-4307 && "$account" == 816079798533 ]] || stop "AWS account"
origin=$(git remote get-url origin | sed -E 's|^.*github.com[:/]||;s|\.git$||')
[[ "$origin" == "$repo" ]] || stop "Wrong repository"
export GH_REPO="$repo"
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG" >/dev/null
[[ "$(kubectl config current-context)" == "arn:aws:eks:us-east-1:$account:cluster/$P" ]] || stop "Wrong cluster"
if [[ "${1:-}" == recover ]]; then
 [[ "${2:-}" =~ ^ip-10-173-(11|12)-[0-9]+\.ec2\.internal$ ]] || stop "Wrong worker"
 kubectl uncordon "$2"
 kubectl get nodes -L topology.kubernetes.io/zone
 exit
fi
registry=$(platform .registry)
url=$(platform .url)
[[ "$registry" == "$account.dkr.ecr.us-east-1.amazonaws.com/$P" && "$url" == "https://$P-alb-"*.us-east-1.elb.amazonaws.com ]] || stop "Check registry or ALB"
opts=(-fsS --max-time 12)
if [[ -s private/cert.pem ]]; then
 pin=$(openssl x509 -in private/cert.pem -pubkey -noout |openssl pkey -pubin -outform der|openssl dgst -sha256 -binary|openssl base64)
 opts+=(-k --pinnedpubkey "sha256//$pin")
fi
out="docs/evidence/$P-zone-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"
echo "Evidence: $out"
# One worker per zone. Exclude Prometheus and unknown local data.
exec > >(tee "$out/session.txt") 2>&1
k(){ kubectl --request-timeout=20s "$@"; }
a(){ k -n mentors "$@"; }
nodes(){ k get nodes -o json | jq -ce '[.items[]|{node:.metadata.name,zone:.metadata.labels["topology.kubernetes.io/zone"],ready:any(.status.conditions[];.type=="Ready" and .status=="True"),off:(.spec.unschedulable//false)}]|sort_by(.zone)'; }
pods(){ a get pods -l app=mentors -o json | jq -ce '[.items[]|select(.metadata.deletionTimestamp==null)|{name:.metadata.name,node:.spec.nodeName,ready:any(.status.conditions[];.type=="Ready" and .status=="True")}]'; }
pair(){ pods | jq -e --arg x "$1" --arg y "$2" 'length==2 and all(.[];.ready) and (map(.node)|sort)==([$x,$y]|sort)' >/dev/null; }
ready(){ curl "${opts[@]}" "$url/readyz" | jq -e '.ready==true and .checks.db==true and .checks.storage==true' >/dev/null; }
snapshot(){
 echo "=== $1 ==="
 k get nodes -L topology.kubernetes.io/zone | tee "$out/$1-nodes.txt"
 a get pods -l app=mentors -o wide | tee "$out/$1-pods.txt"
}
ns=$(nodes)
jq -e 'map(.zone)==["us-east-1a","us-east-1b"] and all(.[];.ready and (.off|not))' <<<"$ns" >/dev/null || stop "Expected 2 Ready schedulable workers in 1a and 1b"
x=$(jq -r '.[0].node' <<<"$ns")
y=$(jq -r '.[1].node' <<<"$ns")
pair "$x" "$y" || stop "Need two ready mentors pods on different workers"
ready || stop "Check /readyz"
dep=$(a get deploy mentors -o json)
jq -e '.spec.replicas==2 and .status.availableReplicas==2 and .spec.strategy.rollingUpdate.maxUnavailable==0 and any(.spec.template.spec.topologySpreadConstraints[];.topologyKey=="topology.kubernetes.io/zone" and .nodeTaintsPolicy=="Honor" and .whenUnsatisfiable=="DoNotSchedule" and .maxSkew==1 and (.matchLabelKeys|index("pod-template-hash"))!=null)' <<<"$dep" >/dev/null || stop "Check zone spread and rolling strategy"
generation=$(jq -r .metadata.generation <<<"$dep")
inventory(){
 k get pods -A --field-selector="spec.nodeName=$1" -o json | jq -c '[.items[]|select(.status.phase!="Succeeded" and .status.phase!="Failed")|select(any(.metadata.ownerReferences[]?;.kind=="DaemonSet")|not)|{ns:.metadata.namespace,p:.metadata.name,owner:([.metadata.ownerReferences[]?|select(.controller==true)|.kind][0]//"none"),local:[.spec.volumes[]?|select(.emptyDir!=null)|.name],disk:any(.spec.volumes[]?;.persistentVolumeClaim!=null or .hostPath!=null)}]'
}
safe(){
 jq -e 'all(.[]; .owner=="ReplicaSet" and (.disk|not) and (
 (.ns=="mentors" and (.p|startswith("mentors-")) and ((.local-["tmp","credentials","opentelemetry-auto-instrumentation-java","opentelemetry-auto-instrumentation-nodejs","opentelemetry-auto-instrumentation-python","opentelemetry-auto-instrumentation-dotnet"])|length==0)) or
 (.ns=="amazon-cloudwatch" and (.p|startswith("amazon-cloudwatch-observability-controller-manager-")) and .local==[]) or
 (.ns=="kube-system" and (.p|test("^(coredns|metrics-server|eks-pod-identity-webhook|aws-load-balancer-controller|ebs-csi-controller)-"))) or
 (.ns=="monitoring" and (.p|test("^cloud-(grafana|kube-state-metrics|kube-prometheus-stac-operator)-")))))' >/dev/null
}
target=""
for candidate in "$y" "$x"; do
 inv=$(inventory "$candidate")
 echo "$inv" >"$out/$candidate.json"
 if safe <<<"$inv"; then
   target=$candidate
   if ! jq -e 'any(.[];.p|startswith("cloud-grafana-"))' <<<"$inv" >/dev/null; then break; fi
 fi
done
if [[ -z "$target" ]]; then
 cat "$out/$x.json" "$out/$y.json" | jq -c '.[]'
 stop "No safe node to drain. Nothing changed."
fi
other=$x
if [[ "$target" == "$x" ]]; then other=$y; fi
zone=$(jq -r --arg n "$target" '.[]|select(.node==$n)|.zone' <<<"$ns")
survivor=$(jq -r --arg n "$other" '.[]|select(.node==$n)|.zone' <<<"$ns")
snapshot BEFORE
a get hpa | tee "$out/hpa.txt"
echo "Worker to drain: $target ($zone). Remaining worker: $other ($survivor)"
jq -r '.[]|[.ns,.p,("emptyDir="+(.local|join(",")))]|@tsv' "$out/$target.json"
echo "Будут пересозданы перечисленные Pod. Временные emptyDir удалятся. Если есть Grafana, несохранённые в конфигурации изменения могут пропасть."
echo "EKS only: no EC2 shutdown, no changes to DB, S3, subnets or node groups."
echo "Сохрани изменения Grafana заранее. Enter = отмена. DRAIN = начать."
ask DRAIN
[[ "$(nodes)" == "$ns" ]] && pair "$x" "$y" && ready || stop "State changed"
[[ "$(inventory "$target" | jq -c 'sort_by(.p)')" == "$(jq -c 'sort_by(.p)' "$out/$target.json")" ]] || stop "Pod inventory changed"
probe(){
 local code
 code=$(curl "${opts[@]}" --max-time 5 -o /dev/null -w '%{http_code}' "$url/api/items" 2>>"$out/curl-errors.txt") || { if [[ ! "$code" =~ ^[45][0-9][0-9]$ ]]; then code=000; fi; }
 echo "$(date -u +%FT%TZ) $code" >> "$out/http.txt"
}
probe
grep -q ' 200$' "$out/http.txt" || stop "API not ready"
armed=0
pid=""
restore(){
 local i
 for i in 1 2 3; do
   if k uncordon "$target" && k get node "$target" -o json | jq -e '.spec.unschedulable!=true' >/dev/null; then armed=0; return 0; fi
   sleep 2
 done
 echo "MANUAL RECOVERY: bash CSS4005-Zone.sh recover $target"
 return 1
}
finishprobes(){
 touch "$out/stop"
 if [[ -n "$pid" ]]; then wait "$pid" || true; pid=""; fi
}
cleanup(){
 rc=$?
 trap - EXIT INT TERM HUP
 set +e
 if [[ "$armed" == 1 ]]; then restore || rc=1; fi
 finishprobes
 echo "Evidence: $out"
 exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
(while [[ ! -f "$out/stop" ]]; do probe; sleep 0.5; done) &
pid=$!
echo "Emergency recovery only: bash CSS4005-Zone.sh recover $target"
armed=1
k cordon "$target"
kubectl drain "$target" --ignore-daemonsets --delete-emptydir-data --timeout=180s |tee "$out/drain.txt"
for ((i=0;i<45;i++)); do
 if pair "$other" "$other"; then break; fi
 sleep 3
done
pair "$other" "$other" || { snapshot INCOMPLETE; stop "Pods did not relocate"; }
sleep 10
snapshot DURING
pair "$other" "$other" && ready || stop "Single-zone readiness failed"
echo "DURING OK | $zone drained | 2 ready pods in $survivor | API, DB, storage ready"
cp "$out/http.txt" "$out/through-drain.txt"
restore || stop "Uncordon failed"
kubectl wait --for=condition=Ready "node/$target" --timeout=90s
for ((i=0;i<20;i++)); do
 if k get node "$target" -o json | jq -e 'all(.spec.taints[]?;.key!="node.kubernetes.io/unschedulable")' >/dev/null; then break; fi
 sleep 2
done
if ! pair "$x" "$y"; then
 [[ "$(a get deployment mentors -o jsonpath='{.metadata.generation}')" == "$generation" ]] || stop "Deployment changed, skipping rebalance"
 echo "Rebalance mentors across both zones, keeping the same image"
 a rollout restart deployment/mentors
 kubectl -n mentors rollout status deployment/mentors --timeout=5m
fi
sleep 5
finishprobes
snapshot AFTER
pair "$x" "$y" && ready || stop "Check restored worker and application"
nodes | jq -e 'length==2 and all(.[];.ready and (.off|not))' >/dev/null || stop "Check nodes"
{
 echo "=== ZONE DRILL | EKS worker drain ==="
 echo "BEFORE: 1 ready pod per zone"
 echo "DURING: $zone drained, 2 ready pods in $survivor"
 echo "AFTER: 2 schedulable nodes, 1 ready pod per zone, ready=true db=true storage=true"
 for f in through-drain http; do
   awk -v f="$f" '$2==200 {ok++} END{print f, "total=" NR, "HTTP_200=" ok+0, "failed=" NR-ok}' "$out/$f.txt"
 done
 echo "ZONE RESTORED | $out"
} |tee "$out/summary.txt"
{
 echo "BEFORE | both zones"
 cat "$out/BEFORE-nodes.txt" "$out/BEFORE-pods.txt"
 echo "DURING | $zone drained, serving from $survivor"
 cat "$out/DURING-nodes.txt" "$out/DURING-pods.txt"
} >"$out/comparison.txt"
echo "Скриншот 07: cat $out/comparison.txt"
echo "Скриншот 08: cat $out/AFTER-nodes.txt $out/AFTER-pods.txt $out/summary.txt"

mkdir -p docs/evidence/screenshots
if [[ -t 0 ]] && command -v screencapture >/dev/null; then
 capture(){
   local file="docs/evidence/screenshots/$1.png" answer=""
   shift
   printf '\033[2J\033[H'
   cat "$@"
   if [[ -f "$file" ]]; then file="${file%.png}-$(date +%s).png"; fi
   echo "Enter = выделить область мышкой. s = пропустить. $file"
   read -r answer || return 0
   if [[ -z "$answer" ]]; then
     screencapture -i -s "$file" || true
     if [[ ! -s "$file" ]]; then echo "Снимок не сохранён, используй Shift+Cmd+4"; fi
   fi
 }
 capture 07-Zone-Before-During "$out/comparison.txt"
 capture 08-Zone-Restored "$out/AFTER-nodes.txt" "$out/AFTER-pods.txt" "$out/summary.txt"
 echo "Скриншоты: docs/evidence/screenshots/"
fi
