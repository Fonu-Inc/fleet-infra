#!/usr/bin/env bash
# Creates the Doppler service tokens the operator reads, one Kubernetes secret
# per Doppler config. Run where `doppler login` is done and kubectl reaches the
# cluster. Tokens go straight from Doppler into the cluster and are never printed.
set -euo pipefail

NS=doppler-operator-system
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

create() {
  local secret="$1" config="$2"
  doppler configs tokens create "k8s-${config}-$(date +%Y%m%d)" -p truckmoov -c "$config" --plain \
    | tr -d '\n' \
    | kubectl -n "$NS" create secret generic "$secret" --from-file=serviceToken=/dev/stdin --dry-run=client -o yaml \
    | kubectl apply -f -
}

create doppler-token-auth stg_auth
create doppler-token-fleet stg_fleet
create doppler-token-notification stg_notification
create doppler-token-realtime stg_realtime
create doppler-token-tracking stg_tracking
create doppler-token-dispatch stg_dispatch
create doppler-token-platform stg_platform
create doppler-token-secret stg
