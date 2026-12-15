#!/bin/bash
# Read-only AWS / GitHub inventory. Only local evidence files are created.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
check_account
[[ "$P" == ci-bekkhan-tleuov-4307 && "$account" == 816079798533 && "$AWS_REGION" == us-east-1 ]] || exit 1
out="docs/evidence/$P-audit-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"
exec > >(tee "$out/summary.txt") 2>&1
echo "=== $P | $AWS_REGION | $(date -u +%FT%TZ) ==="
echo "BUDGET USD | limit | actual | forecast"
aws budgets describe-budget --account-id "$account" --budget-name "$P-monthly" --output json | jq -r '.Budget|[.BudgetName,.BudgetLimit.Amount,.CalculatedSpend.ActualSpend.Amount,.CalculatedSpend.ForecastedSpend.Amount]|@tsv' || echo 'Budget unavailable'
echo "=== DLM | PostgreSQL | $P ==="
if policies=$(aws dlm get-lifecycle-policies --output json); then
 ids=$(jq -r --arg p "$P" '.Policies[]?|select((.Description//"")|contains($p))|.PolicyId' <<<"$policies")
 [[ -n "$ids" ]] || echo "No policy matching project description"
 for id in $ids; do
  aws dlm get-lifecycle-policy --policy-id "$id" --output json | jq '.Policy|{PolicyId,State,StatusMessage,DateCreated,DateModified,TargetTags:.PolicyDetails.TargetTags,Schedules:[.PolicyDetails.Schedules[]?|{Name,CreateRule,RetainRule}]}' |tee "$out/$id.json" || echo "Policy read failed"
 done
else echo "DLM lookup failed"; fi
echo "=== DB volumes | $P ==="
echo "IP | State | Device | Volume | GiB | Encrypted | SnapshotGroup"
instances=$(aws ec2 describe-instances --instance-ids i-0d29fc9cfc67f80b1 i-0ed1eac2d6a6569ec --output json | jq -ce --arg p "$P" '[.Reservations[].Instances[]|select(any(.Tags[]?;.Key=="Project" and .Value==$p))|{key:.InstanceId,value:[.PrivateIpAddress,.State.Name]}]|if length==2 then from_entries else error("Check DB IDs") end')
aws ec2 describe-volumes --filters 'Name=attachment.instance-id,Values=i-0d29fc9cfc67f80b1,i-0ed1eac2d6a6569ec' --output json | jq -e --argjson db "$instances" '[.Volumes[] as $v|$v.Attachments[]|select($db[.InstanceId]!=null)|$db[.InstanceId]+[.Device,$v.VolumeId,$v.Size,$v.Encrypted,([$v.Tags[]?|select(.Key=="SnapshotGroup")|.Value][0]//"MISSING")]]|sort_by(.[0],.[2])|select(length>0)' >"$out/volumes.json"
jq -r '.[]|@tsv' "$out/volumes.json"
vols=$(jq -r 'map(.[3])|join(",")' "$out/volumes.json")
echo "=== EBS snapshots | $P ==="
aws ec2 describe-snapshots --owner-ids self --filters "Name=volume-id,Values=$vols" --output json |jq '[.Snapshots[]|{SnapshotId,VolumeId,StartTime,State,Policy:([.Tags[]?|select(.Key=="aws:dlm:lifecycle-policy-id")|.Value][0]//"no DLM ID")} ]|sort_by(.StartTime)|reverse' >"$out/snapshots.json"
jq -r 'if length==0 then "0 snapshots for current DB volumes" else .[:10][]|[.SnapshotId,.VolumeId,.StartTime,.State,.Policy]|@tsv end' "$out/snapshots.json"
echo "=== S3 | latest logical backups ==="
if bucket=$(platform .bucket); then
 aws s3api list-objects-v2 --bucket "$bucket" --prefix backup/ --output json |jq -r '[.Contents[]?|select(.Key|endswith(".dump"))]|sort_by(.LastModified)|reverse|.[:4][]|[.LastModified,.Size,.Key]|@tsv' || echo "S3 list unavailable"
fi
echo "=== Git | local vs GitHub main ==="
git branch --show-current
git diff --stat HEAD -- terraform/modules/database/main.tf terraform/modules/identity/main.tf
git status --short >"$out/git-status.txt"
repo=Bekhan9/ci-bekkhan-tleuov-4307-alumni-mentors
if gh api "repos/$repo/git/trees/main?recursive=1" --jq 'select(.truncated==false)|.tree[]|select(.type=="blob")|.path' >"$out/main-files.txt" && [[ -s "$out/main-files.txt" ]]; then
 for f in *.sh scripts/*.sh; do
  if [[ -f "$f" ]] && ! grep -Fqx "$f" "$out/main-files.txt"; then echo "$f"; fi
 done >"$out/local-only.txt"
 echo "Local shell paths absent from main: $(wc -l <"$out/local-only.txt" | tr -d ' ')"
 cat "$out/local-only.txt"
else echo "Cannot confirm main files"; fi
echo "Evidence: $out"
