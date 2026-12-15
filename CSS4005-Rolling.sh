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
git diff --quiet HEAD -- scripts/github-vars.sh .github/workflows/ci.yml || stop "Check local workflow/vars changes"
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG" >/dev/null
[[ "$(kubectl config current-context)" == "arn:aws:eks:us-east-1:$account:cluster/$P" ]] || stop "Wrong cluster"
registry=$(platform .registry)
url=$(platform .url)
[[ "$registry" == "$account.dkr.ecr.us-east-1.amazonaws.com/$P" && "$url" == "https://$P-alb-"*.us-east-1.elb.amazonaws.com ]] || stop "Check registry or ALB"
opts=(-fsS --max-time 12)
if [[ -s private/cert.pem ]]; then
 pin=$(openssl x509 -in private/cert.pem -pubkey -noout |openssl pkey -pubin -outform der|openssl dgst -sha256 -binary|openssl base64)
 opts+=(-k --pinnedpubkey "sha256//$pin")
fi
out="docs/evidence/$P-rolling-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"
echo "Evidence: $out"
mainsha(){ gh api "repos/$repo/commits/main" --jq .sha; }
current(){ kubectl -n mentors get deploy mentors -o json | jq -er '.spec.template.spec.containers[]|select(.name=="app")|.image'; }
verify(){
 local phase="$1" want="$2" info i
 echo "=== $P | $phase ==="
 kubectl -n mentors rollout status deployment/mentors --timeout=5m
 [[ "$(current)" == "$registry:$want" ]] || stop "Unexpected deployment image"
 kubectl -n mentors get pods -l app=mentors -o wide |tee "$out/$phase-pods.txt"
 kubectl -n mentors rollout history deployment/mentors |tee "$out/$phase-history.txt"
 for ((i=0;i<12;i++)); do
  if info=$(curl "${opts[@]}" "$url/info") && jq -e --arg s "$want" '.git_sha==$s' <<<"$info" >/dev/null && curl "${opts[@]}" "$url/readyz" | jq -e '.ready and .checks.db and .checks.storage' >/dev/null; then
   jq '{app,git_sha,hostname,db_engine,storage_backend}' <<<"$info" |tee "$out/$phase-info.json"
   echo "$phase OK | ready=true db=true storage=true"; return 0
  fi
  sleep 4
 done
 stop "ALB /info or /readyz failed"
}
sha=ef52280717b0f500964810ef420f91cda7e27cc7
[[ "$(mainsha)" == "$sha" ]] || stop "main changed"
old=$(current)
oldsha=${old##*:}
[[ "$old" == "$registry:32faf06a4819277a03cf332049b2c7f26c7c5ed6" ]] || stop "Unexpected image $old. No update."
verify BEFORE "$oldsha"
k(){ kubectl -n mentors "$@"; }
k get nodes -L topology.kubernetes.io/zone | tee "$out/nodes.txt"
k get hpa | tee "$out/hpa.txt"
k get deploy mentors -o json | jq -e '.spec.strategy.type=="RollingUpdate" and .spec.strategy.rollingUpdate.maxUnavailable==0 and .status.readyReplicas>=2' >/dev/null || stop "Check rolling strategy or readiness"
rev=$(k get replicasets -l app=mentors -o json | jq -er --arg img "$registry:$sha" --arg s "$sha" '
 [.items[] | select(any(.metadata.ownerReferences[];.kind=="Deployment" and .name=="mentors"))
 | select(any(.spec.template.spec.containers[];.name=="app" and .image==$img and any(.env[];.name=="GIT_SHA" and .value==$s)))
 | select(any(.spec.template.spec.initContainers[];.name=="credentials" and .image==$img))
 | .metadata.annotations["deployment.kubernetes.io/revision"] | tonumber] | max') || stop "No verified revision"
[[ "$rev" =~ ^[1-9][0-9]*$ ]] || stop "Bad revision"
echo "Rolling update: $oldsha -> $sha (revision $rev)"
probe(){
 local code
 code=$(curl "${opts[@]}" --max-time 5 -o /dev/null -w '%{http_code}' "$url/api/items") || code=000
 echo "$(date -u +%FT%TZ) $code" >>"$out/http.txt"
}
probe
grep -q ' 200$' "$out/http.txt" || stop "API not ready"
[[ "$(current)" == "$old" ]] || stop "Deployment changed"
(while [[ ! -f "$out/stop" ]]; do probe; sleep 0.5; done) &
pid=$!
trap 'touch "$out/stop"; wait "$pid" || true' EXIT
k rollout undo deployment/mentors --to-revision="$rev" | tee "$out/action.txt"
k rollout status deployment/mentors --timeout=5m |tee "$out/status.txt"
sleep 5
touch "$out/stop"
wait "$pid"
trap - EXIT
verify AFTER "$sha"
echo "$oldsha -> $sha" | tee "$out/versions.txt"
awk '$2==200 {ok++} END {print "HTTPS /api/items | total=" NR " HTTP_200=" ok+0 " failed=" NR-ok; exit (NR<3 || NR!=ok)}' "$out/http.txt" | tee "$out/summary.txt" || stop "See $out/http.txt. Do not repeat rollout."
echo "ROLLING UPDATE OK | $out"
