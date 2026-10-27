#!/bin/sh
# Applies each database's access script. DB_ACCESS_MODE=report prints every
# statement without running it; enforce runs them.
set -eu

apply=false
[ "${DB_ACCESS_MODE:-report}" = "enforce" ] && apply=true

# run <host> <port> <admin user> <admin password> <database> <script> <psql variables...>
# Each variable is read from the upper-cased environment variable of the same
# name, so no password appears on a command line.
run() {
  host=$1 port=$2 user=$3 password=$4 database=$5 script=$6
  shift 6
  echo "== $script on $database ($DB_ACCESS_MODE)"
  {
    echo '\set ON_ERROR_STOP on'
    echo '\set VERBOSITY terse'
    echo '\o /dev/null'
    echo "SET tm.apply = '$apply';"
    for var in "$@"; do
      echo "\\set $var ''"
      echo "\\getenv $var $(echo "$var" | tr '[:lower:]' '[:upper:]')"
    done
    cat /sql/common.sql "/sql/$script"
  } | PGPASSWORD="$password" psql -X -q -tA -h "$host" -p "$port" -U "$user" -d "$database"
}

# TimescaleDB runs in the cluster and may still be starting; give each database five minutes.
wait_for() {
  tries=0
  until pg_isready -q -h "$1" -p "$2"; do
    tries=$((tries + 1))
    [ "$tries" -ge 100 ] && { echo "$1:$2 not reachable" >&2; exit 1; }
    sleep 3
  done
}
wait_for "$POSTGRES_HOST" "$POSTGRES_PORT"
wait_for "$TIMESCALE_HOST" "$TIMESCALE_PORT"

run "$POSTGRES_HOST" "$POSTGRES_PORT" "$POSTGRES_USER" "$POSTGRES_PASSWORD" "$POSTGRES_DB" main.sql \
  auth_user auth_password fleet_user fleet_password \
  dispatch_user dispatch_password notification_user notification_password
run "$POSTGRES_HOST" "$POSTGRES_PORT" "$POSTGRES_USER" "$POSTGRES_PASSWORD" "$TRACCAR_DB_NAME" traccar.sql \
  traccar_user traccar_password
run "$TIMESCALE_HOST" "$TIMESCALE_PORT" "$TIMESCALE_ADMIN_USER" "$TIMESCALE_ADMIN_PASSWORD" "$TIMESCALE_DB" telemetry.sql \
  tracking_user tracking_password
