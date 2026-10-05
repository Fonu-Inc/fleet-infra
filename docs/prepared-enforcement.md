# Prepared enforcement flips (no live write from this branch)

Gitops ConfigMaps for auth/fleet/notification/tracking/dispatch/realtime now
carry explicit safe defaults:

| Key | ConfigMap value | Flip via Doppler to |
|---|---|---|
| `PERMISSION_ENFORCEMENT` | `log` | `enforce` |
| `PORTAL_ENFORCEMENT` | `log` | `enforce` |
| `ADMIN_TWO_FACTOR` (auth only) | `optional` | `required` |

Doppler `envFrom` secretRef is listed **after** the ConfigMap on Deployments,
so a Doppler value wins when present.

## Flip order

1. `PERMISSION_ENFORCEMENT=enforce` on every deployed service config
   (`stg_auth`, `stg_fleet`, `stg_realtime`, `stg_notification`, `stg_tracking`,
   `stg_dispatch`).
2. Watch would-deny / `missing_permission` / `route_refused` logs.
3. Then `PORTAL_ENFORCEMENT=enforce` on the same configs.
4. Separately, when admin SPA 2FA enrolment/code step is ready:
   `ADMIN_TWO_FACTOR=required` on `stg_auth` only.

## Rollback

Set the Doppler key back to `log` / `optional` (or delete it to fall through
to the ConfigMap `log` / `optional`). No image rebuild.

Console service is out of scope for these keys.
