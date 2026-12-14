#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
for role in primary replica; do
 instance=$(platform ".db.$role")
 echo "$role $instance"
 command=$(aws ssm send-command --instance-ids "$instance" --document-name AWS-RunShellScript --parameters 'commands=["cloud-init status","systemctl is-active postgresql@16-main","systemctl is-active mentor-backup.timer","ss -tulpn |grep 5432","sudo -u postgres psql -d campus -c \"select pg_is_in_recovery(),count(*) from items;\" -c \"select state,sync_state from pg_stat_replication;\" -c \"select status from pg_stat_wal_receiver;\""]' --query Command.CommandId --output text)
 aws ssm wait command-executed --command-id "$command" --instance-id "$instance" || true
 aws ssm get-command-invocation --command-id "$command" --instance-id "$instance" --query '[Status,StandardOutputContent,StandardErrorContent]' --output text
done | tee "docs/evidence/db-$(date +%s).txt"
