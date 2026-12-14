#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
[[ "$(platform .cluster)" = "$P" ]]
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG"
kubectl get nodes -L topology.kubernetes.io/zone
registry=$(platform .registry)
bucket=$(platform .bucket)
writer=$(platform .writer)
if [ -s private/current-writer ]; then writer=$(cat private/current-writer); fi
sha=$(git rev-parse HEAD)
if ! aws ecr describe-images --repository-name "$P" --image-ids imageTag="$sha" >/dev/null 2>&1; then
 git diff --quiet HEAD -- app Dockerfile requirements.txt || { echo 'Commit app changes before tagging the image'; exit 1; }
 aws ecr get-login-password |docker login --username AWS --password-stdin "${registry%%/*}"
 docker buildx build --platform linux/amd64 --provenance=false -t "$registry:$sha" --push .
fi
kubectl create namespace mentors --dry-run=client -o yaml |kubectl apply -f -
kubectl -n mentors create configmap mentors --from-literal=APP_NAME="$(platform .app)" --from-literal=APP_OWNER="Tleuov Bekhan" \
 --from-literal=APP_VERSION=1.0.0 --from-literal=PASSWORD_MIN_LENGTH="$(platform .minlength)" \
 --from-literal=DB_URL="postgresql+psycopg://app_rw:\${DB_PASSWORD}@$writer:5432/campus?sslmode=require" \
 --from-literal=STORAGE_BACKEND=s3 --from-literal=BUCKET="$bucket" --from-literal=LOG_FORMAT=json --dry-run=client -o yaml |kubectl apply -f -
aws ssm get-parameters --names "/$P/db/app_rw" "/$P/app/key" --with-decryption --output json |
 jq -e 'if (.Parameters|length)==2 then {apiVersion:"v1",kind:"Secret",metadata:{name:"mentors"},data:(.Parameters |map({key:(if .Name|endswith("app_rw") then "password" else "key" end),value:(.Value|@base64)})|from_entries)} else error("SSM values missing") end' |
 kubectl -n mentors apply --server-side -f -
sed -e "s|IMAGE_URI|$registry:$sha|g" -e "s/BUILD_SHA/$sha/g" -e "s/HPA_TARGET/$(platform .hpa)/g" kubernetes/app.yaml |kubectl -n mentors apply -f -
kubectl -n mentors rollout restart deploy/mentors
kubectl -n mentors rollout status deploy/mentors --timeout=6m
kubectl -n mentors get pod,hpa,svc -o wide
echo "$(platform .url)/readyz"
