#!/usr/bin/env bash
# One-time ArgoCD bootstrap. Run on the cluster host with kubectl access, after
# the cluster, Cilium and storage are up (see bootstrap/k8s/README.md).
# Needs GITOPS_REPO_TOKEN: a GitHub token with read access to truckmoov-gitops.
set -euo pipefail

: "${GITOPS_REPO_TOKEN:?set GITOPS_REPO_TOKEN to a GitHub token that can read truckmoov-gitops}"

HERE="$(dirname "$0")"

# Pinned upstream versions (bump deliberately, never float).
ARGOCD_VERSION="v3.5.1"
RELOADER_VERSION="v1.4.21"

# 1. Install ArgoCD
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml"

# 1b. Plain HTTP behind the host nginx, which holds the TLS certificate and
# reaches ArgoCD on the loopback-only NodePort.
kubectl -n argocd patch configmap argocd-cmd-params-cm --type merge -p '{"data":{"server.insecure":"true"}}'
kubectl apply -f "$HERE/argocd-nodeport.yaml"
kubectl -n argocd rollout restart deployment argocd-server

# 1c. Read access to this repo
kubectl -n argocd create secret generic gitops-repo \
  --from-literal=type=git \
  --from-literal=url=https://github.com/Fonu-Inc/truckmoov-gitops \
  --from-literal=username=x-access-token \
  --from-literal=password="$GITOPS_REPO_TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n argocd label secret gitops-repo argocd.argoproj.io/secret-type=repository --overwrite

# 2. Install Reloader (handles ConfigMap-triggered pod restarts for platform services)
kubectl apply -f "https://raw.githubusercontent.com/stakater/Reloader/${RELOADER_VERSION}/deployments/kubernetes/reloader.yaml"

# 3. Doppler service tokens, read by the operator that ArgoCD installs from apps/doppler-operator.yaml
"$HERE/doppler-tokens.sh"

# 3a. Expose ArgoCD via Kong
kubectl apply -f "$HERE/argocd-kong-ingress.yaml"

# 3b. Configure notifications (ntfy push on sync failed / health degraded / deployed)
kubectl apply -f "$HERE/argocd-notifications-cm.yaml"

# 3c. App-of-apps root: from here on, ArgoCD watches the apps/ directory
# itself. Registering a new service is just "commit apps/<service>.yaml" —
# no further kubectl apply, ever. This is the last manual Application apply
# this script (or anyone) should need to run.
kubectl apply -f "$HERE/root-app.yaml"

# 4. Print initial admin password
echo ""
echo "ArgoCD initial admin password:"
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
echo ""
echo ""
echo "ArgoCD answers on 127.0.0.1:30080 (the host nginx forwards argocd.truckmoov.com there)."
echo "Login with user: admin"
echo ""
echo "Done: root-app.yaml auto-discovers every Application manifest under apps/."
echo "The image pull secret comes from Doppler (ghcr-pull-secret-doppler); imagepullsecret.sh is not needed."
