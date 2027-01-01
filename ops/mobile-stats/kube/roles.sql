-- Local to the new database. CNPG manages the two login passwords from individual Secrets.
BEGIN;
DO $check$
BEGIN
    IF current_database() <> 'mobile_stats' THEN RAISE EXCEPTION 'Unexpected database'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='mobile_gateway') THEN
        CREATE ROLE mobile_gateway NOINHERIT LOGIN CONNECTION LIMIT 6;
    END IF;
END $check$;
ALTER ROLE mobile_ru NOLOGIN;
ALTER ROLE mobile_en NOLOGIN;
ALTER ROLE mobile_reader SET default_transaction_read_only TO on;
ALTER ROLE mobile_reader SET statement_timeout TO '10s';
ALTER ROLE mobile_gateway SET statement_timeout TO '10s';
GRANT mobile_ru, mobile_en TO mobile_gateway;
GRANT USAGE ON SCHEMA mobile_api TO mobile_gateway;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE CONNECT ON DATABASE mobile_stats FROM PUBLIC;
GRANT CONNECT ON DATABASE mobile_stats TO mobile_gateway, mobile_reader, mobile_owner;
REVOKE CREATE ON DATABASE mobile_stats FROM PUBLIC;
COMMIT;
