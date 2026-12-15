#!/bin/bash
# CSS4005 controlled PostgreSQL failover. Run from the project root.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
check_account
[[ "$P" == ci-bekkhan-tleuov-4307 && "$account" == 816079798533 && "$AWS_REGION" == us-east-1 && "$(platform .cluster)" == "$P" ]] || exit 1
[[ ! -e private/current-writer && ! -e private/failover-in-progress ]] || { echo "STOP: existing failover state. Do not restart the old primary."; exit 1; }
export OLD_ID="$(platform .db.primary)" NEW_ID="$(platform .db.replica)" URL="$(platform .url)" P
[[ "$OLD_ID" == i-0d29fc9cfc67f80b1 && "$NEW_ID" == i-0ed1eac2d6a6569ec && "$URL" == "https://$P-alb-"*.us-east-1.elb.amazonaws.com ]] || { echo 'STOP: instance IDs or ALB changed'; exit 1; }
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG" >/dev/null
[[ "$(kubectl config current-context)" == "arn:aws:eks:us-east-1:$account:cluster/$P" ]] || exit 1
export OUT="docs/evidence/$P-failover-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
python3 -u - "${1:-check}" <<'PY' 2>&1 | tee "$OUT/session.txt"
import json,os,sys,time,subprocess as sp,threading,shlex,datetime,hashlib,base64
from pathlib import Path
out=Path(os.environ['OUT'])
old,new,url,p=[os.environ[k] for k in ('OLD_ID','NEW_ID','URL','P')]
ip1,ip2='10.173.21.10','10.173.22.10'
lock=Path('private/failover-in-progress')
clock=time.monotonic
def require(ok,msg):
    if not ok: raise RuntimeError(msg)
def run(*cmd,data=None):
    r=sp.run(cmd,input=data,stdout=sp.PIPE,stderr=sp.PIPE,timeout=60)
    if r.returncode: raise RuntimeError(cmd[0]+' '+r.stderr.decode()[:500])
    return r.stdout
def aws(*args):
    return json.loads(run('aws',*args,'--output','json'))
def k(*args):
    return run('kubectl','-n','mentors',*args).decode().strip()
def states():
    r=aws('ec2','describe-instances','--instance-ids',old,new)
    return {i['InstanceId']:(i['PrivateIpAddress'],i['State']['Name']) for a in r['Reservations'] for i in a['Instances']}
def instances(status):
    require(states()=={old:(ip1,status),new:(ip2,'running')},'Check EC2 state and addresses')
def remote(i,cmd):
    cid=aws('ssm','send-command','--document-name','AWS-RunShellScript','--instance-ids',i,'--parameters',json.dumps({'commands':['set -e\ncd /tmp\n'+cmd]}))['Command']['CommandId']
    for _ in range(60):
        time.sleep(2)
        try: r=aws('ssm','get-command-invocation','--command-id',cid,'--instance-id',i)
        except RuntimeError as e:
            if 'InvocationDoesNotExist' in str(e): continue
            raise
        if r['Status'] in ('Pending','Delayed','InProgress','Cancelling'): continue
        require(r['Status']=='Success','SSM '+cid+' '+r.get('StandardErrorContent','')[:400])
        return r['StandardOutputContent'].strip()
    raise RuntimeError('SSM timeout '+cid)
def sql(i,q):
    return remote(i,'sudo -u postgres psql -XqAt -v ON_ERROR_STOP=1 -d campus -c '+shlex.quote(q))
curl=['curl','-sS','--max-time','5','--connect-timeout','3']
if Path('private/cert.pem').exists():
    pub=run('openssl','x509','-in','private/cert.pem','-pubkey','-noout')
    der=run('openssl','pkey','-pubin','-outform','der',data=pub)
    curl+=['-k','--pinnedpubkey','sha256//'+base64.b64encode(hashlib.sha256(der).digest()).decode()]
def api(path,title=None):
    opts=['-H','Content-Type: application/json','-d',json.dumps({'title':title})] if title else []
    return json.loads(run(*curl,'-f',*opts,url+path))
def ready():
    r=api('/readyz')
    require(r['ready'] and r['checks']['db'] and r['checks']['storage'],'API readiness')
prefix='postgresql+psycopg://app_rw:${DB_PASSWORD}@'
db=lambda ip:prefix+ip+':5432/campus?sslmode=require'
patch=json.dumps([{'op':'test','path':'/data/DB_URL','value':db(ip1)},{'op':'replace','path':'/data/DB_URL','value':db(ip2)}])
patchargs=['patch','configmap','mentors','--type=json','-p',patch]
def checks():
    instances('running')
    ready()
    require(k('get','configmap','mentors','-o','jsonpath={.data.DB_URL}')==db(ip1),'Unexpected DB_URL')
    k(*patchargs,'--dry-run=server')
    require(k('auth','can-i','patch','deployments.apps/mentors')=='yes','Missing deployment permission')
    d=json.loads(k('get','deploy','mentors','-o','json'))
    require(d['status'].get('readyReplicas',0)>=2 and d['spec']['strategy']['rollingUpdate']['maxSurge']==1,'Check deployment')
    stat=sql(old,"SELECT pg_is_in_recovery(),state,client_addr,pg_wal_lsn_diff(pg_current_wal_lsn(),replay_lsn) FROM pg_stat_replication WHERE client_addr='10.173.22.10' AND state='streaming'")
    require(stat.startswith('f|streaming|10.173.22.10|'),'Check sender '+stat)
    require(sql(new,"SELECT pg_is_in_recovery(),status,sender_host FROM pg_stat_wal_receiver")=='t|streaming|10.173.21.10','Check replica receiver')
    print('=== BEFORE | '+p+' ===')
    print('Primary',ip1,old,'| Replica',ip2,new)
    print('Streaming | lag bytes:',stat.split('|')[-1])
    print('API, DB, S3 ready | ConfigMap dry run passed')
    print('Targets: RTO 1 hour | RPO 4 hours')
    print('PREFLIGHT OK | no DB changes yet')
def fingerprint():
    return "SELECT count(*),md5(coalesce(string_agg(to_jsonb(i)::text, E'\\n' ORDER BY id),'')) FROM public.items i"
def drill():
    if sys.argv[1]=='check': return
    require(sys.argv[1]=='run','Use check or run')
    print('Скрин 17. FAILOVER остановит старую VM, повысит реплику и переключит приложение. Сервис временно недоступен. После теста нет резервной реплики. Enter = отмена.')
    with open('/dev/tty') as term:
        if term.readline().strip()!='FAILOVER': print('Cancelled'); return
    require(not lock.exists() and not Path('private/current-writer').exists(),'Existing failover')
    instances('running')
    ready()
    tag='drill-'+datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    row=api('/api/items',tag)
    rid=int(row['id'])
    require(row['title']==tag,'Marker insert')
    print('Committed via API:',tag,'id',rid)
    q="SELECT count(*) FROM public.items WHERE id=%d AND title='%s'"%(rid,tag)
    remote(old,'systemctl start mentor-backup.service')
    before=sql(old,fingerprint())
    for _ in range(8):
        if sql(new,q)=='1' and sql(new,fingerprint())==before: break
        time.sleep(1)
    else: raise RuntimeError('Waiting for replication. Both instances remain running.')
    print('Pre-failover items count|checksum',before,'| marker on standby')
    instances('running')
    require(sql(new,'SELECT pg_is_in_recovery()')=='t','No standby')
    require(k('get','configmap','mentors','-o','jsonpath={.data.DB_URL}')==db(ip1),'DB config changed')
    ready()
    with lock.open('x') as f: f.write(str(out)+'\n'+tag+'\n')
    start=clock()
    done=threading.Event()
    samples=[]
    def watch():
        with (out/'http.tsv').open('w') as f:
            while not done.is_set():
                try: code=run(*curl,'-o','/dev/null','-w','%{http_code}',url+'/api/items').decode()
                except Exception: code='000'
                t=clock()-start
                samples.append((t,code))
                print('%.2f'%t,code,sep='\t',file=f,flush=True)
                done.wait(1)
    worker=threading.Thread(target=watch,daemon=True)
    worker.start()
    print('Stopping old primary. Do not restart it.')
    aws('ec2','stop-instances','--instance-ids',old)
    for _ in range(90):
        if states().get(old)==(ip1,'stopped'): break
        time.sleep(4)
    instances('stopped')
    print('Old primary stopped. Promoting',ip2)
    require(sql(new,'SELECT pg_promote(true,60)')=='t','Promotion not confirmed')
    require(sql(new,'SELECT pg_is_in_recovery()')=='f','Writer not confirmed')
    Path('private/current-writer').write_text(ip2+'\n')
    k(*patchargs)
    print(k('rollout','restart','deployment/mentors'))
    print('Waiting for API read/write through ALB...')
    for _ in range(150):
        try:
            ready()
            if api('/api/items/'+str(rid))['title']==tag: break
        except Exception: pass
        time.sleep(2)
    else: raise RuntimeError('API recovery unconfirmed')
    after=sql(new,fingerprint())
    post=api('/api/items','after-'+tag)
    require(api('/api/items/'+str(int(post['id'])))['title']=='after-'+tag,'Read-back failed')
    elapsed=clock()-start
    done.set()
    worker.join(8)
    sp.run(['kubectl','-n','mentors','rollout','status','deployment/mentors','--timeout=5m'],check=True)
    instances('stopped')
    ready()
    require(sql(new,"SELECT count(*) FROM public.items WHERE title='after-"+tag+"'")=='1','New write missing')
    print('=== FAILOVER | '+p+' ===')
    print('Old primary',ip1,'stopped | new primary',ip2,'writable')
    print('Before:',before,'| After promotion:',after)
    print('Marker retained:',tag,'| new write verified, id',post['id'])
    print('Stop request to verified API write/read: %.1f s | target 3600 s'%elapsed)
    bad=[t for t,c in samples if c!='200']
    print('HTTP probes:',len(samples),'failed:',len(bad))
    if bad:
        ok=next((t for t,c in samples if t>bad[-1] and c=='200'),elapsed)
        print('First failed probe to next confirmed recovery: ~%.1f s'%(ok-bad[0]))
    print('RPO target 4 h | observed loss:', '0 tested rows' if before==after else 'CHECK DATA DIFFERENCE')
    require(before==after and elapsed<=3600,'Review RTO or data difference')
    print('FAILOVER OK | API read/write, DB and S3 ready | no standby')
    lock.unlink()
print('Evidence:',out)
try:
    checks()
    drill()
except (Exception,KeyboardInterrupt) as e:
    print('STOP:',e)
    if lock.exists(): print('Do not start old VM or repeat failover. Check state in',out)
    sys.exit(1)
PY
