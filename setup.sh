#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="practise-lab-cluster"
NAMESPACE="lab-ns"
STATEFULSET="mongo-ss"

# ANSI Colors
BOLD="\033[1m"
CYAN="\033[0;36m"
GREEN="\033[0;32m"
YELLOW="\033[0;33m"
RESET="\033[0m"

step() {
  printf "\n${BOLD}${CYAN}%s${RESET}\n" "$1"
}

info() {
  printf "  ${YELLOW}➜ %s${RESET}\n" "$1"
}

success() {
  printf "\n${BOLD}${GREEN}%s${RESET}\n" "$1"
}

step "1/9 Creating kind cluster '${CLUSTER_NAME}'..."
kind delete cluster --name "${CLUSTER_NAME}" 2>/dev/null || true
kind create cluster --config kind-config.yaml

step "2/9 Building Docker images..."
docker build -t mern-backend:v2 ./backend
docker build -t mern-frontend:v2 ./frontend

step "3/9 Loading images into '${CLUSTER_NAME}'..."
kind load docker-image mern-backend:v2 mern-frontend:v2 --name "${CLUSTER_NAME}"

step "4/9 Creating namespace and changing the context"
kubectl apply -f k8s/namespace.yaml
kubectl config set-context --current --namespace="${NAMESPACE}"

step "5/9 Installing Calico and applying zero-trust network policies..."
kubectl apply -f addons/calico/calico.yaml
kubectl rollout status daemonset/calico-node -n kube-system --timeout=180s
kubectl rollout status deployment/calico-kube-controllers -n kube-system --timeout=180s
kubectl apply -f k8s/network-policies.yaml

step "6/9 Installing Ingress-NGINX controller..."
kubectl apply -f addons/ingress-nginx/deploy.yaml
kubectl patch deployment ingress-nginx-controller -n ingress-nginx \
  --type='json' \
  -p='[{"op": "add", "path": "/spec/template/spec/nodeSelector/ingress-ready", "value": "true"}]'
kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=180s

step "7/9 Installing Metrics Server..."
kubectl apply -f addons/metrics-server/components.yaml
kubectl patch deployment metrics-server -n kube-system \
  --type='json' \
  -p='[{"op": "add", "path": "/spec/template/spec/containers/0/args/-", "value": "--kubelet-insecure-tls"}]'
kubectl rollout status deployment/metrics-server -n kube-system --timeout=90s

step "8/9 Deploying MERN manifests..."
kubectl apply -f k8s/config-secret.yaml
kubectl apply -f k8s/rbac.yaml
kubectl apply -f k8s/mongo.yaml

info "Waiting for all pods in StatefulSet '${STATEFULSET}' to be created and ready..."
kubectl rollout status statefulset/"${STATEFULSET}" -n "${NAMESPACE}" --timeout=300s
kubectl apply -f k8s/mongo-rs-init-job.yaml

info "Waiting for MongoDB ReplicaSet initialization job to complete..."
kubectl wait --for=condition=complete job/mongo-rs-init-job -n "${NAMESPACE}" --timeout=120s

kubectl apply -f k8s/backend.yaml
kubectl apply -f k8s/frontend.yaml
kubectl apply -f k8s/ingress.yaml
kubectl apply -f k8s/hpa.yaml

step "9/9 Waiting for application pods to be ready..."
kubectl wait --for=condition=ready pod -l app=mongo --timeout=90s
kubectl wait --for=condition=ready pod -l app=backend --timeout=90s
kubectl wait --for=condition=ready pod -l app=frontend --timeout=90s

success "Done! Your MERN app is live at: http://localhost"
