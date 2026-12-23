#!/bin/sh
# Draws the tiles most people open before anyone asks: one at a time, with a pause, so the
# renderer stays free for real requests. Tiles already in the cache return at once.
set -eu
base=http://127.0.0.1:8080
until wget -q -T 5 -O /dev/null "$base/health" 2>/dev/null; do sleep 5; done

# minLon minLat maxLon maxLat minZoom maxZoom
tiles() {
  awk -v w="$1" -v s="$2" -v e="$3" -v n="$4" -v from="$5" -v to="$6" '
    function X(lon, z) { return int((lon + 180) / 360 * 2 ^ z) }
    function Y(lat, z, r) { r = lat * atan2(0, -1) / 180; return int((1 - log(sin(r) / cos(r) + 1 / cos(r)) / atan2(0, -1)) / 2 * 2 ^ z) }
    BEGIN { for (z = from; z <= to; z++) for (x = X(w, z); x <= X(e, z); x++) for (y = Y(n, z); y <= Y(s, z); y++) print z "/" x "/" y }'
}

draw() {
  while read -r tile; do
    for style in dark light; do
      wget -q -T 60 -O /dev/null "$base/styles/$style/$tile@2x.png" || echo "skipped $style/$tile"
      sleep "${PAUSE:-0.3}"
    done
  done
}

{
  tiles 2.6 4.2 14.7 13.9 0 11  # Nigeria
  tiles 3.2 6.4 3.6 6.75 12 16  # Lagos
} | if [ "${1:-}" = list ]; then cat; else draw; echo "Pre-draw finished"; fi
