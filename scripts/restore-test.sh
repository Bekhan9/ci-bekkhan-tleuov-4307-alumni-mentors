#!/bin/bash
# Execute on the primary as postgres via Session Manager.
set -euo pipefail
source /etc/mentors.env
export AWS_DEFAULT_REGION
db=restore_$(date +%s)
start=$(date +%s)
key=$(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix backup/ --query 'sort_by(Contents,&LastModified)[-1].Key' --output text)
[[ "$key" = backup/*.dump ]]
createdb "$db"
aws s3 cp "s3://$BUCKET/$key" - | pg_restore --exit-on-error -d "$db"
psql -d "$db" -c 'select count(*),max(id) from items;' -c 'select id,title from items order by id desc limit 3;'
echo "$key restored into $db in $(( $(date +%s)-start )) seconds"
