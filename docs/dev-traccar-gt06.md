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

## Rollback

Close the external 5023 allowance first. Roll Cilium back to the recorded Helm
revision; wait for it to be healthy and recycle affected pods in a controlled
order. Verify policy and confirm that the 5023 forwarding and external access
are gone. There is no HAProxy or host-network pod to remove.
