# Dev GT06 ingress via Cilium Portmap

The dev overlay leaves Traccar on the pod network and keeps only its existing
GT06 hostPort (TCP 5023). TCP 5027 and 5055 remain container ports but are not
published to the node. The Traccar HTTP service stays internal at TCP 8082.

## Existing dev cluster: plan a maintenance window

1. Keep inbound traffic to the tracker ports blocked during this change. Use
   the dev kubeconfig, confirm the Cilium release and current chart version
   (`helm list -n kube-system`), and save the current Helm revision. Audit all
   pods for declared host ports, and confirm the trusted executable
   `/opt/cni/bin/portmap` exists on every dev node where workloads can run.
2. Sync the dev Traccar overlay first and verify its running pod advertises only
   the 5023 hostPort. This step recreates Traccar; the other protocol ports must
   not be present as hostPorts when the new chain is activated.
3. Upgrade the existing Cilium release in place, using the same installed chart
   version and its existing settings. Do not change kube-proxy replacement:
   ```sh
   helm upgrade cilium cilium --repo https://helm.cilium.io \
     --namespace kube-system --version <installed-chart-version> --reuse-values \
     -f bootstrap/k8s/cilium-dev-portmap-values.yaml --wait --timeout 10m
   ```
4. Confirm the Cilium DaemonSet is ready and the generated CNI list on every dev
   node has Cilium followed by Portmap with the portMappings capability.
   Recreate existing non-host-network workloads in a controlled rollout so
   they attach through the new chain. Cilium documents that policy enforcement
   does not apply to old pods until they are recreated. Verify policy behavior
   and service health before opening external access. Do not indiscriminately
   delete all pods at once. Verify the replacement Traccar pod is ready and
   the node has a Portmap rule for TCP 5023. A host socket in `ss` is not
   expected: Portmap forwards via DNAT.
5. Add or confirm **only** the approved dev TCP 5023 access (currently ANY source; see Known exposure below) in the provider
   firewall and the node's forwarded-traffic policy. Portmap DNATs traffic
   before filtering, so check the forwarded path to the pod; an INPUT-only UFW
   rule is not sufficient. Check rule ordering so Portmap cannot circumvent the
   intended allowlist. Where possible, restrict to the tracker SIM's egress
   range. Verify that allowed sources can reach 5023 and disallowed sources
   cannot. Keep 5027 and 5055 blocked. Only then configure the tracker.
   A TCP connection is not a received heartbeat; confirm a real report in
   Traccar.

For a fresh dev bootstrap only, use `-e cilium_dev_portmap=true` with the
existing server playbook after placing the binary on each node. The default
bootstrap, local clusters and non-dev overlays remain unchanged.

## Known exposure (TODO: lock down before leaving dev)

TCP 5023 is currently allowed from **any source** on the dev node (a ufw
`route allow` for 5023/tcp, see `ansible/server.yml`). This is a deliberate dev
trade-off: the tracker fleet is growing and the SIM egress ranges are not
fixed, so a CIDR allowlist is not practical yet. Consequences: the port is
reachable by internet scanners, and GT06 has no authentication beyond the
device IMEI, so unknown devices can attempt to register.

Lock it down before this pattern is used outside dev. Options, in order of
preference:

1. Put the node on Tailscale and restrict 5023 to the tailnet (replace the
   `route allow ... from any` rule with `from <tailscale CIDR>` / the
   `tailscale0` interface), if trackers can reach the node that way.
2. Allow only the SIM/APN egress CIDRs of the trackers' carrier.
3. Keep it open, but disable Traccar's automatic device registration so only
   pre-registered IMEIs are accepted, and rate-limit the port.

To remove the exposure now: `ufw route delete allow proto tcp from any to any port 5023`.
The tracker port proxy (below) replaces it with a rotating enrolment port and
fixed pool ports; its cut-over removes this rule.

## Tracker port proxy (rotating enrolment port)

Installers never get a permanent port. They set the tracker to a short-lived
**enrolment port** by SMS at fitting; when the device check first runs, the
platform moves the tracker over GPRS to its permanent **pool port**. An
enrolment port copied off an installer's phone stops working once it rotates
out.

How it fits together:

- The platform (auth) keeps the settings in `tracker_port_settings`: range
  5100-5131, pool ports 5100-5103, the current and previous enrolment port,
  rotation every 24 h, 2 h grace for the previous one. Every 5 minutes it picks
  a new random enrolment port (outside the pool) once the interval has passed.
  Staff see and rotate it at `GET /auth/system/tracker-ports` and
  `POST /auth/system/tracker-ports/rotate`.
- Each tracker gets the least-used pool port (`tracker_pool_assignments`) the
  first time its device check runs. With `TRACKER_PROXY_ENABLED=true` on auth,
  the installer's `{server_port}` is the enrolment port, the check expects the
  pool port, and its automatic correction sends `SERVER,...,<pool port>,0#`.
  A tracker read back on an enrolment port counts as still enrolling, not as a
  wrong port. Both ports stay masked in every installer response.
- The host nginx `stream` block listens only on the active set (pool ports,
  current enrolment port, previous one during its grace) and forwards to
  Traccar's GT06 listener, at most `tracker_proxy_per_ip_limit` (3) open
  connections per source address and a 5 s connect timeout.
  `/usr/local/sbin/tracker-ports-sync` (systemd timer, every 5 minutes) reads
  the set from `GET /auth/internal/tracker-ports/active`, renders
  `/etc/nginx/stream.d/tracker-ports.conf`, runs `nginx -t` and reloads only on
  a change (a reload keeps open tracker connections), and keeps ufw INPUT rules
  (comment `truckmoov tracker-proxy`) open for exactly those ports. nginx
  terminates the connection, so these are INPUT rules, not `route` rules.
- Connection reports: an njs script (`/etc/nginx/njs/tracker_proxy.js`, from
  `ansible/tracker-proxy/tracker_proxy.js`) reads the IMEI from each tracker's
  GT06 login packet in the preread phase (bytes are forwarded unchanged; only
  the first packet is waited for, at most 5 s) and, once proxying, posts
  `{imei, port, at}` to `POST /auth/internal/tracker-ports/connections` with the
  `X-Tracker-Proxy-Token` header. That report is what proves a tracker moved to
  its pool port. A failed report is only logged (nginx error log,
  `tracker-proxy: report`). Each session is also logged at close in
  `/var/log/nginx/tracker-proxy.log` as `<time> <port> <source> imei=<imei> ...`.

Choices:

- **Upstream: the `traccar-gt06` ClusterIP service**
  (`manifests/platform/overlays/dev/tracker-proxy.yaml`), resolved by the
  script on every run. `127.0.0.1:5023` is avoided because Portmap's hostPort
  DNAT is not guaranteed to apply to locally generated loopback traffic, and a
  NodePort is avoided because it would publish another tracker port on the
  node's public address. Host-to-ClusterIP traffic is DNATed by kube-proxy in
  OUTPUT and leaves for the pod network (10.42.0.0/16), which the existing ufw
  "node to pods" rule allows; `traccar-ingress` already admits 5023 from any
  source.
- **Auth for the internal endpoint: a Kubernetes service-account token**, the
  same mechanism every internal route uses. The script runs as root with
  `/etc/kubernetes/admin.conf` and mints a 10-minute token for the
  `tracker-proxy` service account (`kubectl create token --audience auth`).
  The sync itself needs no static key; `/etc/truckmoov/tracker-proxy.env` (0600,
  root) holds names, ports, limits and the proxy token. Kong blocks
  `/auth/internal`, so the script and nginx call the `auth-service` ClusterIP
  directly. nginx cannot mint service-account tokens, so its connection reports
  carry a shared `TRACKER_PROXY_TOKEN` instead: Doppler `stg_auth` for auth,
  exported before the playbook runs for the host. The rendered
  `tracker-ports.conf` holds it too, so it is written 0600.
- **Source address:** Traccar sees the node, not the tracker, for proxied
  connections. Traccar's device listeners do not accept the PROXY protocol (no
  such option in its configuration reference, no HAProxy decoder in its
  pipeline; checked on the current master, not the 6.14 tag). Use the nginx
  error log for per-source refusals (`limiting connections by zone
  "tracker_per_ip"`).
- **Per-source limit:** carriers put many SIMs behind a few public addresses
  (CGNAT). Watch the nginx error log for refusals after cut-over and raise the
  limit with `-e tracker_proxy_per_ip_limit=<n>` if real trackers are refused.

### Cut-over

Nothing changes for trackers until step 4; 5023 stays open until step 7.

1. Deploy the platform change (auth migration creates and seeds
   `tracker_port_settings`) and let ArgoCD sync this repo (the `traccar-gt06`
   service, the `tracker-proxy` service account, the db-access ownership list).
   Keep `TRACKER_PROXY_ENABLED: "false"` in `manifests/auth/configmap.yaml`.
2. If the Contabo firewall filters inbound traffic, allow TCP 5100-5131 there.
3. On the server as root, from a checkout of this repo at `main`:
   ```sh
    export TRACKER_PROXY_TOKEN=...   # auth's value from Doppler stg_auth
   ansible-playbook -i localhost, ansible/tracker-proxy-site.yml
   systemctl start tracker-ports-sync.service
   journalctl -u tracker-ports-sync -n 20 --no-pager
   cat /etc/nginx/stream.d/tracker-ports.conf
   ss -ltnp | grep nginx              # the pool and enrolment ports only
   tail /var/log/nginx/tracker-proxy.log   # port, source and IMEI per closed session
   ufw status | grep 'tracker-proxy'  # the same ports
   ```
   From outside the server: `nc -vz 194.5.152.212 5100` connects, a range
   port that is not active (see `GET /auth/system/tracker-ports`) is refused.
   Point one test tracker at a pool port by SMS and confirm a fresh position
   in Traccar.
4. Set `TRACKER_PROXY_ENABLED: "true"` in `manifests/auth/configmap.yaml` and
   sync. `GET /auth/system/tracker-ports` shows `proxyEnabled: true`; new
   installer guides now carry the enrolment port.
5. Move every tracker fitted before the proxy: for each IMEI in Traccar,
   `POST /auth/system/tracker-ports/devices/<imei>/move` with an admin token.
   It assigns the pool port and sends the server setting over GPRS (queued
   until the next report when the tracker is offline). Confirm each tracker
   reconnects and reports.
6. Wait until no tracker connects to 5023 directly: in the Traccar log, GT06
   sessions from an address that is not the node's own are still direct.
   Re-send step 5 for any that remain.
7. Close the direct port:
   ```sh
   ansible-playbook -i localhost, ansible/tracker-proxy-site.yml -e tracker_proxy_close_direct_port=true
   ufw status verbose | grep -i routed   # must be deny (routed)
   ```
   From outside, `nc -vz 194.5.152.212 5023` must fail. When the full server
   playbook runs later, pass `-e tracker_proxy=true -e
   tracker_proxy_close_direct_port=true` so it neither skips the proxy nor
   reopens 5023.

### Rollback

- Installers only (trackers stay where they are): set
  `TRACKER_PROXY_ENABLED: "false"` and sync. Installers get the catalogue port
  again and the check stops moving trackers. Keep the proxy running for
  trackers already on pool ports.
- The whole proxy: reopen 5023 first
  (`ufw route allow proto tcp from any to any port 5023 comment 'dev GT06 trackers: ANY source, TODO lock down'`),
  set `TRACKER_PROXY_ENABLED: "false"`, then send every tracker on a pool port
  `SERVER,1,<TELEMETRY_INGEST_HOST>,5023,0#` from Traccar (Send command,
  custom) and wait until they all report on 5023. Only then:
  ```sh
  systemctl disable --now tracker-ports-sync.timer
  rm /etc/nginx/stream.d/tracker-ports.conf && nginx -t && systemctl reload nginx
  for p in $(ufw status | grep '# truckmoov tracker-proxy' | grep -v '(v6)' | grep -oE '^[0-9]+' | sort -u); do
    ufw delete allow proto tcp from any to any port "$p"
  done
  ```
  The stream block in `/etc/nginx/nginx.conf` (between the `tracker-proxy
  stream` markers) can stay; ansible left a dated backup next to it.

## Rollback

Close the external 5023 allowance first. Roll Cilium back to the recorded Helm
revision; wait for it to be healthy and recycle affected pods in a controlled
order. Verify policy and confirm that the 5023 forwarding and external access
are gone. There is no HAProxy or host-network pod to remove.
