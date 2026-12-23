# appdb (dev Postgres)

Postgres 16 with PostGIS, running in the dev cluster (`manifests/platform/overlays/dev/appdb`). It holds `dev_truckmoov`, `traccar` and `iot_logger`. It uses the same logins and passwords as the Vancouver database, from `truckmoov-platform-secrets`; `postgres` has the same password as the admin login.

There is one copy on one server: if the server is lost, everything since the last backup is lost.

## Backups

`appdb-backup` runs at 01:00 UTC. It writes every database and login, encrypted with `SECRET_ENCRYPTION_KEY`, to `backups/appdb/<date>/` in the private Wasabi bucket and keeps 14 days. Without that key the backups cannot be read; if it is ever changed, keep the old value for 14 days.

Take one now:

```bash
kubectl -n truckmoov create job appdb-backup-manual --from=cronjob/appdb-backup
```

## Restore

1. Download and decrypt. Set `BUCKET`, `BACKUP_KEY` and rclone's `RCLONE_CONFIG_STORE_*` variables as in `backup-cronjob.yaml`, then:

   ```bash
   export RCLONE_CONFIG_BACKUP_TYPE=crypt RCLONE_CONFIG_BACKUP_REMOTE="store:$BUCKET/backups/appdb"
   export RCLONE_CONFIG_BACKUP_FILENAME_ENCRYPTION=off RCLONE_CONFIG_BACKUP_DIRECTORY_NAME_ENCRYPTION=false
   export RCLONE_CONFIG_BACKUP_PASSWORD=$(printf %s "$BACKUP_KEY" | rclone obscure -)
   rclone lsf backup: --dirs-only
   rclone copy backup:<date> ./restore
   ```

2. On an empty server, create the logins and then the databases, as `postgres`:

   ```bash
   cd restore && psql -d postgres -f logins.sql
   for f in *.dump; do pg_restore --create --exit-on-error -d postgres "$f"; done
   ```

To restore one database on a running server, stop the services that use it, `DROP DATABASE` it, and run only its `pg_restore`.

## Copy from Vancouver

`appdb-copy` is suspended and never runs by itself. Each run replaces appdb's three databases with a fresh copy and compares tables, row counts, owners, permissions, constraints and sequences:

```bash
kubectl -n truckmoov create job appdb-copy-1 --from=cronjob/appdb-copy
```

Row counts differ if services are writing to Vancouver during the copy. Do not push to this repo while it runs: every sync starts `db-access`, which locks the same tables, and the copy then stops before changing anything. Remove the job from the repo once the services have moved.
