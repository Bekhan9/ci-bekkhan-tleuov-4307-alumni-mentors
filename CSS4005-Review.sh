#!/bin/bash
# Final evidence and local Git review, no push or deployment.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
check_account
[[ "$P" == ci-bekkhan-tleuov-4307 && "$account" == 816079798533 && "$AWS_REGION" == us-east-1 ]] || exit 1
[[ -s private/current-writer && "$(cat private/current-writer)" == 10.173.22.10 ]] || { echo "STOP: unexpected DB writer"; exit 1; }
stamp=$(date -u +%Y%m%dT%H%M%SZ)
out="docs/evidence/$P-review-$stamp"
mkdir -p "$out"
exec > >(tee "$out/results.txt") 2>&1
echo "Evidence: $out"
id=$(platform .db.replica)
[[ "$id" == i-0ed1eac2d6a6569ec ]] || exit 1
state=$(aws ec2 describe-instances --instance-ids "$id" --output json)
jq -e --arg p "$P" '.Reservations[0].Instances[0] | .State.Name=="running" and .PrivateIpAddress=="10.173.22.10" and .PublicIpAddress==null and any(.Tags[]?;.Key=="Project" and .Value==$p)' <<<"$state" >/dev/null || { echo "Check DB address/state"; exit 1; }
sg=$(jq -er '.Reservations[0].Instances[0].SecurityGroups[].GroupId' <<<"$state")
echo "=== 26 | $P | DB network ==="
echo "Current writer 10.173.22.10 | no public IPv4"
aws ec2 describe-security-groups --group-ids $sg --output json | jq -r '.SecurityGroups[] as $g|$g.IpPermissions[]|[$g.GroupId,.IpProtocol,.FromPort,.ToPort,([.UserIdGroupPairs[]?.GroupId,.IpRanges[]?.CidrIp,.Ipv6Ranges[]?.CidrIpv6,.PrefixListIds[]?.PrefixListId]|join(","))]|@tsv' |tee "$out/db-ingress.tsv"
echo "=== 27 | $P | PostgreSQL controls ==="
remote=$(cat <<'REMOTE'
set -eu
cd /tmp
sql(){ sudo -u postgres psql -XqAt -v ON_ERROR_STOP=1 -d campus "$@"; }
test "$(sql -c 'SELECT pg_is_in_recovery()')" = f
sql -c "SELECT current_database(),current_setting('server_version'),current_setting('password_encryption'),current_setting('shared_preload_libraries');"
sql -c "SELECT rolname,rolsuper,rolreplication FROM pg_roles WHERE rolname IN ('app_ro','app_rw','admin','replicator') ORDER BY 1;"
sql -c "SELECT grantee,string_agg(privilege_type,', ' ORDER BY privilege_type) FROM information_schema.role_table_grants WHERE table_schema='public' AND table_name='items' AND grantee IN ('app_ro','app_rw') GROUP BY grantee ORDER BY 1;"
echo "Backup timer: $(systemctl is-active mentor-backup.timer || true)"
sql <<'SQL'
BEGIN;
SET LOCAL ROLE app_ro;
DO $check$
BEGIN
  BEGIN
    DELETE FROM public.items WHERE false;
    RAISE EXCEPTION 'FAIL: app_ro could DELETE';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'app_ro DELETE denied (42501)';
  END;
END
$check$;
ROLLBACK;
BEGIN;
SET LOCAL ROLE app_rw;
DO $check$
BEGIN
  BEGIN
    EXECUTE format('CREATE TABLE public.%I (id integer)', 'review_'||txid_current());
    RAISE EXCEPTION 'FAIL: app_rw could CREATE TABLE';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'app_rw CREATE TABLE denied (42501)';
  END;
END
$check$;
ROLLBACK;
BEGIN;
DO $check$
DECLARE
  candidate text;
  probe text := 'css_review_'||txid_current();
BEGIN
  FOREACH candidate IN ARRAY ARRAY['A1!'||repeat('b',10),'A1'||repeat('b',12)] LOOP
    BEGIN
      EXECUTE format('CREATE ROLE %I NOLOGIN PASSWORD %L',probe,candidate);
      RAISE EXCEPTION 'FAIL: weak password accepted';
    EXCEPTION WHEN OTHERS THEN
      IF SQLERRM NOT LIKE '%password policy requires a symbol and at least 14%' THEN RAISE; END IF;
      RAISE NOTICE 'Rejected % | %',CASE length(candidate) WHEN 13 THEN '13 characters' ELSE '14 characters without symbol' END,SQLERRM;
    END;
  END LOOP;
END
$check$;
ROLLBACK;
SELECT 'Role and password checks passed | all test transactions rolled back';
SQL
REMOTE
)
cmd=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript --parameters "$(jq -nc --arg s "$remote" '{commands:[$s]}')" --query Command.CommandId --output text)
aws ssm wait command-executed --instance-id "$id" --command-id "$cmd" || true
aws ssm get-command-invocation --command-id "$cmd" --instance-id "$id" --output json |jq '{Status,StandardOutputContent,StandardErrorContent}' >"$out/db.json"
jq -r '.StandardOutputContent,.StandardErrorContent,.Status' "$out/db.json"
if ! jq -e '.Status=="Success"' "$out/db.json" >/dev/null; then echo "CHECK DB TEST OUTPUT"; fi
echo "=== 28 | $P | S3 ==="
b=$(platform .bucket)
aws s3api get-public-access-block --bucket "$b" --query PublicAccessBlockConfiguration --output json
aws s3api get-bucket-versioning --bucket "$b" --output json
aws s3api get-bucket-encryption --bucket "$b" --query 'ServerSideEncryptionConfiguration.Rules[].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output json
aws s3api get-bucket-lifecycle-configuration --bucket "$b" --output json >"$out/lifecycle.json"
jq -c '.Rules[]|{ID,Status,Transitions,Expiration,NoncurrentVersionExpiration}' "$out/lifecycle.json"
echo "=== LOCAL GIT REVIEW | no push ==="
origin=$(git remote get-url origin |sed -E 's|^.*github.com[:/]||;s|\.git$||')
[[ "$origin" == "Bekhan9/ci-bekkhan-tleuov-4307-alumni-mentors" ]] || exit 1
git fetch origin main
base=$(git rev-parse FETCH_HEAD)
echo "Remote main: $base"
git check-ignore -q archives/review/test || { echo 'STOP: archives not ignored'; exit 1; }
tree="$PWD/archives/review-$stamp"
mkdir -p archives
git worktree add --detach "$tree" "$base"
mkdir -p "$tree/scripts"
echo "$tree" >"$out/review-path.txt"
echo "Local review folder: $tree"
for f in CSS4005-{Spread,Rolling,Zone,Worker,Restore,Failover,Audit,Proof,Review}.sh scripts/mentors-monitor.sh; do
 [[ -f "$f" && ! -L "$f" ]] || { echo "Skipped $f"; continue; }
 bash -n "$f"
 if [[ -e "$tree/$f" ]]; then echo "Already on main: $f"; continue; fi
 install -m 755 "$f" "$tree/$f"
 git -C "$tree" add -- "$f"
done
for f in terraform/modules/{database,identity}/main.tf; do
 if git diff --quiet HEAD "$base" -- "$f" && [[ -f "$f" && ! -L "$f" && ! -L "$tree/$f" ]]; then
  cp "$f" "$tree/$f"
  git -C "$tree" add -- "$f"
 else echo "Manual review needed for $f"; fi
done
git -C "$tree" diff --cached --check
git -C "$tree" diff --cached --stat
echo "fix-pg16.sh versions kept outside the proposed commit"
git diff --no-index --stat -- fix-pg16.sh scripts/fix-pg16.sh || true
if command -v terraform >/dev/null; then
 if terraform fmt -check -recursive "$tree/terraform"; then echo "Terraform fmt OK"; else echo "Review Terraform formatting"; fi
fi
echo "No commit, push or merge. Review locally: git -C \"$tree\" diff --cached"
echo "Evidence: $out"
