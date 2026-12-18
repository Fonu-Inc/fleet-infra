-- Positions and unknown-tracker records sent by the load-test trackers.
DO $$
DECLARE n bigint;
BEGIN
  DELETE FROM telemetry_samples
  WHERE imei LIKE '35977%' OR imei LIKE '35978%' OR device_id LIKE '35977%' OR device_id LIKE '35978%';
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'telemetry_samples: % deleted', n;

  DELETE FROM tracking_quarantine WHERE imei LIKE '35977%' OR imei LIKE '35978%';
  GET DIAGNOSTICS n = ROW_COUNT; RAISE NOTICE 'tracking_quarantine: % deleted', n;
END $$;
