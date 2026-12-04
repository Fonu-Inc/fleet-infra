-- The telemetry store. Tracking is its only writer.

SELECT pg_temp.tm_login_role(:'tracking_user', :'tracking_password');
SELECT pg_temp.tm_apply(format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO %I', current_database(), :'tracking_user'));
SELECT pg_temp.tm_apply(format('GRANT USAGE, CREATE ON SCHEMA public TO %I', :'tracking_user'));
-- The hypertable's chunks follow their parent's owner.
SELECT pg_temp.tm_own(:'tracking_user', 'telemetry_samples');
SELECT pg_temp.tm_own(:'tracking_user', 'tracking_quarantine');
SELECT pg_temp.tm_own(:'tracking_user', 'schema_migrations_tracking');

SELECT pg_temp.tm_report_unclaimed();
