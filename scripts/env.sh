set -euo pipefail
umask 077
cd "$(git rev-parse --show-toplevel)"
export AWS_CONFIG_FILE="$HOME/.aws/cloud-final/config" AWS_SHARED_CREDENTIALS_FILE="$HOME/.aws/cloud-final/credentials"
export AWS_PROFILE=cloud-terraform AWS_REGION=us-east-1 AWS_DEFAULT_REGION=us-east-1 AWS_PAGER=""
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
T=terraform/environments/dev
P=$(awk '$1=="resource_prefix" {gsub(/"/,"",$3); print $3}' "$T/terraform.tfvars")
[[ "$P" =~ ^ci-[a-z0-9-]+$ ]]
mkdir -p private docs/evidence
export KUBECONFIG="$PWD/private/config"
tf(){ terraform -chdir="$T" "$@"; }
platform(){ tf output -json platform | jq -er "$1"; }
check_account(){
 account=$(aws sts get-caller-identity --query Account --output text)
 [[ "$account" = "$(cat private/account)" ]] || { echo "Check AWS account"; exit 1; }
}
