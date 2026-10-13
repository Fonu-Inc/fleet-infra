-- Helpers shared by every database this job provisions. Each change goes
-- through tm_apply so report mode prints exactly what enforce mode would run.

-- shown replaces the statement in the log when it carries a password.
CREATE OR REPLACE FUNCTION pg_temp.tm_apply(statement text, shown text DEFAULT NULL) RETURNS void AS $$
BEGIN
  IF current_setting('tm.apply') = 'true' THEN
    EXECUTE statement;
    RAISE NOTICE 'applied: %', coalesce(shown, statement);
  ELSE
    RAISE NOTICE 'would run: %', coalesce(shown, statement);
  END IF;
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION pg_temp.tm_login_role(role_name text, role_password text) RETURNS void AS $$
BEGIN
  IF coalesce(role_name, '') = '' OR role_name = current_user OR coalesce(role_password, '') = '' THEN
    IF current_setting('tm.apply') = 'true' THEN
      RAISE EXCEPTION 'service login % is missing or is the admin login', coalesce(role_name, '<unset>');
    END IF;
    RAISE WARNING 'service login % is missing or is the admin login; give it its own credentials', coalesce(role_name, '<unset>');
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = role_name) THEN
    PERFORM pg_temp.tm_apply(
      format('ALTER ROLE %I LOGIN PASSWORD %L', role_name, role_password),
      format('ALTER ROLE %I LOGIN ... PASSWORD <redacted>', role_name));
  ELSE
    PERFORM pg_temp.tm_apply(
      format('CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD %L', role_name, role_password),
      format('CREATE ROLE %I LOGIN ... PASSWORD <redacted>', role_name));
  END IF;
  -- The admin keeps the ability to manage what the service owns.
  PERFORM pg_temp.tm_apply(format('GRANT %I TO %I', role_name, current_user));
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION pg_temp.tm_own(role_name text, table_name text) RETURNS void AS $$
BEGIN
  IF to_regclass(format('public.%I', table_name)) IS NULL THEN
    RAISE NOTICE 'skipped, not created yet: %', table_name;
    RETURN;
  END IF;
  PERFORM pg_temp.tm_apply(format('ALTER TABLE public.%I OWNER TO %I', table_name, role_name));
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION pg_temp.tm_grant(privileges text, table_name text, role_name text) RETURNS void AS $$
BEGIN
  IF to_regclass(format('public.%I', table_name)) IS NULL THEN
    RAISE NOTICE 'skipped grant, not created yet: %', table_name;
    RETURN;
  END IF;
  PERFORM pg_temp.tm_apply(format('GRANT %s ON public.%I TO %I', privileges, table_name, role_name));
END $$ LANGUAGE plpgsql;

-- Tables nobody claimed stay with the admin, so no service can reach them.
-- Listed so an unmapped table is noticed before a service needs it.
CREATE OR REPLACE FUNCTION pg_temp.tm_report_unclaimed() RETURNS void AS $$
DECLARE t record;
BEGIN
  FOR t IN
    SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'S')
      AND pg_get_userbyid(c.relowner) = current_user
      AND NOT (c.relkind = 'S' AND EXISTS (
        SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype IN ('a', 'i')))
      -- Extension objects such as PostGIS's spatial_ref_sys belong to the admin by design.
      AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.objid = c.oid AND d.deptype = 'e')
    ORDER BY c.relname
  LOOP
    RAISE WARNING 'unclaimed, still owned by admin: %', t.relname;
  END LOOP;
END $$ LANGUAGE plpgsql;
