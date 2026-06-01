#!/usr/bin/env bash
# One-time ArgoCD bootstrap. Run from the k3s host with kubectl access.
set -euo pipefail

# 1. Install ArgoCD
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

# 2. Install Reloader (handles ConfigMap-triggered pod restarts for platform services)
kubectl apply -f https://raw.githubusercontent.com/stakater/Reloader/master/deployments/kubernetes/reloader.yaml

# 3. Expose ArgoCD via Kong
kubectl apply -f "$(dirname "$0")/argocd-kong-ingress.yaml"

# 3b. Configure notifications (ntfy push on sync failed / health degraded / deployed)
kubectl apply -f "$(dirname "$0")/argocd-notifications-cm.yaml"

# 4. Print initial admin password
echo ""
echo "ArgoCD initial admin password:"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
echo ""
echo ""
echo "Access ArgoCD at: https://<node-ip>/argocd"
echo "Login with user: admin"
echo ""
echo "Next steps:"
echo "  1. Run ./imagepullsecret.sh to create GHCR pull secret"
echo "  2. Configure ArgoCD repo access to truckmoov-gitops (via UI or argocd CLI)"
echo "  3. kubectl apply -f ../apps/ to register all ArgoCD Applications"
