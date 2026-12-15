#!/bin/bash
# Run from the repository root. No credentials or signed links in evidence.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source scripts/env.sh
check_account
[[ "$account" == 816079798533 && "$P" == ci-bekkhan-tleuov-4307 && "$AWS_REGION" == us-east-1 ]] || exit 1
URL=$(platform .url)
BUCKET=$(platform .bucket)
[[ "$URL" == "https://$P-alb-"*.us-east-1.elb.amazonaws.com ]] || exit 1
OUT="docs/evidence/$P-proof-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$OUT"
export P OUT URL BUCKET
python3 -u - "${1:-check}" <<'PY' 2>&1 | tee "$OUT/results.txt"
import os,sys,json,subprocess as sp,time,hashlib,base64,urllib.parse as up,uuid,re
from pathlib import Path
p,url,bucket,out=[os.environ[k] for k in ('P','URL','BUCKET','OUT')]
def need(test,text):
    if not test: raise ValueError(text)
def run(args,data=None):
    result=sp.run(args,input=data,stdout=sp.PIPE,stderr=sp.PIPE,timeout=50)
    if result.returncode:
        msg=re.search(rb'\(([A-Za-z0-9.]+)\)',result.stderr)
        raise ValueError(' '.join(args[:3])+' failed: '+(msg.group(1).decode() if msg else str(result.returncode)))
    return result.stdout
def aws(*args):
    return json.loads(run(['aws',*args,'--output','json']) or b'{}')
def ask(word,description):
    print(description)
    print('Введите '+word+' для подтверждения или Enter для пропуска:')
    with open('/dev/tty') as tty: return tty.readline().strip()==word
def mail():
    topic='arn:aws:sns:us-east-1:816079798533:'+p+'-alarms'
    addr=Path('private/email').read_text().strip().lower()
    need(bool(addr),'private/email empty')
    sub=aws('sns','list-subscriptions-by-topic','--topic-arn',topic)['Subscriptions']
    matches=[s['SubscriptionArn'] for s in sub if s.get('Endpoint','').lower()==addr and s['Protocol']=='email']
    print('SNS',p+'-alarms','| email:', 'CONFIRMED' if any(a.startswith(topic+':') for a in matches) else 'PENDING' if matches else 'NOT FOUND')
    budget=['--account-id','816079798533','--budget-name',p+'-monthly']
    for n in aws('budgets','describe-notifications-for-budget',*budget)['Notifications']:
        req={k:n[k] for k in ('NotificationType','ComparisonOperator','Threshold','ThresholdType') if k in n}
        subscribers=aws('budgets','describe-subscribers-for-notification',*budget,'--notification',json.dumps(req))['Subscribers']
        found=any(s['SubscriptionType']=='EMAIL' and s['Address'].lower()==addr for s in subscribers)
        print('Budget',n['NotificationType'],n['Threshold'],n.get('ThresholdType',''), '| email configured:',found)
def opts():
    flags=['curl','-fsS','--max-time','15']
    if Path('private/cert.pem').exists():
        pub=run(['openssl','x509','-in','private/cert.pem','-pubkey','-noout'])
        der=run(['openssl','pkey','-pubin','-outform','der'],pub)
        flags+=['-k','--pinnedpubkey','sha256//'+base64.b64encode(hashlib.sha256(der).digest()).decode()]
    return flags
def tls():
    lb=aws('elbv2','describe-load-balancers','--names',p+'-alb')['LoadBalancers'][0]
    need(lb['DNSName']==up.urlsplit(url).hostname,'ALB mismatch')
    listeners=aws('elbv2','describe-listeners','--load-balancer-arn',lb['LoadBalancerArn'])['Listeners']
    listener=next(x for x in listeners if x['Port']==443 and x['Protocol']=='HTTPS')
    arn=listener['Certificates'][0]['CertificateArn']
    print('ALB HTTPS 443 |',listener['SslPolicy'],'| ACM matches local ARN:',arn==Path('private/cert-arn').read_text().strip())
    cert=aws('acm','describe-certificate','--certificate-arn',arn)['Certificate']
    for key in ['Type','Status','Subject','Issuer','NotAfter']: print(key,cert.get(key))
    print('URL',url+'/readyz')
    r=json.loads(run(opts()+[url+'/readyz']))
    print('HTTPS /readyz',r.get('ready'),'| checks',r.get('checks'))
vol='vol-02f1dc7c14bb946f8'
def ebs(create=False):
    policy=aws('dlm','get-lifecycle-policy','--policy-id','policy-098bb4676d446d2a5')['Policy']
    rule=policy['PolicyDetails']['Schedules'][0]
    print('DLM',policy['State'],'| UTC',rule['CreateRule'].get('Times'),'| retention',rule['RetainRule'].get('Interval'),'days')
    v=aws('ec2','describe-volumes','--volume-ids',vol)['Volumes'][0]
    need(v['Encrypted'] and any(t['Key']=='SnapshotGroup' and t['Value']==p for t in v['Tags']) and any(a['InstanceId']=='i-0ed1eac2d6a6569ec' and a['Device']=='/dev/sdf' and a['State']=='attached' for a in v['Attachments']),'Wrong data disk')
    print('DB data disk',vol,'| size GiB',v['Size'],'| encrypted',v['Encrypted'])
    snaps=aws('ec2','describe-snapshots','--owner-ids','self','--filters','Name=volume-id,Values='+vol)['Snapshots']
    for s in sorted(snaps,key=lambda s:s['StartTime'],reverse=True)[:5]:
        tag=next((t['Value'] for t in s.get('Tags',[]) if t['Key']=='aws:dlm:lifecycle-policy-id'),'no DLM tag')
        print(s['SnapshotId'],s['StartTime'],s['State'],tag)
    if any(s['State'] in ['pending','completed'] for s in snaps): return
    print('No completed or pending snapshot on this volume')
    if not create: return
    need(Path('private/current-writer').read_text().strip()=='10.173.22.10','Check current writer')
    db=aws('ec2','describe-instances','--instance-ids','i-0ed1eac2d6a6569ec')['Reservations'][0]['Instances'][0]
    need(db['State']['Name']=='running' and db['PrivateIpAddress']=='10.173.22.10','Check live DB')
    if not ask('SNAPSHOT','Один ручной снимок работающего диска EBS. Возможна плата за хранение. После проверки удали его отдельно.'): return
    tags=[{'ResourceType':'snapshot','Tags':[{'Key':'Project','Value':p},{'Key':'Name','Value':p+'-manual-proof'}]}]
    s=aws('ec2','create-snapshot','--volume-id',vol,'--description',p+' manual DB volume evidence','--tag-specifications',json.dumps(tags))
    print('MANUAL EBS |',s['SnapshotId'],s['StartTime'],s['State'],'| not DLM')
    Path(out,'manual-id.txt').write_text(s['SnapshotId']+'\n')
    for _ in range(18):
        time.sleep(10)
        r=aws('ec2','describe-snapshots','--snapshot-ids',s['SnapshotId'])['Snapshots'][0]
        if r['State']!='pending': break
    print('Manual snapshot',r['SnapshotId'],r['VolumeId'],r['StartTime'],r['State'])
    if r['State']=='pending': print('Later: bash CSS4005-Proof.sh check')
def signed():
    flags=opts()
    api=url+'/api/items'
    rows=json.loads(run(flags+[api+'?limit=100']))
    rid=next((int(r['id']) for r in rows if r.get('attachment_name')),None)
    if not rid:
        if not ask('FILE','Создать одну тестовую запись и маленькое текстовое вложение? Они останутся в PostgreSQL и S3.'): return
        tag='proof-'+uuid.uuid4().hex[:12]
        r=json.loads(run(flags+['-H','Content-Type: application/json','-d',json.dumps({'title':tag}),api]))
        rid=int(r['id'])
        print('Test item ID',rid)
        run(flags+['-F','file=@-;filename=proof.txt;type=text/plain',api+'/'+str(rid)+'/attachment'],tag.encode())
    raw=run(flags+['-o','/dev/null','-w','%{http_code} %{redirect_url}',api+'/'+str(rid)+'/attachment']).decode()
    status,link=raw.split(' ',1)
    u=up.urlsplit(link)
    need(status=='307' and u.scheme=='https' and u.hostname in [bucket+'.s3.amazonaws.com',bucket+'.s3.us-east-1.amazonaws.com','s3.amazonaws.com','s3.us-east-1.amazonaws.com'] and not any(c in link for c in ['"','\n','\r',chr(92)]),'Unexpected S3 redirect')
    q={k.lower():v[0] for k,v in up.parse_qs(u.query).items()}
    ttl=int(q['x-amz-expires']) if 'x-amz-expires' in q else int(q['expires'])-int(time.time())
    need(0<ttl<=90,'Check TTL')
    def fetch():
        return run(['curl','-sS','--max-time','15','-o','/dev/null','-w','%{http_code}','-K','-'],('url = "'+link+'"\n').encode()).decode()
    first=fetch()
    print('Item',rid,'| redirect 307 | TTL',ttl,'s | before expiry HTTP',first)
    need(first=='200','Initial download failed')
    print('Waiting for the same signed URL to expire...')
    time.sleep(ttl+6)
    last=fetch()
    print('After expiry HTTP',last)
    need(last=='403','Expiry not confirmed')
    print('PRESIGNED URL OK | 200 -> 403')
def git():
    print('Branch',run(['git','branch','--show-current']).decode().strip())
    for f in sorted(Path('.').glob('*.sh')):
        other=Path('scripts')/f.name
        if other.exists(): print(f.name,'root vs scripts/:','identical' if f.read_bytes()==other.read_bytes() else 'DIFFERENT')
    print(run(['git','diff','--stat','HEAD','--','terraform/modules/database/main.tf','terraform/modules/identity/main.tf']).decode())
    print('Exit codes and file names only. No staging or push.')
mode=sys.argv[1]
need(mode in ['check','all'],'Use check or all')
failed=[]
steps=[('21 SNS & BUDGET',mail),('22 TLS',tls),('23 EBS',lambda:ebs(mode=='all')),('GIT',git)]
if mode=='all': steps.append(('24 S3',signed))
for label,fn in steps:
    print('\n===',label,'|',p,'===')
    try: fn()
    except Exception as e:
        failed.append(label)
        print('CHECK:',str(e) if type(e)==ValueError else type(e).__name__)
print('Evidence:',out+'/results.txt')
if failed: print('Review:',', '.join(failed));sys.exit(1)
PY
