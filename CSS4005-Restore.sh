#!/bin/bash
# Alumni Mentors: fresh pg_dump to S3, then a timed restore into a new database.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
check_account
[[ "$account" == 816079798533 && "$P" == ci-bekkhan-tleuov-4307 ]] || { echo "STOP: wrong account/project"; exit 1; }
instance=$(platform .db.primary)
[[ "$instance" =~ ^i-[0-9a-f]+$ && ! -f private/current-writer ]] || { echo "Check primary after failover"; exit 1; }
out="docs/evidence/$P-restore-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$out"
echo "Evidence: $out"
remote=$(cat <<'REMOTE'
set -e
cd /tmp
systemctl is-active --quiet postgresql@16-main
echo "Backup timer: $(systemctl is-active mentor-backup.timer || true)"
sudo -u postgres bash <<'POSTGRES'
set -euo pipefail
source /etc/mentors.env
export AWS_DEFAULT_REGION AWS_PAGER="" TZ=UTC PGTZ=UTC
[[ "$PREFIX" == ci-bekkhan-tleuov-4307 && "$ROLE" == primary && -n "$BUCKET" ]] || { echo "STOP: wrong server"; exit 1; }
sql(){ psql -X -qAt -v ON_ERROR_STOP=1 -d "$1" -c "$2"; }
[[ "$(sql campus 'select pg_is_in_recovery()')" == f ]] || { echo "STOP: standby"; exit 1; }
count(){ sql "$1" 'select count(*) from public.items'; }
hash_items(){ psql -X -qAt -v ON_ERROR_STOP=1 -d "$1" -c 'COPY (SELECT * FROM public.items ORDER BY id) TO STDOUT' | sha256sum | cut -d' ' -f1; }
rows=$(count campus)
[[ "$rows" -gt 0 ]] || { echo "STOP: items empty"; exit 1; }
before=$(hash_items campus)
stamp=$(date -u +%Y%m%dT%H%M%S)
suffix=$(cat /proc/sys/kernel/random/uuid | cut -c1-8)
db="restore_${stamp,,}_$suffix"
key="backup/${stamp}Z-restore-$suffix.dump"
s3="/usr/local/bin/aws"
echo "=== POSTGRESQL | BACKUP ==="
echo "Source: campus | primary | items=$rows"
pg_dump --format=custom --dbname=campus | "$s3" s3 cp - "s3://$BUCKET/$key" --only-show-errors
bytes=$("$s3" s3api head-object --bucket "$BUCKET" --key "$key" --query ContentLength --output text)
[[ "$bytes" -gt 0 ]]
echo "S3 object: $key | bytes=$bytes"
echo "=== RESTORE TEST | fresh database ==="
echo "Destination: $db"
start=$(date +%s%3N)
createdb --template=template0 "$db"
"$s3" s3 cp "s3://$BUCKET/$key" - --only-show-errors | pg_restore --single-transaction --exit-on-error --dbname="$db"
after=$(hash_items "$db")
restored=$(count "$db")
elapsed=$(( $(date +%s%3N) - start ))
echo "items: source=$rows restored=$restored"
echo "Source SHA256:   $before"
echo "Restored SHA256: $after"
echo "Restore + verification: $elapsed ms | target: 3600000 ms (1 h)"
[[ "$rows" == "$restored" && "$before" == "$after" ]] || { echo "STOP: items mismatch. Check concurrent writes."; exit 1; }
echo "RESTORE OK | public.items MATCH | campus unchanged by test"
if ((elapsed<=3600000)); then echo "Restore time within 1 h"; else echo "Restore time exceeds 1 h"; fi
POSTGRES
REMOTE
)
params=$(jq -nc --arg cmd "$remote" '{commands:[$cmd],executionTimeout:["600"]}')
id=$(aws ssm send-command --instance-ids "$instance" --document-name AWS-RunShellScript --parameters "$params" --query Command.CommandId --output text)
echo "$id" >"$out/command-id.txt"
echo "SSM $id | primary $instance"
for ((i=0;i<220;i++)); do
 if aws ssm get-command-invocation --instance-id "$instance" --command-id "$id" --output json >"$out/status.json" 2>"$out/ssm.err"; then
  case "$(jq -r '.Status' "$out/status.json")" in
   Pending|InProgress|Delayed|Cancelling) ;;
   *)
    jq -r '.StandardOutputContent,.StandardErrorContent' "$out/status.json" |tee "$out/restore.txt"
    jq -e '.Status=="Success"' "$out/status.json" >/dev/null && grep -q '^RESTORE OK' "$out/restore.txt" || { echo "STOP: restore not confirmed. See $out/restore.txt"; exit 1; }
    echo "Evidence: $out/restore.txt"
    exit 0;;
  esac
 elif ! grep -q InvocationDoesNotExist "$out/ssm.err"; then cat "$out/ssm.err"; exit 1; fi
 sleep 3
done
echo "SSM timeout. Check command $id before repeating."
exit 1
