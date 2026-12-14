#!/bin/bash
source "$(dirname "$0")/env.sh"
account=$(aws sts get-caller-identity --query Account --output text)
export TF_VAR_email=preview@example.invalid
export TF_VAR_repository="$(git remote get-url origin|sed -E 's|^.*github.com[:/]||;s|\.git$||')"
export TF_VAR_certificate_arn="arn:aws:acm:us-east-1:$account:certificate/00000000-0000-0000-0000-000000000000"
echo 'Preview only. Placeholder certificate and email. NO saved plan.'
tf plan -input=false -no-color |tail -28
