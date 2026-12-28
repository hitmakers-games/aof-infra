-- Local game server only. No password. Local PostgreSQL peer authentication as the service user.
BEGIN;
SET LOCAL lock_timeout='1500ms';
SET LOCAL statement_timeout='5s';
DO $role$
BEGIN
    IF to_regclass('public.play_platform_day') IS NULL OR to_regclass('public.payment') IS NULL THEN
        RAISE EXCEPTION 'Missing game tables';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='aof_mobile_report') THEN
        CREATE ROLE aof_mobile_report LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS CONNECTION LIMIT 1 PASSWORD NULL;
        COMMENT ON ROLE aof_mobile_report IS 'AOF-3707 aggregate export only';
    ELSIF NOT EXISTS (
        SELECT FROM pg_roles WHERE rolname='aof_mobile_report'
        AND shobj_description(oid,'pg_authid')='AOF-3707 aggregate export only'
        AND NOT rolsuper AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolreplication AND NOT rolbypassrls
    ) THEN RAISE EXCEPTION 'Existing role aof_mobile_report is not owned by this exporter'; END IF;
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO aof_mobile_report',current_database());
    IF to_regclass('public.play_platform_msk') IS NOT NULL THEN
        GRANT SELECT(activity_day,player_id,platform,event) ON public.play_platform_msk TO aof_mobile_report;
    END IF;
END $role$;
ALTER ROLE aof_mobile_report SET default_transaction_read_only TO on;
ALTER ROLE aof_mobile_report SET statement_timeout TO '15s';
ALTER ROLE aof_mobile_report SET search_path TO pg_catalog, public;
GRANT USAGE ON SCHEMA public TO aof_mobile_report;
GRANT SELECT(activity_day,player_id,platform,event,confirmed) ON public.play_platform_day TO aof_mobile_report;
GRANT SELECT(player_id,operator,payment_status,initiated_at,sum_rub_total,sum_rub_our) ON public.payment TO aof_mobile_report;
COMMIT;
