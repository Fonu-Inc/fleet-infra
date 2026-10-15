-- Traccar's own database. Traccar is its only user.

SELECT pg_temp.tm_login_role(:'traccar_user', :'traccar_password');
SELECT pg_temp.tm_apply(format('ALTER DATABASE %I OWNER TO %I', current_database(), :'traccar_user'));
SELECT pg_temp.tm_apply(format('ALTER SCHEMA public OWNER TO %I', :'traccar_user'));
SELECT pg_temp.tm_apply(format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database()));

-- Per object rather than REASSIGN OWNED, which would also hand over every
-- other database the admin owns.
SELECT pg_temp.tm_apply(format('ALTER %s public.%I OWNER TO %I',
  CASE c.relkind WHEN 'S' THEN 'SEQUENCE' WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' ELSE 'TABLE' END,
  c.relname, :'traccar_user'))
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
  AND pg_get_userbyid(c.relowner) = current_user
  AND NOT (c.relkind = 'S' AND EXISTS (
    SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype IN ('a', 'i')));

SELECT pg_temp.tm_report_unclaimed();
