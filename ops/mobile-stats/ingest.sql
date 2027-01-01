-- Executed on the dedicated reporting database only. RLS applies under the caller's world role.
BEGIN;
CREATE SCHEMA IF NOT EXISTS mobile_api;
REVOKE ALL ON SCHEMA mobile_api FROM PUBLIC;
CREATE OR REPLACE FUNCTION mobile_api.aof_mobile_ingest_v1(
    batch jsonb, first_age integer, last_age integer, oldest integer
) RETURNS integer LANGUAGE plpgsql SECURITY INVOKER
SET search_path = pg_catalog, pg_temp AS $body$
DECLARE
    today date := (now() AT TIME ZONE 'Europe/Moscow')::date;
    first_day date := today-first_age;
    last_day date := today-last_age;
    next_age integer;
BEGIN
    IF NOT coalesce(current_user IN ('mobile_ru','mobile_en') AND first_age BETWEEN last_age AND oldest
        AND last_age >= 0 AND oldest <= 120 AND first_age-last_age <= 6
        AND jsonb_typeof(batch)='array' AND jsonb_array_length(batch)=4*(first_age-last_age+1),false)
    THEN RAISE EXCEPTION 'Invalid reporting window' USING ERRCODE='22023'; END IF;

    CREATE TEMP TABLE incoming (LIKE mobile.daily INCLUDING CONSTRAINTS) ON COMMIT DROP;
    INSERT INTO incoming SELECT * FROM jsonb_populate_recordset(NULL::mobile.daily,batch);
    IF EXISTS (SELECT FROM incoming WHERE 'mobile_'||lower(world)<>current_user
               OR day NOT BETWEEN first_day AND last_day
               OR captured NOT BETWEEN now()-interval '3 minutes' AND now()+interval '1 minute'
               OR least(dau,newcomers,mau,month_new,gross,net,payers,active_payers,cohort,r1,r2,r7,r30,revenue30)<0
               OR newcomers>dau OR month_new>mau OR active_payers>least(payers,dau)
               OR greatest(r1,r2,r7,r30)>cohort)
       OR EXISTS (SELECT FROM incoming GROUP BY day HAVING count(DISTINCT app)<>4)
    THEN RAISE EXCEPTION 'Invalid aggregate batch' USING ERRCODE='22023'; END IF;
    INSERT INTO mobile.daily AS d SELECT * FROM incoming
    ON CONFLICT (world,day,app) DO UPDATE SET
        captured=excluded.captured, aligned=excluded.aligned, dau=excluded.dau, newcomers=excluded.newcomers,
        mau=excluded.mau, month_new=excluded.month_new, gross=excluded.gross, net=excluded.net,
        payers=excluded.payers, active_payers=excluded.active_payers, cohort=excluded.cohort,
        r1=excluded.r1, r2=excluded.r2, r7=excluded.r7, r30=excluded.r30, revenue30=excluded.revenue30
    WHERE d.captured < excluded.captured;
    INSERT INTO mobile.checkpoint
    SELECT world,day,app,mobile.quarter_slot(captured),
           dau,newcomers,gross,payers
      FROM incoming WHERE day=(captured AT TIME ZONE 'Europe/Moscow')::date
    ON CONFLICT DO NOTHING;
    DELETE FROM mobile.checkpoint WHERE day < (now() AT TIME ZONE 'Europe/Moscow')::date-1;

    -- RLS limits this search to the reporting world. No player or financial values are returned.
    SELECT min(age) INTO next_age FROM generate_series(2,oldest) AS ages(age)
    WHERE (SELECT count(*) FROM mobile.daily d WHERE d.day=today-age
           AND d.captured >= (today::timestamp AT TIME ZONE 'Europe/Moscow')) < 4;
    RETURN coalesce(next_age,-1);
END $body$;
REVOKE ALL ON FUNCTION mobile_api.aof_mobile_ingest_v1(jsonb,integer,integer,integer) FROM PUBLIC;
GRANT USAGE ON SCHEMA mobile_api TO mobile_ru,mobile_en;
GRANT EXECUTE ON FUNCTION mobile_api.aof_mobile_ingest_v1(jsonb,integer,integer,integer) TO mobile_ru,mobile_en;
COMMIT;
