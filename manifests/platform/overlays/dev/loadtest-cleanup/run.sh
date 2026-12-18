#!/bin/sh
# One-off: removes the k6 load-test trackers and vehicles from dev.
set -eu
until pg_isready -q -h "$POSTGRES_HOST" -p "$POSTGRES_PORT"; do sleep 3; done
until pg_isready -q -h "$TIMESCALE_HOST" -p "$TIMESCALE_PORT"; do sleep 3; done
echo "== fleet on $POSTGRES_DB"
PGPASSWORD="$POSTGRES_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/fleet.sql
echo "== telemetry on $TIMESCALE_DB"
PGPASSWORD="$TIMESCALE_ADMIN_PASSWORD" psql -X -q -v ON_ERROR_STOP=1 -h "$TIMESCALE_HOST" -p "$TIMESCALE_PORT" -U "$TIMESCALE_ADMIN_USER" -d "$TIMESCALE_DB" -f /sql/telemetry.sql
echo "== done"
