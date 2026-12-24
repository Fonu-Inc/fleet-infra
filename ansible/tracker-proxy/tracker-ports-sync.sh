#!/usr/bin/env bash
# Renders the nginx stream listeners for the active tracker ports and keeps ufw
# open for exactly those ports. On any failure the running config is left alone.
set -euo pipefail

ENV_FILE=/etc/truckmoov/tracker-proxy.env
CONF=/etc/nginx/stream.d/tracker-ports.conf
UFW_TAG="truckmoov tracker-proxy"
CA=/etc/truckmoov/internal-ca.crt

# shellcheck source=/dev/null
. "$ENV_FILE"
export KUBECONFIG

log() { echo "tracker-ports-sync: $*"; }

exec 9>/run/tracker-ports-sync.lock
flock -n 9 || { log "another run is in progress"; exit 0; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
chmod 700 "$work"

svc_ip() { kubectl -n "$NAMESPACE" get svc "$1" -o jsonpath='{.spec.clusterIP}'; }
auth_ip=$(svc_ip "$AUTH_SERVICE")
traccar_ip=$(svc_ip "$TRACCAR_SERVICE")
[[ $auth_ip =~ ^[0-9.]+$ && $traccar_ip =~ ^[0-9.]+$ ]] || { log "service addresses not found"; exit 1; }
[[ ${TRACKER_PROXY_TOKEN:-} =~ ^[A-Za-z0-9._~+/=-]{32,}$ ]] || { log "TRACKER_PROXY_TOKEN missing or malformed"; exit 1; }

token=$(kubectl -n "$NAMESPACE" create token "$SERVICE_ACCOUNT" --audience auth --duration 10m)
auth_host=$AUTH_SERVICE.$NAMESPACE.svc.cluster.local
dns_ip=$(kubectl -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
[[ $dns_ip =~ ^[0-9.]+$ ]] || { log "cluster DNS address not found"; exit 1; }
kubectl -n "$NAMESPACE" get secret internal-trust -o jsonpath='{.data.ca\.crt}' | base64 -d > "$work/ca.crt"
[[ -s $work/ca.crt ]] || { log "internal certificate authority not found"; exit 1; }
cmp -s "$work/ca.crt" "$CA" || install -m 0644 "$work/ca.crt" "$CA"
printf 'x-service-token: %s\n' "$token" > "$work/header"
curl -fsS --max-time 15 --cacert "$CA" --resolve "$auth_host:$AUTH_PORT:$auth_ip" -H @"$work/header" \
  "https://$auth_host:$AUTH_PORT/auth/internal/tracker-ports/active" > "$work/active.json"

mapfile -t ports < <(jq -r '.data.ports[]' "$work/active.json" | sort -n -u)
(( ${#ports[@]} > 0 )) || { log "auth returned no ports"; exit 1; }
for p in "${ports[@]}"; do
  if ! [[ $p =~ ^[0-9]+$ ]] || (( p < RANGE_START || p > RANGE_END )); then
    log "port $p is outside $RANGE_START-$RANGE_END"
    exit 1
  fi
done

{
  echo "# Written by tracker-ports-sync every few minutes. Do not edit."
  echo "limit_conn_zone \$binary_remote_addr zone=tracker_per_ip:10m;"
  echo "js_path /etc/nginx/njs/;"
  echo "js_import tracker_proxy.js;"
  echo "js_var \$tracker_imei;"
  echo "js_var \$tracker_auth_url https://$auth_host:$AUTH_PORT/auth/internal/tracker-ports/connections;"
  echo "js_fetch_trusted_certificate $CA;"
  echo "resolver $dns_ip;"
  echo "js_var \$tracker_proxy_token $TRACKER_PROXY_TOKEN;"
  echo "js_fetch_timeout 5s;"
  echo "log_format tracker_proxy '\$time_iso8601 \$server_port \$remote_addr imei=\$tracker_imei \$status \$session_time';"
  echo "upstream traccar_gt06 { server $traccar_ip:$TRACCAR_PORT; }"
  echo "server {"
  for p in "${ports[@]}"; do echo "    listen $p;"; done
  echo "    preread_timeout 5s;"
  echo "    js_preread tracker_proxy.preread;"
  echo "    js_filter tracker_proxy.report;"
  echo "    access_log /var/log/nginx/tracker-proxy.log tracker_proxy;"
  echo "    proxy_pass traccar_gt06;"
  echo "    proxy_connect_timeout ${CONNECT_TIMEOUT};"
  echo "    proxy_timeout ${IDLE_TIMEOUT};"
  echo "    limit_conn tracker_per_ip ${PER_IP_LIMIT};"
  echo "    limit_conn_log_level warn;"
  echo "}"
} > "$work/tracker-ports.conf"

if ! cmp -s "$work/tracker-ports.conf" "$CONF"; then
  [[ -f $CONF ]] && cp -p "$CONF" "$work/previous.conf"
  install -m 0600 "$work/tracker-ports.conf" "$CONF"
  if ! nginx -t -q; then
    if [[ -f $work/previous.conf ]]; then install -m 0600 "$work/previous.conf" "$CONF"; else rm -f "$CONF"; fi
    log "nginx -t failed; kept the previous config"
    exit 1
  fi
  systemctl reload nginx
  log "listening on ${ports[*]}"
fi

if [[ ${MANAGE_UFW:-true} == true ]] && ufw status | grep -q '^Status: active'; then
  mapfile -t open < <(ufw status | grep "# $UFW_TAG" | grep -v '(v6)' | grep -oE '^[0-9]+' | sort -n -u)
  for p in "${ports[@]}"; do
    printf '%s\n' "${open[@]}" | grep -qx "$p" || ufw allow proto tcp from any to any port "$p" comment "$UFW_TAG" >/dev/null
  done
  for p in "${open[@]}"; do
    printf '%s\n' "${ports[@]}" | grep -qx "$p" || ufw delete allow proto tcp from any to any port "$p" >/dev/null
  done
fi
