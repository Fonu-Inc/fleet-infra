-- Load-test trackers: k6 IMEIs start 35977, seeded ones 35978. Test vehicles: plates starting K6.
BEGIN;

CREATE TEMP TABLE lt_devices ON COMMIT DROP AS
  SELECT id::text AS id, vehicle_id::text AS vehicle_id, imei
  FROM fleet_devices
  WHERE imei LIKE '35977%' OR imei LIKE '35978%';

-- Vehicles that carried a test tracker and no real one: their positions, alerts and scores came from the load test.
CREATE TEMP TABLE lt_touched ON COMMIT DROP AS
  SELECT DISTINCT d.vehicle_id AS id
  FROM lt_devices d
  WHERE d.vehicle_id IS NOT NULL
    AND NOT EXISTS (
      SELECT 1 FROM fleet_devices r
      WHERE r.vehicle_id::text = d.vehicle_id AND r.id::text NOT IN (SELECT id FROM lt_devices));

-- Test vehicles are deleted whole, unless a driver is assigned to one.
CREATE TEMP TABLE lt_vehicles ON COMMIT DROP AS
  SELECT v.id::text AS id
  FROM fleet_vehicles v
  WHERE (v.plate_number LIKE 'K6%' OR v.registration_number LIKE 'K6%')
    AND NOT EXISTS (
      SELECT 1 FROM fleet_devices r
      WHERE r.vehicle_id = v.id AND r.id::text NOT IN (SELECT id FROM lt_devices))
    AND NOT EXISTS (SELECT 1 FROM fleet_drivers r WHERE r.assigned_vehicle_id::text = v.id::text);

DO $$
DECLARE
  n bigint;
  t text;
BEGIN
  SELECT count(*) INTO n FROM lt_devices;  RAISE NOTICE 'test trackers found: %', n;
  SELECT count(*) INTO n FROM lt_touched;  RAISE NOTICE 'vehicles that carried only test trackers: %', n;
  SELECT count(*) INTO n FROM lt_vehicles; RAISE NOTICE 'K6 test vehicles to delete: %', n;
  IF EXISTS (SELECT 1 FROM lt_devices WHERE imei = '358657106993442') THEN
    RAISE EXCEPTION 'real tracker matched, stopping';
  END IF;

  DELETE FROM fleet_geofence_alert_reads WHERE alert_id::text IN (
    SELECT id::text FROM fleet_alerts
    WHERE vehicle_id::text IN (SELECT id FROM lt_touched UNION SELECT id FROM lt_vehicles));
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'fleet_geofence_alert_reads: % deleted', n;

  -- Position-driven rows on every vehicle that carried only test trackers.
  FOREACH t IN ARRAY ARRAY[
    'fleet_speeding_trip_alerts', 'fleet_alerts', 'violations', 'violation_streaks',
    'fleet_driver_behavior_events', 'fleet_vehicle_last_positions', 'fleet_road_speeding_state',
    'fleet_zone_occupancy', 'fleet_vehicle_fuel_levels'
  ] LOOP
    EXECUTE format('DELETE FROM %I WHERE vehicle_id::text IN (SELECT id FROM lt_touched UNION SELECT id FROM lt_vehicles)', t);
    GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE '%: % deleted', t, n;
  END LOOP;

  -- Everything else that belongs to a K6 test vehicle.
  FOR t IN
    SELECT c.table_name FROM information_schema.columns c
    JOIN information_schema.tables tb ON tb.table_schema = c.table_schema AND tb.table_name = c.table_name
    WHERE c.table_schema = 'public' AND c.column_name = 'vehicle_id' AND tb.table_type = 'BASE TABLE'
      AND c.table_name NOT IN ('fleet_vehicles', 'fleet_devices')
      AND c.table_name NOT LIKE 'dispatch%'
    ORDER BY 1
  LOOP
    EXECUTE format('DELETE FROM %I WHERE vehicle_id::text IN (SELECT id FROM lt_vehicles)', t);
    GET DIAGNOSTICS n = ROW_COUNT;
    IF n > 0 THEN RAISE NOTICE '%: % deleted', t, n; END IF;
  END LOOP;

  DELETE FROM fleet_device_verification_failures WHERE imei LIKE '35977%' OR imei LIKE '35978%';
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'fleet_device_verification_failures: % deleted', n;

  UPDATE fleet_vehicles SET gps_device_id = NULL
  WHERE gps_device_id::text IN (SELECT id FROM lt_devices UNION SELECT imei FROM lt_devices)
    AND id::text NOT IN (SELECT id FROM lt_vehicles);
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'fleet_vehicles: % kept vehicles unlinked from a test tracker', n;

  DELETE FROM fleet_devices WHERE id::text IN (SELECT id FROM lt_devices);
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'fleet_devices: % deleted', n;

  DELETE FROM fleet_vehicles WHERE id::text IN (SELECT id FROM lt_vehicles);
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'fleet_vehicles: % deleted', n;
END $$;

COMMIT;
