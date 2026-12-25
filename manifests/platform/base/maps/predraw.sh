#!/bin/sh
# Draws the tiles most people open before anyone asks: one at a time, with a pause after each new
# one, so the renderer stays free for real requests. $1 lists the tiles around vehicles.
set -eu
base=${MAPS_URL:-https://maps:8443}
stop=$(($(date +%s) + ${MAX_SECONDS:-19800}))

# minZoom maxZoom, over the whole Nigeria map
nigeria() {
  awk -v w=2.6 -v s=4.2 -v e=14.7 -v n=13.9 -v from="$1" -v to="$2" '
    function X(lon, z) { return int((lon + 180) / 360 * 2 ^ z) }
    function Y(lat, z, r) { r = lat * atan2(0, -1) / 180; return int((1 - log(sin(r) / cos(r) + 1 / cos(r)) / atan2(0, -1)) / 2 * 2 ^ z) }
    BEGIN { for (z = from; z <= to; z++) for (x = X(w, z); x <= X(e, z); x++) for (y = Y(n, z); y <= Y(s, z); y++) print z "/" x "/" y }'
}

# $1 path before the tile, $2 after it
each() { { nigeria 0 9; cat "$list"; nigeria 10 11; } | sed "s#^#$1/#; s#\$#$2#"; }

list=$1
# Phones first: the map data newer apps draw from (it stops at zoom 15), then pictures for older
# ones. Last, the plain size the web uses on ordinary monitors.
{
  each data/protomaps .pbf | grep -v "/16/"
  each styles/dark @2x.png
  each styles/light @2x.png
  each styles/light .png
} | {
  drawn=0 kept=0 failed=0
  while read -r tile; do
    if [ "$(date +%s)" -ge "$stop" ]; then echo "out of time, the rest waits for the next run"; break; fi
    # Tried again before it counts as failed: one dropped request in thousands is normal on a busy server.
    if ! headers=$(curl -fsS -m 60 --retry 3 --retry-delay 2 --retry-all-errors -D - -o /dev/null -w 'took %{time_total}s, answer %{http_code}' "$base/$tile" 2>/dev/null); then
      failed=$((failed + 1)); echo "a tile failed: $(echo "$headers" | tail -1)"
    elif echo "$headers" | grep -qi "X-Cache-Status: HIT"; then
      kept=$((kept + 1))
    else
      drawn=$((drawn + 1)); sleep "${PAUSE:-0.3}"
    fi
  done
  # Counts only: tile numbers in a log would show where vehicles are.
  echo "drawn $drawn, already kept $kept, failed $failed"
  [ "$failed" -eq 0 ]
}
