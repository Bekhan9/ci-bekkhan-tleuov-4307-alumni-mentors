#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
export TF_VAR_email="$(cat private/email)"
export TF_VAR_repository="$(git remote get-url origin |sed -E 's|^.*github.com[:/]||;s|\.git$||')"
[[ "$TF_VAR_repository" =~ ^[a-zA-Z0-9_.-]+/ci-bekkhan-tleuov-4307-alumni-mentors$ ]]
export TF_VAR_certificate_arn="$(cat private/cert-arn)"
arn="arn:aws:iam::$account:oidc-provider/token.actions.githubusercontent.com"
if aws iam list-open-id-connect-providers --output json |jq -e --arg arn "$arn" '.OpenIDConnectProviderList|any(.Arn==$arn)' >/dev/null; then
 if ! tf state list 2>/dev/null | grep -F 'module.identity.aws_iam_openid_connect_provider.github' >/dev/null; then export TF_VAR_oidc_provider="$arn"; fi
fi
if [ "$#" = 0 ]; then
 tf plan -input=false -out=platform.tfplan
elif [ "$1" = destroy ]; then
 tf plan -destroy -input=false -out=retire.tfplan
else
 exit 1
fi
