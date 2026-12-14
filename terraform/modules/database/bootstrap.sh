set -euo pipefail
export DEBIAN_FRONTEND=noninteractive AWS_DEFAULT_REGION=us-east-1
umask 022
apt-get -o Acquire::Retries=5 update
apt-get -o Acquire::Retries=5 install -y cron postgresql-16 postgresql-server-dev-16 gcc unzip curl jq unattended-upgrades
curl --retry 4 -fsS https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/cli.zip
unzip -qo /tmp/cli.zip -d /tmp
/tmp/aws/install --update
systemctl stop postgresql@16-main
disk=$(lsblk -dnbo NAME,SIZE,TYPE | awk '$2==17179869184 && $3=="disk"{print "/dev/"$1}')
[[ "$disk" =~ ^/dev/nvme[0-9]+n1$ ]]
if ! blkid "$disk"; then mkfs.ext4 "$disk"; fi
mkdir -p /srv/pg
echo "UUID=$(blkid -s UUID -o value "$disk") /srv/pg ext4 defaults 0 2" >> /etc/fstab
mount /srv/pg
install -d -o postgres -g postgres -m 0700 /srv/pg/main
cd /tmp
cat > policy.c <<'C'
#include "postgres.h"
#include "fmgr.h"
#include "commands/user.h"
#include "libpq/crypt.h"
#include <ctype.h>
PG_MODULE_MAGIC;
void _PG_init(void);
static void enforce(const char *role,const char *pw,PasswordType t,Datum until,bool noexpiry){
 bool punctuation=false;
 for(const unsigned char *c=(const unsigned char*)pw;*c;c++) if(ispunct(*c)) punctuation=true;
 if(t!=PASSWORD_TYPE_PLAINTEXT || strlen(pw)<MINIMUM || !punctuation)
  ereport(ERROR,(errmsg("password policy requires a symbol and at least %d bytes",MINIMUM)));
}
void _PG_init(void){check_password_hook=enforce;}
C
sed -i '/#include "postgres.h"/a #include "mb/pg_wchar.h"' policy.c
sed -i 's/strlen(pw)/pg_mbstrlen(pw)/;s/%d bytes/%d characters/' policy.c
gcc -DMINIMUM="$MINLEN" -fPIC -shared -I"$(pg_config --includedir-server)" policy.c -o "$(pg_config --pkglibdir)/mentorpolicy.so"
conf=/etc/postgresql/16/main
cat >> "$conf/postgresql.conf" <<EOF
data_directory='/srv/pg/main'
listen_addresses='*'
wal_level=replica
wal_keep_size='256MB'
hot_standby=on
shared_preload_libraries='mentorpolicy'
password_encryption='scram-sha-256'
log_min_error_statement=panic
EOF
cat >> "$conf/pg_hba.conf" <<EOF
hostssl replication replicator $SECONDARY/32 scram-sha-256
hostssl replication replicator $PRIMARY/32 scram-sha-256
hostssl campus app_rw,app_ro 10.173.11.0/24 scram-sha-256
hostssl campus app_rw,app_ro 10.173.12.0/24 scram-sha-256
EOF
umask 077
for attempt in {1..40}; do
 if credentials=$(aws ssm get-parameters-by-path --path "/$PREFIX/db" --with-decryption --output json) && [ "$(jq '.Parameters | length' <<< "$credentials")" -eq 4 ]; then break; fi
 sleep 10
done
for role in admin app_ro app_rw replicator; do
 pass=$(jq -er --arg n "/$PREFIX/db/$role" '.Parameters[]|select(.Name==$n)|.Value' <<< "$credentials")
 [[ "$pass" =~ ^[A-Za-z0-9_!-]+$ ]]
 printf -v "$role" '%s' "$pass"
done
if [ "$ROLE" = primary ]; then
 cp -a /var/lib/postgresql/16/main/. /srv/pg/main/
 systemctl start postgresql@16-main
 sudo -u postgres psql -X -v ON_ERROR_STOP=1 <<EOF
CREATE ROLE admin LOGIN PASSWORD '$admin';
CREATE ROLE app_rw LOGIN PASSWORD '$app_rw';
CREATE ROLE app_ro LOGIN PASSWORD '$app_ro';
CREATE ROLE replicator LOGIN REPLICATION PASSWORD '$replicator';
CREATE DATABASE campus OWNER admin;
\connect campus
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
SET ROLE admin;
CREATE TABLE items(id serial PRIMARY KEY,title varchar(200) NOT NULL,description text NOT NULL DEFAULT '',created_at timestamp NOT NULL DEFAULT now(),attachment_key varchar(300),attachment_name varchar(200),attachment_type varchar(100));
GRANT USAGE ON SCHEMA public TO app_rw,app_ro;
GRANT SELECT,INSERT,UPDATE,DELETE ON items TO app_rw;
GRANT USAGE,SELECT ON SEQUENCE items_id_seq TO app_rw;
GRANT SELECT ON items TO app_ro;
INSERT INTO items(title,description) VALUES('Alex Morgan','Cloud engineering mentor'),('Daniel Kim','Data engineering mentor');
EOF
else
 printf '%s:5432:replication:replicator:%s\n' "$PRIMARY" "$replicator" >/var/lib/postgresql/.pgpass
 chown postgres:postgres /var/lib/postgresql/.pgpass
 for attempt in {1..100}; do
 if sudo -u postgres pg_basebackup -w -d "host=$PRIMARY user=replicator sslmode=require passfile=/var/lib/postgresql/.pgpass" -D /srv/pg/main -R -X stream; then break; fi
 sleep 10
 done
 test -f /srv/pg/main/standby.signal
 systemctl start postgresql@16-main
fi
unset credentials admin app_rw app_ro replicator pass
umask 022
cat >/etc/mentors.env <<EOF
BUCKET=$BUCKET
PREFIX=$PREFIX
ROLE=$ROLE
AWS_DEFAULT_REGION=us-east-1
EOF
cat >/usr/local/bin/mentor-backup <<'EOF'
#!/bin/bash
set -euo pipefail
source /etc/mentors.env
export AWS_DEFAULT_REGION
[ "$(psql -Atqc 'select pg_is_in_recovery()')" = f ] || exit 0
pg_dump -Fc campus | /usr/local/bin/aws s3 cp - "s3://$BUCKET/backup/$(date -u +%Y%m%dT%H%M%SZ).dump" --only-show-errors
EOF
chmod 755 /usr/local/bin/mentor-backup
cat >/etc/systemd/system/mentor-backup.service <<'EOF'
[Unit]
After=postgresql@16-main.service
[Service]
Type=oneshot
User=postgres
ExecStart=/usr/local/bin/mentor-backup
EOF
cat >/etc/systemd/system/mentor-backup.timer <<EOF
[Timer]
OnActiveSec=30s
OnUnitActiveSec=${PERIOD}h
[Install]
WantedBy=timers.target
EOF
cat >/usr/local/bin/mentor-metrics <<'EOF'
#!/bin/bash
set -eu
source /etc/mentors.env
export AWS_DEFAULT_REGION
report(){
 /usr/local/bin/aws cloudwatch put-metric-data --namespace "$PREFIX" --metric-name "$1" --dimensions Instance="$ROLE" --value "$2"
}
report DiskUsed "$(df --output=pcent /srv/pg|tail -1|tr -dc '0-9')"
report Connections "$(psql -Atqc 'select count(*) from pg_stat_activity')"
if [ "$(psql -Atqc 'select pg_is_in_recovery()')" = f ]; then
 report LagBytes "$(psql -Atqc 'select coalesce(max(pg_wal_lsn_diff(pg_current_wal_lsn(),replay_lsn)),0) from pg_stat_replication')"
 report Standbys "$(psql -Atqc "select count(*) from pg_stat_replication where state='streaming'")"
fi
EOF
chmod 755 /usr/local/bin/mentor-metrics
echo '* * * * * postgres /usr/local/bin/mentor-metrics' >/etc/cron.d/mentor
systemctl daemon-reload
systemctl enable --now mentor-backup.timer
curl --retry 4 -fsS https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb -o /tmp/agent.deb
dpkg -i /tmp/agent.deb
cat >/etc/mentor-agent.json <<EOF
{"logs":{"logs_collected":{"files":{"collect_list":[{"file_path":"/var/log/postgresql/postgresql-16-main.log","log_group_name":"/$PREFIX/postgres","log_stream_name":"$ROLE-{instance_id}"}]}}}}
EOF
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -c file:/etc/mentor-agent.json -s
echo 'MENTOR_DB_READY'
