#!/bin/bash
source "$(dirname "$0")/env.sh"
aws sts get-caller-identity --query Arn --output text
read -rp "Enter the 12 digit account ID to confirm the target: " id
[[ "$id" =~ ^[0-9]{12}$ ]]
if [ -e private/account ]; then check_account; else
 [[ "$(aws sts get-caller-identity --query Account --output text)" = "$id" ]]
 echo "$id" >private/account
fi
[[ "$id" = "$(cat private/account)" ]]
read -rp "Budget and SNS email: " email
[[ "$email" == *@*.* ]]
printf '%s\n' "$email" >private/email
if [ ! -s private/cert-arn ]; then
 read -rp "Existing ACM ARN or type DEMO to import a self-signed certificate: " cert
 if [ "$cert" = DEMO ]; then
 openssl req -x509 -newkey rsa:2048 -nodes -days 14 -subj "/CN=mentors.invalid" -keyout private/tls.key -out private/cert.pem
 cert=$(aws acm import-certificate --certificate fileb://private/cert.pem --private-key fileb://private/tls.key --tags Key=Project,Value="$P" --query CertificateArn --output text)
 fi
 [[ "$cert" == "arn:aws:acm:us-east-1:$id:certificate/"* ]]
 aws acm describe-certificate --certificate-arn "$cert" --query Certificate.Status
 echo "$cert" >private/cert-arn
fi
for key in db/admin db/app_rw db/app_ro db/replicator app/key; do
 name="/$P/$key"
 if aws ssm get-parameter --name "$name" --query Parameter.Name --output text >/dev/null 2>private/lookup.log; then
 echo "Preserved $name"
 else
 grep -q ParameterNotFound private/lookup.log || { cat private/lookup.log; exit 1; }
 python3 -c 'import secrets,json,sys; print(json.dumps(dict(Name=sys.argv[1],Value="Ab9!"+secrets.token_hex(22),Type="SecureString",Tier="Standard")))' "$name" |
 aws ssm put-parameter --cli-input-json file:///dev/stdin --no-overwrite
 echo "$name" >>private/created-parameters
 fi
done
