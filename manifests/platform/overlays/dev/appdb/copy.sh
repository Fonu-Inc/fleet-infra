#!/bin/bash
# Replaces appdb's databases with a fresh copy of the Vancouver ones, then
# compares them. Dropping a database fails while anything is connected to it, so
# this cannot replace one that is in use. Logins keep their current passwords.
set -euo pipefail
umask 077
[ "$SOURCE_HOST" != appdb ] || { echo "the source is appdb itself" >&2; exit 1; }
DBS="dev_truckmoov traccar iot_logger"
start=$SECONDS
lap() { echo "[$((SECONDS - start))s] $*"; }
src() { PGPASSWORD=$SOURCE_PASSWORD PGHOST=$SOURCE_HOST PGPORT=$SOURCE_PORT PGUSER=$SOURCE_USER \
  PGOPTIONS="-c default_transaction_read_only=on" "$@"; }
dst() { PGPASSWORD=$SOURCE_PASSWORD PGHOST=appdb PGPORT=5432 PGUSER=postgres \
  PGOPTIONS="-c synchronous_commit=off" "$@"; }

export SOURCE_PASSWORD AUTH_PASSWORD FLEET_PASSWORD DISPATCH_PASSWORD NOTIFICATION_PASSWORD TRACCAR_PASSWORD
dst psql -X -q -v ON_ERROR_STOP=1 -d postgres <<'SQL'
SET client_min_messages = warning;
\getenv admin SOURCE_PASSWORD
\getenv auth AUTH_PASSWORD
\getenv fleet FLEET_PASSWORD
\getenv dispatch DISPATCH_PASSWORD
\getenv notification NOTIFICATION_PASSWORD
\getenv traccar TRACCAR_PASSWORD
SELECT format('CREATE ROLE %I', r) FROM unnest(ARRAY['dev_truckmoovdb', 'svc_auth', 'svc_fleet',
  'svc_dispatch', 'svc_notification', 'svc_traccar']) r
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) \gexec
ALTER ROLE dev_truckmoovdb LOGIN CREATEDB CREATEROLE PASSWORD :'admin';
ALTER ROLE svc_auth LOGIN PASSWORD :'auth';
ALTER ROLE svc_fleet LOGIN PASSWORD :'fleet';
ALTER ROLE svc_dispatch LOGIN PASSWORD :'dispatch';
ALTER ROLE svc_notification LOGIN PASSWORD :'notification';
ALTER ROLE svc_traccar LOGIN PASSWORD :'traccar';
GRANT svc_auth, svc_fleet, svc_dispatch, svc_notification, svc_traccar TO dev_truckmoovdb WITH ADMIN OPTION;
SQL
lap "logins ready"

pids=()
for db in $DBS; do
  # The console never shipped; its migration table stays behind.
  src pg_dump -Fd -j 4 -d "$db" -T public.mikro_migrations_console -f "/work/$db" &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done
lap "copied out: $(du -sh /work | cut -f1)"

for db in $DBS; do
  dst psql -X -q -v ON_ERROR_STOP=1 -d postgres -c "SET client_min_messages = warning" -c "DROP DATABASE IF EXISTS $db"
  # --create carries over the database's owner, encoding and access rules.
  dst pg_restore --create --exit-on-error -d postgres --section=pre-data "/work/$db"
  dst pg_restore --exit-on-error -j 4 -d "$db" --section=data --section=post-data "/work/$db"
  dst psql -X -q -d "$db" -c "ANALYZE"
  lap "restored $db"
done

# One line per fact, so a plain diff names what differs.
cat > /work/facts.sql <<'SQL'
SELECT 'rows ' || c.relname || ' ' || (xpath('/row/n/text()', query_to_xml(format(
  'SELECT count(*) AS n FROM %I.%I', n.nspname, c.relname), false, true, '')))[1]
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind = 'r' AND c.relname <> 'mikro_migrations_console';
SELECT 'object ' || c.relkind::text || ' ' || c.relname || ' owner=' || pg_get_userbyid(c.relowner) || ' acl=' ||
  coalesce((SELECT string_agg(a::text, ',' ORDER BY a::text) 
  FROM unnest(coalesce(c.relacl, acldefault(CASE c.relkind WHEN 'S' THEN 's' ELSE 'r' END::"char", c.relowner))) a), '')
FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm', 'S', 'i')
  AND c.relname NOT LIKE 'mikro_migrations_console%';
SELECT 'column ' || attrelid::regclass || '.' || attname || ' ' || format_type(atttypid, atttypmod) ||
  ' notnull=' || attnotnull || ' acl=' || coalesce(attacl::text, '')
FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p') AND attnum > 0 AND NOT attisdropped
  AND c.relname <> 'mikro_migrations_console';
SELECT 'constraint ' || conrelid::regclass || ' ' || conname || ' ' ||
  -- Postgres rewrites casts and brackets in checks when a dump is loaded; the rule is the same.
  regexp_replace(pg_get_constraintdef(oid), '::(text|character varying)(\[\])?|[()]', '', 'g')
FROM pg_constraint WHERE connamespace = 'public'::regnamespace AND conrelid::regclass::text <> 'mikro_migrations_console';
SELECT 'sequence ' || sequencename || ' ' || coalesce(last_value::text, 'unused') FROM pg_sequences
WHERE schemaname = 'public' AND sequencename NOT LIKE 'mikro_migrations_console%';
SELECT 'trigger ' || tgrelid::regclass || ' ' || tgname FROM pg_trigger WHERE NOT tgisinternal;
SQL
failed=0
for db in $DBS; do
  src psql -XAt -v ON_ERROR_STOP=1 -d "$db" -f /work/facts.sql | LC_ALL=C sort > "/work/$db.source" &
  dst psql -XAt -v ON_ERROR_STOP=1 -d "$db" -f /work/facts.sql | LC_ALL=C sort > "/work/$db.copy"
  wait $!
  if diff "/work/$db.source" "/work/$db.copy" > "/work/$db.diff"; then
    lap "$db matches: $(grep -c '^rows' "/work/$db.copy") tables, $(wc -l < "/work/$db.copy") facts"
  else
    lap "$db differs in $(grep -c '^[<>]' "/work/$db.diff") lines (< source, > copy)"
    head -40 "/work/$db.diff"
    failed=1
  fi
done
dst psql -XAtq -d postgres -c "CHECKPOINT"
lap "finished"
exit $failed
