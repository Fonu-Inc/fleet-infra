-- Every tile within :radius_km of a vehicle's last known position, once each, as zoom/x/y.
-- Positions are rounded to about 1 km, so vehicles parked together count as one circle.
WITH places AS (
  SELECT DISTINCT round(ST_X(geom::geometry)::numeric, 2)::float8 AS lon, round(ST_Y(geom::geometry)::numeric, 2)::float8 AS lat
  FROM fleet_vehicle_last_positions
  WHERE geom IS NOT NULL
), circles AS (
  -- Centre and radius in tile units; web mercator keeps a small circle round.
  SELECT z, (lon + 180) / 360 * 2 ^ z AS cx,
    (1 - ln(tan(radians(lat)) + 1 / cos(radians(lat))) / pi()) / 2 * 2 ^ z AS cy,
    :radius_km / (40075 * cos(radians(lat))) * 2 ^ z AS r
  FROM places, generate_series(12, 16) AS z
)
SELECT DISTINCT z, x, y
FROM circles,
  generate_series(floor(cx - r)::int, floor(cx + r)::int) AS x,
  generate_series(floor(cy - r)::int, floor(cy + r)::int) AS y
WHERE greatest(x - cx, cx - x - 1, 0) ^ 2 + greatest(y - cy, cy - y - 1, 0) ^ 2 <= r ^ 2
ORDER BY z, x, y;
