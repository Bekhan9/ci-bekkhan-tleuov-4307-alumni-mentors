#!/bin/bash
source "$(dirname "$0")/env.sh"
for tool in git python3 terraform aws; do command -v "$tool"; done
for f in .env private/config archives/back.zip "$T/terraform.tfvars" "$T/network.tfstate" "$T/test.tfplan"; do git check-ignore -q "$f" || { echo "Check .gitignore: $f"; exit 1; }; done
for f in scripts/*.sh terraform/modules/database/bootstrap.sh; do bash -n "$f"; done
terraform fmt -check -recursive terraform
tf init -input=false
tf validate
tf test
aws sts get-caller-identity --query Arn --output text
aws freetier get-account-plan-state --query '[accountPlanType,accountPlanStatus,accountPlanRemainingCredits,accountPlanExpirationDate]' || echo 'Check Free Plan manually'
aws eks list-clusters || echo 'Check EKS permissions'
aws ec2 describe-availability-zones --zone-names us-east-1a us-east-1b --query 'AvailabilityZones[].[ZoneName,State]' --output table
for tool in jq helm kubectl docker gh; do command -v "$tool" || echo "Missing $tool"; done
git status --short
echo 'Checks finished. No apply was run.'
