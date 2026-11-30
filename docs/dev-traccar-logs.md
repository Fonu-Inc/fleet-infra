# Dev Traccar device logs

Traccar writes device connections, protocol messages and decode/forwarding
diagnostics to `/opt/traccar/logs/tracker-server.log`. The dev overlay adds
a read-only sidecar that follows this file across rotation and writes to its
own stdout. Promtail already collects that stdout; no collector restart,
change in log level, or new public endpoint is needed.

## View the stream

Open [Traccar Device Logs](https://dev-api.truckmoov.com/grafana/d/truckmoov-traccar-device-logs/traccar-device-logs)
under **Dashboards → Truckmoov**. The dashboard opens on the last hour and
refreshes every 30 seconds. Use the dropdown for GT06 or warnings and errors,
or enter a plain IMEI, connection ID, or text in **Search logs**. Not every
packet includes an IMEI.

The existing `container="traccar"` stream remains available for startup
output. Access needs a signed-in Grafana account. Logs can contain IMEIs,
raw packets and locations; do not share unredacted exports.

## Verify after syncing dev

Traccar is a single-replica, Recreate deployment. Adding or removing the
sidecar replaces the pod and briefly interrupts dev tracker connections.
The old pod's local log files are ephemeral and are not backfilled to Loki.
Grafana also restarts when its versioned dashboard bundle changes so it can
load the file automatically.

```sh
kubectl -n truckmoov rollout status deployment/traccar --timeout=5m
kubectl -n truckmoov logs deployment/traccar -c traccar-device-logs --since=10m
```

Check startup log lines in the new stream, then send a fresh tracker report
and compare its server receipt time to the corresponding LogQL results. If
the stream is missing, check the sidecar output first and then Promtail.
