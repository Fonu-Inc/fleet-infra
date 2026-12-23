#!/bin/bash
# Dumps the logins and every database, and checks each dump can be read back.
set -euo pipefail
umask 077
out=/work/$(date -u +%Y-%m-%dT%H%MZ)
rm -rf /work/20*
mkdir "$out"
# Without postgres: restoring it would change the new server's own password.
pg_dumpall --globals-only | grep -vE '^(CREATE|ALTER) ROLE postgres[ ;]' > "$out/logins.sql"
dbs=$(psql -d postgres -XAtc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres'")
[ -n "$dbs" ] || { echo "no databases found" >&2; exit 1; }
for db in $dbs; do
  pg_dump -Fc -d "$db" -f "$out/$db.dump"
  pg_restore -l "$out/$db.dump" >/dev/null
  echo "dumped $db: $(stat -c %s "$out/$db.dump") bytes"
done
