#!/usr/bin/env bash
# One-time ArgoCD bootstrap. Run from the k3s host with kubectl access.
set -euo pipefail

# Pinned upstream versions (bump deliberately, never float).
ARGOCD_VERSION="v3.5.1"
RELOADER_VERSION="v1.4.21"

# 1. Install ArgoCD
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"

# 2. Install Reloader (handles ConfigMap-triggered pod restarts for platform services)
kubectl apply -f "https://raw.githubusercontent.com/stakater/Reloader/${RELOADER_VERSION}/deployments/kubernetes/reloader.yaml"

# 3. Expose ArgoCD via Kong
kubectl apply -f "$(dirname "$0")/argocd-kong-ingress.yaml"

# 3b. Configure notifications (ntfy push on sync failed / health degraded / deployed)
kubectl apply -f "$(dirname "$0")/argocd-notifications-cm.yaml"

# 3c. App-of-apps root: from here on, ArgoCD watches the apps/ directory
# itself. Registering a new service is just "commit apps/<service>.yaml" —
# no further kubectl apply, ever. This is the last manual Application apply
# this script (or anyone) should need to run.
kubectl apply -f "$(dirname "$0")/root-app.yaml"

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
echo "  3. Done — root-app.yaml (applied above) auto-discovers every Application"
echo "     manifest under apps/. New services never need a manual kubectl apply:"
echo "     just commit apps/<service>.yaml and ArgoCD picks it up on its own."
