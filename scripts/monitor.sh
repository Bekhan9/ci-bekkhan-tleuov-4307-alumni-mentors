#!/bin/bash
source "$(dirname "$0")/env.sh"
check_account
aws eks update-kubeconfig --name "$P" --kubeconfig "$KUBECONFIG"
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
helm upgrade --install cloud prometheus-community/kube-prometheus-stack -n monitoring --create-namespace --wait --timeout 10m \
 --set prometheus.prometheusSpec.retention=6h --set alertmanager.enabled=false
kubectl apply -f kubernetes/monitor.yaml
kubectl -n monitoring create configmap mentor-dashboard --from-file=mentors.json=kubernetes/dashboard.json --dry-run=client -o yaml |
 kubectl label --local -f - grafana_dashboard=1 -o yaml |kubectl apply -f -
echo 'Grafana login admin, password on local clipboard'
kubectl -n monitoring get secret cloud-grafana -o jsonpath='{.data.admin-password}' |base64 -D |pbcopy
kubectl -n monitoring port-forward svc/cloud-grafana 3300:80
