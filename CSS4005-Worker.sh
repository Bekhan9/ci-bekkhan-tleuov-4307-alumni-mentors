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
out="docs/evidence/$P-worker-$(date -u +%Y%m%dT%H%M%SZ)"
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
echo "=== CloudWatch | notification actions ==="
alarm="$P-unhealthy"
aws cloudwatch describe-alarms --alarm-names "$alarm" --output json | jq '.MetricAlarms[]|{AlarmName,ActionsEnabled,AlarmActions,OKActions}' | tee "$out/alarm.json" || echo "Check CloudWatch console"
aws cloudwatch describe-alarm-history --alarm-name "$alarm" --history-item-type Action --max-items 6 --output json | jq -r '.AlarmHistoryItems[]|[.Timestamp,.HistorySummary]|@tsv' | tee "$out/actions.txt" || echo "Check SNS email"
group=$(aws eks describe-nodegroup --cluster-name "$P" --nodegroup-name "$P-workers" --query 'nodegroup.resources.autoScalingGroups[0].name' --output text)
[[ "$group" == "eks-$P-workers-"* ]] || stop "Wrong group"
asg(){ aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$group" --output json | jq -ce '.AutoScalingGroups[0]|{min:.MinSize,max:.MaxSize,want:.DesiredCapacity,suspended:[.SuspendedProcesses[].ProcessName],members:[.Instances[]|{id:.InstanceId,zone:.AvailabilityZone,state:.LifecycleState,health:.HealthStatus,protected:.ProtectedFromScaleIn}]|sort_by(.zone)}'; }
healthy(){ jq -e '.min==2 and .max==4 and .want==2 and .suspended==[] and (.members|map(.zone))==["us-east-1a","us-east-1b"] and all(.members[];.state=="InService" and .health=="Healthy" and .protected==false)' >/dev/null; }
iid(){ k get node "$1" -o json | jq -er --arg g "$P-workers" 'select(.metadata.labels["eks.amazonaws.com/nodegroup"]==$g)|.spec.providerID|split("/")[-1]'; }
tg=$(aws elbv2 describe-target-groups --names "$P-app" --query 'TargetGroups[0].TargetGroupArn' --output text)
lb(){ aws elbv2 describe-target-health --target-group-arn "$tg" --output json | jq -e --arg id "$1" 'any(.TargetHealthDescriptions[];.Target.Id==$id and .TargetHealth.State=="healthy")' >/dev/null; }
initial=$(asg)
healthy <<<"$initial" || stop "Group busy or not 2/4/2"
old=$(iid "$target")
keep=$(iid "$other")
[[ "$old" =~ ^i-[a-f0-9]{17}$ && "$keep" != "$old" ]] || stop "Worker IDs"
jq -e --arg id "$old" --arg z "$zone" --arg keep "$keep" 'any(.members[];.id==$id and .zone==$z) and any(.members[];.id==$keep)' <<<"$initial" >/dev/null || stop "ASG membership mismatch"
lb "$keep" && lb "$old" || stop "Check ALB targets"
echo "$initial" >"$out/before-asg.json"
echo "ASG: $group | min=2 max=4 desired=2"
echo "KEEP: $other $keep | TERMINATE: $target $old"
echo "После drain будет удалена одна EC2 VM и её локальные данные. ASG должна создать новую. Enter = отмена."
ask "$old"
[[ "$(asg)" == "$initial" ]] || stop "Group changed"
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
 echo "MANUAL RECOVERY: bash CSS4005-Worker.sh recover $target"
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
echo "Emergency recovery only: bash CSS4005-Worker.sh recover $target"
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
[[ "$(asg)" == "$initial" && "$(iid "$target")" == "$old" && "$(iid "$other")" == "$keep" ]] || stop "ASG changed"
lb "$keep" || stop "Remaining ALB target not healthy"
inventory "$target" | jq -e 'length==0' >/dev/null || stop "Worker still hosts non-daemon pods"
start=$(date +%s)
aws autoscaling terminate-instance-in-auto-scaling-group --instance-id "$old" --no-should-decrement-desired-capacity --output json >"$out/activity.json"
armed=0
echo "Termination accepted for $old. Waiting for ASG, Kubernetes and ALB."
new=""
for ((i=0;i<90;i++)); do
 state=$(asg)
 if healthy <<<"$state" && jq -e --arg a "$old" --arg b "$keep" 'all(.members[];.id!=$a) and any(.members[];.id==$b)' <<<"$state" >/dev/null; then
   newid=$(jq -r --arg z "$zone" '.members[]|select(.zone==$z)|.id' <<<"$state")
   if newnode=$(k get nodes -o json | jq -er --arg id "$newid" '.items[]|select((.spec.providerID|split("/")[-1])==$id and .spec.unschedulable!=true and any(.status.conditions[];.type=="Ready" and .status=="True"))|.metadata.name') && [[ "$(iid "$newnode")" == "$newid" ]] && lb "$newid" && lb "$keep"; then
     new=$newnode
     break
   fi
 fi
 if ((i%6==0)); then echo "Waiting... $(( $(date +%s)-start )) s"; fi
 sleep 8
done
[[ -n "$new" ]] || stop "Replacement not confirmed. Do not terminate another worker. Check ASG Activity."
elapsed=$(( $(date +%s)-start ))
echo "$state" >"$out/after-asg.json"
if ! pair "$other" "$new"; then
 [[ "$(a get deployment mentors -o jsonpath='{.metadata.generation}')" == "$generation" ]] || stop "Deployment changed"
 a rollout restart deployment/mentors
 kubectl -n mentors rollout status deployment/mentors --timeout=5m
fi
sleep 5
finishprobes
snapshot AFTER
pair "$other" "$new" && ready && lb "$keep" && lb "$newid" || stop "Check app or ALB"
{
 echo "=== WORKER REPLACEMENT | $P ==="
 echo "ASG $group"
 echo "BEFORE $zone: $target $old"
 echo "AFTER  $zone: $new $newid"
 echo "Other worker: $other $keep"
 echo "ASG desired 2 -> 2 | replacement Ready + ALB healthy after $elapsed s"
 echo "2 ready pods in 2 zones | ready=true db=true storage=true"
 awk '$2==200 {ok++} END{print "HTTPS /api/items | total=" NR, "HTTP_200=" ok+0, "failed=" NR-ok}' "$out/http.txt"
 echo "WORKER REPLACED"
} |tee "$out/summary.txt"
