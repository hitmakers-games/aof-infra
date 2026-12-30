-- Run only in the isolated mobile reporting DB, after AOF-3707.
BEGIN;
SET LOCAL lock_timeout='2s';
DO $roles$
BEGIN
    IF current_database() <> 'mobile_stats' OR to_regclass('mobile.report') IS NULL
       THEN RAISE EXCEPTION 'Missing reporting database'; END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='play_recorder') THEN
        CREATE ROLE play_recorder NOLOGIN NOINHERIT;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='play_gateway') THEN
        CREATE ROLE play_gateway LOGIN NOINHERIT CONNECTION LIMIT 5;
    END IF;
END $roles$;
ALTER ROLE play_gateway SET statement_timeout TO '2s';
GRANT CONNECT ON DATABASE mobile_stats TO play_gateway;
CREATE SCHEMA IF NOT EXISTS play_diag;
CREATE SCHEMA IF NOT EXISTS play_signal;
REVOKE ALL ON SCHEMA play_diag, play_signal FROM PUBLIC;
CREATE TABLE IF NOT EXISTS play_diag.attempt (
    fingerprint text PRIMARY KEY CHECK (fingerprint ~ '^[0-9a-f]{64}$'),
    world text NOT NULL CHECK (world IN ('EN','RU')),
    placed timestamptz NOT NULL,
    player bigint NOT NULL CHECK (player>0),
    nickname varchar(48) NOT NULL CHECK (nickname !~ '[@<>[:cntrl:]]'),
    pack varchar(48) NOT NULL CHECK (pack ~ '^[A-Za-z0-9_-]+$'),
    state text NOT NULL CHECK (state IN ('STARTED','GEMS_GRANTED','GEMS_TAKEN','REFUNDED'))
);
CREATE INDEX IF NOT EXISTS play_attempt_time ON play_diag.attempt(placed DESC);
CREATE TABLE IF NOT EXISTS play_diag.refresh (
    world text PRIMARY KEY CHECK (world IN ('EN','RU')),
    seen timestamptz NOT NULL
);
CREATE TABLE IF NOT EXISTS play_diag.event (
    fingerprint text REFERENCES play_diag.attempt ON DELETE CASCADE,
    step text NOT NULL,
    code integer NOT NULL,
    detail integer NOT NULL,
    build integer NOT NULL,
    received timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (fingerprint,step)
);
ALTER TABLE play_diag.attempt ENABLE ROW LEVEL SECURITY;
ALTER TABLE play_diag.refresh ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS per_world ON play_diag.attempt;
CREATE POLICY per_world ON play_diag.attempt TO mobile_en,mobile_ru
    USING ('mobile_'||lower(world)=current_user) WITH CHECK ('mobile_'||lower(world)=current_user);
DROP POLICY IF EXISTS per_world ON play_diag.refresh;
CREATE POLICY per_world ON play_diag.refresh TO mobile_en,mobile_ru
    USING ('mobile_'||lower(world)=current_user) WITH CHECK ('mobile_'||lower(world)=current_user);
DROP POLICY IF EXISTS matching ON play_diag.attempt;
CREATE POLICY matching ON play_diag.attempt FOR SELECT TO play_recorder USING (true);
GRANT USAGE ON SCHEMA play_diag TO mobile_en,mobile_ru,play_recorder;
GRANT SELECT,INSERT,DELETE,UPDATE(state) ON play_diag.attempt TO mobile_en,mobile_ru;
GRANT SELECT,INSERT,UPDATE(seen) ON play_diag.refresh TO mobile_en,mobile_ru;
GRANT SELECT(fingerprint,placed) ON play_diag.attempt TO play_recorder;
GRANT INSERT ON play_diag.event TO play_recorder;

-- Only the existing world-authenticated receiver exposes this RPC. Empty batches update health.
CREATE OR REPLACE FUNCTION mobile_api.aof_play_import_v1(batch jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $import$
DECLARE
    source text := upper(right(current_user,2));
    n integer;
BEGIN
    IF current_user NOT IN ('mobile_ru','mobile_en') OR batch IS NULL
       OR jsonb_typeof(batch)<>'array' OR jsonb_array_length(batch)>75
       THEN RAISE EXCEPTION 'Invalid batch' USING ERRCODE='22023'; END IF;
    WITH incoming AS MATERIALIZED (
        SELECT fingerprint,world,placed,player,nickname,pack,state FROM jsonb_to_recordset(batch)
            AS r(fingerprint text,world text,placed timestamptz,player bigint,nickname text,pack text,state text)
        WHERE world=source AND placed BETWEEN now()-interval '8 days' AND now()+interval '2 minutes'
    ), changed AS (
        INSERT INTO play_diag.attempt AS a(fingerprint,world,placed,player,nickname,pack,state)
        SELECT i.* FROM incoming i
        LEFT JOIN play_diag.attempt old USING(fingerprint)
        WHERE old.fingerprint IS NULL OR old.state IS DISTINCT FROM i.state
        ON CONFLICT(fingerprint) DO UPDATE SET state=excluded.state
        WHERE a.player=excluded.player AND a.world=excluded.world AND a.placed=excluded.placed AND a.pack=excluded.pack
        RETURNING fingerprint
    )
    SELECT count(*) INTO n FROM incoming i
    LEFT JOIN changed c USING(fingerprint)
    LEFT JOIN play_diag.attempt old USING(fingerprint)
    WHERE c.fingerprint IS NOT NULL OR (old.state=i.state AND old.player=i.player AND old.placed=i.placed AND old.pack=i.pack);
    IF n<>jsonb_array_length(batch) THEN RAISE EXCEPTION 'Invalid checkout' USING ERRCODE='22023'; END IF;
    DELETE FROM play_diag.attempt WHERE placed < now()-interval '30 days';
    INSERT INTO play_diag.refresh(world,seen) VALUES(source,now())
        ON CONFLICT(world) DO UPDATE SET seen=excluded.seen;
    RETURN n;
END $import$;
REVOKE ALL ON FUNCTION mobile_api.aof_play_import_v1(jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION mobile_api.aof_play_import_v1(jsonb) TO mobile_en,mobile_ru;

-- The only public operation. No caller-supplied identity, money, message or server status.
-- Unknown proofs allocate no rows. A 409 tells the worker to retry after the world import.
CREATE OR REPLACE FUNCTION play_signal.aof_play_event_v1(proof text,step text,code integer,detail integer,build integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $event$
DECLARE
    fp text;
BEGIN
    IF NOT coalesce(proof ~ '^[a-f0-9]{64}$' AND build>0 AND
        (detail=0 OR (step='RESULT' AND detail BETWEEN 1 AND 100)
          OR (step='DELIVERY' AND code=0 AND detail IN (1,2))) AND
        CASE
          WHEN step IN ('START','OPENED','EMPTY','PENDING','PURCHASED') THEN code=0
          WHEN step IN ('PRODUCT','LAUNCH','RESULT') THEN code BETWEEN -3 AND 100 AND code<>0
          WHEN step='VALIDATION' THEN code BETWEEN 1 AND 7
          WHEN step='UNAVAILABLE' THEN code BETWEEN 0 AND 100
          WHEN step='DELIVERY' THEN code=0 OR code BETWEEN 100 AND 599
          ELSE false END,false)
    THEN RAISE EXCEPTION 'Invalid signal' USING ERRCODE='PT400'; END IF;
    fp := encode(sha256(decode(proof,'hex')),'hex');
    IF NOT EXISTS(SELECT FROM play_diag.attempt a WHERE a.fingerprint=fp AND a.placed>now()-interval '8 days')
       THEN RAISE EXCEPTION 'Checkout not imported' USING ERRCODE='PT409'; END IF;
    INSERT INTO play_diag.event(fingerprint,step,code,detail,build)
    VALUES(fp,CASE WHEN step='DELIVERY' AND code BETWEEN 200 AND 299 THEN 'ACCEPTED' ELSE step END,
           code,detail,build)
    ON CONFLICT DO NOTHING;
END $event$;
ALTER FUNCTION play_signal.aof_play_event_v1(text,text,integer,integer,integer) OWNER TO play_recorder;
REVOKE ALL ON FUNCTION play_signal.aof_play_event_v1(text,text,integer,integer,integer) FROM PUBLIC;
GRANT USAGE ON SCHEMA play_signal TO play_gateway;
GRANT EXECUTE ON FUNCTION play_signal.aof_play_event_v1(text,text,integer,integer,integer) TO play_gateway;

-- Prefer game facts, then bound receipts. Arrival order does not affect the outcome.
-- Keep the first error even if delivery later recovers.
CREATE OR REPLACE VIEW mobile.play_diagnostics AS
SELECT a.placed,a.world,a.player::text AS player,a.nickname,a.pack,a.state,
       CASE WHEN a.state='REFUNDED' THEN 'REFUNDED'
            WHEN a.state='GEMS_TAKEN' THEN 'CREDITED'
            WHEN a.state='GEMS_GRANTED' OR e.step='ACCEPTED' THEN 'GRANTING'
            WHEN e.step='DELIVERY' THEN 'DELIVERY_ERROR'
            WHEN e.step='PURCHASED' THEN 'PURCHASED'
            WHEN e.step='PENDING' THEN 'PENDING'
            WHEN e.step IN ('RESULT','LAUNCH') AND e.code=1 AND e.detail=0 THEN 'CANCELED'
            WHEN e.step IN ('VALIDATION','PRODUCT','UNAVAILABLE','LAUNCH','RESULT') THEN 'ERROR'
            ELSE 'UNKNOWN' END AS outcome,
       coalesce(d.step,e.step) AS step,coalesce(d.code,e.code) AS code,
       coalesce(d.detail,e.detail) AS detail,coalesce(d.build,e.build) AS build
FROM play_diag.attempt a
LEFT JOIN LATERAL (
    SELECT step,code,detail,build FROM play_diag.event x WHERE x.fingerprint=a.fingerprint
    ORDER BY array_position(ARRAY['ACCEPTED','DELIVERY','PURCHASED','PENDING','RESULT','EMPTY',
                                  'LAUNCH','UNAVAILABLE','PRODUCT','VALIDATION','OPENED','START'],step)
    LIMIT 1
) e ON true
LEFT JOIN play_diag.event d ON d.fingerprint=a.fingerprint AND d.step='DELIVERY';
CREATE OR REPLACE VIEW mobile.play_refresh AS SELECT world,seen FROM play_diag.refresh;
GRANT SELECT ON mobile.play_diagnostics,mobile.play_refresh TO mobile_reader;
NOTIFY pgrst,'reload schema';
COMMIT;
