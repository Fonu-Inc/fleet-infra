#!/usr/bin/env bash
# Run once on the cluster to create the GHCR imagePullSecret.
# Requires: GHCR_PAT env var (GitHub PAT with read:packages scope)
set -euo pipefail

: "${GHCR_PAT:?GHCR_PAT env var must be set}"
: "${GITHUB_USER:?GITHUB_USER env var must be set}"

kubectl create secret docker-registry ghcr-pull-secret \
  --docker-server=ghcr.io \
  --docker-username="$GITHUB_USER" \
  --docker-password="$GHCR_PAT" \
  --namespace=truckmoov \
  --dry-run=client -o yaml | kubectl apply -f -

echo "ghcr-pull-secret created/updated in namespace truckmoov"
