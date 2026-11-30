# Dev Traccar device logs

Traccar writes device connections, protocol messages and decode/forwarding
diagnostics to `/opt/traccar/logs/tracker-server.log`. The dev overlay adds
a read-only sidecar that follows this file across rotation and writes to its
own stdout. Promtail already collects that stdout; no collector restart,
change in log level, or new public endpoint is needed.

## View the stream

Open [dev Grafana Explore](https://dev-api.truckmoov.com/grafana/explore),
select **Truckmoov Loki**, and run:

```logql
{namespace="truckmoov", container="traccar-device-logs"}
```

For GT06, add `|~ "(?i)gt06"` to find protocol lines. Use a tracker IMEI or
connection ID as a plain text filter if needed; not every packet includes
the IMEI. The existing `container="traccar"` stream remains available for
startup output. Access needs a signed-in Grafana account. Logs can contain
IMEIs, raw packets and locations; do not share unredacted exports.

## Verify after syncing dev

Traccar is a single-replica, Recreate deployment. Adding or removing the
sidecar replaces the pod and briefly interrupts dev tracker connections.
The old pod's local log files are ephemeral and are not backfilled to Loki.

```sh
kubectl -n truckmoov rollout status deployment/traccar --timeout=5m
kubectl -n truckmoov logs deployment/traccar -c traccar-device-logs --since=10m
```

Check startup log lines in the new stream, then send a fresh tracker report
and compare its server receipt time to the corresponding LogQL results. If
the stream is missing, check the sidecar output first and then Promtail.
